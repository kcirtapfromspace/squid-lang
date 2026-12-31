"""Runs suites: those that only compute side by side, those that measure time or load by themselves.

SQUID_SKIP names suites to leave out. SQUID_TEST_JOBS tells each suite how many workers it may have."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
# These wait more than they work, so they may wait together.
WAITING = ("ws", "tls", "https", "http2", "http3", "postgres")
ALONE = ("http_stress", "profile", "threads")


def suites(names, jobs=None, compiler=None, random_args=()):
    """What each suite says, True or False, without those that SQUID_SKIP names."""
    jobs = jobs or os.cpu_count() or 4

    def run(name, workers):
        start = time.monotonic()
        # One C compiler for each worker.
        env = dict(os.environ, SQUID_TEST_JOBS=str(workers), SQUID_JOBS="1")
        env.setdefault("SQUID_CACHE", str(ROOT / "tmp" / "tests-cache"))
        if compiler:
            env["SQUIDC"] = str(compiler)
        args = random_args if name in ("fuzz", "flow") else ()
        p = subprocess.run([sys.executable, f"tests/{name}.py", *args], cwd=ROOT, env=env, capture_output=True, text=True, errors="replace")
        lines = (p.stdout + p.stderr).strip().splitlines()
        label = f"{name} ({time.monotonic() - start:.0f} s)"
        if p.returncode:
            print(f"FAIL {label}, exit {p.returncode}", *[l for l in lines if not l.startswith("ok")], sep="\n", flush=True)
        else:
            print(f"ok   {label}: {(p.stdout.strip().splitlines() or [''])[-1]}", flush=True)
        return p.returncode == 0

    left_out = os.environ.get("SQUID_SKIP", "").split()
    for name in names:
        if name in left_out:
            print(f"LEFT OUT {name}", flush=True)
    names = [name for name in names if name not in left_out]
    good = []
    with ThreadPoolExecutor(min(4, jobs)) as pool:
        good += pool.map(lambda name: run(name, max(1, jobs // 2)), [n for n in names if n not in WAITING + ALONE])
        good += pool.map(lambda name: run(name, jobs), [n for n in names if n in WAITING])
    return good + [run(name, jobs) for name in names if name in ALONE]
