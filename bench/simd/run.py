"""macOS arm64, from repo root: python3 bench/simd/run.py BASELINE CANDIDATE."""
import hashlib
import json
import os
from pathlib import Path
import re
from statistics import median
import subprocess
import sys
import tempfile
import time


def run(compiler, cache, source, n):
    start = time.perf_counter()
    p = subprocess.run(["/usr/bin/time", "-l", compiler, "run", source, "--", str(n)],
                       env=dict(os.environ, SQUID_NATIVE="only", SQUID_CACHE=cache),
                       check=True, capture_output=True, text=True)
    ms = (time.perf_counter() - start) * 1000
    count = int(re.search(r"(\d+)\s+instructions retired", p.stderr)[1])
    return p.stdout, count, round(ms, 3)


def main(base, candidate):
    paths = [base, candidate]
    for path in paths:
        print(path, hashlib.sha256(Path(path).read_bytes()).hexdigest(), flush=True)
    with tempfile.TemporaryDirectory(dir="tmp") as root:
        caches = [str(Path(root, str(i)).resolve()) for i in range(2)]
        for source, size in [("bench/simd/brightness.sq", 8000),
                             ("bench/simd/flags.sq", 8000),
                             ("bench/native_loops/series.sq", 30000000)]:
            expected = {}
            rows = [[], []]
            for pair in range(6):
                for i in (range(2) if pair % 2 else (1, 0)):
                    samples = []
                    for n in (0, size):
                        out, count, ms = run(paths[i], caches[i], source, n)
                        assert out == expected.setdefault(n, out), (source, n, out)
                        samples.append((count, ms))
                    if pair:
                        rows[i].append(samples)
            medians = [[median(full[k] - zero[k] for zero, full in row) for k in range(2)]
                       for row in rows]
            print(json.dumps(dict(source=source, size=size, output=expected[size].strip(),
                                  samples=rows, medians=medians,
                                  reduction=1-medians[1][0]/medians[0][0])), flush=True)


if __name__ == "__main__":
    main(*sys.argv[1:])
