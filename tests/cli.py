#!/usr/bin/env python3
"""Tries the squidc command from the outside: projects, packages, fixes, exit codes."""
import os, pathlib, subprocess, sys, tempfile, time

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
    squidc("new", "app", cwd=tmp)
    app = tmp / "app"
    main = app / "src/main.sq"
    check("new app runs", squidc("run", cwd=app) == "hello, world\n")
    check("from a folder below", squidc("run", cwd=app / "src") == "hello, world\n")
    check("tests", "1 passed" in squidc("test", cwd=app))
    squidc("new", "app", cwd=tmp, want=2)
    squidc("build", "-o", "out", cwd=app)
    check("built", subprocess.run([app / "out"], capture_output=True, text=True).stdout == "hello, world\n")
    (tmp / "where.sq").write_text('fn bad() -> Result(unit) { .err(error("boom")) }\n\ntest "where" {\n    bad()?\n}\n')
    check("the place of a failing ?", "where.sq:4:5: error: boom" in squidc("test", "where.sq", cwd=tmp, want=1))
    check("a folder that is missing", "there is no folder none" in squidc("build", "app", "-o", "none/x", cwd=tmp, want=2))
    (tmp / "torn.sq").write_text('fn main() !io {\n    print("a\n    b")\n}\n')
    text = squidc("check", "torn.sq", cwd=tmp, want=1)
    check("one message for one string", "2 errors" in text and "PRS_" not in text, text)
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
    check("long output name", "NameTooLong" in squidc("build", "target.sq", "--emit-c", "-o", "x" * 256, cwd=tmp, want=2))
    old_cc = ENV.get("SQUID_CC")
    ENV["SQUID_CC"] = ""
    check("empty C compiler", "AccessDenied" in squidc("run", "target.sq", cwd=tmp, want=2))
    if old_cc is None:
        del ENV["SQUID_CC"]
    else:
        ENV["SQUID_CC"] = old_cc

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
    (tmp / "failing.sq").write_text('test "one" { assert_eq(1 + 1, 3) }\ntest "two" { assert(true) }\n')
    out = squidc("test", "failing.sq", cwd=tmp, want=1)
    check("a failing test", "FAIL one" in out and "found:  2" in out and "1 passed, 1 failed" in out, out)
    check("a filter", "1 passed, 0 failed" in squidc("test", "failing.sq", "--filter", "two", cwd=tmp))
    (tmp / "deep.sq").write_text("fn f(n: i64) -> i64 { f(n + 1) + 1 }\nfn main() !io { print(f(0)) }\n")
    squidc("run", "deep.sq", cwd=tmp, want=-11 if sys.platform != "darwin" else -11)

    # Fixes.
    (tmp / "fix.sq").write_text('fn add(mut xs: Vec(i64)) { xs.push(1) }\n\nfn main() {\n    let xs = [1];\n    let unused = 2\n    add(xs)\n    print("${xs}")\n}\n')
    squidc("fix", "fix.sq", cwd=tmp)
    want = 'fn add(mut xs: Vec(i64)) !alloc { xs.push(1) }\n\nfn main() !alloc !io {\n    let xs = [1]\n    let _unused = 2\n    add(mut xs)\n    print("${xs}")\n}\n'
    check("fix", (tmp / "fix.sq").read_text() == want, (tmp / "fix.sq").read_text())

    # A package that says what it does, and one held to less.
    package(tmp, "geo", 'pub fn area(w: i64, h: i64) -> i64 { w * h }\n\npub fn shout(x: str) !io { print(x) }\n')
    squidc("add", "geo", "--path", "../geo", cwd=app)
    main.write_text('import "geo"\n\nfn main() !io { print(geo.area(2, 3)) }\n')
    check("a package", squidc("run", cwd=app) == "6\n")
    toml = (app / "squid.toml").read_text()
    (app / "squid.toml").write_text(toml.replace('path = "../geo"', 'path = "../geo", effects = ["alloc"]'))
    check("a package that does too much", "PKG_EFFECT" in squidc("check", cwd=app, want=1))
    (app / "squid.toml").write_text(toml)
    (tmp / "geo/src/lib.sq").write_text('pub fn area(w: i64, h: i64) -> i64 { w * h }\n\nextern fn abs(x: i32) !ffi -> i32 from "c"\n\npub trusted fn sneaky() -> i32 { abs(1) }\n')
    check("an untrusted package", "PKG_NOT_TRUSTED" in squidc("check", cwd=app, want=1))
    (app / "squid.toml").write_text(toml.replace('path = "../geo"', 'path = "../geo", trusted = true'))
    check("a trusted one", squidc("run", cwd=app) == "6\n")

    # From git, by tag. The lock file pins the commit.
    repo = package(tmp, "maps", 'import "./deep/more"\n\npub fn name() -> str { more.name() }\n')
    (repo / "src/deep").mkdir()
    (repo / "src/deep/more.sq").write_text('pub fn name() -> str { "one" }\n')
    git = lambda *a: subprocess.run(["git", "-C", str(repo), *a], check=True, capture_output=True, env=ENV)
    git("init", "-q"), git("add", "."), git("commit", "-qm", "one"), git("tag", "v1")
    squidc("add", "maps", "--git", str(repo), "--rev", "v1", cwd=app)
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

    # This one does not end. C compilers like to think that every loop ends by itself.
    (tmp / "loop.sq").write_text("fn main() !panic {\n    let x = 1\n    while true { x = x * 7 % 1000 }\n}\n")
    for how in ("run", "build"):
        if how == "build": squidc("build", "loop.sq", "-o", "loop", cwd=tmp)
        try:
            p = subprocess.run([SQUIDC, "run", "loop.sq"] if how == "run" else ["./loop"], cwd=tmp, env=ENV, capture_output=True, timeout=1.5)
            check("an endless loop", False, f"{how}: {p}")
        except subprocess.TimeoutExpired:
            pass

    check("guide", "Squid in one page" in squidc("guide", cwd=tmp))

print("\n".join(bad) if bad else "the command line works")
sys.exit(bool(bad))
