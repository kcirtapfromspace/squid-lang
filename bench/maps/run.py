#!/usr/bin/env python3
"""Changing an entry of a map or making it: `m.entry(key, start)` next to what was written before it, and next to Rust.

run.py [ROUNDS]   The programs run in turns, the order turned round each time. On a Mac each run is counted by
                  `/usr/bin/time -l`: printed are the median of the processor's cycles with its quartiles, that
                  median over Rust's, the least count of instructions, and last the time on the clock. Cycles and
                  instructions belong to the program alone. The clock does not: with other work on the machine it
                  says more about that work than about the program. Elsewhere only the clock is printed.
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


def run(binary, size):
    """What it printed, milliseconds on the clock, and on a Mac millions of cycles and of instructions."""
    start = time.perf_counter_ns()
    if sys.platform != "darwin":
        out = subprocess.check_output([str(binary), str(size)])
        return out, (time.perf_counter_ns() - start) / 1e6, None, None
    p = subprocess.run(["/usr/bin/time", "-l", str(binary), str(size)], capture_output=True, check=True)
    ms = (time.perf_counter_ns() - start) / 1e6
    count = lambda what: int(re.search(rb"(\d+)\s+" + what, p.stderr)[1]) / 1e6
    return p.stdout, ms, count(b"cycles elapsed"), count(b"instructions retired")


def middle(values):
    q = statistics.quantiles(values, n=4)
    return statistics.median(values), q[0], q[2]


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
            runs = {label: [] for label, _ in progs}
            wanted = None
            for r in range(ROUNDS):
                k = r % len(progs)
                order = progs[k:] + progs[:k]
                for label, binary in order[::-1] if r // len(progs) % 2 else order:
                    out, *counts = run(binary, size)
                    runs[label].append(counts)
                    wanted = wanted or out
                    if out != wanted: sys.exit(f"{name}: {label} printed {out!r}, not {wanted!r}")
            rust = statistics.median(c[1] or c[0] for c in runs["rust"])
            for label, _ in progs:
                ms, ms_low, ms_high = middle([c[0] for c in runs[label]])
                clock = f"{ms:7.1f} ms ({ms_low:6.1f}..{ms_high:6.1f})"
                if runs[label][0][1] is None:
                    print(f"{name:8} {label:9} {clock}   {ms / rust:4.2f} of Rust", flush=True)
                    continue
                cycles, low, high = middle([c[1] for c in runs[label]])
                least = min(c[2] for c in runs[label])
                print(f"{name:8} {label:9} {cycles:6.1f} M cycles ({low:6.1f}..{high:6.1f})   {cycles / rust:4.2f} of Rust   {least:6.1f} M instructions   {clock}", flush=True)

main()
