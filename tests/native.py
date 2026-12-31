#!/usr/bin/env python3
"""Our own machine code with the C compiler forbidden: the programs of tests/run, the tests of the library, squidc itself, and random programs.

    tests/native.py [COUNT] [FIRST_SEED]
"""
from trap_output import matches
import concurrent.futures as cf, os, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
os.chdir(ROOT)
SQUIDC = os.environ.get("SQUIDC_SELF", str(ROOT / "zig-out/bin/squidc-self"))
WORKERS = int(os.environ.get("SQUID_TEST_JOBS", 4))
env = dict(os.environ, SQUID_NATIVE="only", SQUIDC=SQUIDC)
# `env.program` gives a file to start again, and a program in memory has none. Their tests go by way of C.
BY_C = ("config", "env", "term", "tui")


def program(path):
    want = path.with_suffix(".out").read_text()
    try: p = subprocess.run([SQUIDC, "run", path], env=env, capture_output=True, timeout=120)
    except subprocess.TimeoutExpired: return "it does not end"
    err = p.stderr.decode(errors="replace")
    got = p.stdout.decode(errors="replace") + err + (f"exit {p.returncode}\n" if p.returncode else "")
    if got == want or p.returncode == 134 and matches(got, want): return ""
    if "no machine code of ours" in err: return err.strip()[:300]
    a, b = want.splitlines() + ["(end)"], got.splitlines() + ["(end)"]
    at = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), 0)
    return f"line {at + 1}: wanted {a[at]!r}, got {b[at]!r}, exit {p.returncode}"


def module(path):
    p = subprocess.run([SQUIDC, "test", path], env=env, capture_output=True, text=True, errors="replace", timeout=300)
    if path.stem in BY_C: return "" if "asks for its own file" in p.stderr else "it was to be refused"
    return "" if p.returncode == 0 else (p.stdout + p.stderr).strip()[-600:]


def itself():
    with tempfile.TemporaryDirectory() as tmp:
        for name, how in [("ours", dict(env)), ("theirs", None)]:
            cmd = [SQUIDC, "run", "self", "--"] if how else [SQUIDC]
            p = subprocess.run([*cmd, "build", "self", "--emit-c", "-o", f"{tmp}/{name}.c"], env=how, capture_output=True, text=True, timeout=300)
            if p.returncode: return p.stderr[-600:]
        return "" if Path(tmp, "ours.c").read_bytes() == Path(tmp, "theirs.c").read_bytes() else "it writes other C"


def many(what, jobs, one):
    start = time.time()
    with cf.ThreadPoolExecutor(WORKERS) as ex: bad = [(p, why) for p, why in zip(jobs, ex.map(one, jobs)) if why]
    for path, why in bad: print(f"FAIL {path}: {why}")
    print(f"{what}: {len(jobs) - len(bad)} of {len(jobs)} ({time.time() - start:.1f} s)", flush=True)
    return not bad


good = many("programs", sorted(Path("tests/run").glob("*.sq")), program)
good &= many("modules of the library", sorted(p for p in Path("compiler/lib/std").resolve().glob("*.sq") if p.stem != "core"), module)
good &= many("squidc writes the same C", ["self"], lambda _: itself())
for name in ("fuzz", "flow"):
    p = subprocess.run([sys.executable, f"tests/{name}.py", *(sys.argv[1:] or ["200", "1"])], env=env, capture_output=True, text=True)
    print(f"{name}: {(p.stdout.strip().splitlines() or ['nothing'])[-1]}" if p.returncode == 0 else f"FAIL {name}\n{p.stdout[-1500:]}{p.stderr[-500:]}", flush=True)
    good &= p.returncode == 0
sys.exit(not good)
