#!/usr/bin/env python3
"""Runs the tests inside every module of the standard library with the sanitizers and the leak count."""
import concurrent.futures as cf, os, pathlib, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
names = sys.argv[1:] or sorted(p.stem for p in (ROOT / "compiler/lib/std").glob("*.sq") if p.stem != "core")


def one(name):
    p = subprocess.run([SQUIDC, "test", "--sanitize", str(ROOT / f"compiler/lib/std/{name}.sq")], capture_output=True, text=True)
    lines = (p.stdout + p.stderr).strip().splitlines()
    return name, p.returncode, lines


bad = 0
with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as ex:
    for name, code, lines in ex.map(one, names):
        if code:
            bad += 1
            print(f"FAIL std/{name}\n  " + "\n  ".join(lines[-25:]))
        else:
            print(f"ok   std/{name}: {lines[-1] if lines else 'nothing to run'}")
sys.exit(bad > 0)
