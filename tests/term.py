"""Exercise the native terminal with a real line discipline."""
import fcntl
import os
from pathlib import Path
import pty
import select
import signal
import struct
import subprocess
import tempfile
import termios
import time

source = """
import "std/term"
import "std/task"
import "std/proc"
import "std/io"

fn body() -> Result(unit) {
    assert(term.raw(|| 1).is_err())
    assert(task.spawn(|| term.raw(|| 2).is_err()).join())
    assert(term.size()?.width == 80)
    assert(term.read(5)?.is_empty())
    print("ready")
    assert(io.flush())
    while true {
        let b = term.read(200)?
        if term.resized() && term.size()?.width == 90 { print("resize")
            assert(io.flush()) }
        if b.is_empty() { continue }
        if b[0] == 120 { proc.exit(7) }
        if b[0] == 116 { panic("test trap") }
        return .ok
    }
}
fn main() -> Result(unit) {
    term.raw(body)?
}
"""


def until(fd, word):
    data = b""
    end = time.monotonic() + 3
    while word not in data:
        assert select.select([fd], [], [], max(0, end - time.monotonic()))[0], data
        data += os.read(fd, 4096)


def resize(fd, width):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, width, 0, 0))


def exercise(exe, action):
    master, slave = pty.openpty()
    resize(slave, 80)
    before = termios.tcgetattr(slave)
    p = subprocess.Popen([exe], stdin=slave, stdout=slave, stderr=slave)
    try:
        until(master, b"ready")
        raw = termios.tcgetattr(slave)
        assert not raw[3] & (termios.ICANON | termios.ECHO)
        if action == "close":
            os.close(master)
            master = None
            assert p.wait(3) > 0
            return
        if action == "resume":
            p.send_signal(signal.SIGTSTP)
            for _ in range(300):
                if os.waitpid(p.pid, os.WUNTRACED | os.WNOHANG)[0]:
                    break
                time.sleep(.005)
            assert termios.tcgetattr(slave) == before
            p.send_signal(signal.SIGCONT)
            for _ in range(300):
                if termios.tcgetattr(slave) == raw:
                    break
                time.sleep(.005)
            resize(slave, 90)
            p.send_signal(signal.SIGWINCH)
            until(master, b"resize")
            assert termios.tcgetattr(slave) == raw
            action = b"q"
        if isinstance(action, bytes):
            os.write(master, action)
            for _ in range(300):
                if select.select([master], [], [], 0)[0]:
                    os.read(master, 4096)
                if p.poll() is not None:
                    break
                time.sleep(.005)
            code = p.wait(3)
            assert (code != 0 if action == b"t" else code == (7 if action == b"x" else 0))
        else:
            p.send_signal(action)
            assert p.wait(3) == -action
        assert termios.tcgetattr(slave) == before, (action, before, termios.tcgetattr(slave))
    finally:
        p.kill()
        p.wait()
        os.close(slave)
        if master is not None:
            os.close(master)


Path("tmp").mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir="tmp") as root:
    compiler = os.environ.get("SQUIDC", str(Path(__file__).resolve().parent.parent / "zig-out/bin/squidc"))
    exe = Path(root) / "terminal"
    path = exe.with_suffix(".sq")
    path.write_text(source)
    subprocess.run([compiler, "fix", path], check=True)
    subprocess.run([compiler, "build", path, "-o", exe], check=True)
    assert subprocess.run([exe], input=b"", capture_output=True, timeout=3).returncode > 0
    for action in [b"q", b"x", b"t", signal.SIGINT, signal.SIGTERM, signal.SIGHUP, "resume", "close"]:
        exercise(exe, action)
print("terminal: pipe and 8 pty cases")

with tempfile.TemporaryDirectory(dir="tmp") as root:
    exe = Path(root) / "todos"
    subprocess.run([compiler, "build", "examples/tui.sq", "-o", exe], check=True)
    master, slave = pty.openpty()
    resize(slave, 80)
    before = termios.tcgetattr(slave)
    p = subprocess.Popen([exe], stdin=slave, stdout=slave, stderr=slave)
    try:
        until(master, b"Read mail")
        os.write(master, b"\x1b[B ")
        until(master, b"x")
        os.write(master, b"\x1b[<0;1;1M")
        until(master, b"x")
        resize(slave, 60)
        p.send_signal(signal.SIGWINCH)
        until(master, b"Buy tea")
        os.write(master, b"q")
        until(master, b"?1049l")
        assert p.wait(3) == 0
        assert termios.tcgetattr(slave) == before
    finally:
        p.kill()
        p.wait()
        os.close(master)
        os.close(slave)
print("tui: keys, mouse and resize")
