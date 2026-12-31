#!/usr/bin/env python3
"""The native back end up to the machine: does the C of `codegen.sq` still do the same after a way through `native_read.sq`?

    tests/native_read.py [PART ...]     all parts without one; -j N for the number of workers

Each program becomes C, is read into the tree K, comes back as other C (`native_print.sq`), and has to print what it always
prints. Nothing falls back: a function that is refused is a failure, and is counted. The suites that exist run
unchanged, with this file standing in for `squidc`.

SQUIDC       the compiler that makes the C; the one in Squid
NATIVE_STEP  `k` for the tree, `ir` for what `native_lower.sq` makes of it, also as C
"""
import argparse, concurrent.futures as cf, hashlib, json, os, pathlib, re, shutil, subprocess, sys, tempfile, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
WORK = pathlib.Path(os.environ.get("NATIVE_WORK", ROOT / ".cache/native_read"))
REAL = os.environ.get("NATIVE_SQUIDC") or os.environ.get("SQUIDC") or str(ROOT / "zig-out/bin/squidc-self")
TOOL = WORK / "tool/tool.bin"
LOG = WORK / "log.jsonl"
FLAGS = ["-std=gnu17", "-O1", "-fno-strict-aliasing", "-fno-finite-loops", "-ffp-contract=off", "-w", "-pthread", "-fno-omit-frame-pointer"]

# What reads a program and writes it again. It is no part of the compiler, so it is written here.
DRIVER = r'''
import "std/env"
import "std/fs"
import "std/proc"
import "./native_check" as check
import "./native_lower" as lower
import "./native_print" as print_
import "./native_read" as k

fn main() !env !fs !io !alloc !panic !proc {
    let args = env.args()
    if args[0] == "layouts" { return print(print_.layouts(k.read("// types\n"))) }
    let text = fs.read_text(args[1]).unwrap()
    let at = text.find("\n// types\n").unwrap()
    let u = k.read(text[at..])
    print("{\"functions\": ${u.funcs.len()}, \"refused\": [")
    for i, r in u.refused { print("${if i > 0 { "," } else { "" }}\"${r.name}: ${r.why.replace("\\", "/").replace("\"", "'").replace("\t", " ")}\"") }
    print("]}")
    if u.refused.len() > 0 { proc.exit(9) }
    let c = ""
    if args[0] == "ir" {
        let m = match lower.lower(u) {
            .ok(m) => m
            .err(e) => {
                eprint("not lowered: ${e.what}")
                proc.exit(8)
            }
        }
        let wrong = check.check(m)
        for i in 0..min(20, wrong.len()) { eprint("wrong: ${wrong[i]}") }
        if wrong.len() > 0 { proc.exit(7) }
        c = check.text(m, u.may)
    } else { c = print_.text(u) }
    fs.write_text(args[2], text[0..at] + c).unwrap()
}
'''


def run(*cmd, **kw):
    return subprocess.run([str(c) for c in cmd], capture_output=True, text=True, errors="replace", **kw)


def build_tool():
    """The modules in a folder of their own, with a `main`."""
    folder = WORK / "tool"
    folder.mkdir(parents=True, exist_ok=True)
    (WORK / ".gitignore").write_text("*\n")
    for p in (ROOT / "self/src").glob("native_*.sq"):
        if p.name in ("native_ir.sq", "native_read.sq", "native_print.sq", "native_lower.sq", "native_check.sq"):
            shutil.copy(p, folder / p.name)
    (folder / "main.sq").write_text(DRIVER)
    p = run(REAL, "build", folder / "main.sq", "-o", TOOL, env=dict(os.environ, SQUID_CACHE=str(WORK / "cache")))
    if p.returncode:
        sys.exit(p.stdout + p.stderr)


def note(**what):
    with open(LOG, "a") as f:
        f.write(json.dumps(what) + "\n")


def libraries(c):
    """What the driver passes on for the modules of the library that are in there."""
    out = ["-lm"]
    for name, lib in {"sqx_http__send(": "curl", "sqx_net__tls(": "curl", "sqx_ws__connect_tls(": "curl", "sqx_sqlite__open(": "sqlite3", "sqx_gzip_compress(": "z", "sqx_postgres__open(": "pq"}.items():
        if name in c:
            out.append(f"-l{lib}")
    if "-lpq" in out:
        out[-1:] = [f"-L{run('pg_config', '--libdir').stdout.strip()}", "-lpq"]
    return list(dict.fromkeys(out))


def compiled(c_file, flags, shown):
    """The program after its way through the tree: path of the binary."""
    folder = c_file.parent
    step = os.environ.get("NATIVE_STEP", "k")
    other = folder / "again.c"
    p = run(TOOL, step, c_file, other)
    try:
        seen = json.loads(p.stdout)
    except ValueError:
        seen = {"functions": 0, "refused": [f"the tool failed with {p.returncode}: {p.stderr[-600:]}"]}
    if p.returncode in (7, 8):
        seen["refused"].append("ir: " + p.stderr.splitlines()[0])
    note(program=shown, **seen)
    if p.returncode:
        sys.stderr.write(f"native_read: refused\n{p.stdout}{p.stderr}")
        sys.exit(99)
    text = other.read_text(errors="surrogateescape")
    # What the program never set must not look like zero by luck.
    cmd = [os.environ.get("SQUID_CC", "cc"), *FLAGS, "-ftrivial-auto-var-init=pattern", *flags, *os.environ.get("SQUID_CFLAGS", "").split()]
    key = hashlib.sha256((" ".join(cmd) + text).encode(errors="surrogateescape")).hexdigest()[:24]
    out = WORK / "bin" / key
    if not out.exists():
        out.parent.mkdir(exist_ok=True)
        fresh = folder / "a.out"
        p = run(*cmd, "-o", fresh, other, *libraries(text))
        if p.returncode:
            note(program=shown, cc=p.stderr[:2000])
            kept = WORK / f"cc-{key}.c"
            shutil.copy(other, kept)
            sys.stderr.write(f"native_read: the C compiler failed on {kept}\n{p.stderr[:4000]}")
            sys.exit(98)
        os.replace(fresh, out)
    return out


def stand_in(args):
    """`squidc run`, `test` and `build` by way of the tree. Everything else goes to the real one."""
    command = args[0] if args else ""
    if command not in ("run", "test", "build") or "--target" in args or "--emit-c" in args or os.environ.get("SQUID_CC") == "":
        os.execv(REAL, [REAL, *args])
    paths, rest, extra, flags, out = [], [], [], [], None
    i = 1
    while i < len(args):
        a = args[i]
        i += 1
        if a == "--":
            rest = args[i:]
            break
        if a == "-o": out, i = args[i], i + 1
        elif a == "--filter": extra, i = ["--filter", args[i]], i + 1
        elif a in ("--seed", "--samples"): rest, i = rest + [a, args[i]], i + 1
        elif a == "--json" and command == "test": rest = ["--json", *rest]
        elif a == "--sanitize": flags += ["-g", "-DSQ_LEAKS", "-DSQ_UNCONFINED", "-fsanitize=address,undefined", "-fno-sanitize=function", "-fno-sanitize-recover=all"]
        elif a == "--sanitize=thread": flags += ["-g", "-DSQ_TSAN", "-DSQ_UNCONFINED", "-fsanitize=thread"]
        elif a == "--confined": flags.append("-DSQ_CONFINED")
        elif a == "--unconfined": flags.append("-DSQ_UNCONFINED")
        elif a == "--release": pass
        elif a.startswith("-"): os.execv(REAL, [REAL, *args])
        else: paths.append(a)
    if "--samples" in args or "--seed" in args or "--json" in args:
        rest = [x for x in args[1:] if x == "--json"] + [x for j, a in enumerate(args) if a in ("--samples", "--seed") for x in (a, args[j + 1])] + (args[args.index("--") + 1:] if "--" in args else [])
    if command == "build" and out is None:
        os.execv(REAL, [REAL, *args])
    if command != "build":
        flags += ["-DSQ_DEV", "-fno-optimize-sibling-calls"]
    (WORK / "tmp").mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=WORK / "tmp") as folder:
        c_file = pathlib.Path(folder) / "program.c"
        p = subprocess.run([REAL, "test" if command == "test" else "build", "--emit-c", *paths, *extra, "-o", str(c_file)], capture_output=True)
        sys.stdout.buffer.write(p.stdout)
        sys.stderr.buffer.write(p.stderr)
        if p.returncode:
            sys.exit(p.returncode)
        made = compiled(c_file, flags, " ".join([command, *paths]))
    if command == "build":
        shutil.copy(made, out)
        print(out, file=sys.stderr)
        return
    sys.stdout.flush()
    sys.stderr.flush()
    os.execv(made, [str(made), *rest])


# ---- the parts

SUITES = {
    "run": ["run.py", "tests/run"], "std": ["std.py"], "docs": ["docs.py"], "regex": ["regex.py"], "threads": ["threads.py"],
    "libs": ["libs.py"], "libs_numbers": ["libs_numbers.py"], "libs_services": ["libs_services.py"], "libs_media": ["libs_media.py"],
    "libs_packing": ["libs_packing.py"], "confine": ["confine.py"], "cli": ["cli.py"],
    "fuzz": ["fuzz.py"], "flow": ["flow.py"], "http_stress": ["http_stress.py"], "ws": ["ws.py"], "tls": ["tls.py"], "term": ["term.py"],
}


def suite(name, jobs, random_args):
    shim = WORK / "squidc"
    env = dict(os.environ, SQUIDC=str(shim), NATIVE_SQUIDC=REAL, SQUID_TEST_JOBS=str(jobs), SQUID_CACHE=str(WORK / "cache"), NATIVE_WORK=str(WORK))
    if name == "threads":
        # A struct of 256 KB there: clang works on the copies of its bytes for minutes if it is to optimise them.
        env["SQUID_CFLAGS"] = "-O0"
    start = time.time()
    p = run(sys.executable, ROOT / "tests" / SUITES[name][0], *SUITES[name][1:], *(random_args if name in ("fuzz", "flow") else []), cwd=ROOT, env=env)
    lines = (p.stdout + p.stderr).strip().splitlines()
    print(f"{'FAIL' if p.returncode else 'ok  '} {name} ({time.time() - start:.0f} s): {lines[-1] if lines else ''}", flush=True)
    if p.returncode:
        print("\n".join("    " + l for l in lines if not l.startswith("ok"))[:6000], flush=True)
    return p.returncode == 0


def summary(start):
    """How many functions went through, and why others did not."""
    seen, functions, why, failed = {}, 0, {}, 0
    for line in open(LOG).read().splitlines()[start:]:
        x = json.loads(line)
        if "cc" in x:
            failed += 1
            continue
        functions += x["functions"]
        seen[x["program"]] = True
        for r in x["refused"]:
            text = re.sub(r"\d+", "N", r.split(": ", 1)[1].split(" >>> ")[0].split(":")[0])
            why[text] = why.get(text, 0) + 1
    print(f"{functions} functions in {len(open(LOG).read().splitlines()) - start} runs of the reader, {sum(why.values())} refused, {failed} programs that the C compiler did not take")
    for text, n in sorted(why.items(), key=lambda x: -x[1]):
        print(f"    {n} × {text}")
    return not why and not failed


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--squidc":
        return stand_in(sys.argv[2:])
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("parts", nargs="*", default=[])
    parser.add_argument("-j", "--jobs", type=int, default=6)
    parser.add_argument("--count", default="200")
    parser.add_argument("--seed", default="1")
    parser.add_argument("--no-build", action="store_true", help="the tool is there already")
    o = parser.parse_args()
    if not o.no_build:
        build_tool()
        shim = WORK / "squidc"
        shim.write_text(f'#!/bin/sh\nexec "{sys.executable}" "{pathlib.Path(__file__).resolve()}" --squidc "$@"\n')
        shim.chmod(0o755)
    LOG.touch()
    start = len(LOG.read_text().splitlines())
    good = [suite(name, o.jobs, [o.count, o.seed]) for name in (o.parts or ["run", "std", "docs", "fuzz", "flow"])]
    good.append(summary(start))
    sys.exit(not all(good))


main()
