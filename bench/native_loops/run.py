"""From the repo root on macOS arm64, run with BASELINE CANDIDATE paths."""
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import statistics
import subprocess
import sys

cases = [
    ("bench/native_loops/series.sq", 30000000),
    ("bench/native_loops/shared.sq", 1000000),
    ("evals/heldout2/filter.sq", 1000000),
    ("evals/heldout2/heat.sq", 40000),
    ("evals/heldout/sieve.sq", 5000000),
    ("evals/heldout2/ledger.sq", 300000),
]


def run(compiler, source, n, native):
    result = subprocess.run(
        ["/usr/bin/time", "-l", compiler, "run", source, "--", str(n)],
        env=dict(os.environ, SQUID_NATIVE="only" if native else "no"),
        check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    count = re.search(r"(\d+)\s+instructions retired", result.stderr)
    if not count:
        raise RuntimeError(result.stderr)
    return result.stdout, int(count[1])


def main(base, candidate):
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        sys.exit("requires macOS arm64 instruction counters")
    compilers = [base, candidate]
    for compiler in compilers:
        print(compiler, hashlib.sha256(Path(compiler).read_bytes()).hexdigest(), flush=True)
    for source, size in cases:
        expected = {}
        for n in (0, 1, 2, 3, 7, 8, 9, 31, 32, 33, 65, size):
            expected[n], _ = run(candidate, source, n, False)
            for compiler in compilers:
                answer, _ = run(compiler, source, n, True)
                if answer != expected[n]:
                    raise RuntimeError((compiler, source, n, answer, expected[n]))
        rows = {c: dict(zero=[], full=[], delta=[]) for c in compilers}
        for i in range(5):
            for compiler in compilers[::1 if i % 2 else -1]:
                row = rows[compiler]
                for n, key in [(0, "zero"), (size, "full")]:
                    answer, count = run(compiler, source, n, True)
                    if answer != expected[n]:
                        raise RuntimeError((compiler, source, n, answer, expected[n]))
                    row[key].append(count)
                row["delta"].append(row["full"][-1] - row["zero"][-1])
        before, after = [statistics.median(rows[c]["delta"]) for c in compilers]
        print(json.dumps(dict(source=source, size=size, checksum=expected[size].strip(),
                              samples=list(rows.values()), reduction=1-after/before)), flush=True)


if __name__ == "__main__":
    main(*sys.argv[1:])
