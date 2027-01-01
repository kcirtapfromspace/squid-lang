#!/usr/bin/env python3
"""Tests WebAssembly builds (`--target wasm` and `--target web`).

Skipped with a message when no WebAssembly C compiler or runtime is available.
"""
import concurrent.futures as cf, difflib, json, os, pathlib, shutil, subprocess, sys, tempfile, threading

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
ENV = dict(os.environ, SQUID_CACHE=os.environ.get("SQUID_CACHE", str(pathlib.Path(tempfile.gettempdir()) / "squid-wasm-cache")))


def has_toolchain():
    return bool(os.environ.get("SQUID_WASM_CC") or shutil.which("zig") or os.environ.get("WASI_SDK_PATH"))


def has_engine():
    return bool(os.environ.get("SQUID_WASM") or shutil.which("wasmtime") or shutil.which("node"))


def run(cmd, *, cwd=ROOT, env=None, stdin=None, timeout=180):
    p = subprocess.run(cmd, capture_output=True, text=True, input=stdin, cwd=cwd, env=env or ENV, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def test_run_suite():
    bad = []
    # There are no threads and no zlib for pictures and no locks, and a size in C has 32 bits.
    files = [p for p in sorted((HERE / "run").glob("*.sq")) if "task.spawn(" not in p.read_text() and p.stem not in ("to_c", "to_c_structs", "to_c_sockets", "other_readers", "fold_release", "sqlite_turns", "closure_open", "let_open")]

    def one(path):
        # Native callers do not appear on WebAssembly.
        want = "".join(line for line in path.with_suffix(".out").read_text().splitlines(True)
                       if not line.startswith("  from "))
        code, out, err = run([SQUIDC, "run", "--target", "wasm", "--sanitize", str(path.relative_to(ROOT))])
        got = out + err + (f"exit {code}\n" if code else "")
        if got != want:
            return path.name, "".join(difflib.unified_diff(want.splitlines(True), got.splitlines(True), "wanted", "got"))
        return path.name, None

    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as ex:
        for name, diff in ex.map(one, files):
            if diff:
                bad.append(f"run/{name}:\n{diff}")
    return len(files), bad


def test_std_suite(tmp):
    bad = []
    full = ["_search", "bytes", "cli", "csv", "env", "hash", "html", "io", "json", "math", "path", "proto", "rand", "decimal", "diff", "jwt", "lru", "markdown", "semver", "cbor", "msgpack", "yaml", "xml", "toml", "url"]
    filtered = [
        ("glob", ["paths and Unicode", "bounded alternatives", "arbitrary patterns"]),
        ("cron", ["steps, lists", "bad schedules", "arbitrary schedule"]),
        ("log", ["UTC timestamp"]),
        ("time", ["calendar", "floor limit", "formats without padding", "clocks and dates", "now in UTC"]),
        ("fs", ["files, mixed reads and errors", "copying a directory", "appending and raw bytes"]),
    ]

    # From outside the library, as `std/task` beside it has tests that need threads.
    # Import the real module so its internal imports and compiler optimizations apply.
    source = pathlib.Path("compiler/lib/std/regex.sq").read_text()
    (tmp / "regex.sq").write_text('''
import "std/regex"
import "std/task"
fn compile(p: str) !alloc -> Result(regex.Regex) { regex.compile(p) }
fn escape(s: str) !alloc -> str { regex.escape(s) }
''' + source[source.index('\ntest "'):])

    def one_full(m):
        code, out, err = run([SQUIDC, "test", "--target", "wasm", "--sanitize", str(tmp / "regex.sq") if m == "regex" else f"compiler/lib/std/{m}.sq"])
        return f"std/{m}", code, out + err

    def one_filtered(item):
        m, filters = item
        for flt in filters:
            code, out, err = run([SQUIDC, "test", "--target", "wasm", "--sanitize", "--filter", flt, f"compiler/lib/std/{m}.sq"])
            if code != 0 or "0 passed" in out:
                return f"std/{m} ({flt})", 1, out + err
        return f"std/{m}", 0, ""

    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as ex:
        for label, code, text in list(ex.map(one_full, full + ["regex"])) + list(ex.map(one_filtered, filtered)):
            if code != 0:
                bad.append(f"{label} failed (exit {code}):\n{text[-1200:]}")

    # Single-threaded std/task (Mutex, Channel, Event, cores, inline map) and time.Zone.load error.
    extra = tmp / "task_and_zone.sq"
    extra.write_text(
        '''import "std/task"
import "std/time"

fn main() !alloc !thread !fs !time !io !panic -> Result(unit) {
    assert_eq(task.cores(), 1)
    let m = task.Mutex.new(10)
    m.with(|mut x| x += 5)
    assert_eq(m.get(), 15)
    m.set(42)
    assert_eq(m.get(), 42)

    let ch: task.Channel(str) = task.Channel.new(3)
    assert(ch.send("a"))
    assert(ch.send("b"))
    assert_eq(ch.receive(), .some("a"))
    ch.close()
    assert(!ch.send("c"))
    assert_eq(ch.receive(), .some("b"))
    assert_eq(ch.receive(), .none)
    assert_eq(ch.receive_within(0.01), .none)

    let ev = task.Event.new()
    assert(!ev.is_set())
    assert(!ev.wait(0.01))
    ev.set()
    assert(ev.is_set())
    assert(ev.wait(1.0))

    let doubled = task.map([1, 2, 3, 4], |x| x * 2)
    assert_eq(doubled, [2, 4, 6, 8])

    // Zone.load needs zoneinfo files, so it fails with an ordinary error.
    assert(time.Zone.load("America/Denver").is_err())
    print("task_and_zone ok")
    .ok
}
'''
    )
    code, out, err = run([SQUIDC, "run", "--target", "wasm", "--sanitize", str(extra)])
    if code != 0 or out != "task_and_zone ok\n":
        bad.append(f"task_and_zone (exit {code}):\n{out}{err}")

    return len(full) + len(filtered) + 1, bad


def test_wasi_cli(tmp):
    bad = []
    prog = tmp / "wasi_cli.sq"
    prog.write_text(
        '''import "std/env"
import "std/fs"
import "std/io"
import "std/rand"
import "std/time"

fn main() !io !env !fs !time !rand !alloc -> Result(i64) {
    let line = io.read_line() ?? ""
    let args = env.args()
    let val = env.get("SQUID_TEST_ENV") ?? "missing"
    fs.write_text("wasi_tmp.txt", "data:${line}")?
    let back = fs.read_text("wasi_tmp.txt")?
    fs.remove("wasi_tmp.txt")?
    let r = rand.bytes(16)
    let now = time.now()
    print("line=${line} args=${args} env=${val} file=${back} rlen=${r.len()} t=${now > 1700000000.0}")
    .ok(7)
}
'''
    )
    # What grows beyond half of the memory there is: there is no room for the old block beside the new one. Not with `--sanitize`, which grows in another way.
    grow = tmp / "grow.sq"
    grow.write_text("""fn main() !alloc !io {
    let s = "a".repeat(8388584)
    s += "b"
    print("${s.len()} ${s.ends_with("ab")}")
}
""")
    got = run([SQUIDC, "run", "--target", "wasm", str(grow)], env=dict(ENV, SQUID_CFLAGS="-Wl,--max-memory=33554432"))
    if got != (0, "8388585 true\n", ""):
        bad.append(f"growing in little memory: {got}")

    wasm = tmp / "wasi_cli.wasm"
    code, out, err = run([SQUIDC, "build", "--target", "wasm", "-o", str(wasm), str(prog)])
    if code != 0:
        return [f"build wasi_cli failed: {out}{err}"]

    env = dict(ENV, SQUID_TEST_ENV="hello_env")
    want = 'line=from_stdin args=["--flag", "x"] env=hello_env file=data:from_stdin rlen=16 t=true\n'
    # Run via squidc run --target wasm
    code, out, err = run([SQUIDC, "run", "--target", "wasm", str(prog), "--", "--flag", "x"], cwd=tmp, env=env, stdin="from_stdin\n")
    if code != 7 or out != want:
        bad.append(f"squidc run wasi_cli: exit {code}, out={out!r}, err={err!r}")

    # Run built .wasm directly in wasmtime if available
    if shutil.which("wasmtime"):
        code, out, err = run(["wasmtime", "run", "-S", "inherit-env", "--dir=.", str(wasm), "--flag", "x"], cwd=tmp, env=env, stdin="from_stdin\n")
        if code != 7 or out != want:
            bad.append(f"wasmtime wasi_cli: exit {code}, out={out!r}, err={err!r}")

    # Trap message with file:line and exit 134
    trap = tmp / "trap.sq"
    trap.write_text("fn main() !io !alloc {\n    let xs = [1]\n    print(xs[xs.len()])\n}\n")
    code, out, err = run([SQUIDC, "run", "--target", "wasm", str(trap)])
    if code != 134 or "trap.sq:3:11: trap: index 1 is out of range; the length is 1" not in err:
        bad.append(f"wasm trap: exit {code}, err={err!r}")

    # Stack overflow trap
    rec = tmp / "deep.sq"
    rec.write_text('fn f(n: i64) !alloc -> i64 {\n    let s = "${n}"\n    f(n + 1) + s.len()\n}\nfn main() !io !alloc { print(f(0)) }\n')
    code, out, err = run([SQUIDC, "run", "--target", "wasm", str(rec)])
    if code != 134 or ("stack" not in err.lower() and "out of bounds" not in err.lower()):
        bad.append(f"wasm stack overflow: exit {code}, err={err!r}")

    # As deep as a native program, and a size that does not fit in 32 bits
    f = tmp / "sizes.sq"
    f.write_text('''import "std/task"

enum Tree { leaf, node(Tree) }
struct Some { a: str = "a", b: str = "b", c: str = "c", d: str = "d" }
struct Big { a: Some, b: Some, c: Some, d: Some }

fn main() !io !alloc !thread {
    let t = Tree.leaf
    for _ in 0..20000 { t = .node(t) }
    print("${t}".len())
    let c: task.Channel(Big) = task.Channel.new(16777216)
    let _ = c.send(Big { a: Some {}, b: Some {}, c: Some {}, d: Some {} })
}
''')
    code, out, err = run([SQUIDC, "run", "--target", "wasm", str(f)])
    if code != 134 or out != "140005\n" or "out of memory" not in err:
        bad.append(f"wasm sizes: exit {code}, out={out!r}, err={err!r}")

    # Node 22 died of SIGSEGV as soon as its garbage collector started inside a call of WASI, and Node 20 when
    # the program had ended. A collection becomes due as the memory grows (42 MB were enough, 25 MB were not),
    # and can start in any call that follows. Here 20,000 writes follow and nothing else: what goes to
    # standard error is written at once.
    f = tmp / "grown.sq"
    f.write_text('''fn main() !io !alloc {
    let big = "x".repeat(80000000)
    for i in 0..20000 { eprint("${i} ${big.len()}") }
    print("done")
}
''')
    code, out, err = run([SQUIDC, "run", "--target", "wasm", str(f)])
    if (code, out, err.count("\n")) != (0, "done\n", 20000):
        bad.append(f"wasm writes after the memory grew: exit {code}, out={out!r}, {err.count(chr(10))} lines of 20000 on standard error, the last: {err[-200:]!r}")

    # A trap in a channel names the line of the program
    f = tmp / "channel.sq"
    f.write_text('''import "std/env"
import "std/task"

fn main() !io !env !alloc !thread !panic {
    assert(true)
    let c: task.Channel(i64) = task.Channel.new(1)
    if env.args().is_empty() {
        let _ = c.send(1)
        let _ = c.send(2)
    }
    print(c.receive_within((-1.0).sqrt()))
    print(c.receive())
}
''')
    for args, line in ([], "9:17"), (["wait"], "12:11"):
        code, out, err = run([SQUIDC, "run", "--target", "wasm", str(f), "--", *args], timeout=20)
        if code != 134 or f"channel.sq:{line}: trap: cannot " not in err or out != (".none\n" if args else ""):
            bad.append(f"wasm channel: exit {code}, out={out!r}, err={err!r}")

    # Tests go on after one that traps
    f = tmp / "after.sq"
    f.write_text('test "a" { assert_eq(1, 2) }\ntest "b" { let xs: Vec(i64) = []\n    assert_eq(xs[3], 1) }\ntest "c" { assert(true) }\n')
    code, out, err = run([SQUIDC, "test", "--target", "wasm", str(f)])
    shown = f.relative_to(ROOT) if ROOT in f.parents else f
    if code != 1 or "FAIL a" not in out or "| " + str(shown) + ":3:15: trap: index 3" not in out or "ok   c" not in out or "1 passed, 2 failed" not in out:
        bad.append(f"wasm tests after a trap: exit {code}, out={out!r}, err={err!r}")

    # A folder
    f = tmp / "folder.sq"
    f.write_text('''import "std/fs"

fn main() !io !fs !alloc -> Result(unit) {
    fs.make_dir("dir_w")?
    print(fs.read_text("dir_w").map_err(|e| e.kind))
    fs.write_text("dir_w/x", "x")?
    print(fs.remove("dir_w").map_err(|e| e.kind))
    fs.remove("dir_w/x")?
    print(fs.remove("dir_w").map_err(|e| e.kind))
    .ok
}
''')
    code, out, err = run([SQUIDC, "run", "--target", "wasm", str(f)], cwd=tmp)
    if (code, out) != (0, ".err(.is_directory)\n.err(.not_empty)\n.ok\n"):
        bad.append(f"wasm folders: exit {code}, out={out!r}, err={err!r}")

    # What a Mac refuses is refused, whatever it is
    if sys.platform == "darwin":
        f = tmp / "locked.sq"
        f.write_text('import "std/fs"\n\nfn main() !io !fs !alloc { print(fs.remove("locked").map_err(|e| e.kind)) }\n')
        (tmp / "locked").write_text("x")
        subprocess.run(["chflags", "uchg", str(tmp / "locked")], check=True)
        try:
            code, out, err = run([SQUIDC, "run", "--target", "wasm", str(f)], cwd=tmp)
            if (code, out) != (0, ".err(.denied)\n"):
                bad.append(f"wasm locked file: exit {code}, out={out!r}, err={err!r}")
        finally:
            subprocess.run(["chflags", "nouchg", str(tmp / "locked")], check=True)

    return bad


def test_wasmtime_messages(tmp):
    """Its last words are left out after a trap. What a program says goes through at once, even if it sounds like that."""
    bad = []
    fake = tmp / "fake"
    fake.mkdir()
    says = "Error: failed to run main module"
    (fake / "wasmtime").write_text(f'''#!{sys.executable}
import os, sys, time
bin = next(a for a in sys.argv if a.endswith(".wasm") or "/program" in a)
def say(x): os.write(2, x.encode())
say("{says} of the pump\\ncall stack exhausted\\n")
sys.stdin.readline()
say("{says} `" + bin + "`" + "x" * 70000 + "\\n")
sys.stdin.readline()
say("{says} `" + bin + "`\\n\\nCaused by:\\n    2: wasm trap: wasm `unreachable` instruction executed\\n")
sys.exit(134)
''')
    deep = tmp / "deep"
    deep.mkdir()
    # Some versions list every call.
    (deep / "wasmtime").write_text(f'''#!{sys.executable}
import os, sys
bin = next(a for a in sys.argv if a.endswith(".wasm") or "/program" in a)
text = "before\\n{says} `" + bin + "`\\n\\nCaused by:\\n    0: failed to invoke command default\\n    1: error while executing at wasm backtrace:\\n"
text += "".join(f"     {{i}}:   0x9222 - <unknown>!<wasm function 86>\\n" for i in range(60000)) + "    2: wasm trap: call stack exhausted\\n"
while text: text = text[os.write(2, text.encode()):]
sys.exit(134)
''')
    (deep / "wasmtime").chmod(0o755)
    (fake / "wasmtime").chmod(0o755)
    hello = tmp / "says.sq"
    hello.write_text("fn main() {}\n")
    env = dict(ENV, PATH=f"{fake}:{ENV['PATH']}", SQUID_WASM="")
    with subprocess.Popen([SQUIDC, "run", "--target", "wasm", str(hello)], env=env, stdin=subprocess.PIPE, stderr=subprocess.PIPE) as p:
        # Each part has to be here before the next one is asked for.
        killer = threading.Timer(60, p.kill)
        killer.start()
        first = p.stderr.readline() + p.stderr.readline()
        p.stdin.write(b"\n")
        p.stdin.flush()
        second = p.stderr.readline()
        p.stdin.write(b"\n")
        p.stdin.flush()
        rest = p.stderr.read()
        killer.cancel()
        if (first, len(second) > 70000, rest, p.wait()) != (f"{says} of the pump\ncall stack exhausted\n".encode(), True, b"", 134):
            bad.append(f"wasmtime messages: {first}, {second[:200]}, {rest}, {p.returncode}")
    code, out, err = run([SQUIDC, "run", "--target", "wasm", str(hello)], env=dict(env, PATH=f"{deep}:{ENV['PATH']}"))
    if (code, err) != (134, "before\ntrap: stack overflow, most likely a function that calls itself without end\n"):
        bad.append(f"long backtrace: exit {code}, {err[:300]}")
    return bad


def test_errors_and_warnings(tmp):
    bad = []
    for mod in ["http", "net", "sqlite", "gzip", "proc", "postgres", "ws", "png", "zip", "mcp", "redis"]:
        f = tmp / f"bad_{mod}.sq"
        f.write_text(f'import "std/{mod}"\n\nfn main() {{}}\n')
        for tgt in ["wasm", "web"]:
            code, out, err = run([SQUIDC, "check", "--target", tgt, "--json", str(f)])
            diags = [json.loads(l) for l in out.splitlines() if l.strip()]
            codes = [(d["span"]["line"], d["code"], d["message"]) for d in diags]
            if code != 1 or not any(c == "TGT_UNSUPPORTED" and f"std/{mod}" in m and ln == 1 for ln, c, m in codes):
                bad.append(f"bad_{mod} ({tgt}): exit {code}, diags={codes}, err={err}")

    # The reason is named when a module of the library stands behind another.
    f = tmp / "behind.sq"
    f.write_text('import "std/png"\n\nfn main() {}\n')
    code, out, err = run([SQUIDC, "check", "--target", "web", str(f)])
    if code != 1 or "std/png does not work in WebAssembly, as it needs std/gzip" not in out + err:
        bad.append(f"behind: exit {code}, {out}{err}")

    # The screens of a terminal program are only text, and work without a terminal. Reading keys says that there is none.
    f = tmp / "screen.sq"
    f.write_text("""import "std/term"
import "std/tui"

fn main() !io !alloc !time -> Result(unit) {
    let s = tui.screen(12, 2)?
    s.list(s.area(), ["one", "two"], 0, 1)
    print(s.diff(true).replace(str.from_code(27), "^"))
    print(term.table([["a", "b"], ["long", "c"]])?)
    print(term.raw(|| 1).is_err())
    print(tui.run(0, |_, mut _| {}, |mut _, _| false).is_err())
    .ok
}
""")
    for tgt in ["wasm"]:
        code, out, err = run([SQUIDC, "run", "--target", tgt, str(f)])
        if code != 0 or "^[1;1H  one" not in out or "> two" not in out or "long  c" not in out or out.count("true") != 2:
            bad.append(f"screen ({tgt}): exit {code}, {out!r}{err}")

    # A library of the system
    f = tmp / "bad_lib.sq"
    f.write_text('extern fn cos(x: f64) !ffi -> f64 from "m"\nextern fn foo(x: i64) !ffi -> i64 from "foo"\n\nfn main() {}\n')
    for tgt, want in [("wasm", ["TGT_UNSUPPORTED"]), ("web", ["TGT_UNSUPPORTED"]), ("native", [])]:
        args = [] if tgt == "native" else ["--target", tgt]
        code, out, err = run([SQUIDC, "check", *args, "--json", str(f)])
        got = [d["code"] for l in out.splitlines() for d in [json.loads(l)] if d["severity"] == "error" and d["span"]["line"] == 2]
        if got != want:
            bad.append(f"bad_lib ({tgt}): exit {code}, {got}, {out}{err}")

    # A group requires threads even if it never calls spawn.
    for name, expr in [("spawn", "task.spawn(|| 1)"), ("group", "task.group(|mut _| 1)"),
                       ("group_within", "task.group_within(1.0, |mut _| 1)")]:
        f = tmp / f"bad_{name}.sq"
        f.write_text('import "std/task"\n\nfn main() !alloc !thread {\n    let _ = ' + expr + '\n}\n')
        for tgt in ["wasm", "web"]:
            code, out, err = run([SQUIDC, "check", "--target", tgt, "--json", str(f)])
            diags = [json.loads(l) for l in out.splitlines() if l.strip()]
            if code != 1 or not any(d["code"] == "TGT_NO_THREADS" and d["span"]["line"] == 4 for d in diags):
                bad.append(f"bad_{name} ({tgt}): exit {code}, diags={diags}, err={err}")

    # Unexportable pub fn warnings on --target web
    warn_f = tmp / "warn_web.sq"
    warn_f.write_text(
        '''pub struct Box { x: i64 }

pub fn good(a: i64) -> i64 { a + 1 }
pub fn bad_generic<T>(x: T) -> T { x }
pub fn bad_mut(mut a: i64) { a += 1 }
pub fn bad_param(b: Box) -> i64 { b.x }
pub fn bad_ret(x: i64) -> Box { Box { x } }
pub extern fn cos(x: f64) !ffi -> f64 from "m"
'''
    )
    code, out, err = run([SQUIDC, "check", "--target", "web", "--json", str(warn_f)])
    diags = [json.loads(l) for l in out.splitlines() if l.strip()]
    warn_lines = sorted(d["span"]["line"] for d in diags if d["severity"] == "warning" and d["code"] == "TGT_EXPORT")
    if code != 0 or warn_lines != [4, 5, 6, 7, 8]:
        bad.append(f"warn_web: exit {code}, warn_lines={warn_lines}, diags={diags}")
    code, out, err = run([SQUIDC, "build", "--target", "web", "-o", str(tmp / "warn_web.wasm"), str(warn_f)])
    if code != 0:
        bad.append(f"warn_web build: exit {code}, {err}")
    bad += test_wasmtime_messages(tmp)

    # Missing compiler message
    no_cc_env = dict(ENV, PATH="/usr/bin:/bin", SQUID_WASM_CC="", WASI_SDK_PATH="")
    hello = tmp / "hello.sq"
    hello.write_text('fn main() !io { print("hi") }\n')
    code, out, err = run([SQUIDC, "build", "--target", "wasm", "-o", str(tmp / "nope.wasm"), str(hello)], env=no_cc_env)
    if code != 2 or "wasi-sdk" not in err.lower() or "zig" not in err.lower():
        bad.append(f"missing compiler message: exit {code}, err={err!r}")

    return bad


def test_web_from_node(tmp):
    if not shutil.which("node"):
        return []
    bad = []
    site = tmp / "site"
    site.mkdir()

    # 1. Library without main: all types, emoji, large strings, bytes, Option, Result, traps, 100k calls, two instances
    lib = tmp / "web_lib.sq"
    lib.write_text(
        '''import "std/fs"
import "std/io"
import "std/rand"
import "std/task"
import "std/time"

pub struct Pair { a: i64, b: i64 }
pub fn skipped(p: Pair) -> i64 { p.a + p.b }

pub fn greet(name: str) !io !alloc -> str {
    print("hello ${name}")
    eprint("err ${name}")
    "hi, ${name}!"
}

pub fn ints(a: i64, b: u64, c: i32, d: u32, e: i8, f: u8) -> i64 {
    a + b.wrap_i64() + c.to_i64() + d.to_i64() + e.to_i64() + f.to_i64()
}

pub fn say_and_trap() !io !panic {
    print("before")
    panic("the reason")
}
/// The first half of a letter.
pub fn half() !io !alloc { let _ = io.write_bytes([195]) }

pub fn echo_u32(x: u32) -> u32 { x }
pub fn echo_u64(x: u64) -> u64 { x }
pub fn add_f64(a: f64, b: f64) -> f64 { a + b }
pub fn invert(b: bool) -> bool { !b }
pub fn rev_bytes(xs: Vec(u8)) !alloc -> Vec(u8) {
    let out = xs
    out.reverse()
    out
}
pub fn maybe(n: i64) !alloc -> Option(str) {
    if n > 0 { .some("n=${n}") } else { .none }
}
pub fn maybe_u32(n: i64) -> Option(u32) {
    if n > 0 { .some(4294967295) } else { .none }
}
pub fn check_pos(n: i64) !alloc -> Result(str) {
    if n >= 0 { .ok("ok:${n}") } else { .err(error("negative: ${n}")) }
}
pub fn read_missing() !fs !alloc -> Result(str) {
    .ok(fs.read_text("nope.txt")?)
}
pub fn zone_missing() !fs !alloc -> Result(str) {
    let z = time.Zone.load("America/Denver")?
    .ok(z.at(0).show())
}
pub fn time_and_rand() !time !rand !alloc -> bool {
    time.now() > 1700000000.0 && rand.bytes(32).len() == 32
}
pub fn nap(seconds: f64) !time { time.sleep(seconds) }
pub fn do_trap(i: i64) !alloc -> i64 {
    let xs = [10, 20]
    xs[i]
}
pub fn do_overflow(n: i64) !alloc -> i64 {
    let s = "${n}"
    do_overflow(n + 1) + s.len()
}
pub fn bump(s: str) !alloc !thread -> i64 {
    let m = task.Mutex.new(s.len())
    m.with(|mut v| v += 1)
    m.get()
}
'''
    )
    code, out, err = run([SQUIDC, "build", "--target", "web", "-o", str(site / "app.wasm"), str(lib)])
    if code != 0:
        return [f"build --target web failed: {out}{err}"]
    if "TGT_EXPORT" not in err:
        bad.append(f"expected TGT_EXPORT warning for skipped(), got stderr={err!r}")
    for ext in (".wasm", ".js", ".d.ts"):
        if not (site / f"app{ext}").exists():
            bad.append(f"missing site/app{ext}")
    dts = (site / "app.d.ts").read_text()
    for needle in ["greet(name: string): string;", "ints(a: bigint | number, b: bigint | number", 'rev_bytes(xs: Uint8Array): ReturnType<Uint8Array["slice"]>;', "maybe(n: bigint | number): string | null;", "check_pos(n: bigint | number): string;"]:
        if needle not in dts:
            bad.append(f"app.d.ts missing {needle!r}:\n{dts}")

    # 2. Module with main
    with_main = tmp / "web_main.sq"
    with_main.write_text(
        '''import "std/env"
pub fn ping() -> str { "pong" }
fn main() !io !env !alloc -> i64 {
    print("args=${env.args()}")
    3
}
'''
    )
    code, out, err = run([SQUIDC, "build", "--target", "web", "-o", str(site / "cli.wasm"), str(with_main)])
    if code != 0:
        return [f"build --target web (with main) failed: {out}{err}"]
    if "main(args?: string[]): number;" not in (site / "cli.d.ts").read_text():
        bad.append(f"cli.d.ts missing main signature:\n{(site / 'cli.d.ts').read_text()}")

    # 3. Build examples/web
    code, out, err = run([SQUIDC, "build", "--target", "web", "-o", str(site / "md.wasm"), str(ROOT / "examples/web")])
    if code != 0:
        return [f"build --target web examples/web failed: {out}{err}"]

    # Drive everything from Node
    driver = site / "driver.mjs"
    driver.write_text(
        '''import assert from "node:assert/strict";
import loadApp from "./app.js";
import loadCli from "./cli.js";
import loadMd from "./md.js";

// Two independent instances side by side (capture WebAssembly.Memory to verify zero growth)
const memories = [];
const origInstantiate = WebAssembly.instantiate;
WebAssembly.instantiate = async (...args) => {
  const res = await origInstantiate(...args);
  memories.push(res.instance.exports.memory);
  return res;
};
const outA = [];
const outB = [];
const a = await loadApp({ print: s => outA.push(s) });
const b = await loadApp({ print: s => outB.push(s) });
const memB = memories[1];

// Strings with emoji + print/eprint routing
assert.equal(a.greet("Ann 🦑🎉👨‍👩‍👧‍👦"), "hi, Ann 🦑🎉👨‍👩‍👧‍👦!");
assert.equal(outA.join(""), "hello Ann 🦑🎉👨‍👩‍👧‍👦\\nerr Ann 🦑🎉👨‍👩‍👧‍👦\\n");
assert.equal(outB.join(""), "");

// Primitive types including BigInt and unsigned 32/64 high bits
assert.equal(a.ints(10n, 20n, -5, 100, -1, 255), 379n);
assert.equal(a.echo_u32(4294967295), 4294967295);
assert.equal(a.echo_u64(18446744073709551615n), 18446744073709551615n);
assert.equal(a.add_f64(1.5, 2.25), 3.75);
assert.equal(a.invert(true), false);
assert.equal(a.invert(false), true);

// What does not fit is refused, and the module lives on
assert.equal(a.ints(10, 20, -5, 100, -1, 255), 379n);
for (const wrong of [300, -1, 1.5, NaN, Infinity, "1", 1n, undefined])
  assert.throws(() => a.ints(1n, 1n, 1, 1, 1, wrong), /expected a/);
for (const wrong of [-1n, 18446744073709551616n, -1, 1e30, "1", null])
  assert.throws(() => a.echo_u64(wrong), /expected a/);
assert.throws(() => a.greet(5), /expected a string, got number/);
assert.throws(() => a.invert(1), /expected a boolean/);
assert.throws(() => a.rev_bytes("x"), /expected Uint8Array/);
assert.equal(a.greet("\\ufeffBOM"), "hi, \\ufeffBOM!");
assert.equal(outA.pop(), "err \\ufeffBOM\\n");

// `print` cannot call back
let inner = null;
const d = await loadApp({ print: () => { try { d.echo_u32(1); } catch (e) { inner = e; } } });
assert.equal(d.greet("x"), "hi, x!");
assert.match(String(inner), /cannot call the module that prints/);
assert.equal(d.echo_u32(3), 3);

// Its own error comes out after the call, and the module lives on
const e1 = await loadApp({ print: () => { throw new RangeError("mine"); } });
assert.throws(() => e1.greet("x"), (e) => e instanceof RangeError && e.message === "mine");
assert.equal(e1.echo_u32(3), 3);
assert.throws(() => e1.say_and_trap(), /panic: the reason/);
assert.throws(() => e1.echo_u32(3), /module has trapped: .*the reason/s);
assert.throws(() => a.greet("\\ud800"), /half a character/);

// Half a letter does not go on into the next call
const outH = [];
const h = await loadApp({ print: s => outH.push(s), wasm: new URL("./app.wasm", import.meta.url).href });
h.half();
h.greet("x");
assert.equal(outH.join(""), "\\ufffdhello x\\nerr x\\n");
const before = Date.now();
a.nap(0.3);
assert.ok(Date.now() - before >= 299);

// Large string (1 MB) with emoji
const big = "🦑".repeat(250_000);
const bigOut = a.greet(big);
assert.equal(bigOut, `hi, ${big}!`);

// Bytes (empty, binary 0x00..0xFF, and large)
assert.deepEqual(a.rev_bytes(new Uint8Array([])), new Uint8Array([]));
assert.deepEqual(a.rev_bytes(new Uint8Array([0, 1, 128, 255])), new Uint8Array([255, 128, 1, 0]));
const bigBytes = new Uint8Array(200_000);
for (let i = 0; i < bigBytes.length; i++) bigBytes[i] = i & 255;
const revBig = a.rev_bytes(bigBytes);
assert.equal(revBig.length, 200_000);
assert.equal(revBig[0], 199_999 & 255);
assert.equal(revBig[199_999], 0);

// Option & Result (errors throw JS Error, module stays alive!)
assert.equal(a.maybe(5n), "n=5");
assert.equal(a.maybe(0n), null);
assert.equal(a.maybe_u32(1n), 4294967295);
assert.equal(a.maybe_u32(0n), null);
assert.equal(a.check_pos(7n), "ok:7");
assert.throws(() => a.check_pos(-3n), /negative: -3/);
assert.equal(a.check_pos(8n), "ok:8");

// fs has no files and Zone.load fails cleanly in web target
assert.throws(() => a.read_missing(), /cannot read nope\\.txt/);
assert.throws(() => a.zone_missing(), /cannot read/);
assert.equal(a.time_and_rand(), true);
assert.equal(a.bump("hello"), 6n);

// Memory does not grow over 100,000 calls
const sample = "x".repeat(512);
const sampleBytes = new Uint8Array(512).fill(42);
// Warm up allocator
for (let i = 0; i < 1000; i++) {
  b.maybe(BigInt(i + 1));
  b.rev_bytes(sampleBytes);
  b.check_pos(BigInt(i));
  try { b.check_pos(-1n); } catch {}
}
const beforeMem = memB.buffer.byteLength;
for (let i = 0; i < 100_000; i++) {
  const s = b.check_pos(BigInt(i));
  if (s.length < 3) throw new Error("bad");
  const u = b.rev_bytes(sampleBytes);
  if (u.length !== 512) throw new Error("bad bytes");
  if (i % 10 === 0) {
    const g = b.bump(sample);
    if (g !== 513n) throw new Error("bad bump");
  }
}
const afterMem = memB.buffer.byteLength;
assert.equal(afterMem, beforeMem, `Wasm memory grew over 100,000 calls: before=${beforeMem} after=${afterMem}`);

// Trap kills instance `a`, while `b` keeps working!
assert.throws(() => a.do_trap(5n), /trap: index 5 is out of range/);
assert.throws(() => a.greet("after"), /module has trapped/);
assert.equal(b.check_pos(99n), "ok:99");

// Stack overflow trap in a fresh instance
const c = await loadApp({ print: () => {} });
assert.throws(() => c.do_overflow(0n), /stack overflow/);
assert.throws(() => c.greet("after"), /module has trapped/);

// Module with main
const cliOut = [];
const cli = await loadCli({ print: s => cliOut.push(s) });
assert.equal(cli.ping(), "pong");
assert.equal(cli.main(["one", "two"]), 3);
assert.equal(cliOut.join(""), 'args=["one", "two"]\\n');
assert.throws(() => cli.main(["a\\0b"]), /cannot contain the character 0/);
assert.equal(cli.main(), 3);

// examples/web markdown renderer
const md = await loadMd();
assert.equal(md.render("# Hello\\n\\n**Squid** `wasm`"), "<h1>Hello</h1>\\n<p><strong>Squid</strong> <code>wasm</code></p>\\n");
console.log("web ok");
'''
    )
    code, out, err = run(["node", "--no-warnings", str(driver)], cwd=site)
    if code != 0 or out.strip() != "web ok":
        bad.append(f"web driver failed (exit {code}):\n{out}{err}")
    return bad


def main():
    if not has_toolchain() or not has_engine():
        print("skipped: no WebAssembly toolchain or runtime")
        sys.exit(0)

    bad = []
    with tempfile.TemporaryDirectory(prefix="squid-wasm-test-") as d:
        tmp = pathlib.Path(d)
        n_run, b = test_run_suite()
        bad += b
        n_std, b = test_std_suite(tmp)
        bad += b
        bad += test_wasi_cli(tmp)
        bad += test_errors_and_warnings(tmp)
        bad += test_web_from_node(tmp)

    # 100 random programs each of fuzz.py and flow.py targeting wasm
    wasm_env = dict(ENV, SQUID_TARGET="wasm")
    for name in ("fuzz", "flow"):
        code, out, err = run([sys.executable, str(HERE / f"{name}.py"), "100", "1"], env=wasm_env, timeout=600)
        if code != 0:
            bad.append(f"{name}.py (wasm) failed (exit {code}):\n{out}{err}")

    if bad:
        print("\n".join(bad))
        sys.exit(1)
    print(f"wasm ok ({n_run} run, {n_std} std, 100 fuzz, 100 flow, web)")


main()
