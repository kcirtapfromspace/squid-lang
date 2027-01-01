"""Build and exercise the Squid HTTP server, and what the rest of the runtime shows only from outside a
program or across modules. Run after zig build."""
import concurrent.futures
import contextlib
import email.utils
import http.server
import os
from pathlib import Path
import resource
import select
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

# A small or busy machine: waits and limits grow together, so that the tests still show the same.
STRETCH = float(os.environ.get("SQUID_SLOW", "1"))

THREAD = "--sanitize=thread" in sys.argv
EXTRA = ["--sanitize=thread"] if THREAD else []
SAN = EXTRA or ["--sanitize"]

ROOT = Path(__file__).resolve().parents[1]
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
GET = b"GET / HTTP/1.1\r\nHost: local\r\n\r\n"
POST = b"POST /echo HTTP/1.1\r\nHost: local\r\n"
CHUNK = b"Transfer-Encoding: chunked\r\n"
CL = b"Content-Length: 5\r\n"

# Takes the number of threads. Time runs out after a second.
SLOW = """
import "std/env"
import "std/http"
import "std/proc"
import "std/time"

fn main() !io !net !time !env !proc !alloc -> Result(unit) {
    let _ = proc.catch_stop()
    let threads = env.args()[0].to_i64() ?? 1
    let s = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: threads, idle: 1.0 })?
    eprint(s.port())
    s.run(|req| {
        if req.path == "/sleep" { time.sleep(1.5) }
        if req.path == "/big" { return http.text(200, "x".repeat(3000000)) }
        http.text(200, "hello")
    })?
    print(proc.stopping())
    .ok
}
"""

# What to do is the first argument.
PROGRAM = """
import "std/env"
import "std/http"
import "std/net"
import "std/proc"
import "std/task"
import "std/time"

fn main() !io !net !time !env !proc !thread !panic !alloc -> Result(unit) {
    let what = env.args()[0]
    if what == "write" { write("x".repeat(100000)) }
    if what == "run" { write(proc.run(["echo", "hi"])?.text()) }
    if what == "sleep" { time.sleep(1e300) }
    if what == "find" { print("x".repeat(3000000).find_last("yx").is_none()) }
    if what == "accept" {
        let l = net.listen("127.0.0.1", 0)?
        eprint(l.port())
        time.sleep(0.3)
        print(l.accept()?.read_line()? ?? "")
    }
    if what == "early" {
        let _ = proc.catch_stop()
        let server = http.listen(http.Server { host: "127.0.0.1", port: 0 })?
        let _ = proc.run(["sh", "-c", "kill -TERM ${proc.pid()}"])?
        let _ = proc.wait_stop(5.0)
        server.run(|_req| http.empty(204))?
        print("stopped")
    }
    if what == "stuck" {
        let _ = task.spawn(|| { while true { print("tick") } })
        time.sleep(0.3)
        panic("out of here")
    }
    .ok
}
"""

TESTS = """
import "std/fs"
import "std/net"
import "std/proc"
import "std/task"

fn mode(path: str) !proc !alloc !panic -> str { proc.run(["ls", "-l", path]).unwrap().text()[0..10] }

test "threads that write do not mix their bytes" {
    let l = net.listen("127.0.0.1", 0)?
    let c = net.connect("127.0.0.1", l.port(), 10.0)?
    let s = l.accept()?
    let writers = ["a", "b", "c", "d"].map(|x| task.spawn(|| {
        for _ in 0..20 { c.write_text(x.repeat(60000) + "\\n").unwrap() }
    }))
    for _ in 0..80 {
        let line = s.read_line()?.unwrap()
        assert_eq(line, line[0..1].repeat(60000))
    }
    for w in writers { w.join() }
}

test "permissions stay" {
    let d = fs.temp_dir()?
    let p = d + "/x"
    fs.write_atomic(p, "a".bytes())?
    fs.write_text(d + "/y", "a")?
    assert_eq(mode(p), mode(d + "/y"))
    let _ = proc.run(["chmod", "600", p])?
    fs.write_atomic(p, "a".bytes())?
    assert_eq(mode(p), "-rw-------")
    let _ = proc.run(["chmod", "4644", p])?
    // A sandbox may strip setuid even when chmod reports success.
    let before = mode(p)
    assert(before == "-rwSr--r--" || before == "-rw-r--r--")
    fs.make_executable(p)?
    assert_eq(mode(p), if before == "-rwSr--r--" { "-rwsr--r--" } else { "-rwxr--r--" })
    fs.write_atomic(p, "b".bytes())?
    assert_eq(mode(p), "-rwxr--r--")
    fs.remove_all(d)?
}
"""


STREAMS = """
import "std/http"
import "std/task"

fn main() !io !net !alloc !panic !thread -> Result(unit) {
    let s = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2, idle: 1.0 })?
    let saved: task.Mutex(Option(http.Stream)) = task.Mutex.new(.none)
    let waiter: task.Mutex(Option(task.Task(bool))) = task.Mutex.new(.none)
    eprint(s.port())
    s.run(|req| {
        let path = req.path
        let status = path[1..].to_i64() ?? 200
        let fields = [http.Header { name: req.param("name") ?? "X-Test", value: "yes" }]
        http.stream(status, fields, |out| {
            if req.method == "HEAD" || status != 200 { panic("unexpected body") }
            if path == "/slow" {
                let data = "x".repeat(262144).bytes()
                while out.write(data).is_ok() {}
                eprint("blocked")
                return
            }
            if path == "/share" {
                saved.set(.some(out))
                waiter.set(.some(task.spawn(|| out.wait(60.0))))
                let writers = ["a", "b"].map(|x| task.spawn(|| {
                    for _ in 0..10 { out.write_text(x.repeat(100000)).unwrap() }
                }))
                for w in writers { w.join() }
                return
            }
            out.write_text("hello").unwrap()
            if path == "/wait" {
                assert(!out.wait(60.0))
                assert(out.write_text("gone").is_err())
                eprint("gone")
                return
            }
            if path == "/leave" {
                assert(!out.wait(60.0))
                return
            }
            out.write([]).unwrap()
            assert(out.wait(0.4))
            out.write([0, 255, 1, 2, 3, 4, 5, 6, 7, 8, 9]).unwrap()
        })
    })?
    assert(!waiter.get().unwrap().join())
    let old = saved.get().unwrap()
    assert(!old.wait(1.0))
    assert(old.write_text("late").is_err())
    .ok
}
"""


def chunk(f):
    line = f.readline(32)
    assert line.endswith(b"\r\n") and line[:-2] and all(
        b in b"0123456789abcdefABCDEF" for b in line[:-2]), line
    size = int(line[:-2], 16)
    assert size <= 100000
    data = f.read(size)
    assert len(data) == size and f.read(2) == b"\r\n"
    return data


def streams(tmp):
    source, binary = Path(tmp, "streams.sq"), Path(tmp, "streams")
    source.write_text(STREAMS)
    subprocess.run([SQUIDC, "build", *SAN, source, "-o", binary], check=True)

    def start(c, f, path=b"", status=200, method=b"GET", version=b"1.1"):
        c.sendall(method + b" /" + path + b" HTTP/" + version + b"\r\nHost: local\r\n\r\n")
        assert f.readline().startswith(b"HTTP/" + version + b" " + str(status).encode() + b" ")
        fields = []
        while (line := f.readline()) != b"\r\n":
            assert line
            fields.append(line)
        assert b"X-Test: yes\r\n" in fields and b"Connection: close\r\n" in fields
        assert not any(line.lower().startswith(b"content-length:") for line in fields)
        te = [line for line in fields if line.lower().startswith(b"transfer-encoding:")]
        assert te == ([CHUNK] if version == b"1.1" and status == 200 else [])

    with subprocess.Popen([binary], stderr=subprocess.PIPE, bufsize=0) as p:
        try:
            port = int(p.stderr.readline())
            for version in (b"1.1", b"1.0"):
                with connect(port) as c, c.makefile("rb", buffering=0) as f:
                    start(c, f, version=version)
                    assert (chunk(f) if version == b"1.1" else f.read(5)) == b"hello"
                    c.sendall(GET)
                    assert not select.select([c], [], [], 0.1)[0]
                    tail = bytes([0, 255, *range(1, 10)])
                    if version == b"1.1":
                        assert chunk(f) == tail and chunk(f) == b""
                        tail = b""
                    assert f.read() == tail
            for method, status in [(b"HEAD", 200), (b"GET", 204), (b"GET", 304)]:
                with connect(port) as c, c.makefile("rb") as f:
                    start(c, f, str(status).encode(), status, method)
                    assert not f.read()
            for name in [b"Date", b"transfer-encoding", b"Connection", b"Content-Length"]:
                with connect(port) as c, c.makefile("rb") as f:
                    c.sendall(GET.replace(b"/ ", b"/?name=" + name + b" "))
                    assert reply(f, 500) == b""
            with connect(port) as c, c.makefile("rb") as f:
                start(c, f, b"share")
                assert sorted(chunk(f) for _ in range(20)) == [b"a" * 100000] * 10 + [b"b" * 100000] * 10
                assert chunk(f) == b"" and not f.read()
            with connect(port) as c, c.makefile("rb") as f:
                start(c, f, b"wait")
                assert chunk(f) == b"hello"
                c.sendall(GET)
            assert select.select([p.stderr], [], [], 2)[0] and p.stderr.readline() == b"gone\n"
            with connect(port) as c:
                c.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 16384)
                before = time.monotonic()
                c.sendall(GET.replace(b"/ ", b"/slow "))
                assert select.select([p.stderr], [], [], 5)[0] and p.stderr.readline() == b"blocked\n"
                assert time.monotonic() - before >= 0.9
            with contextlib.ExitStack() as stack:
                for _ in range(500):
                    c = stack.enter_context(connect(port))
                    f = stack.enter_context(c.makefile("rb"))
                    start(c, f, b"wait")
                    assert chunk(f) == b"hello"
                c = stack.enter_context(connect(port))
                left = stack.enter_context(c.makefile("rb"))
                start(c, left, b"leave")
                assert chunk(left) == b"hello"
                p.terminate()
                _, log = p.communicate(timeout=5 * STRETCH)
                assert chunk(left) == b"" and not left.read()  # whole
                assert not f.read()  # cut: its writer was refused
                assert p.returncode == 0 and log == b"gone\n" * 500, log[:500]
        finally:
            if p.poll() is None:
                p.kill()


def connect(port):
    return socket.create_connection(("127.0.0.1", port), timeout=6 * STRETCH)


def reply(f, status, head=False):
    line = f.readline()
    assert line.split()[1:2] == [str(status).encode()], (line, status)
    fields = {}
    while True:
        line = f.readline()
        if line == b"\r\n":
            break
        name, value = line.split(b":", 1)
        fields[name.lower()] = value.strip()
    if status == 100:
        return
    assert b"oops" not in fields
    assert email.utils.parsedate_to_datetime(fields[b"date"].decode())
    size = int(fields[b"content-length"])
    if head:
        assert size == 5
        return
    body = f.read(size)
    assert len(body) == size
    return body


def cases(port):
    def check(request, status=200):
        with connect(port) as c, c.makefile("rb") as f:
            c.sendall(request)
            return reply(f, status)

    with connect(port) as c, c.makefile("rb") as f:
        c.sendall(GET.replace(b"GET", b"HEAD") + POST + CL + b"\r\nhello" + GET)
        reply(f, 200, head=True)
        assert reply(f, 200) == reply(f, 200) == b"hello"
        c.sendall(POST + CHUNK + b"Expect: 100-continue\r\n\r\n")
        reply(f, 100)
        for chunk in [b"3;foo=bar\r", b"\na\x00b\r\n2\r\n", b"cd\r\n0\r\nX-End: yes\r\n\r\n" + GET]:
            c.sendall(chunk)
        assert reply(f, 200) == b"a\x00bcd"
        assert reply(f, 200) == b"hello"
        c.sendall(POST + CL + b"\r\nhello\r\n" + GET)  # Some clients add an empty line.
        assert reply(f, 200) == reply(f, 200) == b"hello"
        c.sendall(GET.replace(b"HTTP/1.1", b"HTTP/1.2")[:-2] + b"Connection: , keep-alive,\r\n\r\n")
        assert reply(f, 200) == b"hello"
        c.sendall(GET[:-2] + b"Connection: close,\r\n\r\n" + GET)
        assert reply(f, 200) == b"hello"
        assert not f.read(1)

    with connect(port) as c, c.makefile("rb") as f:
        c.sendall(b"GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\nGET / HTTP/1.0\r\n\r\n")
        assert reply(f, 200) == reply(f, 200) == b"hello"
        assert not f.read(1)

    assert check(GET.replace(b"/", b"/%69nfo?name=x+y%2B", 1)) == b"GET x y+ local /%69nfo"
    check(GET.replace(b"/", b"/inject", 1), 500)
    for bad in [CL + CL, CL + b"Content-Length: 4\r\n", CHUNK + CL, CL + CHUNK,
                CHUNK + CHUNK, b"Content-Length: +1\r\n", b"X : no\r\n",
                b"X: a\rb\r\n", b"X: a\nb\r\n", b"X: \x00\r\n",
                b"Host: duplicate\r\n", b" folded: yes\r\n"]:
        check(POST + bad + b"\r\nhello" + GET, 400)
    for bad in [b"z\r\n", b"1\r\nx!\r\n", b"0\r\n" + CL + b"\r\n"]:
        check(POST + CHUNK + b"\r\n" + bad, 400)
    with connect(port) as c, c.makefile("rb") as f:
        c.sendall(POST + CL + b"\r\nabc")
        c.shutdown(socket.SHUT_WR)
        reply(f, 400)
    check(b"GET / HTTP/1.1\r\n\r\n", 400)
    check(POST + b"Transfer-Encoding: gzip, chunked\r\n\r\n", 501)
    check(POST + b"Content-Length: 1048577\r\nExpect: 100-continue\r\n\r\n", 413)
    check(POST + b"Content-Length: " + b"9" * 100 + b"\r\n\r\n", 413)
    check(POST + CHUNK + b"\r\n100001\r\n", 413)
    body = bytes(range(256)) * 4096
    assert check(POST + b"Content-Length: 1048576\r\n\r\n" + body) == body
    size = 65536 - len(GET) - len(b"X: \r\n")
    for more, status in [(0, 200), (1, 431)]:
        check(GET[:-2] + b"X: " + b"x" * (size + more) + b"\r\n\r\n", status)
    check(b"GET / HTTP/1.1\r\nHo", 408)
    # Concurrent read-modify-write transactions must each see a distinct count.
    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        counts = pool.map(check, [GET.replace(b"/", b"/count", 1)] * 200)
        assert sorted(map(int, counts)) == list(range(1, 201))
    with contextlib.ExitStack() as stack:
        for _ in range(500):
            c = stack.enter_context(connect(port))
            c.sendall(GET)
            with c.makefile("rb") as f:
                assert reply(f, 200) == b"hello"
        start = time.monotonic()
        assert check(GET) == b"hello"
        assert time.monotonic() - start < 1


def benchmark(port):
    # Date has fixed width. Check every response without parsing dates in the hot loop.
    with connect(port) as c:
        c.sendall(GET)
        sample = b""
        while not sample.endswith(b"\r\n\r\nhello"):
            piece = c.recv(4096)
            assert piece
            sample += piece
    # A large body goes out in pieces, not copied behind the head.
    with socket.socket() as c:
        c.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 65536)
        c.settimeout(5)
        c.connect(("127.0.0.1", port))
        bodies = [os.urandom(n) for n in (16384, 16385, 900000, 0, 5, 200000)]
        sender = threading.Thread(target=c.sendall, args=(b"".join(
            POST + b"Content-Length: %d\r\n\r\n" % len(b) + b for b in bodies) + GET,))
        sender.start()
        with c.makefile("rb", buffering=5000) as f:
            for body in bodies:
                assert reply(f, 200) == body
                time.sleep(0.05)
            assert reply(f, 200) == b"hello"
        sender.join()
    with contextlib.ExitStack() as stack:
        sockets = [stack.enter_context(connect(port)) for _ in range(32)]
        buffers = {c: bytearray() for c in sockets}
        start = time.monotonic()
        for c in sockets:
            c.sendall(GET)
        count = 0
        while count < 50000:
            ready = select.select(sockets, [], [], 5)[0]
            assert ready
            for c in ready:
                data = c.recv(4096)
                assert data
                buf = buffers[c]
                buf.extend(data)
                if len(buf) >= len(sample):
                    assert len(buf) == len(sample) and buf.endswith(b"\r\n\r\nhello")
                    assert buf.startswith(b"HTTP/1.1 200 OK")
                    buf.clear()
                    count += 1
                    c.sendall(GET)
        rate = count / (time.monotonic() - start)
        print(f"{rate:,.0f} requests/s (32 connections, no pipelining)")
        if not THREAD:  # Instrumented throughput depends on the sanitizer.
            assert rate >= 40000

    batch, rounds, workers = 32, 250, 16
    payload = GET * batch

    def load(_):
        with connect(port) as c, c.makefile("rb") as f:
            for _ in range(rounds):
                c.sendall(payload)
                data = f.read(len(sample) * batch)
                assert data.count(b"HTTP/1.1 200 OK\r\n") == batch
                assert data.count(b"\r\n\r\nhello") == batch

    start = time.monotonic()
    with concurrent.futures.ThreadPoolExecutor(workers) as executor:
        list(executor.map(load, range(workers)))
    rate = batch * rounds * workers / (time.monotonic() - start)
    print(f"{rate:,.0f} requests/s ({workers} connections, pipeline {batch})")
    if not THREAD:  # Instrumented throughput depends on the sanitizer.
        assert rate >= 40000


def build(source, binary, *flags):
    subprocess.run([SQUIDC, "build", *EXTRA, *flags, source, "-o", binary], cwd=ROOT, check=True)


def slow(tmp):
    source, binary = Path(tmp, "slow.sq"), os.path.join(tmp, "slow")
    source.write_text(SLOW)
    build(source, binary)

    @contextlib.contextmanager
    def server(threads, before=None):
        with subprocess.Popen([binary, str(threads)], stderr=subprocess.PIPE, stdout=subprocess.PIPE, preexec_fn=before) as p:
            try:
                yield p, int(p.stderr.readline())
                p.terminate()
                # The program waits for the signal as well.
                assert p.stdout.read() == b"true\n" and p.wait(timeout=5 * STRETCH) == 0
            finally:
                p.kill()

    sleep = GET.replace(b"/", b"/sleep", 1)
    with server(1) as (_, port):
        # A head has a second in all, however it comes.
        with connect(port) as c, c.makefile("rb") as f:
            c.sendall(GET[:-2] + b"X: ")
            start = time.monotonic()
            while not select.select([c], [], [], 0.01)[0]:
                c.sendall(b"x")
                assert time.monotonic() - start < 3
            reply(f, 408)
        # A body and a reply have it for each piece.
        with connect(port) as c, c.makefile("rb") as f:
            c.sendall(POST + b"Content-Length: 20\r\n\r\n")
            for _ in range(20):
                c.sendall(b"x")
                time.sleep(0.1)
            assert reply(f, 200) == b"hello"
        with socket.socket() as c:
            c.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 65536)
            c.settimeout(6)
            c.connect(("127.0.0.1", port))
            c.sendall(GET.replace(b"/", b"/big", 1))
            size = 0
            while size < 3000000:
                piece = c.recv(30000)
                assert piece, size
                size += len(piece)
                time.sleep(0.03)
        # At this speed, more than a second passes before the system has room for more.
        with socket.socket() as c:
            c.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 65536)
            c.settimeout(6)
            c.connect(("127.0.0.1", port))
            c.sendall(GET.replace(b"/", b"/big", 1))
            size = 0
            while size < 1800000:
                piece = c.recv(20000)
                assert piece, size
                size += len(piece)
                time.sleep(0.06)
        # What comes while the only thread is busy is in time.
        with connect(port) as a, connect(port) as b, connect(port) as c:
            c.sendall(GET[:9])
            time.sleep(0.1)
            a.sendall(sleep)
            time.sleep(0.1)
            b.sendall(GET)
            c.sendall(GET[9:])
            for x in (a, b, c):
                with x.makefile("rb") as f:
                    assert reply(f, 200) == b"hello"
        # A refused client can finish sending, and then reads why.
        with connect(port) as c, c.makefile("rb") as f:
            c.sendall(POST + b"Content-Length: 200000000\r\n\r\n")
            for _ in range(60):
                c.sendall(b"x" * 100000)
            reply(f, 413)
    # One slow answer holds up nobody else while other threads are free.
    with server(4) as (_, port), contextlib.ExitStack() as stack:
        clients = [stack.enter_context(connect(port)) for _ in range(40)]
        files = [stack.enter_context(c.makefile("rb")) for c in clients]
        for c, f in zip(clients, files):
            c.sendall(GET)
            reply(f, 200)
        clients[0].sendall(sleep)
        time.sleep(0.1)
        start = time.monotonic()
        for c in clients[1:]:
            c.sendall(GET)
        for f in files[1:]:
            reply(f, 200)
        assert time.monotonic() - start < 1
        reply(files[0], 200)
    # Time limits hold while one thread is kept busy by hundreds of clients.
    with server(1) as (_, port), contextlib.ExitStack() as stack:
        clients = [stack.enter_context(connect(port)) for _ in range(400)]
        with connect(port) as late, late.makefile("rb") as f:
            late.sendall(GET[:9])
            start = time.monotonic()
            for c in clients:
                c.sendall(GET * 20)
            while not select.select([late], [], [], 0)[0]:
                for c in select.select(clients, [], [], 1)[0]:
                    assert c.recv(65536)
                    c.sendall(GET * 20)
                assert time.monotonic() - start < 3
            reply(f, 408)
    # Downloads that go on while the server stops are finished, also when some threads have nothing left to do.
    with server(2) as (p, port), contextlib.ExitStack() as stack:
        clients = [stack.enter_context(connect(port)) for _ in range(4)]
        for c in clients:
            c.sendall(GET.replace(b"/", b"/big", 1))
        time.sleep(0.2)
        p.terminate()

        def download(c, wait):
            size = 0
            while piece := c.recv(65536):
                size += len(piece)
                time.sleep(wait)
            return size

        with concurrent.futures.ThreadPoolExecutor(4) as executor:
            sizes = list(executor.map(download, clients, (0, 0.002, 0, 0.002)))
        assert min(sizes) > 3000000, sizes
    # What had come before the stop is answered, also what nobody had looked at yet, and said to be the last.
    with server(2) as (p, port), contextlib.ExitStack() as stack:
        clients = [stack.enter_context(connect(port)) for _ in range(20)]
        idle = stack.enter_context(connect(port))
        time.sleep(0.1)
        for c in clients[1:]:
            c.sendall(GET)
        p.terminate()
        for c in clients[1:]:
            head, body = c.makefile("rb").read().split(b"\r\n\r\n", 1)
            assert body == b"hello", (head, body)
        assert not idle.recv(100)
        assert p.wait(timeout=5 * STRETCH) == 0
    # The reply arrives whole although something of the client is left unread.
    with server(1) as (_, port), connect(port) as c:
        c.sendall(GET.replace(b"/", b"/big", 1)[:-2] + b"Connection: close\r\n\r\n" + b"x" * 100000)
        time.sleep(0.1)
        assert len(c.makefile("rb").read()) > 3000000
    # Without descriptors, new clients wait on Linux; a Mac turns them away.
    with server(4, lambda: resource.setrlimit(resource.RLIMIT_NOFILE, (30, 30))) as (p, port):
        with contextlib.ExitStack() as stack:
            for _ in range(40):
                stack.enter_context(connect(port))
            time.sleep(0.3)
            assert p.poll() is None
        with connect(port) as c, c.makefile("rb") as f:
            c.sendall(GET)
            assert reply(f, 200) == b"hello"


def programs(tmp):
    source, binary = Path(tmp, "program.sq"), os.path.join(tmp, "program")
    source.write_text(PROGRAM)
    build(source, binary)
    # Output that is lost is a failure, also when it is lost at the very end.
    with open(os.devnull, "rb") as unwritable:
        assert subprocess.run([binary, "write"], stdout=unwritable).returncode == 1
    # Whoever starts a program can have told the system to forget its children.
    forget = lambda: signal.signal(signal.SIGCHLD, signal.SIG_IGN)
    assert subprocess.run([binary, "run"], stdout=subprocess.PIPE, preexec_fn=forget).stdout == b"hi\n"
    assert subprocess.run([binary, "find"], stdout=subprocess.PIPE, timeout=5 * STRETCH).stdout == b"true\n"
    with subprocess.Popen([binary, "sleep"]) as p:
        time.sleep(0.2)
        assert p.poll() is None
        p.kill()
    # A thread that waits for someone to read its output does not keep a panic from ending the program.
    with subprocess.Popen([binary, "stuck"], stdout=subprocess.PIPE, stderr=subprocess.PIPE) as p:
        if THREAD:
            # On macOS TSan intercepts _exit and waits on stdout. Check that
            # panic got through the blocked writer before draining the pipe.
            assert select.select([p.stderr], [], [], 5)[0]
            assert b"out of here" in p.stderr.readline()
            p.communicate(timeout=5 * STRETCH)
            assert p.returncode == 134
        else:
            assert p.wait(timeout=5 * STRETCH) == 134 and b"out of here" in p.stderr.read()
    # A stop that comes before the server runs is not forgotten.
    assert subprocess.run([binary, "early"], stdout=subprocess.PIPE, timeout=5 * STRETCH).stdout == b"stopped\n"
    # A client that is gone before `accept` does not hide the next one.
    with subprocess.Popen([binary, "accept"], stderr=subprocess.PIPE, stdout=subprocess.PIPE) as p:
        port = int(p.stderr.readline())
        with connect(port) as c:
            c.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        with connect(port) as c:
            c.sendall(b"next\n")
            assert p.stdout.read() == b"next\n", p.stderr.read()

    source = Path(tmp, "several.sq")
    source.write_text(TESTS)
    subprocess.run([SQUIDC, "test", *SAN, source], check=True)
    # A test that cannot be started has failed, and says why.
    source = Path(tmp, "start.sq")
    source.write_text('test "one" {}\n')
    # A program in a file of its own, as only C makes it.
    env = dict(os.environ, SQUID_CACHE=os.path.join(tmp, "cache"), SQUID_NATIVE="no")
    subprocess.run([SQUIDC, "test", *EXTRA, source], check=True, env=env, stdout=subprocess.DEVNULL)
    binary = next(Path(tmp, "cache/build").glob("objects/*/program"))
    if os.getuid():  # Root has no such limit.
        r = subprocess.run([binary], stdout=subprocess.PIPE, preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_NPROC, (1, 1)))
        assert r.returncode == 1 and b"cannot start a process" in r.stdout, r


GROUP_CLIENTS = """
import "std/task"
import "std/time"
import "std/net"
import "std/http"
import "std/ws"

fn main() !alloc !thread !time !net !panic -> Result(unit) {
    let listener = net.listen("127.0.0.1", 0)?
    let port = listener.port()
    let conn = net.connect("127.0.0.1", port, 10.0)?
    let peer = listener.accept()?
    conn.set_timeout(60.0)?
    let start = time.monotonic()
    task.group_within(0.2, |mut g| {
        let read = g.spawn(|| conn.read(1))
        let get = g.spawn(|| http.get("http://127.0.0.1:${port}/"))
        let tls = g.spawn(|| net.connect_tls("127.0.0.1", port, 60.0, net.Tls {}))
        let ws_client = g.spawn(|| ws.connect("ws://127.0.0.1:${port}/"))
        assert(read.join().is_err())
        assert(get.join().is_err())
        assert(tls.join().is_err())
        assert(ws_client.join().is_err())
    })
    assert(time.monotonic() - start < 1.0)
    peer.write_text("x")?
    assert_eq(conn.read(1)?, "x".bytes())

    let service = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 1 })?
    let entered = task.Event.new()
    let ended = task.Event.new()
    task.group(|mut g| {
        let _ = g.spawn(|| service.run(|_| {
            entered.set()
            time.sleep(60.0)
            ended.set()
            http.empty(204)
        }).unwrap())
        let _ = g.spawn(|| http.get("http://127.0.0.1:${service.port()}/"))
        assert(entered.wait(5.0))
    })
    assert(ended.is_set())
    .ok
}
"""


REUSE = """
import "std/env"
import "std/http"
import "std/task"

fn main() !env !alloc !thread !net !panic {
    let url = env.args()[0]
    task.group(|mut _| { for _ in 0..20 { http.get(url).unwrap() } })
    for _ in 0..20 { http.get(url).unwrap() }
}
"""


def reuse(tmp):
    """Requests in a group and after it go over one connection."""
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def do_GET(self):
            self.send_response(204)
            self.end_headers()

        def log_message(self, *_): pass

    class Server(http.server.ThreadingHTTPServer):
        seen = 0

        def process_request(self, *args):
            self.seen += 1
            super().process_request(*args)

    source = Path(tmp, "reuse.sq")
    source.write_text(REUSE.replace("http.get(url).unwrap()", "assert(http.get(url).is_ok())"))
    with Server(("127.0.0.1", 0), Handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        build(source, Path(tmp, "reuse"))
        subprocess.run([Path(tmp, "reuse"), f"http://127.0.0.1:{server.server_port}/"], check=True, timeout=30)
        server.shutdown()
    assert server.seen == 1, f"40 requests opened {server.seen} connections"


def main():
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 1024:
        resource.setrlimit(resource.RLIMIT_NOFILE, (1024, hard))
    with tempfile.TemporaryDirectory() as tmp:
        clients = Path(tmp, "group_clients.sq")
        clients.write_text(GROUP_CLIENTS)
        # Built apart: how long the C compiler takes on a slow machine is not the question.
        build(clients, Path(tmp, "group_clients"), *SAN)
        subprocess.run([Path(tmp, "group_clients")], check=True, timeout=30)
        reuse(tmp)
        streams(tmp)
        programs(tmp)
        slow(tmp)
        binary = os.path.join(tmp, "server")
        build("tests/programs/http_server.sq", binary)
        for sig in (signal.SIGTERM, signal.SIGINT):
            with subprocess.Popen([binary], stderr=subprocess.PIPE) as server:
                try:
                    port = int(server.stderr.readline())
                    if sig == signal.SIGTERM:
                        cases(port)
                        benchmark(port)
                    with connect(port) as c, c.makefile("rb") as f:
                        c.sendall(GET)
                        assert reply(f, 200) == b"hello"
                        server.send_signal(sig)
                        assert not f.read(1)
                        assert server.wait(timeout=1 * STRETCH) == 0
                finally:
                    if server.poll() is None:
                        server.kill()


if __name__ == "__main__":
    main()
