#!/usr/bin/env python3
"""Every check, side by side. Says what failed. Options go to the random programs: all.py [COUNT] [FIRST_SEED]"""
import subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
start = time.time()


def run(name, *args):
    p = subprocess.run([sys.executable, str(HERE / f"{name}.py"), *args], capture_output=True, text=True, cwd=HERE.parent)
    lines = (p.stdout + p.stderr).strip().splitlines()
    print(f"ok   {name}: {lines[-1] if lines else ''}" if p.returncode == 0 else f"FAIL {name} (exit {p.returncode})\n" + "\n".join(l for l in lines if not l.startswith("ok")), flush=True)
    return p.returncode == 0


with ThreadPoolExecutor() as pool:
    good = list(pool.map(run, ["run", "std", "cli", "docs", "lsp", "regex", "libs"]))
# These measure time or keep every core busy.
good += [run("fuzz", *(sys.argv[1:] or ["200", "1"])), run("flow", *(sys.argv[1:] or ["200", "1"])), run("threads"), run("audit"), run("prove"), run("prove_fuzz"), run("http_stress"), run("ws"), run("tls"), run("profile"), run("wasm"), run("postgres")]
print(f"{sum(good)} of {len(good)} in {time.time() - start:.0f} s")
sys.exit(not all(good))
