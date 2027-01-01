#!/usr/bin/env python3
"""Changing an entry of a map or making it: `m.entry(key, start)` next to what was written before it, and next to Rust.

run.py [ROUNDS]   The programs run in turns, the order turned round each time. Printed: the median in milliseconds
                  with its quartiles, the median of each round's time over Rust's in that round, and on a Mac the
                  instructions of one run (the least of three), which a busy machine does not change.
SQUIDC            the compiler; SQUIDC_OLD, if set, builds the `_old` programs once more with that one ("before").
"""
import os, re, statistics, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parents[1] / "zig-out/bin/squidc"))
OLD = os.environ.get("SQUIDC_OLD")
ROUNDS = int(sys.argv[1]) if len(sys.argv) > 1 else 12
# counter: word -> count. stats: a struct read, changed and put back. teams: a place in what may be new.
# fresh: every key is new. eager: a start that has to be made though the key is nearly always there.
SIZES = {"counter": 3000000, "stats": 2000000, "teams": 1200000, "fresh": 1500000, "eager": 2000000}


def sh(*args):
    subprocess.run([str(a) for a in args], check=True, capture_output=True)


def instructions(binary, size):
    """Millions of instructions retired, as `/usr/bin/time -l` of macOS counts them; nothing elsewhere."""
    least = None
    for _ in range(3):
        p = subprocess.run(["/usr/bin/time", "-l", str(binary), str(size)], capture_output=True, text=True)
        m = re.search(r"(\d+)\s+instructions retired", p.stderr)
        if not m: return ""
        least = min(least or int(m[1]), int(m[1]))
    return f"   {least / 1e6:7.1f} M instructions"


def main():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        for name, size in SIZES.items():
            progs = []
            if OLD:
                sh(OLD, "build", HERE / f"{name}_old.sq", "-o", tmp / f"{name}-before")
                progs.append(("before", tmp / f"{name}-before"))
            sh(SQUIDC, "build", HERE / f"{name}_old.sq", "-o", tmp / f"{name}-old")
            sh(SQUIDC, "build", HERE / f"{name}.sq", "-o", tmp / f"{name}-entry")
            sh("rustc", "-O", "-C", "overflow-checks=on", "-C", "codegen-units=1", HERE / f"{name}.rs", "-o", tmp / f"{name}-rs")
            progs += [("old form", tmp / f"{name}-old"), ("entry", tmp / f"{name}-entry"), ("rust", tmp / f"{name}-rs")]
            times = {label: [] for label, _ in progs}
            wanted = None
            for r in range(ROUNDS):
                k = r % len(progs)
                order = progs[k:] + progs[:k]
                for label, binary in order[::-1] if r // len(progs) % 2 else order:
                    start = time.perf_counter_ns()
                    out = subprocess.check_output([str(binary), str(size)])
                    times[label].append((time.perf_counter_ns() - start) / 1e6)
                    wanted = wanted or out
                    if out != wanted: sys.exit(f"{name}: {label} printed {out!r}, not {wanted!r}")
            for label, _ in progs:
                t = times[label]
                q = statistics.quantiles(t, n=4)
                ratios = [a / b for a, b in zip(t, times["rust"])]
                rq = statistics.quantiles(ratios, n=4)
                print(f"{name:8} {label:9} {statistics.median(t):8.1f} ms ({q[0]:7.1f}..{q[2]:7.1f})   {statistics.median(ratios):5.2f} of Rust ({rq[0]:4.2f}..{rq[2]:4.2f}){instructions(dict(progs)[label], size)}", flush=True)


main()
