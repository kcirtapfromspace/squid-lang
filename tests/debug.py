#!/usr/bin/env python3
"""`squidc debug`: the prompt in a terminal, the protocol for editors, and that a program does not notice.

tests/debug/X.txt is a session with tests/debug/X.sq: what stands behind each prompt is typed, and all the rest has to come.
Everything is done with our own machine code and by way of C. `--write` writes the sessions down as they are now.
"""
import concurrent.futures as cf, difflib, fcntl, json, os, pathlib, pty, re, select, shutil, signal, struct, subprocess, sys, tempfile, termios, time, traceback
from prover import prover

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = prover()
CACHE = os.environ.get("SQUID_CACHE", str(pathlib.Path(tempfile.gettempdir()) / "squid-test-cache"))
WAYS = {"machine code": "only", "C": "no"}
# A first build can take minutes on a machine that has other things to do.
LONG = 400


def env(way): return dict(os.environ, SQUID_CACHE=CACHE, SQUID_NATIVE=WAYS[way])


def piped(source, commands, way, cwd=None, before=()):
    """A session with commands from a pipe. The program reads nothing."""
    p = subprocess.run([*before, SQUIDC, "debug", str(source)], input="".join(c + "\n" for c in commands), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       timeout=LONG, env=env(way), cwd=cwd, text=True, errors="replace")
    return p.stdout, p.returncode


# ---- sessions

def session(path, way):
    want = path.with_suffix(".txt").read_text()
    got, code = piped(path.name, re.findall(r"^\(squid\) (.*)$", want, re.M), way, path.parent)
    # How deep the stack goes and what the C compiler leaves of the library's functions is up to them.
    a, b = (re.sub(r"… \d+ more$|^ \d{4,}  |\([\d,]+ times\)", "N", re.sub(r"^  from (?!main).*\n", "", x, flags=re.M), flags=re.M) for x in (got, want))
    if a == b and code == 0: return None
    return f"exit {code}\n" + "".join(difflib.unified_diff(want.splitlines(True), got.splitlines(True), "wanted", "got"))


def book(way):
    """The sessions that stand in the documents, each with the program before it."""
    docs, bad, n = HERE.parent / "docs", "", 0
    for doc in [*docs.glob("*.md"), *docs.glob("book/*.md")]:
        if doc.name == "duck-log.md": continue
        text = doc.read_text()
        for m in re.finditer(r"^```text\n\$ squidc debug (\S+)\n(.*?)^```\n", text, re.M | re.S):
            n += 1
            program = re.findall(r"^```squid\n(.*?)^```\n", text[:m.start()], re.M | re.S)[-1]
            with tempfile.TemporaryDirectory() as tmp:
                (pathlib.Path(tmp) / m[1]).write_text(program)
                got, _ = piped(m[1], re.findall(r"^\(squid\) (.*)$", m[2], re.M), way, tmp)
            if got.rstrip("\n") != m[2].rstrip("\n"): bad += f"{doc.name} has\n{m[2]}and it is\n{got}"
    return bad or (None if n else "there is no session in the documents")


def write():
    for path in sorted((HERE / "debug").glob("*.sq")):
        typed = path.with_suffix(".in")
        old = path.with_suffix(".txt")
        commands = typed.read_text().splitlines() if typed.exists() else re.findall(r"^\(squid\) (.*)$", old.read_text(), re.M)
        old.write_text(piped(path.name, commands, "machine code", path.parent)[0])


# ---- a terminal

class Terminal:
    def __init__(self, way, *args, cwd=None):
        self.out, self.at = b"", 0
        self.pid, self.fd = pty.fork()
        if not self.pid:
            os.chdir(cwd or ".")
            os.execve(SQUIDC, [SQUIDC, "debug", *map(str, args)], env(way))

    def wait(self, what, limit=LONG):
        """Until this has come, after everything that was waited for before. Gives what came in between."""
        end, start = time.time() + limit, self.at
        while (i := self.out.find(what.encode(), start)) < 0:
            left = end - time.time()
            if left <= 0 or not select.select([self.fd], [], [], left)[0]: raise AssertionError(f"`{what}` did not come after\n{self.out[start:].decode(errors='replace')}")
            try: d = os.read(self.fd, 1 << 16)
            except OSError: d = b""
            if not d: raise AssertionError(f"it ended before `{what}`:\n{self.out.decode(errors='replace')}")
            self.out += d
        self.at = i + len(what.encode())
        return self.out[start:i].decode(errors="replace").replace("\r\n", "\n")

    def type(self, text): os.write(self.fd, text.encode())

    def do(self, command, then="(squid) "):
        """A command at the prompt that has just come, and what it says."""
        self.type(command + "\n")
        said = self.wait(then)
        assert said.startswith(command + "\n"), said
        return said[len(command) + 1:]

    def stop_at(self, *where):
        """^C until it is there. On a busy machine it may take a while from what it prints to the next line."""
        for _ in range(100):
            self.type("\x03")
            said = self.wait("(squid) ")
            if all(x in said for x in where): return
            self.type("continue\n")
            self.wait("continue")
            time.sleep(0.1)
        raise AssertionError(f"it never came to {where}: {said}")

    def end(self):
        try: os.kill(self.pid, signal.SIGKILL)
        except ProcessLookupError: pass
        os.waitpid(self.pid, 0)
        os.close(self.fd)


ASKING = """import "std/io"

fn main() !alloc !io {
    print("who?")
    let name = io.read_line() ?? "nobody"
    let again = io.read_line() ?? "nobody"
    print("${name} and ${again}, ${io.is_terminal()}")
    let n = 0
    while n >= 0 { n += 1 }
}
"""


def terminal(tmp, way):
    """It waits for a line; ^C there and while it works; and what is typed goes to whom it is meant for."""
    (tmp / "asking.sq").write_text(ASKING)
    t = Terminal(way, "asking.sq", cwd=tmp)
    try:
        t.wait("(squid) ")
        t.type("run\n")
        t.wait("who?")
        t.stop_at("waiting for something", "asking.sq:5")
        # The program is still reading. This is not for it.
        assert "`name` has no value yet" in t.do("print name")
        t.type("continue\n")
        t.wait("continue")
        time.sleep(0.2) # Until the keys are the program's.
        t.type("ann\n")
        t.wait("ann")
        t.stop_at("asking.sq:6")
        assert t.do("print name") == '"ann"\n'
        t.type("continue\n")
        t.wait("continue")
        time.sleep(0.2)
        t.type("bob\n")
        t.wait("ann and bob, true")
        t.stop_at("asking.sq:9")
        assert t.do("print n > 0") == "true\n"
        # It goes on from there, and can be stopped again.
        t.type("continue\n")
        t.wait("continue")
        time.sleep(0.2)
        t.type("\x03")
        t.wait("(squid) ")
        # At the prompt ^C is no more than another line.
        t.type("\x03")
        t.wait("(squid) ")
        t.do("where")
        t.type("quit\n")
        assert os.waitpid(t.pid, 0)[1] == 0
        t.pid = os.spawnlp(os.P_NOWAIT, "true", "true")
    finally: t.end()


KEYS = """import "std/io"
import "std/term"

fn main() !alloc !io !time {
    let seen: Vec(u8) = []
    let _ = term.raw(|| {
        print("ready")
        let _ = io.flush()
        let got: Vec(u8) = []
        while got.len() < 2 { got.extend(term.read(60000) ?? []) }
        print("got ${got}")
    })
    print("${term.size()} ${seen}")
}
"""


def keys(tmp, way):
    """A program that takes each key as it comes. ^C is still ours, and the terminal is as before at the prompt."""
    (tmp / "keys.sq").write_text(KEYS)
    t = Terminal(way, "keys.sq", cwd=tmp)
    try:
        fcntl.ioctl(t.fd, termios.TIOCSWINSZ, struct.pack("4H", 31, 97, 0, 0))
        t.wait("(squid) ")
        before = termios.tcgetattr(t.fd)
        t.type("run\n")
        t.wait("ready")
        t.type("a\x03")
        t.wait("(squid) ")
        until(lambda: termios.tcgetattr(t.fd) == before)
        # Typed at the prompt: not a key of the program's.
        t.do("where")
        t.type("continue\n")
        t.wait("continue")
        time.sleep(0.2)
        t.type("b")
        t.wait("got [97, 98]")
        assert "97" in (said := t.wait("(squid) ")) and "31" in said, said
    finally: t.end()


def until(what):
    for _ in range(LONG * 5):
        if what(): return
        time.sleep(0.05)
    raise AssertionError("it did not happen")


def ended_by_others(tmp, way):
    """Whoever ends squidc gets a terminal back in which one can type."""
    (tmp / "asking.sq").write_text(ASKING)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        t = Terminal(way, "asking.sq", cwd=tmp)
        try:
            t.wait("(squid) ")
            before = termios.tcgetattr(t.fd)
            t.type("run\n")
            t.wait("who?")
            until(lambda: termios.tcgetattr(t.fd) != before)
            os.kill(t.pid, sig)
            assert os.WTERMSIG(os.waitpid(t.pid, 0)[1]) == sig
            assert termios.tcgetattr(t.fd) == before
            t.pid = os.spawnlp(os.P_NOWAIT, "true", "true")
        finally: t.end()


def pause_and_condition(tmp, way):
    """^C reaches a program that is nearly always at a breakpoint whose condition does not hold."""
    (tmp / "busy.sq").write_text("fn main() !io {\n    let n = 0\n    while n >= 0 {\n        n += 1\n    }\n    print(n)\n}\n")
    t = Terminal(way, "busy.sq", cwd=tmp)
    try:
        t.wait("(squid) ")
        t.do("break 4 if n < 0")
        t.type("run\n")
        t.wait("run")
        for _ in range(20):
            time.sleep(0.05)
            t.type("\x03")
            assert "stopped" in t.wait("(squid) ", 10)
            t.type("continue\n")
            t.wait("continue")
    finally: t.end()


def folder_std(tmp, way):
    """Not everything in a folder of this name is the library."""
    (tmp / "std").mkdir()
    (tmp / "std/own.sq").write_text('fn main() !io {\n    let a = 1\n    print(a)\n}\n')
    out, code = piped("std/own.sq", ["break 3", "run", "print a"], way, tmp)
    assert code == 0 and "print a\n1\n" in out, out


def left_alone(tmp, way):
    """If squidc is gone, so is the program, with whoever shares its terminal. (`proc.run` makes groups of their own, which ^C does not reach either.)"""
    (tmp / "alone.sq").write_text('''import "std/fs"
import "std/proc"
import "std/task"
import "std/time"

fn main() !alloc !fs !io !proc !thread !time {
    let child = task.spawn(|| { let _ = proc.Command { program: "sh", args: ["-c", "while :; do echo > child; sleep 0.05; done"] }.attach() })
    print("on my way")
    while fs.write_text("alive", "yes").is_ok() { time.sleep(0.01) }
    child.join()
}
''')
    t = Terminal(way, "alone.sq", cwd=tmp)
    try:
        t.wait("(squid) ")
        t.type("run\n")
        t.wait("on my way")
        until(lambda: (tmp / "alive").exists() and (tmp / "child").exists())
        os.kill(t.pid, signal.SIGKILL)
        time.sleep(0.5)
        for f in ("alive", "child"): (tmp / f).unlink()
        time.sleep(1)
        assert not (tmp / "alive").exists(), "the program goes on without squidc"
        assert not (tmp / "child").exists(), "what the program has started goes on"
    finally: t.end()


def deep_condition(tmp, way):
    """The stack ends while a breakpoint is looked at. A small one, so that it does not take all day."""
    (tmp / "far.sq").write_text("fn down(n: i64) -> i64 { down(n + 1) + 1 }\n\nfn main() !io { print(down(1)) }\n")
    out, code = piped("far.sq", ["break down if n == -5", "run", "where", "print n > 1000", "continue"], way, tmp, ["sh", "-c", 'ulimit -s 1000; exec "$@"', "sh"])
    said = out.split("(squid) ")
    assert code == 0 and "stack overflow" in said[2] and "> 0  down at far.sq:1" in said[3] and "main at far.sq:3" in said[3] and said[4] == "print n > 1000\ntrue\n" and "ended: a fault" in said[5], out[-2000:]


# ---- threads: who is where is a matter of luck, so no session is written down

THREADS = """import "std/task"

fn work(id: i64, sum: task.Mutex(i64), go: task.Channel(i64)) !alloc !thread -> i64 {
    let step = go.receive() ?? 0
    for i in 0..2 {
        sum.with(|mut s| s += id * step)
    }
    id
}

fn main() !alloc !io !thread {
    let sum = task.Mutex.new(100)
    let go: task.Channel(i64) = task.Channel.new(0)
    let first = task.spawn(|| work(1, sum, go))
    let _ = go.send(1)
    let n = first.join()
    let second = task.spawn(|| work(2, sum, go))
    let third = task.spawn(|| work(2, sum, go))
    let _ = go.send(10)
    let _ = go.send(10)
    print(n + second.join() + third.join())
    print(sum.get())
}
"""


def threads(tmp, way):
    (tmp / "threads.sq").write_text(THREADS)
    out, code = piped("threads.sq", ["break 6", "run", "threads", "print sum", "thread 1", "where", "thread 2", "next", "next", "print i", "print sum", "delete 1",
                                     "break 8", "continue", "finish", "continue", "continue", "continue", "continue", "continue"], way, tmp)
    said = [s.split("\n", 1)[1] for s in out.split("(squid) ")[1:-1]]
    def has(i, pattern): assert re.search(pattern, said[i]), f"{pattern} is not in {said[i]!r}\n{out}"
    assert code == 0, out
    has(1, r"thread 2: breakpoint 1\nwork at threads.sq:6")
    has(2, r"  1  main at threads.sq:1[56].*\n> 2  work at threads.sq:6\n$")
    has(3, r"^Mutex\(100\)$")
    has(4, r"^main at threads.sq:1[56]\n")
    has(5, r"> 0  main at threads.sq:1[56]\n$")
    has(7, r"^thread 2\nwork at threads.sq:5\n")
    has(10, r"^Mutex\(10[12]\)$")
    has(13, r"^thread 2: breakpoint 2\nwork at threads.sq:8\n")
    # The function that a thread began with has nobody to go back to, but `work` was called by a closure.
    has(14, r"^thread 2: it gave 1\nclosure in main at threads.sq:14\n")
    # Two at the same breakpoint at about the same time: both are told of.
    has(15, r"^thread [34]: breakpoint 2\n")
    has(16, r"^thread [34]: breakpoint 2\n")
    has(17, r"^5\n18[12]\nThe program has ended.\n$")


def a_thread_ends(tmp, way):
    """A step out of the end of a thread leaves nobody to stop, and the program goes on."""
    (tmp / "ends.sq").write_text('import "std/task"\n\nfn main() !alloc !io !thread {\n    let t = task.spawn(|| {\n        let a = 1\n        a + 1\n    })\n    print(t.join())\n'
                                '    let sum = 0\n    for _ in 0..100 {\n        let other = task.spawn(|| {\n            let b = 3\n            b\n        })\n'
                                '        sum += other.join()\n    }\n    print(sum)\n}\n')
    # Nor does a later one step because it has the memory of the first.
    out, code = piped("ends.sq", ["break 6", "run", "step"], way, tmp)
    assert code == 0 and out.endswith("(squid) step\n2\n300\nThe program has ended.\n(squid) \n"), out


DROPPING = """import "std/task"
import "std/time"

fn main() !alloc !io !thread !time {
    let go: task.Channel(i64) = task.Channel.new(0)
    let other = task.spawn(|| {
        let n = go.receive() ?? 0
        time.sleep(0.005)
        n + 1
    })
    {
        let big: Vec(str) = []
        for i in 0..3000000 { big.push("a string that needs a block of its own: ${i}") }
        let _ = go.send(big.len())
    }
    print(other.join())
}
"""


def dropping(tmp, way):
    """Somebody else stops while a large value is being given back: its name is gone by then."""
    (tmp / "dropping.sq").write_text(DROPPING)
    for _ in range(20):
        out, code = piped("dropping.sq", ["break 9", "run", "thread 1", "where", "locals", "continue"], way, tmp)
        said = out.split("(squid) ")
        assert code == 0 and "breakpoint 1" in said[2] and "3000001" in said[6], out
        assert "big" not in said[5] and "go = " in said[5], out
        if "> 0  main at dropping.sq:11\n" in said[4]: return
        # On a busy machine the other one gets its turn only when all has been given back.
        assert "> 0  main at dropping.sq:16\n" in said[4], out
    raise AssertionError(out)


# ---- an editor

class Editor:
    def __init__(self, way, *args, cwd=None):
        self.p = subprocess.Popen([SQUIDC, "debug", "--dap", *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env(way), cwd=cwd)
        self.seq, self.rest, self.events, self.said = 0, b"", [], ""

    def read(self, limit):
        end = time.time() + limit
        while True:
            head, there, body = self.rest.partition(b"\r\n\r\n")
            if there and len(body) >= (n := int(head.split(b":")[1])):
                self.rest = body[n:]
                m = json.loads(body[:n])
                if m["type"] == "event" and m["event"] == "output": self.said += m["body"]["output"]
                return m
            left = end - time.time()
            if left <= 0 or not select.select([self.p.stdout], [], [], left)[0]: raise AssertionError(f"nothing came; events {self.events}, output {self.said!r}")
            d = os.read(self.p.stdout.fileno(), 1 << 16)
            if not d: raise AssertionError(f"it is gone: {self.p.stderr.read().decode()}")
            self.rest += d

    def ask(self, command, ok=True, **arguments):
        self.seq += 1
        me = self.seq
        m = json.dumps({"seq": me, "type": "request", "command": command, "arguments": arguments}).encode()
        self.p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(m) + m)
        self.p.stdin.flush()
        while True:
            r = self.read(LONG)
            if r["type"] == "event":
                self.events.append(r)
                continue
            assert r["request_seq"] == me and r["success"] == ok, f"{r}\n{self.said}"
            return r["body"] if ok else r["message"]

    def event(self, name):
        while True:
            for i, e in enumerate(self.events):
                if e["event"] == name: return self.events.pop(i)["body"]
            r = self.read(LONG)
            if r["type"] == "event": self.events.append(r)

    def begin(self, program, breakpoints=(), **more):
        assert self.ask("initialize", adapterID="squid")["supportsConfigurationDoneRequest"]
        self.ask("launch", program=str(program), **more)
        self.event("initialized")
        got = self.ask("setBreakpoints", source={"path": str(program)}, breakpoints=list(breakpoints))["breakpoints"]
        self.ask("configurationDone")
        return got

    def frame(self, thread=1, n=0): return self.ask("stackTrace", threadId=thread)["stackFrames"][n]

    def names(self, frame):
        scope = self.ask("scopes", frameId=frame["id"])["scopes"][0]
        return {v["name"]: v for v in self.ask("variables", variablesReference=scope["variablesReference"])["variables"]}

    def inside(self, v): return {x["name"]: x["value"] for x in self.ask("variables", variablesReference=v["variablesReference"])["variables"]}

    def end(self):
        self.p.kill()
        for f in (self.p.stdin, self.p.stdout, self.p.stderr): f.close()
        self.p.wait()


def editor(tmp, way):
    program = tmp / "trap.sq"
    shutil.copy(HERE / "debug/trap.sq", program)
    e = Editor(way, cwd="/")
    try:
        set_ = e.begin(program, [{"line": 6, "condition": "at == 0"}, {"line": 7}, {"line": 99}, {"line": 5, "condition": "at +"}], cwd=str(tmp))
        assert [(b["verified"], b["line"]) for b in set_] == [(True, 6), (True, 10), (False, 99), (False, 5)], set_
        s = e.event("stopped")
        assert s["reason"] == "breakpoint" and s["hitBreakpointIds"] == [2] and s["allThreadsStopped"], s
        assert e.said == "adding up\n", e.said
        e.ask("setBreakpoints", source={"path": str(program)}, breakpoints=[{"line": 6, "condition": "at == 0"}])
        e.ask("continue", threadId=1)
        s = e.event("stopped")
        f = e.frame()
        assert (f["name"], f["line"], f["source"]["path"]) == ("price_of", 6, str(program)), f
        names = e.names(f)
        assert list(names) == ["orders", "at", "extra", "order"] and names["at"]["value"] == "0" and names["extra"]["type"] == "f64", names
        # Lists, structs and what is in them.
        assert names["orders"]["indexedVariables"] == 2
        first = {v["name"]: v for v in e.ask("variables", variablesReference=names["orders"]["variablesReference"], start=0, count=1)["variables"]}
        assert list(first) == ["[0]"] and first["[0]"]["type"] == "Order", first
        assert e.inside(first["[0]"]) == {"id": "7", "price": "1.25", "tags": '["new", "red"]'}
        assert e.ask("evaluate", expression="orders[1].id * 2", frameId=f["id"], context="watch")["result"] == "16"
        assert "no `sum` here" in e.ask("evaluate", expression="sum", frameId=f["id"], context="hover", ok=False)
        outer = e.frame(n=1)
        assert outer["name"] == "total" and e.names(outer)["sum"]["value"] == "3.5", outer
        old = names["orders"]["variablesReference"]
        e.ask("stepOut", threadId=1)
        assert e.event("stopped")["reason"] == "step"
        assert "gone on" in e.ask("variables", variablesReference=old, ok=False)
        assert "gone" in e.ask("next", threadId=77, ok=False)
        f = e.frame()
        assert f["name"] == "total" and e.names(f)["(it gave)"]["value"] == "1.75", f
        e.ask("next", threadId=1)
        s = e.event("stopped")
        # The next thing that happens is the trap.
        assert s["reason"] == "exception" and "index 2 is out of range" in s["text"], s
        assert "index 2" in e.ask("exceptionInfo", threadId=1)["description"]
        assert [x["name"] for x in e.ask("stackTrace", threadId=1)["stackFrames"]] == ["price_of", "total", "main"]
        e.ask("continue", threadId=1)
        assert e.event("exited")["exitCode"] == 134
        e.event("terminated")
        assert "trap.sq:5:17: trap: index 2" in e.said, e.said
        e.ask("disconnect")
        assert e.p.wait(LONG) == 0
    finally: e.end()


def editor_input(tmp, way):
    """The console feeds the program; `pause` and `terminate` reach it; both of its outputs come, characters whole."""
    program = tmp / "talk.sq"
    program.write_text("""import "std/io"
import "std/proc"

fn main() !alloc !io !proc {
    let _ = proc.catch_stop()
    print("wer ä?")
    let name = io.read_line() ?? "nobody"
    eprint("hello ${name}")
    let n = 0
    while !proc.stopping() && n >= 0 { n += 1 }
    print("tidied up")
}
""")
    e = Editor(way, str(program), cwd=tmp)
    try:
        e.ask("initialize")
        e.ask("launch")
        e.event("initialized")
        assert [b["verified"] for b in e.ask("setFunctionBreakpoints", breakpoints=[{"name": "main"}, {"name": "nothing"}])["breakpoints"]] == [True, False]
        e.ask("configurationDone")
        f = e.event("stopped") and e.frame()
        assert f["line"] == 5, f
        e.ask("continue", threadId=1)
        while "wer ä?" not in e.said: e.read(LONG)
        assert "running" in e.ask("next", threadId=1, ok=False)
        e.ask("evaluate", expression="käthe", context="repl")
        while "hello käthe" not in e.said: e.read(LONG)
        e.ask("pause", threadId=1)
        assert e.event("stopped")["reason"] == "pause"
        assert e.names(e.frame())["name"]["value"] == '"käthe"'
        e.ask("terminate")
        assert e.event("exited")["exitCode"] == 0
        assert "tidied up" in e.said, e.said
    finally: e.end()


TWO = """import "./other"

fn main() !alloc !io {
    let sum = 0
    for i in 0..200 {
        sum += other.twice(i)
        sum -= i
    }
    print(sum)
}
"""


def editor_busy(tmp, way):
    """Questions and other breakpoints while it runs: no stop is lost by them, and none comes twice."""
    (tmp / "main.sq").write_text(TWO)
    (tmp / "other.sq").write_text("pub fn twice(n: i64) -> i64 {\n    let m = n\n    if m < 0 { return 1 }\n    m * 2\n}\n")
    e = Editor(way, cwd=tmp)
    try:
        e.begin(tmp / "main.sq", [{"line": 7}])
        for i in range(200):
            assert e.event("stopped")["hitBreakpointIds"] == [1]
            e.ask("continue", threadId=1)
            # It may be there again already, so not all of these are answered with yes.
            e.ask("setBreakpoints", source={"path": str(tmp / "other.sq")}, breakpoints=[{"line": 3, "condition": "m < 0"}] if i % 2 else [])
            e.ask("threads")
        e.event("exited")
        assert e.said == "19900\n", e.said
    finally: e.end()


NOISE = """import "std/task"

fn noise() !io { while true { print("a line that is there again and again") } }

fn count(n: i64) -> i64 {
    let m = n + 1
    m
}

fn main() !alloc !io !thread {
    let t = task.spawn(|| noise())
    let n = 0
    while n >= 0 { n = count(n) }
    t.join()
}
"""


def editor_noise(tmp, way):
    """One thread prints without end. The editor is heard all the same, and each thread has its own."""
    program = tmp / "noise.sq"
    program.write_text(NOISE)
    e = Editor(way, cwd=tmp)
    try:
        e.begin(program)
        # Only with its first line is the other thread there: the system may start it late, and until then nothing prints and nobody is thread 2.
        e.event("output")
        for _ in range(5):
            e.ask("threads")
            e.ask("pause", threadId=1)
            e.event("stopped")
            e.ask("continue", threadId=1)
        e.ask("setBreakpoints", source={"path": str(program)}, breakpoints=[{"line": 7}])
        assert e.event("stopped")["threadId"] == 1
        e.ask("setBreakpoints", source={"path": str(program)}, breakpoints=[])
        e.ask("stepOut", threadId=1)
        assert e.event("stopped")["threadId"] == 1
        assert "(it gave)" in e.names(e.frame()) and "(it gave)" not in e.names(e.frame(thread=2))
    finally: e.end()


def editor_counts(tmp, way):
    """Lines and columns from 0, columns in UTF-16, lists by parts, and the last half of a character."""
    program = tmp / "counts.sq"
    program.write_text("""import "std/io"

struct Three { a: i64, b: i64, c: i64 }

fn show_it(n: i64) !alloc !io {
    print(n)
}

fn main() !alloc !io {
    let many = Vec.filled(1500, 7)
    let one = Three { a: 1, b: 2, c: 3 }
    if "𝄞é" != "" { show_it(many.len() + one.c) }
    let _ = io.write_bytes([65, 0xc3])
}
""")
    e = Editor(way, cwd=tmp)
    try:
        e.ask("initialize", linesStartAt1=False, columnsStartAt1=False)
        e.ask("launch", program=str(program))
        e.event("initialized")
        assert e.ask("setBreakpoints", source={"path": str(program)}, breakpoints=[{"line": 5}])["breakpoints"][0]["line"] == 5
        e.ask("configurationDone")
        e.event("stopped")
        f = e.frame(n=1)
        assert (f["line"], f["column"]) == (11, 21), f
        names = e.names(f)
        def part(name, **how): return [(v["name"], v["value"]) for v in e.ask("variables", variablesReference=names[name]["variablesReference"], **how)["variables"]]
        assert part("one") == [("a", "1"), ("b", "2"), ("c", "3")]
        assert part("one", start=1, count=1) == [("b", "2")]
        assert part("one", filter="indexed") == [] and part("many", filter="named") == []
        assert part("many", start=1498, count=100, filter="indexed") == [("[1498]", "7"), ("[1499]", "7")]
        assert len(part("many")) == 1001 and part("many")[-1] == ("…", "500 more")
        e.ask("continue", threadId=1)
        e.event("exited")
        assert e.said == "1503\nA\ufffd", ascii(e.said)
    finally: e.end()


def editor_nonsense(tmp, way):
    """What is no message ends it, and not by a trap of ours."""
    for text in (b"Content-Length: 9223372036854775800\r\n\r\n{}", b"GET / HTTP/1.1\r\n" + b"x" * 9000):
        p = subprocess.run([SQUIDC, "debug", "--dap"], input=text, capture_output=True, timeout=LONG, env=env(way))
        assert (p.returncode, p.stdout, p.stderr) == (0, b"", b""), p


def editor_at_once(tmp, way):
    """Whoever has told of a stop is held from then on: its values are shown by their own `show`, however soon one asks."""
    (tmp / "own.sq").write_text("""import "std/task"

struct Hot { of: i64 }

fn Hot.show(self) !alloc -> str { "${self.of} °C" }

fn busy(on: task.Mutex(bool)) !thread -> i64 {
    let n = 0
    while n % 1000 != 0 || on.get() { n += 1 }
    n
}

fn main() !alloc !io !thread {
    let on = task.Mutex.new(true)
    // They all want to stop at the same moment.
    let others: Vec(task.Task(i64)) = []
    for _ in 0..12 { others.push(task.spawn(|| busy(on))) }
    let sum = 0
    for i in 0..300 {
        let h = Hot { of: i }
        sum += h.of
    }
    on.set(false)
    for t in others { let _ = t.join() }
    print(sum)
}
""")
    e = Editor(way, cwd=tmp)
    try:
        e.begin(tmp / "own.sq", [{"line": 21}])
        for i in range(300):
            e.event("stopped")
            got = e.ask("evaluate", expression="h", frameId=0)["result"]
            assert got == f"{i} °C", got
            e.ask("continue", threadId=1)
        e.event("exited")
    finally: e.end()


def editor_flood(tmp, way):
    """More than any pipe holds, and all of it is there before the program stops."""
    program = tmp / "flood.sq"
    program.write_text('import "std/io"\n\nfn main() !alloc !io {\n    let line = "é".repeat(5000)\n    for i in 0..300 { print(line) }\n    let _ = io.write_bytes("no end".bytes())\n    print("done")\n}\n')
    e = Editor(way, cwd=tmp)
    try:
        e.begin(program, [{"line": 7}])
        e.event("stopped")
        assert e.said == ("é" * 5000 + "\n") * 300 + "no end", (len(e.said), e.said.count("\ufffd"))
        e.ask("disconnect")
        assert e.p.wait(LONG) == 0
    finally: e.end()


def editor_entry(tmp, way):
    """Held at the first statement, with arguments, from a folder of its own."""
    program = tmp / "entry.sq"
    program.write_text('import "std/env"\n\nfn main() !alloc !env !io {\n    let all = env.args()\n    print(all)\n}\n')
    e = Editor(way, cwd="/")
    try:
        e.begin(program, stopOnEntry=True, args=["ä b", "2"])
        assert e.event("stopped")["reason"] == "entry" and e.frame()["line"] == 4
        e.ask("next", threadId=1)
        assert e.event("stopped")["reason"] == "step"
        assert '"ä b", "2"]' in e.names(e.frame())["all"]["value"]
        e.ask("continue", threadId=1)
        assert e.event("exited")["exitCode"] == 0
    finally: e.end()


def editor_mistake(tmp, way):
    program = tmp / "wrong.sq"
    program.write_text("fn main() { nothing() }\n")
    e = Editor(way, cwd=tmp)
    try:
        e.ask("initialize")
        e.ask("launch", program=str(program), ok=False)
        assert "nothing" in e.said and "wrong.sq:1" in e.said, e.said
        e.event("terminated")
    finally: e.end()


# ---- the program does not notice

def unnoticed(path, way):
    """Without a breakpoint it prints what it prints without us, and ends the same way."""
    plain = subprocess.run([SQUIDC, "run", str(path)], capture_output=True, stdin=subprocess.DEVNULL, timeout=LONG, env=dict(env(way), SQUID_NATIVE=""), cwd=HERE.parent)
    p = subprocess.run([SQUIDC, "debug", str(path)], input=b"run\n" + (b"continue\n" if plain.returncode == 134 else b""), capture_output=True, timeout=LONG, env=env(way), cwd=HERE.parent)
    out = p.stdout.decode(errors="replace")
    want = plain.stdout.decode(errors="replace")
    end = {0: "The program has ended.\n", 134: "The program has ended: a trap or a panic.\n"}.get(plain.returncode, f"The program has ended with code {plain.returncode}.\n")
    if plain.returncode == 134:
        # The callers can differ: without the stops more of them are left out.
        told = lambda s: [l for l in s.decode(errors="replace").splitlines() if not l.startswith("  ")]
        good = out.split("(squid) run\n", 1)[-1].startswith(want) and "(squid) continue\n" + end in out and told(p.stderr) == told(plain.stderr) != []
    else: good = out.endswith(f"(squid) run\n{want}{end}(squid) \n") and p.stderr == plain.stderr
    good = good and p.returncode == 0
    return None if good else f"with the debugger:\n{out[-600:]}{p.stderr.decode()[-300:]}\nwithout:\n{want[-600:]}{plain.stderr.decode()[-300:]}exit {plain.returncode}"


def walked(path, way):
    """Every name that is said to be there at a statement is there."""
    out, code = piped(path.relative_to(HERE.parent), ["step", "locals", "where"] * 120 + ["continue", "continue", "quit"], way, HERE.parent)
    bad = [l[:200] for l in out.splitlines() if "<not readable>" in l or "cannot be started" in l]
    # What `main` binds in one line it has in the next.
    stops = re.findall(r"^(\S.*) at \S+:\d+\n>  *\d+ \| (.*)\n\(squid\) locals\n((?:(?!\(squid\)).*\n)*)", out, re.M)
    for (f, line, _), (g, then, names) in zip(stops, stops[1:]):
        if f == g == "main" and (m := re.match(r"    let (\w+)(:.*)? = ", line)) and re.match(r"    \w", then) and not re.search(rf"^{m[1]} = ", names, re.M):
            bad.append(f"no `{m[1]}` after `{line}`")
    return None if code == 0 and stops and not bad and "The program has ended" in out else f"exit {code}, {bad[:3]}\n{out[-300:]}"


def untouched(tmp, way):
    """A program that nobody debugs has nothing of it: neither in the C, nor in what is made of it."""
    c = tmp / "plain.c"
    subprocess.run([SQUIDC, "build", "--emit-c", "-o", str(c), str(HERE / "debug/trap.sq")], check=True, env=env(way), capture_output=True)
    text = c.read_text()
    text = text[text.index("\n// types\n"):]
    assert not re.search(r"sqx?_debug|SqFrame|\bfv\[", text)
    seen = subprocess.run([os.environ.get("SQUID_CC", "cc"), "-E", "-P", str(c)], capture_output=True, text=True, check=True).stdout
    assert "sq_debug_trap" not in seen and "sqx_debug" not in seen


def main():
    if "--write" in sys.argv: return write()
    only = [a for a in sys.argv[1:] if not a.startswith("-")]
    jobs = []
    for way in WAYS:
        jobs.append((f"book, {way}", lambda way=way: book(way)))
        for p in sorted((HERE / "debug").glob("*.sq")): jobs.append((f"session {p.stem}, {way}", lambda p=p, way=way: session(p, way)))
        for f in (terminal, deep_condition, keys, ended_by_others, pause_and_condition, folder_std, left_alone, threads, a_thread_ends, dropping, editor, editor_input, editor_busy, editor_noise, editor_counts, editor_nonsense, editor_at_once, editor_flood, editor_entry, editor_mistake, untouched):
            def one(f=f, way=way):
                with tempfile.TemporaryDirectory() as tmp:
                    try: return f(pathlib.Path(tmp).resolve(), way)
                    except Exception: return traceback.format_exc()
            jobs.append((f"{f.__name__}, {way}", one))
        # Our own machine code calls no C but the runtime's; the compiler takes the way over C for that by itself.
        for p in sorted((HERE / "run").glob("*.sq")):
            if way == "machine code" and p.stem.startswith("to_c"): continue
            jobs.append((f"unnoticed {p.stem}, {way}", lambda p=p, way=way: unnoticed(p, way)))
            jobs.append((f"walked {p.stem}, {way}", lambda p=p, way=way: walked(p, way)))
    jobs = [j for j in jobs if not only or any(o in j[0] for o in only)]
    bad = 0
    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as ex:
        for (name, _), why in zip(jobs, ex.map(lambda j: j[1](), jobs)):
            if why:
                bad += 1
                print(f"FAIL {name}\n{why}")
    print(f"{len(jobs) - bad} of {len(jobs)} passed")
    sys.exit(bad > 0 or not jobs)


main()
