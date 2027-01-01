#!/usr/bin/env python3
"""Our own machine code with the C compiler forbidden: the programs of tests/run, the tests of the library, squidc itself, and random programs.

    tests/native.py [COUNT] [FIRST_SEED]
"""
import concurrent.futures as cf, os, re, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
os.chdir(ROOT)
SQUIDC = os.environ.get("SQUIDC_SELF", str(ROOT / "zig-out/bin/squidc-self"))
WORKERS = int(os.environ.get("SQUID_TEST_JOBS", 4))
env = dict(os.environ, SQUID_NATIVE="only", SQUIDC=SQUIDC)
# `env.program` gives a file to start again, and a program in memory has none. Their tests go by way of C.
BY_C = ("config", "env", "term", "tui")
SKIP = os.environ.get("SQUID_SKIP", "").split()  # Modules whose library this machine does not have.


def program(path):
    want = path.with_suffix(".out").read_text()
    try: p = subprocess.run([SQUIDC, "run", path], env=env, capture_output=True, timeout=120)
    except subprocess.TimeoutExpired: return "it does not end"
    err = p.stderr.decode(errors="replace")
    got = p.stdout.decode(errors="replace") + err + (f"exit {p.returncode}\n" if p.returncode else "")
    # C may put a function into its caller, and then the trap does not name it. Ours names all.
    # It calls no C but the runtime's.
    if path.stem.startswith("to_c"): return "" if "no machine code of ours" in err else "it was to be refused"
    if got == want: return ""
    if "no machine code of ours" in err: return err.strip()[:300]
    a, b = want.splitlines() + ["(end)"], got.splitlines() + ["(end)"]
    at = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), 0)
    return f"line {at + 1}: wanted {a[at]!r}, got {b[at]!r}, exit {p.returncode}"


def module(path):
    p = subprocess.run([SQUIDC, "test", path], env=env, capture_output=True, text=True, errors="replace", timeout=300)
    if path.stem in BY_C: return "" if "asks for its own file" in p.stderr else "it was to be refused"
    return "" if p.returncode == 0 else f"exit {p.returncode}: {(p.stdout + p.stderr).strip()[-600:]}"


def itself():
    with tempfile.TemporaryDirectory() as tmp:
        for name, how in [("ours", dict(env)), ("theirs", None)]:
            cmd = [SQUIDC, "run", "self", "--"] if how else [SQUIDC]
            p = subprocess.run([*cmd, "build", "self", "--emit-c", "-o", f"{tmp}/{name}.c"], env=how, capture_output=True, text=True, timeout=300)
            if p.returncode: return f"{name}: exit {p.returncode}: {p.stderr[-600:]}"
        return "" if Path(tmp, "ours.c").read_bytes() == Path(tmp, "theirs.c").read_bytes() else "it writes other C"


EDGE = """import "std/env"
import "std/io"
import "std/proc"

fn main() !io !env !alloc !panic !proc {
    print(env.args().join("|"))
    eprint("aside")
    print(io.read_line() ?? "no input")
    if env.args().contains("trap") { print([1, 2].get(env.args().len()).unwrap()) }
    if env.args().contains("seven") { proc.exit(7) }
}

test "good" { assert(true) }
test "bad" { assert_eq(1, 2) }
"""


def edges():
    """Both ways in odd surroundings: the same exit code and the same text."""
    with tempfile.TemporaryDirectory() as tmp:
        for name, text in [("edge", EDGE), ("one", 'test "one" { assert(true) }\n')]: Path(tmp, name + ".sq").write_text(text)
        cache = Path(tmp, "cache")
        ways = [dict(env, SQUID_CACHE=str(cache), SQUID_NATIVE=way) for way in ("only", "no")]
        q, edge, one = f"'{SQUIDC}'", f"'{tmp}/edge.sq'", f"'{tmp}/one.sq'"
        p = subprocess.run([SQUIDC, "run", f"{tmp}/edge.sq", "--", "seven"], env=ways[0], input="line\n", capture_output=True, text=True)
        if (p.returncode, p.stdout, p.stderr) != (7, "seven\nline\n", "aside\n"): return f"the program does not even run: {p}"
        cases = [f"{q} run {edge} -- a 'b c' ''", f"echo line | {q} run {edge}", f"{q} run {edge} -- trap", f"{q} run {edge} -- seven",
                 f"{q} run {edge} <&-", f"{q} run {edge} >&-", f"{q} run {edge} 2>&-", f"{q} run {edge} <&- >&- 2>&-", f"{q} test {one} <&-",
                 f"{q} test {one} | true; echo ${{PIPESTATUS[0]}}", f"{q} test {edge} --filter good", f"{q} test {edge}", f"ulimit -n 20; {q} run {edge}"]
        if sys.platform == "darwin": cases.append(f"sandbox-exec -p '(version 1)(allow default)' {q} run {edge}")
        for turn in ("", "nobody can write the cache"):
            if turn: subprocess.run(["chmod", "-R", "a-w", cache])
            for case in cases:
                said = []
                for way in ways:
                    p = subprocess.run(["bash", "-c", case], env=way, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
                    said.append((p.returncode, *(re.sub(r"\([0-9.]+ m?s\)", "", x) for x in (p.stdout, p.stderr))))
                if said[0] != said[1]:
                    subprocess.run(["chmod", "-R", "u+w", cache])
                    return f"{case.replace(SQUIDC, 'squidc').replace(tmp, '')} {turn}\n  ours: {said[0]}\n  by C: {said[1]}"
        subprocess.run(["chmod", "-R", "u+w", cache])
        p = subprocess.run([SQUIDC, "run", "--release", f"{tmp}/edge.sq"], env=ways[0], capture_output=True, text=True)
        return "" if p.returncode == 2 and "no machine code of ours" in p.stderr else "SQUID_NATIVE=only let --release go by C"


def many(what, jobs, one):
    start = time.time()
    with cf.ThreadPoolExecutor(WORKERS) as ex: bad = [(p, why) for p, why in zip(jobs, ex.map(one, jobs)) if why]
    for path, why in bad: print(f"FAIL {path}: {why}")
    print(f"{what}: {len(jobs) - len(bad)} of {len(jobs)} ({time.time() - start:.1f} s)", flush=True)
    return not bad


good = many("programs", sorted(Path("tests/run").glob("*.sq")), program)
good &= many("modules of the library", sorted(p for p in Path("compiler/lib/std").resolve().glob("*.sq") if p.stem not in ("core", *SKIP)), module)
if SKIP: print("left out:", *SKIP)
good &= many("squidc writes the same C", ["self"], lambda _: itself())
good &= many("the same as by C at the edges", ["edges"], lambda _: edges())
for name in ("fuzz", "flow"):
    p = subprocess.run([sys.executable, f"tests/{name}.py", *(sys.argv[1:] or ["200", "1"])], env=env, capture_output=True, text=True)
    print(f"{name}: {(p.stdout.strip().splitlines() or ['nothing'])[-1]}" if p.returncode == 0 else f"FAIL {name}\n{p.stdout[-1500:]}{p.stderr[-500:]}", flush=True)
    good &= p.returncode == 0
sys.exit(not good)
