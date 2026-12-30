"""Keep the load tests alone. Share one worker budget between independent suites."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
INDEPENDENT = ("run", "std", "docs", "lsp", "regex", "libs", "audit")


def suites(names, jobs=4, compiler=None, random_args=()):
    def run(name, workers):
        start = time.monotonic()
        env = dict(os.environ, SQUID_TEST_JOBS=str(workers), SQUID_JOBS="1")
        env.setdefault("SQUID_CACHE", str(ROOT / "tmp" / "tests-cache"))
        if compiler:
            env["SQUIDC"] = str(compiler)
        args = random_args if name in ("fuzz", "flow") else ()
        p = subprocess.run([sys.executable, f"tests/{name}.py", *args], cwd=ROOT,
                           env=env, capture_output=True, text=True)
        lines = (p.stdout + p.stderr).strip().splitlines()
        label = f"{name} ({time.monotonic() - start:.1f}s)"
        if p.returncode:
            print(f"FAIL {label} (exit {p.returncode})", *lines, sep="\n", flush=True)
        else:
            print(f"ok   {label} {lines[-1] if lines else ''}", flush=True)
        return p.returncode == 0

    batch = [name for name in names if name in INDEPENDENT]
    with ThreadPoolExecutor(jobs) as pool:
        good = list(pool.map(lambda name: run(name, 1), batch))
    good.extend(run(name, jobs) for name in names if name not in INDEPENDENT)
    return good
