"""From repo root on macOS: python3 bench/cow/run.py BASE_SELF CANDIDATE_SELF"""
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


def run(*args, env):
    return subprocess.run(args, env=env, check=True, capture_output=True, text=True)


def compare(source, folder, compilers):
    expected = None
    rows = []
    for i, compiler in enumerate(compilers):
        env = dict(os.environ, SQUID_CACHE=str(folder / f"cache{i}"), SQUID_NATIVE="no")
        binary = folder / f"{source.stem}{i}"
        run(compiler, "build", source, "-o", binary, env=env)
        rows.append((compiler, env, binary, dict(copies=[], bytes=[], instructions=[], ms=[])))
    for pair in range(6):  # discard warmup
        for compiler, env, binary, samples in rows[::1 if pair % 2 else -1]:
            start = time.perf_counter_ns()
            result = run("/usr/bin/time", "-l", binary, env=env)
            ms = (time.perf_counter_ns() - start) / 1e6
            instructions = int(re.search(r"(\d+)\s+instructions retired", result.stderr)[1])
            answer, data = run(compiler, "profile", "--json", source, env=env).stdout.split("\n", 1)
            if expected is None:
                expected = answer
            assert result.stdout == expected + "\n" and answer == expected
            copies = json.loads(data)["copies"]
            if pair:
                samples["ms"].append(round(ms, 3))
                samples["instructions"].append(instructions)
                samples["copies"].append(sum(x["count"] for x in copies))
                samples["bytes"].append(sum(x["bytes"] for x in copies))
    # Each shared buffer is at least 64 KiB, so every SQ_COPY is counted.
    required = 30000 * 16384 * 8 if source.stem == "live" else 0
    assert rows[1][3]["bytes"] == [required] * 5
    for compiler, _, _, samples in rows:
        print(json.dumps(dict(source=str(source), answer=expected, compiler=compiler, samples=samples,
                              medians={k: median(v) for k, v in samples.items()})), flush=True)


if __name__ == "__main__":
    base, candidate = sys.argv[1:]
    for path in (base, candidate):
        print(path, hashlib.sha256(Path(path).read_bytes()).hexdigest(), flush=True)
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        for name in ("vector", "text", "live"):
            compare(Path("bench/cow") / (name + ".sq"), Path(folder).resolve(), (base, candidate))
