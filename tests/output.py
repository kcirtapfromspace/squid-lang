#!/usr/bin/env python3
"""What a program prints reaches a pipe or a file while the program waits or works on, and all of it however the program ends.

Nothing here is a measurement: a program that has printed waits for minutes, and the line has a third of one to come."""
import concurrent.futures as cf, os, pathlib, re, select, shutil, signal, socket, subprocess, sys, tempfile, time, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
LIMIT = 20
bad = []

# Each prints, and then waits far longer than the test does. PORT is one where somebody listens and says nothing.
# MANY is more lines than go out one by one: the last of them are there only if the wait itself sent them. Where
# another thread waits too, it does so half a second before the lines are printed, so that it is not the one who sends.
MANY = b"".join(b"line %d\n" % i for i in range(500))
WAITS = {
    "a sleep": ('import "std/time"\nfn main() !io !time {\n    print("ready")\n    time.sleep(600.0)\n}\n', b"ready\n"),
    "standard input": ('import "std/io"\nfn main() !io !alloc {\n    for i in 0..500 { print("line ${i}") }\n    let _ = io.read_line()\n}\n', MANY),
    "a question, then standard input": ('import "std/io"\nfn main() !io !alloc {\n    write("name? ")\n    let _ = io.read_line()\n}\n', b"name? "),
    "bytes, then standard input": ('import "std/io"\nfn main() !io !alloc {\n    let _ = io.write_bytes("name? ".bytes())\n    let _ = io.read_line()\n}\n', b"name? "),
    "a thread": ('''import "std/task"
import "std/time"
fn main() !io !time !thread !alloc {
    let job = task.spawn(|| time.sleep(600.0))
    time.sleep(0.5)
    for i in 0..500 { print("line ${i}") }
    job.join()
}
''', MANY),
    "a lock": ('''import "std/task"
import "std/time"
fn main() !io !time !thread !alloc {
    let lock = task.Mutex.new(0)
    let taken = task.Event.new()
    let _ = task.spawn(|| lock.with(|mut n| {
        n += 1
        taken.set()
        time.sleep(600.0)
    }))
    let _ = taken.wait(600.0)
    time.sleep(0.5)
    for i in 0..500 { print("line ${i}") }
    lock.with(|mut n| n += 1)
}
''', MANY),
    "a channel that is empty": ('''import "std/task"
fn main() !io !thread !alloc {
    let ch: task.Channel(i64) = task.Channel.new(1)
    for i in 0..500 { print("line ${i}") }
    let _ = ch.receive()
}
''', MANY),
    "a channel that is full": ('''import "std/task"
fn main() !io !thread !alloc {
    let ch: task.Channel(i64) = task.Channel.new(1)
    let _ = ch.send(1)
    for i in 0..500 { print("line ${i}") }
    let _ = ch.send(2)
}
''', MANY),
    "an event": ('''import "std/task"
fn main() !io !thread !alloc {
    let never = task.Event.new()
    for i in 0..500 { print("line ${i}") }
    let _ = never.wait(600.0)
}
''', MANY),
    "another program": ('''import "std/proc"
fn main() !io !proc !alloc {
    for i in 0..500 { print("line ${i}") }
    let _ = proc.run(["sleep", "600"])
}
''', MANY),
    "a connection": ('''import "std/net"
fn main() !io !net !alloc -> Result(unit) {
    let conn = net.connect("127.0.0.1", PORT, 600.0)?
    for i in 0..500 { print("line ${i}") }
    let _ = conn.read(16)?
    .ok
}
''', MANY),
    "many lines, then a sleep": ('import "std/time"\nfn main() !io !time !alloc {\n    for i in 0..500 { print("line ${i}") }\n    time.sleep(600.0)\n}\n', MANY),
    "many lines from a thread that then waits": ('''import "std/task"
fn main() !io !thread !alloc {
    let never = task.Event.new()
    let job = task.spawn(|| {
        for i in 0..500 { print("line ${i}") }
        let _ = never.wait(600.0)
    })
    job.join()
}
''', MANY),
    # Nobody waits after these lines: the thread that printed them ends, and all others have been waiting for long.
    "many lines from a thread that then ends": ('''import "std/task"
import "std/time"
fn main() !io !time !thread !alloc {
    let long = task.spawn(|| time.sleep(600.0))
    let _ = task.spawn(|| {
        time.sleep(0.5)
        for i in 0..500 { print("line ${i}") }
    })
    long.join()
}
''', MANY),
    # The wait is for a lock of the runtime that another thread holds while it waits for the outside.
    "many lines, then standard input that another thread reads": ('''import "std/io"
import "std/task"
import "std/time"
fn main() !io !time !thread !alloc {
    let _ = task.spawn(|| { let _ = io.read_line() })
    time.sleep(0.5)
    for i in 0..500 { print("line ${i}") }
    let _ = io.read_line()
}
''', MANY),
    "many lines, then a connection that another thread reads": ('''import "std/net"
import "std/task"
import "std/time"
fn main() !io !net !time !thread !alloc -> Result(unit) {
    let conn = net.connect("127.0.0.1", PORT, 600.0)?
    let _ = task.spawn(|| { let _ = conn.read(16) })
    time.sleep(0.5)
    for i in 0..500 { print("line ${i}") }
    let _ = conn.read(16)?
    .ok
}
''', MANY),
    # A pipe with a name: nobody has the other end of the first, and nobody writes to the second.
    "many lines, then a pipe with a name that nobody writes to": ('''import "std/fs"
fn main() !io !fs !alloc {
    for i in 0..500 { print("line ${i}") }
    let _ = fs.open("FIFO_ALONE")
}
''', MANY),
    "many lines, then a pipe with a name that is empty": ('''import "std/fs"
fn main() !io !fs !alloc {
    match fs.open("FIFO_HELD") {
        .ok(f) => {
            for i in 0..500 { print("line ${i}") }
            let _ = f.read_line()
        }
        .err(e) => print(e.show())
    }
}
''', MANY),
    # What the callback prints when the command has said something, while the command waits for more.
    "many lines from a dialogue with a command": ('''import "std/proc"
fn main() !io !proc !alloc {
    let cmd = proc.Command { program: "cat", input: "go\\n" }
    let _ = cmd.dialogue(|_, mut _| {
        for i in 0..500 { print("line ${i}") }
        true
    })
}
''', MANY),
    # No wait at all: it computes for an hour.
    "work": ('''fn main() !io {
    print("one")
    print("two")
    write("three")
    let n = 0
    for i in 0..4000000000000 { n = (n + i) % 1000003 }
    print(n)
}
''', b"one\ntwo\nthree"),
}

# Each prints 200,000 lines and ends in another way: its code, and what it says at the end. A full stack is the one
# end that may lose lines, those that were held: its handler cannot call stdio. What arrives is the beginning of
# what was printed, with nothing twice, and it may end inside a line, where stdio's buffer was full the last time.
LINES = 200000
ENDS = {
    "the end of main": ("", "", "", 0),
    "a trap": ("", "", "    let xs = [1]\n    print(xs[n])\n", 134),
    "a panic": ("", " !panic", '    panic("enough")\n', 134),
    "proc.exit": ('import "std/proc"\n', " !proc", "    proc.exit(3)\n", 3),
    "a stack that is full": ("", "", "    print(deep(n))\n", -signal.SIGSEGV),
}
END = '''%sfn deep(n: i64) -> i64 { if n < 0 { 0 } else { 1 + deep(n + 1) } }
fn main() !io !alloc%s {
    let n = %d
    for i in 0..n { print("line ${i}") }
%s}
'''


def check(what, ok, detail=""):
    if not ok:
        bad.append(f"{what}\n{detail}")


def build(tmp, name, source):
    path = tmp / (re.sub(r"\W+", "_", name) + ".sq")
    path.write_text(source)
    p = subprocess.run([SQUIDC, "build", path.name, "-o", path.stem], cwd=tmp, env=ENV, capture_output=True, text=True, timeout=600)
    if p.returncode:
        bad.append(f"{name}: does not build\n{p.stdout}{p.stderr}")
        return None
    return str(tmp / path.stem)


def start(args, **how):
    """In a group of its own, so that what it started ends with it."""
    return subprocess.Popen(args, stdin=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True, env=ENV, **how)


def end(p):
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    p.wait()
    for f in (p.stdin, p.stdout, p.stderr):
        if f: f.close()


def arrives(p, want, limit=LIMIT):
    """What came from the program's standard output within the limit, while it runs on. Stops when `want` is there."""
    got, until = b"", time.monotonic() + limit
    while want not in got and time.monotonic() < until:
        if select.select([p.stdout], [], [], 0.2)[0]:
            more = os.read(p.stdout.fileno(), 65536)
            if not more: break
            got += more
    return got


def waits(item):
    name, (program, want) = item
    if not program: return
    p = start([program], stdout=subprocess.PIPE)
    try:
        got = arrives(p, want)
        check(f"before {name}, what was printed is there", got == want and p.poll() is None, f"wanted {want[-60:]!r}, got {len(got)} bytes ending {got[-60:]!r}, exit {p.poll()}")
    finally:
        end(p)


def ends(item):
    name, program, code = item
    if not program: return
    p = subprocess.run([program], env=ENV, capture_output=True, timeout=600)
    want = b"".join(b"line %d\n" % i for i in range(LINES))
    if code == -signal.SIGSEGV:
        begins = want.startswith(p.stdout) and p.stdout.count(10) >= 100
        check(f"after {name}, what was sent is the beginning of what was printed", begins and p.returncode == code and b"stack overflow" in p.stderr,
              f"{p.stdout.count(10)} lines, ending {p.stdout[-40:]!r}, exit {p.returncode}, wanted {code}\n{p.stderr.decode(errors='replace')[:300]}")
        return
    check(f"after {name}, every line is there", p.stdout == want and p.returncode == code,
          f"{p.stdout.count(10)} lines of {LINES}, ending {p.stdout[-40:]!r}, exit {p.returncode}, wanted {code}\n{p.stderr.decode(errors='replace')[:300]}")


with tempfile.TemporaryDirectory() as tmp:
    tmp = pathlib.Path(tmp).resolve()
    ENV = dict(os.environ, SQUID_CACHE=os.environ.get("SQUID_CACHE", str(tmp / "cache")))
    quiet = socket.socket()
    quiet.bind(("127.0.0.1", 0))
    quiet.listen(8)
    for name in ("alone", "held"): os.mkfifo(tmp / name)
    held = os.open(tmp / "held", os.O_RDWR)
    sources = {name: source.replace("PORT", str(quiet.getsockname()[1])).replace("FIFO_ALONE", str(tmp / "alone")).replace("FIFO_HELD", str(tmp / "held"))
               for name, (source, _) in WAITS.items()}
    sources.update({name: END % (imports, effects, LINES, last) for name, (imports, effects, last, _) in ENDS.items()})
    sources["a server"] = '''import "std/http"
fn main() !io !net !alloc -> Result(unit) {
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0 })?
    print("http://127.0.0.1:${server.port()}/")
    server.run(|req| {
        print("${req.method} ${req.path}")
        if req.path == "/many" {
            for i in 0..500 { print("line ${i}") }
        }
        http.text(200, "hello\\n")
    })?
    print("stopped")
    .ok
}
'''
    sources["a stop"] = '''import "std/proc"
fn main() !io !proc !alloc {
    let _ = proc.catch_stop()
    let n = 0
    while !proc.stopping() {
        print("line ${n}")
        n += 1
    }
    print("stopped after ${n}")
}
'''
    sources["threads"] = '''import "std/task"
fn main() !io !thread !alloc {
    let jobs = [0, 1, 2, 3, 4, 5, 6, 7].map(|t| task.spawn(|| {
        for i in 0..25000 { print("thread ${t} says ${i}, and that is a whole line") }
    }))
    for job in jobs { job.join() }
}
'''
    jobs = int(os.environ.get("SQUID_TEST_JOBS", 4))
    with cf.ThreadPoolExecutor(jobs) as pool:
        built = dict(zip(sources, pool.map(lambda item: build(tmp, *item), sources.items())))
        list(pool.map(waits, [(name, (built[name], want)) for name, (_, want) in WAITS.items()]))
        list(pool.map(ends, [(name, built[name], code) for name, (_, _, _, code) in ENDS.items()]))

    # The same into a file, and when `squidc run` starts the program.
    if built["a sleep"]:
        with open(tmp / "log", "wb") as log:
            p = start([built["a sleep"]], stdout=log)
        try:
            until = time.monotonic() + LIMIT
            while (tmp / "log").read_bytes() != b"ready\n" and time.monotonic() < until: time.sleep(0.05)
            check("before a sleep, what was printed is in the file", (tmp / "log").read_bytes() == b"ready\n" and p.poll() is None, (tmp / "log").read_bytes())
        finally:
            end(p)
        p = start([SQUIDC, "run", "a_sleep.sq"], stdout=subprocess.PIPE, cwd=tmp)
        try:
            check("with squidc run", arrives(p, b"ready\n", 120) == b"ready\n" and p.poll() is None)
        finally:
            end(p)
        if shutil.which("node") or shutil.which("wasmtime") or os.environ.get("SQUID_WASM"):
            p = start([SQUIDC, "run", "--target", "wasm", "a_sleep.sq"], stdout=subprocess.PIPE, cwd=tmp)
            try:
                got = arrives(p, b"ready\n", 120)
                check("in WebAssembly", got == b"ready\n" and p.poll() is None, f"{got!r}\n{p.stderr.read().decode(errors='replace') if p.poll() is not None else ''}")
            finally:
                end(p)

    # A server: its address before it serves, each request as it comes, and the last line when it is told to stop.
    if built["a server"]:
        p = start([built["a server"]], stdout=subprocess.PIPE)
        try:
            got = arrives(p, b"/\n")
            check("a server says where it is", re.fullmatch(rb"http://127\.0\.0\.1:\d+/\n", got), got)
            if got.endswith(b"/\n"):
                url = got.decode().strip()
                for path in ("one", "two"):
                    urllib.request.urlopen(url + path, timeout=LIMIT).read()
                    line = arrives(p, b"\n")
                    check("a server says what it was asked", line == f"GET /{path}\n".encode(), line)
                # More lines than go out one by one, and then nobody asks for anything: the server sends the rest.
                urllib.request.urlopen(url + "many", timeout=LIMIT).read()
                check("a server that waits for the next request has sent all lines", arrives(p, MANY) == b"GET /many\n" + MANY)
                os.kill(p.pid, signal.SIGTERM)
                check("a server that is told to stop says its last line", arrives(p, b"stopped\n") == b"stopped\n" and p.wait(LIMIT) == 0)
        finally:
            end(p)

    # A signal that the program catches: it prints as fast as it can when the signal comes, and no line is missing.
    if built["a stop"]:
        p = start([built["a stop"]], stdout=subprocess.PIPE)
        try:
            got = arrives(p, b"line 5000\n")
            os.kill(p.pid, signal.SIGTERM)
            rest = p.stdout.read()
            lines = (got + rest).decode().splitlines()
            check("after a signal that it catches, every line is there", p.wait(LIMIT) == 0 and len(lines) > 5000
                  and lines[:-1] == [f"line {i}" for i in range(len(lines) - 1)] and lines[-1] == f"stopped after {len(lines) - 1}", lines[-3:])
        finally:
            end(p)

    # Eight threads print at once. Each line is whole, and each thread's lines are in its order.
    if built["threads"]:
        p = subprocess.run([built["threads"]], env=ENV, capture_output=True, timeout=600)
        seen = [0] * 8
        whole = True
        for line in p.stdout.decode().splitlines():
            m = re.fullmatch(r"thread (\d) says (\d+), and that is a whole line", line)
            whole = whole and m is not None and seen[int(m[1])] == int(m[2])
            if not whole: break
            seen[int(m[1])] += 1
        check("lines of several threads stay whole", whole and seen == [25000] * 8 and p.returncode == 0, f"{seen}, exit {p.returncode}")
    quiet.close()
    os.close(held)

for b in bad: print(b)
n = len(WAITS) + len(ENDS) + 11
print(f"{n - len(bad)} of {n} checks on printed lines")
sys.exit(bool(bad))
