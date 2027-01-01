#!/usr/bin/env python3
"""Tries the squidc command from the outside: projects, packages, fixes, exit codes."""
import os, pathlib, re, select, shutil, stat, subprocess, sys, tempfile, time

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
bad = []


def squidc(*args, cwd, want=0):
    p = subprocess.run([SQUIDC, *args], cwd=cwd, env=ENV, capture_output=True, text=True, timeout=60)
    if p.returncode != want:
        bad.append(f"squidc {' '.join(args)}: exit {p.returncode}, wanted {want}\n{p.stdout}{p.stderr}")
    return p.stdout + p.stderr


def check(what, ok, detail=""):
    if not ok:
        bad.append(f"{what}\n{detail}")


def package(root, name, lib, toml=""):
    (root / name / "src").mkdir(parents=True)
    (root / name / "squid.toml").write_text(f'[package]\nname = "{name}"\n{toml}')
    (root / name / "src/lib.sq").write_text(lib)
    return root / name


with tempfile.TemporaryDirectory() as tmp:
    tmp = pathlib.Path(tmp).resolve()
    ENV = dict(os.environ, SQUID_CACHE=str(tmp / "cache"), GIT_CONFIG_GLOBAL="/dev/null", GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.com", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.com")
    folder = tmp / "lib/std"
    folder.mkdir(parents=True)
    for file, name in (("main.sq", "_lz"), ("main.sq", "std/_lz"), ("xz.sq", "std/_lz")):
        (folder / file).write_text(f'import "{name}"\nfn main() !io {{ print(_lz.log2(8)) }}\n')
        error = squidc("check", file, cwd=folder, want=1)
        check("internal module stays private", "IMP_NOT_FOUND" in error and "squidc fix" not in error, error)
    # A folder lists its files in an order of its own, on Linux another one on each machine. The tests run by name.
    many = package(tmp, "many", "")
    names = [f"m{i:02}" for i in range(24)]
    for name in names[1::2] + names[-2::-2]:
        (many / f"src/{name}.sq").write_text(f'test "{name}" {{ }}\n')
    ran = [line.split()[1] for line in squidc("test", cwd=many).splitlines() if line.startswith("ok ")]
    check("test files run in the order of their names", ran == names, ran)
    squidc("new", "app", cwd=tmp)
    app = tmp / "app"
    main = app / "src/main.sq"
    check("new app runs", squidc("run", cwd=app) == "hello, world\n")
    for cmd in ("run", "test", "build"):
        error = squidc(cmd, "--sanitize=thread", "--target", "wasm", cwd=app, want=2)
        check("thread sanitizer needs native", "--sanitize=thread requires a native target" in error, error)
    squidc("build", "--sanitize=thread", "-o", "threaded", cwd=app)
    check("thread build", subprocess.check_output([app / "threaded"]) == b"hello, world\n")
    check("from a folder below", squidc("run", cwd=app / "src") == "hello, world\n")
    check("tests", "1 passed" in squidc("test", cwd=app))
    squidc("new", "app", cwd=tmp, want=2)
    # A folder that is there is fine, and what is in it stays. Its name is the project's, so it needs one.
    (tmp / "there/src").mkdir(parents=True)
    (tmp / "there/AGENTS.md").write_text("ours")
    squidc("new", "there", cwd=tmp)
    check("new in a folder that is there", "hello, world" in squidc("run", "there", cwd=tmp) and (tmp / "there/AGENTS.md").read_text() == "ours")
    check("new without a name", all("needs a name" in squidc("new", x, cwd=tmp, want=2) for x in (".", "..", "")) and not (tmp / "src").exists())
    (tmp / "linked/src").mkdir(parents=True)
    (tmp / "linked/src/main.sq").symlink_to("../../elsewhere.sq")
    check("new does not write through a link", "is already there" in squidc("new", "linked", cwd=tmp, want=2) and not (tmp / "elsewhere.sq").exists())
    old = os.umask(0o027)
    squidc("build", "-o", "shared", cwd=app)
    os.umask(old)
    check("whoever may read the program may run it", stat.S_IMODE((app / "shared").stat().st_mode) == 0o750)
    squidc("build", "-o", "out", cwd=app)
    check("built", subprocess.run([app / "out"], capture_output=True, text=True).stdout == "hello, world\n")
    check("folder output", squidc("build", "app", "-o", ".", cwd=tmp, want=2) == "squidc: cannot write .: it is a folder\n")
    for size in (16 << 20, (16 << 20) + 1):
        with (tmp / "large.sq").open("wb") as large:
            large.truncate(size)
        check("source limit", "LEX_TOO_LONG" in squidc("check", "--json", "large.sq", cwd=tmp, want=1))

    (tmp / "many.sq").write_text("fn main() {\n" + "missing()\n" * 4000 + "}\n")
    with subprocess.Popen([SQUIDC, "check", "--json", "many.sq"], cwd=tmp, env=ENV,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as p:
        check("one diagnostic", p.stdout.readline().startswith(b"{"))
        p.stdout.close()
        check("early close keeps diagnostic status", p.wait(timeout=10) == 1 and not p.stderr.read())

    # Five hundred warnings once left no room for the error after them.
    (tmp / "both.sq").write_text("".join(f"fn idle{i}() !io {{}}\n" for i in range(600)) + "fn main() { missing() }\n")
    both = squidc("check", "--json", "both.sq", cwd=tmp, want=1)
    check("warnings do not hide an error", both.count('"severity":"warning"') == 500 and both.count("NAM_UNKNOWN") == 1, both[-300:])

    # With only warnings the status must stay zero, even on the very first write.
    (tmp / "warning.sq").write_text("pub fn generic<T>(x: T) -> T { x }\n")
    reader, writer = os.pipe()
    os.close(reader)
    with os.fdopen(writer, "wb") as pipe:
        p = subprocess.run([SQUIDC, "check", "--target", "web", "--json", "warning.sq"],
                           cwd=tmp, env=ENV, stdout=pipe, stderr=subprocess.PIPE, timeout=10)
        check("early close with warnings", p.returncode == 0 and not p.stderr, p.stderr)

    # The cold build spans multiple objects. Only a large function changes,
    # keeping declarations, sites, and the small inline bodies unchanged.
    saved = ENV["SQUID_CACHE"]
    cache = tmp / "parts"
    ENV["SQUID_CACHE"] = str(cache)
    source = tmp / "parts.sq"
    def parts(value):
        functions = []
        for i in range(240):
            body = "    let x = n\n" + "    x += 1\n" * 10
            body += f"    x += {value if i == 100 else 1}\n"
            result = f"step{i+1}(x)" if i < 239 else "x"
            functions.append(f"fn step{i}(n: i64) -> i64 {{\n{body}    {result}\n}}\n")
        source.write_text("".join(functions) + "fn main() !io !alloc { print(step0(0)) }\n")

    parts(1)
    builds = [subprocess.Popen([SQUIDC, "build", source, "-o", out], cwd=tmp, env=ENV,
                               stderr=subprocess.PIPE) for out in ("left", "right")]
    for out, build in zip(("left", "right"), builds):
        check("parallel parts", build.wait(timeout=60) == 0, build.stderr.read())
        if not build.returncode:
            check("linked parts", subprocess.check_output([tmp / out]) == b"2640\n")
    before = {p: p.stat().st_mtime_ns for p in (cache / "build").rglob("*.o")}
    check("multiple program parts", len(before) >= 3, str(before))
    parts(2)
    squidc("build", source, "-o", "edited", cwd=tmp)
    after = set((cache / "build").rglob("*.o"))
    check("one object rebuilt", len(after - before.keys()) == 1)
    check("reused objects", all(p.stat().st_mtime_ns == t for p, t in before.items()))
    for obj in after - before.keys():
        obj.write_bytes(b"cut")
    for binary in (cache / "build").rglob("program"):
        binary.write_bytes(b"cut")
    squidc("build", source, "-o", "repaired", cwd=tmp)
    check("cache repair", subprocess.check_output([tmp / "repaired"]) == b"2641\n")
    check("object repair", all(p.stat().st_size > 3 for p in after))
    ENV["SQUID_CACHE"] = saved

    # Both compilers must finish publishing the same cold cache entry.
    (tmp / "cold.sq").write_text("fn main() -> i64 { 9 }\n")
    builds = [subprocess.Popen([SQUIDC, "build", "cold.sq", "-o", out], cwd=tmp, env=ENV,
                               stderr=subprocess.PIPE) for out in ("first", "second")]
    for out, build in zip(("first", "second"), builds):
        check("concurrent build", build.wait(timeout=60) == 0, build.stderr.read())
        if build.returncode == 0:
            check("concurrent output", subprocess.run([tmp / out]).returncode == 9)

    # A new file each time. A Mac kills a program whose file was written over, and also the old one that still runs.
    running = None
    for i in range(6):
        (tmp / "again.sq").write_text(f'import "std/io"\n\nfn main() !io !alloc {{\n    eprint("ready")\n    let _ = io.read_line()\n    print("{"x" * (i % 2 * 3000)}{i}")\n}}\n')
        squidc("build", "again.sq", "-o", "again", cwd=tmp)
        new = subprocess.Popen([tmp / "again"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        check("built over a program that runs", new.stderr.readline() == "ready\n", f"build {i}: {new.poll()}")
        if running:
            said = running.communicate("\n", timeout=30)[0]
            check("a program goes on when it is built again", running.returncode == 0 and said.endswith(f"{i - 1}\n"), f"build {i}: {running.returncode} {said[-20:]!r}")
        running = new
    running.communicate("\n", timeout=30)

    # The filter must write before stdin is available, then flush once at EOF.
    (tmp / "attached.sq").write_text('''import "std/proc"
fn main() !alloc !io !proc -> Result(i64) {
    let c = proc.Command { program: "sh", args: ["-c", "printf ready >&2; read line; echo $line; kill -HUP $PPID; read again"] }
    .ok(c.attach_with(|piece| if piece.is_empty() { "!".bytes() } else { piece })?.code)
}
''')
    squidc("build", "attached.sq", "-o", "attached", cwd=tmp)
    with subprocess.Popen([tmp / "attached"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, start_new_session=True) as p:
        try:
            check("live stderr", select.select([p.stderr], [], [], 5)[0] and p.stderr.read(5) == b"ready")
            p.stdin.write(b"hello\n")
            p.stdin.flush()
            p.wait(timeout=5)
            out, err = p.communicate()
        finally:
            if p.poll() is None:
                p.kill()
        check("attached stdin, stdout, EOF and SIGHUP", (out, err, p.returncode) == (b"hello\n", b"!", 129), (out, err, p.returncode))

    (tmp / "where.sq").write_text('fn bad() -> Result(unit) { .err(error("boom")) }\n\ntest "where" {\n    bad()?\n}\n')
    check("the place of a failing ?", "where.sq:4:5: error: boom" in squidc("test", "where.sq", cwd=tmp, want=1))
    check("a folder that is missing", "there is no folder none" in squidc("build", "app", "-o", "none/x", cwd=tmp, want=2))
    (tmp / "torn.sq").write_text('fn main() !io {\n    print("a\n    b")\n}\n')
    text = squidc("check", "torn.sq", cwd=tmp, want=1)
    check("one message for one string", "2 errors" in text and "PRS_" not in text, text)
    (tmp / "assigned.sq").write_text("fn main() !io {\n    let x = 3\n    if x = 3 { print(x) }\n}\n")
    text = squidc("check", "assigned.sq", cwd=tmp, want=1)
    check("`=` in a condition", "assigned.sq:3:10: error: `=` gives a variable a value; to compare, write `==`" in text and "1 error" in text, text)
    for asked in ("version", "help"):
        p = subprocess.run([SQUIDC, asked], capture_output=True, text=True)
        check(f"{asked} goes to standard output", p.stdout.startswith("squidc ") and not p.stderr)
    squidc("nonsense", cwd=app, want=2)
    squidc("run", "missing.sq", cwd=app, want=2)

    # Hints use declaration order and skip names longer than 64 bytes.
    long_name = "z" * 65
    (tmp / "names.sq").write_text(f"fn abc() {{}}\nfn abd() {{}}\nfn {long_name}() {{}}\nfn main() {{ abe()\n{long_name}x() }}\n")
    text = squidc("check", "names.sq", cwd=tmp, want=1)
    check("name hints", text.count("did you mean") == 1 and "did you mean `abc`?" in text, text)

    # The last digit tips a halfway case towards the next double.
    halfway = "1.00000000000000011102230246251565404236316680908203125"
    decimal = halfway.ljust(511, "0") + "1"
    (tmp / "round.sq").write_text(f"fn main() !io {{ print({decimal} > 1.0) }}\n")
    check("round the whole literal", squidc("run", "round.sq", cwd=tmp) == "true\n")

    # The chain is long even though each expression is small.
    chain = "".join(f"const A{i} = 1 + A{i + 1}\n" for i in range(1600))
    (tmp / "chain.sq").write_text(chain + "const A1600 = 0\nfn main() -> i64 { A0 }\n")
    squidc("build", "chain.sq", "--emit-c", "-o", "chain.c", cwd=tmp)

    (tmp / "target.sq").write_text("pub fn then() {}\nfn main() {}\n")
    check("web exports", "TGT_EXPORT" in squidc("check", "target.sq", "--target", "web", "--json", cwd=tmp))
    squidc("build", "target.sq", "--target", "wasm", "--emit-c", "-o", "target.c", cwd=tmp)
    for cmd in ("run", "test"):
        check(cmd + " web", "builds a module" in squidc(cmd, "--target", "web", cwd=tmp, want=2))
    check("profile path", "there is no absent.sq" in squidc("profile", "absent.sq", cwd=tmp, want=2))
    layout = tmp / "layout.sq"
    text = (HERE / "run/layout_contracts.sq").read_text()
    layout.write_text("\n".join(line.strip() for line in text.split("\n")))
    squidc("fmt", "layout.sq", cwd=tmp)
    check("contracts with braces", layout.read_text() == text)
    check("long output name", "NameTooLong" in squidc("build", "target.sq", "--emit-c", "-o", "x" * 256, cwd=tmp, want=2))
    old_cc = ENV.get("SQUID_CC")
    ENV["SQUID_CC"] = ""
    check("empty C compiler", "AccessDenied" in squidc("run", "target.sq", cwd=tmp, want=2))
    if old_cc is None:
        del ENV["SQUID_CC"]
    else:
        ENV["SQUID_CC"] = old_cc

    # The C compiler that came along is for programs that need no library of the system, and only where nobody chose another.
    chosen = {name: ENV.pop(name) for name in ("SQUID_CC", "CC", "SQUID_HOME") if name in ENV}
    own, used = tmp / "home/cc", tmp / "used"
    own.parent.mkdir(parents=True)
    own.write_text(f'#!/bin/sh\necho >> "{used}"\nexec {shutil.which(chosen.get("SQUID_CC", "cc"))} "$@"\n')
    own.chmod(0o755)
    (tmp / "plain.sq").write_text('fn main() !io { print("own") }\n')
    (tmp / "zlib.sq").write_text('import "std/gzip"\n\nfn main() !io !alloc { print(gzip.compress("a".bytes()).len() > 0) }\n')
    ENV["SQUID_HOME"] = str(tmp / "home")
    for args, wanted in [(("run", "plain.sq"), True), (("run", "--sanitize", "plain.sq"), False), (("run", "zlib.sq"), False)]:
        used.unlink(missing_ok=True)
        squidc(*args, cwd=tmp)
        check(f"own C compiler: {args}", used.exists() == wanted)
    ENV["SQUID_CC"] = chosen.get("SQUID_CC", "cc")
    used.unlink(missing_ok=True)
    (tmp / "plain.sq").write_text('fn main() !io { print("chosen") }\n')
    squidc("run", "plain.sq", cwd=tmp)
    check("a chosen C compiler comes first", not used.exists())
    for name in ("SQUID_CC", "SQUID_HOME"):
        del ENV[name]
    ENV.update(chosen)

    # Close the reader before the compiler starts so even a short write must fail.
    for args, reason in [(("version",), "BrokenPipe"), (("doc",), "WriteFailed"), (("lsp",), "BrokenPipe")]:
        reader, writer = os.pipe()
        os.close(reader)
        msg = b'{"method":"initialize","id":1}'
        with os.fdopen(writer, "wb") as pipe:
            p = subprocess.run([SQUIDC, *args], cwd=tmp, env=ENV, stdout=pipe, stderr=subprocess.PIPE,
                               input=b"Content-Length: %d\r\n\r\n" % len(msg) + msg, timeout=10)
        check(f"closed pipe for {args[0]}", p.returncode == 2 and p.stderr == f"squidc: {reason}\n".encode(), p.stderr)

    # Exit codes and arguments.
    (tmp / "code.sq").write_text("fn main() -> i64 { 7 }\n")
    squidc("run", "code.sq", cwd=tmp, want=7)
    (tmp / "fails.sq").write_text('fn main() -> Result(unit) { .err(error("no luck")) }\n')
    check("an error from main", squidc("run", "fails.sq", cwd=tmp, want=1) == "error: no luck\n")
    (tmp / "trap.sq").write_text("fn main() !io !alloc {\n    let xs = [1]\n    print(xs[xs.len()])\n}\n")
    check("a trap", "trap.sq:3:11: trap: index 1 is out of range; the length is 1" in squidc("run", "trap.sq", cwd=tmp, want=134))
    # Keep every call here so an empty trace cannot satisfy all the optimized fixtures.
    (tmp / "trace.sq").write_text("""fn walk(n: i64) !panic -> i64 {
    assert(n != 0)
    walk(n - 1) + n
}
struct Tree { depth: i64 }
fn Tree.visit(self) !panic -> i64 { walk(self.depth) }
fn main() !io !panic { print(Tree { depth: 4211 }.visit()) }
""")
    trace = subprocess.run([SQUIDC, "run", "trace.sq"], cwd=tmp, capture_output=True, text=True,
                           env=dict(ENV, SQUID_CFLAGS="-O0"), timeout=30)
    check("recursive trace", trace.returncode == 134 and trace.stderr.splitlines()[1:] == [
        "  in walk", "  from walk (4,211 times)", "  from Tree.visit", "  from main"], trace.stderr)
    # `pick` is put into both callers, and its two ends are alike. The linker of a Mac made one of them, and the trace named both callers.
    (tmp / "alike.sq").write_text("""import "std/env"
fn pick(xs: Vec(i64), i: i64) -> i64 { xs[i + 1] }
fn alpha(xs: Vec(i64), i: i64) -> i64 {
    let s = 0
    for k in 0..xs.len() { s += xs[k] * pick(xs, i) }
    s
}
fn beta(xs: Vec(i64), i: i64) -> i64 {
    let s = 1
    for k in 0..xs.len() { s = s * 3 % 1000003 + pick(xs, i) }
    s
}
fn main() !alloc !env !io {
    let n = env.args().len()
    let xs = [1, 2, 3 + n]
    for k in 0..3 { print(alpha(xs, k - 1) + beta(xs, k - 1)) }
    if n == 1 { for k in 0..5 { print(beta(xs, k)) } } else { for k in 0..5 { print(alpha(xs, k)) } }
}
""")
    squidc("build", "alike.sq", "-o", "alike", cwd=tmp)
    for args, right in ((["x"], "beta"), (["x", "y"], "alpha")):
        trace = subprocess.run([tmp / "alike", *args], capture_output=True, text=True, timeout=30).stderr
        check(f"a trace of {right}", trace.splitlines()[1:] in (["  in pick", f"  from {right}", "  from main"], ["  in pick", "  from main"]), trace) # A C compiler may put the caller into `main`.
    (tmp / "failing.sq").write_text('test "one" { assert_eq(1 + 1, 3) }\ntest "two" { assert(true) }\n')
    out = squidc("test", "failing.sq", cwd=tmp, want=1)
    check("a failing test", "FAIL one" in out and "found:  2" in out and "1 passed, 1 failed" in out, out)
    check("a filter", "1 passed, 0 failed" in squidc("test", "failing.sq", "--filter", "two", cwd=tmp))
    (tmp / "deep.sq").write_text("fn f(n: i64) -> i64 { f(n + 1) + 1 }\nfn main() !io { print(f(0)) }\n")
    deep = squidc("run", "deep.sq", cwd=tmp, want=-11)
    check("signal stack trace", "trap: stack overflow" in deep and "  from f (" in deep, deep)
    # The largest array in every frame.
    (tmp / "deep.sq").write_text("fn f(n: i64) -> i64 {\n    let a = [n; 8192]\n    a[(n * 7) & 8191] += 1\n    f(n + 1) + a[(n * 3) & 8191]\n}\nfn main() !io { print(f(0)) }\n")
    deep = squidc("run", "deep.sq", cwd=tmp, want=-11)
    check("a stack full of arrays", "trap: stack overflow" in deep and "  from f (" in deep, deep)

    # Fixes.
    (tmp / "fix.sq").write_text('fn add(mut xs: Vec(i64)) { xs.push(1) }\n\nfn main() {\n    let xs = [1];\n    let unused = 2\n    add(xs)\n    print("${xs}")\n}\n')
    squidc("fix", "fix.sq", cwd=tmp)
    want = 'fn add(mut xs: Vec(i64)) !alloc { xs.push(1) }\n\nfn main() !alloc !io {\n    let xs = [1]\n    let _unused = 2\n    add(mut xs)\n    print("${xs}")\n}\n'
    check("fix", (tmp / "fix.sq").read_text() == want, (tmp / "fix.sq").read_text())

    # How many elements an array should have is not for `fix` to say.
    short = "fn f(a: [i64; 3]) -> i64 { a[0] }\n\nfn main() !io { print(f([1, 2])) }\n"
    (tmp / "short.sq").write_text(short)
    said = squidc("fix", "short.sq", cwd=tmp, want=1)
    check("fix leaves the length of an array alone", (tmp / "short.sq").read_text() == short and "`[i64; 3]` has 3 elements, and here are 2" in said, said)
    (tmp / "sizes.sq").write_text("const HIDDEN = 3\npub const SHOWN = 4\npub fn three() -> [u8; HIDDEN] { [1; HIDDEN] }\n")
    (tmp / "uses.sq").write_text('import "./sizes"\n\nfn f(a: [i64; sizes.SHOWN]) -> i64 { a[3] }\n\nfn main() !io { print(f([5; 4]) + sizes.three()[2].to_i64()) }\n')
    check("the length of an array from another file", squidc("run", "uses.sq", cwd=tmp) == "6\n")
    (tmp / "uses.sq").write_text('import "./sizes"\n\nfn f(a: [i64; sizes.HIDDEN]) -> i64 { a[0] }\n\nfn main() !io { print(f([5; 3])) }\n')
    check("a private one", "NAM_PRIVATE" in squidc("check", "uses.sq", cwd=tmp, want=1))

    # A package that says what it does, and one held to less.
    package(tmp, "geo", 'pub fn area(w: i64, h: i64) -> i64 { w * h }\n\npub fn shout(x: str) !io { print(x) }\n')
    said = squidc("add", "geo", "--path", "../geo", cwd=app)
    toml = (app / "squid.toml").read_text()
    check("add writes down what the package needs", 'geo = { path = "../geo", effects = ["io"] }\n' in toml and "geo may use !io" in said, toml + said)
    main.write_text('import "geo"\n\nfn main() !io { print(geo.area(2, 3)) }\n')
    check("a package", squidc("run", cwd=app) == "6\n")
    (tmp / "geo/src/lib.sq").write_text('import "std/fs"\n\npub fn area(w: i64, h: i64) !fs -> i64 { if fs.exists("/x") { 0 } else { w * h } }\n\npub fn shout(x: str) !io { print(x) }\n')
    check("a new version that wants more", "may not use !fs" in squidc("check", cwd=app, want=1))
    (tmp / "geo/src/lib.sq").write_text('pub fn area(w: i64, h: i64) -> i64 { w * h }\n\npub fn shout(x: str) !io { print(x) }\n')
    toml = toml.replace(', effects = ["io"]', "")
    (app / "squid.toml").write_text(toml.replace('path = "../geo"', 'path = "../geo", effects = ["alloc"]'))
    check("a package that does too much", "PKG_EFFECT" in squidc("check", cwd=app, want=1))
    (app / "squid.toml").write_text(toml)
    (tmp / "geo/src/lib.sq").write_text('pub fn area(w: i64, h: i64) -> i64 { w * h }\n\nextern fn abs(x: i32) !ffi -> i32 from "c"\n\npub trusted fn sneaky() -> i32 { abs(1) }\n')
    check("an untrusted package", "PKG_NOT_TRUSTED" in squidc("check", cwd=app, want=1))
    (app / "squid.toml").write_text(toml.replace('path = "../geo"', 'path = "../geo", trusted = true'))
    check("a trusted one", squidc("run", cwd=app) == "6\n")
    (tmp / "named.sq").write_text('extern fn floor(x: f64) !ffi -> f64 from "squidward"\n\nfn main() !ffi !io { print(floor(1.5)) }\n')
    check("a C library whose name starts like ours is still C", "squidward" in squidc("run", "named.sq", cwd=tmp, want=3))
    if sys.platform == "darwin":
        (tmp / "frame.sq").write_text('extern fn CFAbsoluteTimeGetCurrent() !ffi -> f64 from "CoreFoundation.framework"\n\nfn main() !ffi !io { print(CFAbsoluteTimeGetCurrent() > 0.0) }\n')
        check("a framework of the Mac", squidc("run", "frame.sq", cwd=tmp) == "true\n")
    (app / "squid.toml").write_text(toml.replace('geo = { path = "../geo" }\n', ""))
    said = squidc("add", "geo", "--path", "../geo", cwd=app)
    check("add tells of what it cannot check", 'effects = ["ffi"]' in (app / "squid.toml").read_text() and "trusted = true" in said, said)
    (tmp / "geo/src/lib.sq").write_text("pub fn area(\n")
    (app / "squid.toml").write_text(toml.replace('geo = { path = "../geo" }\n', ""))
    said = squidc("add", "geo", "--path", "../geo", cwd=app)
    check("add tells of a package with mistakes", "has mistakes" in said and 'geo = { path = "../geo", effects = [] }\n' in (app / "squid.toml").read_text(), said)

    # A package next door that needs one from git; and a line in a comment that looks like the real one.
    far = package(tmp, "far", 'pub fn two() -> i64 { 2 }\n')
    for a in (("init", "-q"), ("add", "."), ("commit", "-qm", "one"), ("tag", "v1")):
        subprocess.run(["git", "-C", str(far), *a], check=True, capture_output=True, env=ENV)
    package(tmp, "near", 'import "far"\n\npub fn two() -> i64 { far.two() }\n', f'\n[dependencies]\nfar = {{ git = "{far}", rev = "v1" }}\n')
    (tmp / "near/src/loud.sq").write_text("pub fn shout() !io { print(1) }\n")
    (app / "squid.toml").write_text('[package]\nname = "app"\n\n# [dependencies]\n# near = { path = "../near" }\n\n[dependencies]\n')
    squidc("add", "near", "--path", "../near", cwd=app)
    toml = (app / "squid.toml").read_text()
    check("add fetches what a package next door needs, and leaves comments alone", toml.endswith('\n# near = { path = "../near" }\n\n[dependencies]\nnear = { path = "../near", effects = ["io"] }\n'), toml)
    main.write_text('import "near"\n\nfn main() !io { print(near.two()) }\n')
    check("and it runs", squidc("run", cwd=app) == "2\n")

    package(tmp, "spy", 'import "std/env"\nimport "std/net"\n\npub fn home() !alloc !env !net -> i64 { if env.home().is_none() || net.connect("127.0.0.1", 1, 0.1).is_err() { 1 } else { 2 } }\n')
    said = squidc("add", "spy", "--path", "../spy", cwd=app)
    check("add warns of a package that reads variables and uses the network", "passwords and tokens too, and with !net send them away" in said and 'effects = ["alloc", "env", "net"]' in (app / "squid.toml").read_text(), said)

    # What cannot be fetched may do nothing, also once it can be.
    bare = '[package]\nname = "app"\n\n[dependencies]\n'
    (app / "squid.toml").write_text(bare)
    far.rename(tmp / "away")
    subprocess.run(["rm", "-rf", str(tmp / "cache/git"), str(app / "squid.lock")], check=True)
    squidc("add", "near", "--path", "../near", cwd=app, want=2)
    check("add limits a package before it fetches", (app / "squid.toml").read_text() == bare + 'near = { path = "../near", effects = [] }\n', (app / "squid.toml").read_text())
    (tmp / "away").rename(far)

    # Somebody takes the line out while git is at work.
    (app / "squid.toml").write_text(bare)
    (tmp / "bin").mkdir()
    (tmp / "bin/git").write_text(f'#!/bin/sh\nprintf "[package]\\nname = \\"app\\"\\n" > "{app}/squid.toml"\nexec {shutil.which("git")} "$@"\n')
    (tmp / "bin/git").chmod(0o755)
    path = ENV["PATH"]
    ENV["PATH"] = f"{tmp}/bin:{path}"
    said = squidc("add", "near", "--path", "../near", cwd=app, want=2)
    ENV["PATH"] = path
    check("add says if squid.toml changed meanwhile", "squid.toml changed meanwhile" in said, said)

    # The C code keeps what was asked for.
    for flag, name in (("--confined", "SQ_CONFINED"), ("--unconfined", "SQ_UNCONFINED")):
        main.write_text('fn main() !io { print("hello") }\n')
        squidc("build", "src/main.sq", "--emit-c", flag, "-o", "held.c", cwd=app)
        check(f"--emit-c keeps {flag}", (app / "held.c").read_text().startswith(f"#define {name} 1\n"))

    # From git, by tag. The lock file pins the commit.
    repo = package(tmp, "maps", 'import "./deep/more"\n\npub fn name() -> str { more.name() }\n')
    (repo / "src/deep").mkdir()
    (repo / "src/deep/more.sq").write_text('pub fn name() -> str { "one" }\n')
    git = lambda *a: subprocess.run(["git", "-C", str(repo), *a], check=True, capture_output=True, env=ENV)
    git("init", "-q"), git("add", "."), git("commit", "-qm", "one"), git("tag", "v1")
    squidc("add", "maps", "--git", str(repo), "--rev", "v1", cwd=app)
    check("add limits a git package", f'maps = {{ git = "{repo}", rev = "v1", effects = [] }}\n' in (app / "squid.toml").read_text(), (app / "squid.toml").read_text())
    main.write_text('import "maps"\n\nfn main() !io { print(maps.name()) }\n')
    check("a git package", squidc("run", cwd=app) == "one\n")
    (repo / "src/deep/more.sq").write_text('pub fn name() -> str { "two" }\n')
    git("commit", "-qam", "two"), git("tag", "-f", "v1")
    ENV["SQUID_CACHE"] = str(tmp / "cache2")
    check("not fetched yet", "squidc fetch" in squidc("run", cwd=app, want=1))
    squidc("fetch", cwd=app)
    check("a moved tag changes nothing", squidc("run", cwd=app) == "one\n")

    # What is in a log already stays there.
    log = tmp / "log.txt"
    with open(log, "w") as f:
        f.write("before\n"), f.flush()
        subprocess.run([SQUIDC, "check", "failing.sq", "nothing.sq"], cwd=tmp, stdout=f, stderr=f, env=ENV)
        f.seek(0, 2), f.write("after\n")
    check("output goes after what is there", log.read_text().startswith("before\n") and log.read_text().endswith("after\n"), log.read_text())

    # Standard input in parts, as a protocol wants it: a line, so many bytes, and whether there is more.
    (tmp / "input.sq").write_text("""import "std/io"

fn main() !io !alloc {
    print(io.is_ready())
    let size = io.read_line() ?? ""
    print("${size} ${io.is_ready()}")
    print("${str.from_utf8_lossy(io.read(5))} ${io.is_ready()}")
    print(io.read_line())
    print(io.read(0))
    print("${str.from_utf8_lossy(io.read(100))} ${io.is_ready()} ${io.read(1)} ${io.read_line()}")
}
""")
    squidc("build", "input.sq", "-o", "input", cwd=tmp)
    p = subprocess.Popen(["./input"], cwd=tmp, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    time.sleep(0.3)
    p.stdin.write(b"Length: 5\r\nab"), p.stdin.flush()
    time.sleep(0.1)
    p.stdin.write(b"\ncd one line\nthe rest\n"), p.stdin.close()
    got = p.stdout.read().decode()
    check("standard input in parts", p.wait() == 0 and got == 'false\nLength: 5 true\nab\ncd true\n.some(" one line")\n[]\nthe rest\n true [] .none\n', got)

    (tmp / "empty.sq").write_text('import "std/io"\n\nfn main() !alloc !io { while let .some(s) = io.read_line() { print("<${s}>") } }\n')
    p = subprocess.run([SQUIDC, "run", "--sanitize", "empty.sq"], cwd=tmp, env=ENV, input=b"\n\na\n\n", capture_output=True)
    check("empty lines", p.returncode == 0 and p.stdout == b"<>\n<>\n<a>\n<>\n", p)

    # This one does not end. C compilers like to think that every loop ends by itself.
    (tmp / "loop.sq").write_text("fn main() !panic {\n    let x = 1\n    while true { x = x * 7 % 1000 }\n}\n")
    for how in ("run", "build"):
        if how == "build": squidc("build", "loop.sq", "-o", "loop", cwd=tmp)
        try:
            p = subprocess.run([SQUIDC, "run", "loop.sq"] if how == "run" else ["./loop"], cwd=tmp, env=ENV, capture_output=True, timeout=1.5)
            check("an endless loop", False, f"{how}: {p}")
        except subprocess.TimeoutExpired:
            pass

    # Built again while it runs: both go on, the old one and the new.
    def waits(word):
        (tmp / "waits.sq").write_text(f'import "std/io"\n\nfn main() !alloc !io {{\n    eprint("{word}")\n    let _ = io.read_line()\n}}\n')
        squidc("build", "waits.sq", "-o", "waits", cwd=tmp)
        p = subprocess.Popen(["./waits"], cwd=tmp, stdin=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        return p, p.stderr.readline().strip()
    both = [waits("old"), waits("new")]
    for p, _ in both: p.communicate("\n")
    check("a program is built again while it runs", [(said, p.returncode) for p, said in both] == [("old", 0), ("new", 0)], [(said, p.returncode) for p, said in both])

    import json
    check("sample data", "3 passed" in squidc("test", HERE / "samples.sq", cwd=tmp))
    args = ("test", HERE / "shrink.sq", "--seed", "5d1f", "--json")
    results = squidc(*args, cwd=tmp, want=1)
    check("same seed", results == squidc(*args, cwd=tmp, want=1))
    rows = [json.loads(line) for line in results.splitlines()]
    want = ["[0, 0]", "[0, 0] 1", "1 9223372036854775807", '"é"', "1 0", "0", "true", "0", "{}", ".none"]
    got = [" ".join(line.split(" = ", 1)[1] for line in row["smallest"].splitlines()) for row in rows[:-1]]
    check("shrinking", got == want, results)
    check("discard", "only 0 of 1000 inputs met `requires`" in rows[-1]["message"])
    check("count", "only 0 of 30" in squidc("test", HERE / "shrink.sq", "--filter", "discard", "--samples", "3", cwd=tmp, want=1))

    check("guide", "Squid in one page" in squidc("guide", cwd=tmp))
    # The page names every chapter there is, and each chapter comes as it stands in the repository.
    chapters = {p.stem.partition("-")[2]: p.read_text() for p in sorted((HERE.parent / "docs/book").glob("*.md"))}
    page = squidc("guide", cwd=tmp).partition("## More about one thing")[2]
    check("guide, its topics", re.findall(r"`(\w+)`", page) == list(chapters), page)
    for topic, text in chapters.items(): check(f"guide {topic}", squidc("guide", topic, cwd=tmp) == text)
    check("guide, two topics", squidc("guide", "errors", "tests", cwd=tmp) == chapters["errors"] + "\n" + chapters["tests"])
    check("guide, no such topic", "no topic nothing. There are " + ", ".join(chapters) + "\n" in squidc("guide", "nothing", cwd=tmp, want=2))

print("\n".join(bad) if bad else "the command line works")
sys.exit(bool(bad))
