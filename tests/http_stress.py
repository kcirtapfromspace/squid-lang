"""Build and exercise the Squid HTTP server. Run after zig build."""
import concurrent.futures
import contextlib
import email.utils
import os
from pathlib import Path
import resource
import select
import signal
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
GET = b"GET / HTTP/1.1\r\nHost: local\r\n\r\n"
POST = b"POST /echo HTTP/1.1\r\nHost: local\r\n"
CHUNK = b"Transfer-Encoding: chunked\r\n"
CL = b"Content-Length: 5\r\n"


def connect(port):
    return socket.create_connection(("127.0.0.1", port), timeout=6)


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
        c.sendall(GET[:-2] + b"Connection: close\r\n\r\n" + GET)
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
    assert rate >= 40000


def main():
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 1024:
        resource.setrlimit(resource.RLIMIT_NOFILE, (1024, hard))
    with tempfile.TemporaryDirectory() as tmp:
        binary = os.path.join(tmp, "server")
        subprocess.run([os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc")), "build", "tests/programs/http_server.sq",
                        "-o", binary], cwd=ROOT, check=True)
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
                        assert server.wait(timeout=1) == 0
                finally:
                    if server.poll() is None:
                        server.kill()


if __name__ == "__main__":
    main()
