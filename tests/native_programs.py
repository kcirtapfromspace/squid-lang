#!/usr/bin/env python3
"""Runs the test programs on our own machine code, with the C compiler switched off, and says why any of them does not."""
from trap_output import matches
import collections, concurrent.futures as cf, os, subprocess, sys, time
from pathlib import Path

root = Path(__file__).resolve().parent.parent
os.chdir(root)
SQUIDC = os.environ.get("SQUIDC_SELF", "zig-out/bin/squidc-self")
env = dict(os.environ, SQUID_NATIVE="only")


def one(path):
    want = path.with_suffix(".out").read_text()
    try: p = subprocess.run([SQUIDC, "run", path], env=env, capture_output=True, timeout=60)
    except subprocess.TimeoutExpired: return "wrong", "does not end"
    err = p.stderr.decode(errors="replace")
    got = p.stdout.decode(errors="replace") + err + (f"exit {p.returncode}\n" if p.returncode else "")
    if got == want or (p.returncode == 134 and matches(got, want)): return "ok", ""
    if "no machine code of ours" in err: return "refused", err.strip()[:300]
    a, b = want.splitlines(), got.splitlines()
    at = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    return "wrong", f"line {at + 1}: wanted {(a + ['(end)'])[at]!r}, got {(b + ['(end)'])[at]!r}, exit {p.returncode}"


only = sys.argv[1:]
paths = [p for p in sorted(Path("tests/run").glob("*.sq")) if not only or any(o in p.name for o in only)]
begin, count = time.time(), collections.Counter()
with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 6))) as ex:
    for path, (how, why) in zip(paths, ex.map(one, paths)):
        count[how] += 1
        if how != "ok": print(f"{how:8} {path.stem}: {why}")
print(f"{count['ok']} of {len(paths)} on our own machine code, {count['refused']} refused, {count['wrong']} wrong ({time.time() - begin:.1f} s)")
sys.exit(count["ok"] != len(paths))
