"""The kernel holds a program to what `main` says (docs/confinement.md). A library in C tries everything it should not be able to do,
once before `main` and once after. Each attempt is also made by a program whose `main` allows it: if it fails there too, the test says nothing."""
import ctypes
import fcntl
import os
import pty
import socket
import subprocess
import sys
import tempfile
import termios
import threading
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


def main():
    with tempfile.TemporaryDirectory(dir=Path.home() if MAC else None) as d:
        d = Path(d).resolve()
        lib = d / ("libhostile.dylib" if MAC else "libhostile.so")
        made = run(["cc", "-shared", "-fPIC", "-w", HERE / "confine/hostile.c", "-o", lib, "-pthread", *(["-install_name", lib, "-framework", "IOKit"] if MAC else [])])
        if made.returncode:
            raise SystemExit("cannot build the library: " + made.stderr)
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
        finally:
            other.kill()
    print(f"\n{len(failures)} failures, {'on a Mac' if MAC else f'Landlock {landlock}' if landlock else 'without Landlock'}")
    sys.exit(bool(failures))


if __name__ == "__main__":
    main()
