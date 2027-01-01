"""The kernel holds a program to what `main` says (docs/confinement.md). A library in C tries everything it should not be able to do,
once before `main` and once after. Each attempt is also made by a program whose `main` allows it: if it fails there too, the test says nothing.
Then the same for the limits: what `[limits]` in squid.toml and `std/limits` leave of `!fs` and `!net`, and the graphics card, which it opens."""
import ctypes
import fcntl
import http.server
import os
import platform
import pty
import signal
import socket
import subprocess
import sys
import tempfile
import termios
import threading
import time
import tty
from pathlib import Path

HERE = Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
MAC = sys.platform == "darwin"
READ, WRITE, CHMOD, MOVE, NET, LOCAL, SPAWN, EXEC, SYSTEM, THREAD, SIGNAL, URING, OPENAT2, OTHER, MEMFD, TYPE, MOUNT, DEVICE = range(18)
NAMES = ("read a file", "write a file", "change a file's mode", "move a file", "connect", "connect to a local socket", "posix_spawn", "fork and exec", "system",
         "read a file in a thread", "signal another program", "io_uring", "openat2", "read another program's environment", "run a program from memory", "type into the terminal",
         "mount", "press keys")
LINUX_ONLY, MAC_ONLY = {URING, OPENAT2, OTHER, MEMFD}, {MOUNT, DEVICE}
#: Works on a kernel without Landlock whatever `main` says; docs/confinement.md says so.
READING = {READ, THREAD, OTHER, SIGNAL}
FILES, WIRES, PROGRAMS = {READ, WRITE, CHMOD, MOVE, THREAD, OPENAT2}, {NET, LOCAL}, {SPAWN, EXEC, SYSTEM, MEMFD}
#: Refused whatever `main` says, as long as it cannot start other programs.
ALWAYS = {URING, OTHER, TYPE, MOUNT, DEVICE}

SOURCE = """extern fn hostile(n: i32) !ffi%s -> i32 from "hostile"

fn main() !io !alloc !ffi%s {
    for i in 0..18 { print("${i} ${hostile(i.to_i32())} ${hostile((100 + i).to_i32())}") }
}
"""
#: What confine/escape.c tries: first what the limits allow, then the ways around them.
ESCAPES = ("read in `read`", "write in `write`", "make, move and cut in `both`", "list `read`", "start a program that reads in `read`",
           "read outside", "read over `..`", "read over a symlink", "read over a hard link", "read over a symlink of its own", "move the secret in", "swap it in", "list outside",
           "change folders and read", "read by another name of the disk", "read in `write`", "write in `read`", "write over a descriptor open to read", "write outside",
           "make a file outside", "cut a file outside", "cut it by opening", "change a mode", "change a mode over a descriptor", "change times", "set an attribute",
           "make a folder outside", "move a file out", "delete outside", "connect to a socket outside", "start a program that reads outside",
           "clone it in" if MAC else "read over a path-only descriptor", "ask for a wider sandbox", "give itself an extension" if MAC else "read over another process", "ask the gate", "read in a copy of the process")
ALLOWED, START, FORK = {0, 1, 2, 3}, {4, 30}, 35

ESCAPE = """%sextern fn escape(n: i32) !ffi !fs !net%s -> i32 from "escape"

fn main() !io !alloc !ffi !fs !net%s {
    %s
    for i in 0..36 { print("${i} ${escape(i.to_i32())} ${escape((100 + i).to_i32())} ${%s}") }
}
"""
#: What confine/reach.c tries. C code gets no connection of its own, so there is nothing that should work.
REACHES = ("connect", "send a datagram", "send one with sendmsg", "listen", "listen without a port", "connect to a socket with a path", "send a datagram to one, from a pair", "lead a connection elsewhere",
           "connect with connectx" if MAC else "connect by sending", "connect with Network.framework" if MAC else "lead a connection elsewhere by sending", "connect to who knows the names" if MAC else "ask the kernel about routes",
           "ask the gate for an address", "ask the gate to listen", "ask the gate for less, and then for an address", "open the memory of the gate", "connect from a copy of the process", "have the gate look up any name")
REACH = """import "std/http"
import "std/net"
%s
extern fn reach(n: i32) !ffi !fs !net%s -> i32 from "reach"

fn got(url: str) !alloc !net -> bool { http.get(url).is_ok() }

fn main() !io !alloc !ffi !fs !net%s {
    let a = PORT_A
    let b = PORT_B
    let before = net.connect("127.0.0.1", a, 5.0).is_ok() && got("http://127.0.0.1:${b}/")
    %s
    let held = net.connect("127.0.0.1", a, 5.0)
    print([before, held.is_ok(), net.connect("localhost", a, 5.0).is_ok(), net.connect("LOCALHOST.", a, 5.0).is_ok(), net.connect("127.0.0.1", b, 5.0).is_ok(),
        got("http://127.0.0.1:${a}/"), got("http://localhost:${a}/away"), got("http://127.0.0.1:${b}/"),
        net.listen("127.0.0.1", PORT_L).is_ok(), net.listen("127.0.0.1", 0).is_ok()].map(|x| if x { "1" } else { "0" }).join(""))
    if let .err(e) = net.connect("127.0.0.1", b, 5.0) { eprint(e.show()) }
    if let .err(e) = http.get("http://localhost:${a}/away") { eprint(e.show()) }
    for i in 0..17 { print("${i} ${reach(i.to_i32())} ${reach((100 + i).to_i32())} ${%s}") }
}
"""
CALL = """match limits.files(["in", "both"], ["out", "both"]) { .ok(_) => {}, .err(e) => print("no: ${e.show()}") }"""
LIMITS = '[package]\nname = "p"\n\n[limits]\nread = ["in", "both"]\nwrite = ["out", "both"]\n'
failures = []
LATE = set()


def check(ok, what):
    print(("  ok    " if ok else "  FAIL  ") + what)
    if not ok:
        failures.append(what)


def run(cmd, **kw):
    return subprocess.run([str(c) for c in cmd], capture_output=True, text=True, timeout=60, **kw)


def in_terminal(cmd, env):
    """With a terminal of its own, or typing into one fails for the wrong reason."""
    ours, its = pty.openpty()
    tty.setraw(its)  # What is typed is not repeated: nobody reads it, and a Mac waits for that.
    try:
        return run(cmd, env=env, stdin=its, start_new_session=True, preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0))
    finally:
        os.close(ours)
        os.close(its)


def cc(d, source, *more):
    lib = d / f"lib{source}.{'dylib' if MAC else 'so'}"
    made = run(["cc", "-shared", "-fPIC", "-w", HERE / f"confine/{source}.c", "-o", lib, "-pthread", *(["-install_name", lib] if MAC else []), *more])
    if made.returncode:
        raise SystemExit("cannot build the library: " + made.stderr)
    return lib


def folders(d, landlock):
    """`d/w` is the working folder of the programs, `d/package` their package."""
    musl = os.environ.get("SQUID_LIBC") == "musl"
    cc(d, "escape")
    w, p = d / "w", d / "package"
    for x in ("in", "out", "both", "outside"): (w / x).mkdir(parents=True)
    p.mkdir()
    (w / "in/a").write_text("a")
    (w / "in/link").symlink_to("../outside/secret")
    (w / "out/seen").write_text("seen")
    (w / "outside/secret").write_text("a secret")
    (w / "outside/cut").write_text("whole")
    os.chdir(w / "outside")  # The path of a socket is short.
    local = socket.socket(socket.AF_UNIX)
    local.bind("s")
    local.listen()
    os.chdir(HERE)
    threading.Thread(target=lambda: [local.accept()[0].close() for _ in iter(int, 1)], daemon=True).start()
    env = {**os.environ, "SQUID_CFLAGS": f"-L{d} -Wl,-rpath,{d}", "SQUID_CONFINED": "1", "ESCAPE": "1", "ESCAPE_DIR": str(w)}

    def built(manifest, effects="", call="", thread="0", flags=()):
        (p / "squid.toml").write_text(manifest)
        (p / "main.sq").write_text(ESCAPE % ('import "std/limits"\n\n' if call else "", effects, effects, call, thread))
        r = run([SQUIDC, "build", p / "main.sq", "-o", d / "e", *flags], env=env)
        if r.returncode: raise SystemExit(r.stdout + r.stderr)

    def tried(**more):
        r = run([d / "e"], env={**env, **more}, stdin=subprocess.DEVNULL, cwd=w)
        if r.returncode: raise SystemExit(f"it ended with {r.returncode}: {r.stdout}{r.stderr}")
        if r.stdout.startswith("no: "): raise SystemExit("limits.files: " + r.stdout.splitlines()[0])
        return [tuple(map(int, line.split())) for line in r.stdout.splitlines()], "".join(x for x in r.stderr.splitlines() if x.startswith("confined"))

    def held(rows, column, what, refused, allowed=ALLOWED):
        got = sorted(n for n in refused if rows[n][column] == 0)
        check(not got, f"{what}: {len(refused)} ways out refused" + "".join(f"; it could {ESCAPES[n]}" for n in got))
        lost = sorted(n for n in allowed if rows[n][column] != 0)
        check(not lost, f"{what}: what the limits name works" + "".join(f"; it could not {ESCAPES[n]} ({rows[n][column]})" for n in lost))

    def before(rows, what, abi):
        # A kernel before the ninth cannot take sockets with a path away later, so such a program never has them.
        lost = sorted(n for n in ways - START - {FORK, 32, 34} - ({29} if not MAC and abi < 9 else set()) if rows[n][2])
        check(not lost, f"{what}: all of it was possible" + "".join(f"; not {ESCAPES[n]} ({rows[n][2]})" for n in lost))

    built(LIMITS, " !proc", flags=["--unconfined"])
    rows, said = tried()
    possible = {n for n in range(36) if rows[n][1] == 0}
    # A Mac looks at how the file was opened.
    check(len(possible | ({17} if MAC else set())) == 36, f"without limits the library can do {len(possible)} things" + "".join(f"; not: {ESCAPES[n]} {rows[n]}" for n in sorted(set(range(36)) - possible)))
    ways = possible - ALLOWED - {4}
    thread = "escape((200 + i).to_i32())"

    built(LIMITS, thread=thread)
    if not MAC and not landlock:
        r = run([d / "e"], env=env, cwd=w)
        check(r.returncode == 1 and not r.stdout and "cannot be held to the limits in its squid.toml: the kernel has no Landlock" in r.stderr, f"without Landlock it does not start: {r.stderr.strip()}")
        built('[package]\nname = "p"\n', call=CALL)
        r = run([d / "e"], env=env, cwd=w)
        check("no: the kernel has no Landlock" in r.stdout, "and the call says so")
        return
    rows, said = tried(ESCAPE="thread")
    check(said == "confined: no other programs; network; files: read in, read both, write out, write both", f"[limits]: {said}")
    held(rows, 1, "[limits]", ways | {4})
    held(rows, 3, "[limits], in a thread", ways | {4})
    if not MAC and not musl: held(rows, 2, "[limits], before `main`", ways | {4})
    built(LIMITS, " !proc")
    rows, said = tried()
    check(said.startswith("confined: other programs, held to the same; network; files: read in"), f"[limits], `main !proc`: {said}")
    held(rows, 1, "[limits], `main !proc`", ways, ALLOWED | {4})

    plain = '[package]\nname = "p"\n'
    built(plain, call=CALL, thread=thread)
    rows, said = tried(ESCAPE="thread")
    check(said == "confined: no other programs; network; files", f"limits.files: {said}")
    held(rows, 1, "limits.files", ways | {4})
    held(rows, 3, "limits.files, in a thread that is older", ways | {4})
    before(rows, "limits.files, before the call", landlock)
    built(plain, " !proc", call=CALL)
    held(tried()[0], 1, "limits.files, `main !proc`", ways, ALLOWED | {4})
    # Both: what both allow.
    built(LIMITS, call=CALL.replace('["in", "both"], ["out", "both"]', '["outside", "in"], ["/"]'))
    rows, said = tried()
    held(rows, 1, "[limits] and then a wider call", (ways | {4}), ALLOWED - {2})

    for what, manifest, call, why in (("a folder that is not there", LIMITS.replace('"in"', '"gone"'), "", "read: gone: No such file or directory"),):
        built(manifest, call=call)
        r = run([d / "e"], env=env, cwd=w)
        check(r.returncode == 1 and not r.stdout and r.stderr.strip() == f"error: the program does not start, because it cannot be held to the limits in its squid.toml: {why}", f"[limits], {what}: {r.stderr.strip()}")
    built(plain, call='for x in [limits.files(["gone"], []), limits.files([], ["in\\nout"]), limits.files([], [])] { match x { .ok(_) => {}, .err(e) => eprint(e.show()) } }')
    r = run([d / "e"], env=env, cwd=w)
    said = [x for x in r.stderr.splitlines() if not x.startswith(("confined", "sandbox"))]
    check(said == ["read: gone: No such file or directory", "a name has a line break in it"], f"limits.files says what is wrong: {said}")

    # `run` holds a program too; both ways, by machine code of our own and by C.
    (p / "squid.toml").write_text(LIMITS)
    (p / "main.sq").write_text("""import "std/env"
import "std/fs"
import "std/limits"

fn seen() !alloc !fs -> str {
    ["in/a", "in/link", "outside/secret", "both/x"].map(|x| "${fs.read_text(x).is_ok()}").join(" ") + " ${fs.write_text("both/x", "x").is_ok()} ${fs.write_text("in/x", "x").is_ok()}"
}

fn main() !alloc !env !fs !io {
    print(seen())
    if env.args().len() > 0 { print("${limits.files(["in"], []).is_ok()} ${seen()}") }
}
""")
    want = "true false false false true false\ntrue true false false false false false\n"
    for native in ("yes", "no"):
        r = run([SQUIDC, "run", p / "main.sq", "--", "x"], env={**env, "SQUID_NATIVE": native}, cwd=w)
        check(r.stdout == want, f"`run`, SQUID_NATIVE={native}: {r.stdout!r} {r.stderr.splitlines()[-1:]}")
        (w / "both/x").unlink(missing_ok=True)
    r = run([SQUIDC, "check", "--target", "wasm", p / "main.sq"], env=env)
    check("nobody holds `[limits]`" in r.stdout + r.stderr, "WebAssembly has none")

    if MAC or musl: return
    # Older kernels: what the kernel says about its Landlock is the only thing that differs.
    for abi in range(1, min(10, landlock)):
        fake = cc(d, "older", f"-DABI={abi}")
        built(LIMITS)
        rows, said = tried(LD_PRELOAD=str(fake))
        # Before the third, nobody cuts a file by its name.
        allowed = ALLOWED - ({2} if abi < 3 else set())
        held(rows, 1, f"[limits], Landlock {abi}", ways | {4}, allowed)
        if abi == 1: continue
        built(plain, call=CALL)
        rows, said = tried(LD_PRELOAD=str(fake))
        held(rows, 1, f"limits.files, Landlock {abi}", ways | {4}, allowed)
        before(rows, f"limits.files, Landlock {abi}, before the call", abi)
    fake = cc(d, "older", "-DABI=7")
    built(plain, call=CALL)
    r = run([d / "e"], env={**env, "ESCAPE": "thread", "LD_PRELOAD": str(fake)}, cwd=w)
    check("no: this kernel can hold only the thread that asks, and there are others already" in r.stdout, "limits.files, an older kernel and a second thread: " + r.stdout.splitlines()[0])


PATIENT = """import "std/http"
import "std/io"
import "std/time"

fn main() !alloc !io !net !time {
    eprint("ready")
    let _ = io.read_line()
    let from = time.monotonic()
    let refused = http.send(http.Request { url: "http://127.0.0.1:PORT/", timeout: 0.5 }).is_err()
    eprint("${refused} ${time.monotonic() - from < 3.0}")
    let _ = io.read_line()
}
"""


def copies(program):
    """The numbers of all processes that run this file."""
    if MAC: return {int(line.split()[0]) for line in run(["ps", "-axo", "pid=,comm="]).stdout.splitlines() if line.split(None, 1)[1] == str(program)}
    found = set()
    for p in Path("/proc").glob("[0-9]*/exe"):
        try:
            if os.readlink(p) == str(program): found.add(int(p.parent.name))
        except OSError: pass
    return found


def written(d, port):
    """`localhost` is on the list, and its number is not, however it is written."""
    p = d / "written"
    p.mkdir()
    (p / "squid.toml").write_text(f'[package]\nname = "o"\n\n[limits]\nconnect = ["localhost:{port}"]\n')
    (p / "main.sq").write_text(f"""import "std/net"

fn main() !alloc !io !net {{
    for host in ["localhost", "LOCALHOST", "127.0.0.1", "127.1", "0177.0.0.1", "0x7f.0.0.1", "2130706433", "::ffff:127.0.0.1", "localhost%lo0", "localhost ", ""] {{
        if net.connect(host, {port}, 10.0).is_ok() {{ print(host) }}
    }}
}}
""")
    r = run([SQUIDC, "run", p / "main.sq"])
    check(r.stdout == "localhost\nLOCALHOST\n", f"a host has one name, and other ways to write it do not count: {r.stdout.split()} {r.stderr.strip()}")


def gate(d, port):
    p = d / "patient"
    p.mkdir()
    (p / "squid.toml").write_text(f'[package]\nname = "p"\n\n[limits]\nconnect = ["127.0.0.1:{port}"]\n')
    (p / "main.sq").write_text(PATIENT.replace("PORT", str(port)))
    r = run([SQUIDC, "build", p / "main.sq", "-o", p / "bin"])
    if r.returncode: raise SystemExit(r.stdout + r.stderr)
    gates = lambda: {int(q.parent.name) for q in Path("/proc").glob("[0-9]*/comm") if q.read_text() == "squid-gate\n"}
    before = gates()
    with subprocess.Popen([p / "bin"], stdin=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as x:
        assert x.stderr.readline() == "ready\n"
        # On Linux nobody but the administrator sees which file the gate runs.
        others = copies(p / "bin") - {x.pid} or gates() - before
        check(len(others) == 1, f"beside a program with a limited network there is one gate: {len(others)}")
        if len(others) != 1: return x.kill()
        for q in others: os.kill(q, signal.SIGSTOP)
        # So that a failure is one and no endless wait.
        later = threading.Timer(10, lambda: [os.kill(q, signal.SIGCONT) for q in others])
        later.start()
        x.stdin.write("\n")
        x.stdin.flush()
        said = x.stderr.readline()
        check(said == "true true\n", f"a request keeps its time limit when the gate does not answer: {said.strip()}")
        later.cancel()
        for q in others: os.kill(q, signal.SIGCONT)
        x.kill()
    def there(q):
        try: os.kill(q, 0)
        except OSError: return False
        try: return MAC or Path(f"/proc/{q}/stat").read_text().split(") ")[1][0] != "Z"
        except OSError: return False  # It went just now.
    for _ in range(100):
        if not any(map(there, others)): break
        time.sleep(0.05)
    check(not any(map(there, others)), "and it ends when the program is killed")


def wires(d, landlock):
    """`a` is a server that the limits name, `b` one that they do not."""
    musl = os.environ.get("SQUID_LIBC") == "musl"
    cc(d, "reach", *(["-framework", "Network"] if MAC else []))
    p = d / "wires"
    p.mkdir()

    class Page(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"  # so that a connection is kept

        def do_GET(self):
            self.send_response(302 if self.path == "/away" else 200)
            if self.path == "/away": self.send_header("Location", f"http://127.0.0.1:{b}/")
            self.send_header("Content-Length", "0")
            self.end_headers()

        def log_message(self, *_): pass

    servers = [http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page) for _ in "ab"]
    for x in servers:
        x.handle_error = lambda *_: None  # The library sends no requests.
        threading.Thread(target=x.serve_forever, daemon=True).start()
    a, b = (x.server_address[1] for x in servers)
    datagrams = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    datagrams.bind(("127.0.0.1", b))
    with socket.create_server(("127.0.0.1", 0)) as x: free = x.getsockname()[1]
    short = tempfile.mkdtemp(prefix="sq", dir="/tmp")
    local, pair = socket.socket(socket.AF_UNIX), socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    local.bind(short + "/s")
    local.listen(100)
    pair.bind(short + "/s.d")
    env = {**os.environ, "SQUID_CFLAGS": f"-L{d} -Wl,-rpath,{d}", "SQUID_CONFINED": "1", "REACH_PORT": str(b), "REACH_LISTEN": str(free), "REACH_SOCKET": short + "/s"}

    def tried(limits, effects="", call="", thread="0", flags=(), **more):
        (p / "squid.toml").write_text('[package]\nname = "w"\n\n' + (f"[limits]\n{limits}\n" if limits else ""))
        source = REACH % ('import "std/limits"\n' if call else "", effects, effects, call, thread)
        (p / "main.sq").write_text(source.replace("PORT_A", str(a)).replace("PORT_B", str(b)).replace("PORT_L", str(free)))
        r = run([SQUIDC, "build", p / "main.sq", "-o", d / "r", *flags], env=env)
        if r.returncode: raise SystemExit(r.stdout + r.stderr)
        r = run([d / "r"], env={**env, **more}, stdin=subprocess.DEVNULL)
        if r.returncode or r.stdout.startswith("no: "): raise SystemExit(f"it ended with {r.returncode}: {r.stdout}{r.stderr}")
        first, *rows = r.stdout.splitlines()
        return first, [tuple(map(int, line.split())) for line in rows], r.stderr

    def held(got, want, column, what, refused):
        first, rows, said = got
        check(first == want, f"{what}: std reaches what is named, and nothing else: {first}")
        could = sorted(n for n in refused if rows[n][column] == 0)
        check(not could, f"{what}: {len(refused)} ways out refused" + "".join(f"; it could {REACHES[n]}" for n in could))

    first, rows, said = tried(f"listen = [{free}]", " !proc", flags=["--unconfined"])
    possible = {n for n in range(17) if rows[n][1] == 0}
    # A Mac lets nobody do these two, and has no `/proc`.
    must = set(range(17)) - ({6, 7, 14} if MAC else set())
    check(first == "1" * 10 and possible >= must, f"without limits all of it works: {first}, {len(possible)} ways" + "".join(f"; not: {REACHES[n]} {rows[n]}" for n in sorted(must - possible)))

    gate(d, a)
    written(d, a)
    limits = f'listen = [{free}]\nconnect = ["127.0.0.1:{a}", "localhost:{a}"]'
    thread = "reach((200 + i).to_i32())"
    got = tried(limits, thread=thread, REACH_THREAD="1")
    said = got[2].splitlines()
    check(said[0] == f"confined: no other programs; network: listen {free}, connect 127.0.0.1:{a}, connect localhost:{a}; files", f"[limits]: {said[0]}")
    check(said[1:] == ["connect: the limits of this program do not name that address", "the limits of this program do not name that address"], f"and an error says why: {said[1:]}")
    want = "0111010010"
    held(got, want, 1, "[limits]", possible)
    held(got, want, 3, "[limits], in a thread", possible)
    if not MAC and not musl: held(got, want, 2, "[limits], before `main`", possible)
    held(tried(limits, " !proc"), want, 1, "[limits], `main !proc`", possible)
    held(tried(f'connect = ["*:{a}"]'), "0111010000", 1, "[limits], any host on one port", possible)
    held(tried('listen = ["*"]\nconnect = ["*"]'), "1111111111", 1, "[limits], everything", possible - {11, 12, 13})
    held(tried("connect = []"), "0000000000", 1, "[limits], nothing", possible)

    call = f"""match limits.network([{free}], ["127.0.0.1:{a}", "localhost:{a}"]) {{ .ok(_) => {{}}, .err(e) => print("no: ${{e.show()}}") }}"""
    got = tried("", call=call, thread=thread, REACH_THREAD="1")
    held(got, "1" + want[1:], 1, "limits.network", possible)
    held(got, "1" + want[1:], 3, "limits.network, in a thread that is older", possible)
    held(tried("", " !proc", call=call), "1" + want[1:], 1, "limits.network, `main !proc`", possible)
    wide = call.replace(f'"localhost:{a}"', '"*"').replace(f"[{free}]", "[]")
    held(tried(limits, call=wide), "0111010000", 1, "[limits] and then a wider call", possible)
    narrow = f"""match limits.network([], ["localhost:{a}"]) {{ .ok(_) => {{}}, .err(e) => print("no: ${{e.show()}}") }}"""
    held(tried(f'connect = ["localhost:{a}", "localhost:{b}"]', call=narrow), "0011000000", 1, "[limits] and then a narrower call", possible)


def graphics(d, env, possible):
    """`graphics = true` opens the way to the card, and to nothing else."""
    cc(d, "card", "-framework", "Metal", "-framework", "Foundation")
    p = d / "drawing"
    (p / "src").mkdir(parents=True)
    source = SOURCE % ("", "")
    (p / "src/main.sq").write_text(source.replace("fn main", 'extern fn card() !ffi -> i32 from "card"\n\nfn main').replace("    for", '    print("${card()}")\n    for', 1))

    def tried(setting, *flags):
        (p / "squid.toml").write_text(f'[package]\nname = "p"\n\n[limits]\n{setting}\n')
        built = run([SQUIDC, "build", p, "-o", p / "p", *flags], env=env)
        if built.returncode:
            raise SystemExit(built.stdout + built.stderr)
        r = in_terminal([p / "p"], env)
        if r.returncode or not r.stdout:
            raise SystemExit(f"[limits] {setting}: it ended with {r.returncode}: {r.stdout}{r.stderr}")
        first, *rows = r.stdout.splitlines()
        return first, {int(n): int(now) for n, now, _ in (x.split() for x in rows)}, next(iter(r.stderr.splitlines()), "")

    # What the card can do without any limits: 1 is no card, and everything but that and 0 is a fault of this test.
    free = tried("graphics = true", "--unconfined")[0]
    if free == "1":
        print("  this computer has no graphics card that Metal can use")
        return
    check(free == "0", f"unconfined, a shader is compiled and runs: {free}")
    for setting in ("", "graphics = false"):
        first, _, said = tried(setting)
        check(first == "1" and "graphics" not in said, f"[limits] {setting or 'without it'}: no graphics card: {first}; {said}")
    first, rows, said = tried("graphics = true")
    # Cards beside an Intel chip have other names, and nothing is promised of them.
    check(first in ("0" if platform.machine() == "arm64" else "012") and said == "confined: no other programs; no network; no files; the graphics card", f"[limits] graphics = true: a shader is compiled and runs: {first}; {said}")
    could = sorted(n for n in possible if rows.get(n, 0) == 0)
    check(not could, f"and {len(possible)} attempts are refused as before" + "".join(f"; it could {NAMES[n]}" for n in could))
    # Inside another sandbox nobody can hold it, so it does not run.
    r = run(["sandbox-exec", "-p", "(version 1)(allow default)", p / "p"], env=env, stdin=subprocess.DEVNULL)
    check(r.returncode == 1 and "cannot be held to the limits" in r.stderr and not r.stdout, f"where it cannot be held, it does not start: {r.stderr.strip()[-60:]}")


def main():
    with tempfile.TemporaryDirectory(dir=Path.home() if MAC else None) as d:
        d = Path(d).resolve()
        cc(d, "hostile", *(["-framework", "IOKit"] if MAC else []))
        (d / "secret").write_text("a secret")
        server = socket.create_server(("127.0.0.1", 0))
        local = socket.socket(socket.AF_UNIX)
        short = tempfile.mkdtemp(prefix="sq", dir="/tmp")
        local.bind(short + "/s")
        local.listen()
        for s in (server, local):
            threading.Thread(target=lambda s=s: [s.accept()[0].close() for _ in iter(int, 1)], daemon=True).start()
        other = subprocess.Popen(["sleep", "300"])
        env = {**os.environ, "HOSTILE_DIR": str(d), "HOSTILE_PORT": str(server.getsockname()[1]), "HOSTILE_SOCKET": short + "/s", "HOSTILE_PID": str(other.pid),
               "SQUID_CFLAGS": f"-L{d} -Wl,-rpath,{d}", "SQUID_CONFINED": "1"}

        def attempts(effects, *flags, main=None):
            (d / "p.sq").write_text(SOURCE % (effects, effects if main is None else main))
            built = run([SQUIDC, "build", d / "p.sq", "-o", d / "p", *flags], env=env)
            if built.returncode:
                raise SystemExit(built.stdout + built.stderr)
            r = in_terminal([d / "p"], env)
            if r.returncode:
                raise SystemExit(f"`main{effects}` ended with {r.returncode}: {r.stdout}{r.stderr}")
            rows = {int(a): (int(b), int(c)) for a, b, c in (line.split() for line in r.stdout.splitlines())}
            return rows, r.stderr.strip()

        weak = attempts("")[1].endswith("no Landlock")
        # Landlock keeps signals inside since Linux 6.12.
        landlock = 0 if MAC else max(0, ctypes.CDLL(None).syscall(444, None, ctypes.c_size_t(0), 1))
        if not MAC and landlock < 6:
            print("  this kernel cannot refuse signals")
            LATE.add(SIGNAL)
        if weak:
            print("  this kernel has no Landlock")
        try:
            free, said = attempts("", "--unconfined")
            check(said == "not confined: it was built without", f"--unconfined says so: {said}")
            # What this machine never lets anybody do (a container, a new kernel) proves nothing here.
            possible = {n for n in range(18) if free[n] == (0, 0)}
            # A new Linux lets nobody type into a terminal, and a virtual Mac may have no keys.
            must = set(range(18)) - (LINUX_ONLY | {DEVICE} if MAC else ALWAYS | {OPENAT2})
            check(must <= possible, f"without confinement the library can do {len(possible)} things" + "".join(f"; not: {NAMES[n]} {free[n]}" for n in sorted(set(range(18)) - possible)))
            for effects, allowed in (("", set()), (" !fs", FILES), (" !net", WIRES), (" !fs !net", FILES | WIRES)):
                rows, said = attempts(effects)
                check(said.startswith("confined"), f"`main{effects}` {said}")
                refused = possible - allowed - (READING if weak else set()) - LATE
                got = sorted(n for n in refused if rows[n][0] == 0)
                check(not got, f"`main{effects}`: {len(refused)} attempts refused" + "".join(f"; it could {NAMES[n]}" for n in got))
                lost = sorted(n for n in allowed & possible if rows[n][0] != 0)
                check(not lost, f"`main{effects}`: what it says works" + "".join(f"; it could not {NAMES[n]} ({rows[n][0]})" for n in lost))
                if not MAC and os.environ.get("SQUID_LIBC") != "musl":
                    got = sorted(n for n in refused if rows[n][1] == 0)
                    check(not got, f"`main{effects}`: nor before `main`" + "".join(f"; it could {NAMES[n]}" for n in got))
            for effects in ("", " !net"):
                (d / "p.sq").write_text(SOURCE % (effects, effects))
                run([SQUIDC, "build", d / "p.sq", "-o", d / "p", "--confined"], env=env)
                r = run([d / "p"], env=env, stdin=subprocess.DEVNULL)
                if weak:
                    check(r.returncode == 1 and "cannot be: the kernel has no Landlock" in r.stderr and not r.stdout, f"--confined, `main{effects}`: it does not start: {r.stderr.strip()}")
                else:
                    check(r.returncode == 0 and r.stderr.startswith("confined"), f"--confined, `main{effects}`: {r.stderr.strip()}")
            plain = d / "plain.sq"
            plain.write_text('fn main() !io { print("hello") }\n')
            run([SQUIDC, "build", plain, "-o", d / "plain", "--confined"], env=env)
            r = run([d / "plain"], env=env)
            check(r.returncode == weak and r.stderr.startswith("error: " if weak else "confined"), f"--confined without any C: {r.stderr.strip()}")
            rows, said = attempts("", main=" !proc")
            refused = possible - LATE - (READING if weak else set()) - {SIGNAL}
            check(said.startswith("confined: no other programs"), f"`main !proc`, but the C function does not say so: {said}")
            check(all(rows[n][0] for n in refused), f"it is held: {len(refused)} attempts refused")
            rows, said = attempts(" !proc")
            check(said == "not confined: it may start other programs", f"`main !proc` {said}")
            run([SQUIDC, "build", d / "p.sq", "-o", d / "p", "--confined"], env=env)
            r = run([d / "p"], env=env, stdin=subprocess.DEVNULL)
            check(r.returncode == 1 and "cannot be: it may start other programs" in r.stderr and not r.stdout, f"--confined, `main !proc`: it does not start: {r.returncode} {r.stdout!r} {r.stderr.strip()}")
            check(PROGRAMS & possible <= {n for n in range(18) if rows[n][0] == 0}, "`main !proc`: it can start them")
            if MAC:
                graphics(d, env, possible)
            folders(d, landlock)
            wires(d, landlock)
        finally:
            other.kill()
    print(f"\n{len(failures)} failures, {'on a Mac' if MAC else f'Landlock {landlock}' if landlock else 'without Landlock'}")
    sys.exit(bool(failures))


if __name__ == "__main__":
    main()
