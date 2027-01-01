"""macOS ARM64, from repo root: python3 bench/simd/time_scan.py BASE CANDIDATE."""
import hashlib
import json
import os
from pathlib import Path
from statistics import median
import struct
import subprocess
import sys
import tempfile
import time


# Like disassemble.py, interpose only in a fresh disposable cache. Start
# timing after selection and compilation, with the original policy and image.
TIMER = """#!/usr/bin/env python3
import subprocess, sys, time
start = time.perf_counter_ns()
p = subprocess.run([sys.argv[0]+".real", *sys.argv[1:]],
                   pass_fds=(int(sys.argv[1]), int(sys.argv[2])))
print(time.perf_counter_ns()-start, file=sys.stderr)
sys.exit(p.returncode)
"""


def execute(cmd, env):
    start = time.perf_counter_ns()
    p = subprocess.run(cmd, env=env, capture_output=True, check=True, text=True)
    return p.stdout, p.stderr, (time.perf_counter_ns()-start)/1e6


def prepare(compiler, folder):
    env = dict(os.environ, SQUID_NATIVE="only", SQUID_CACHE=str(folder))
    out, _, _ = execute([compiler, "run", "bench/simd/scan.sq", "--", "1", "33"], env)
    assert out.strip() == "201"
    runner, = (folder / "build/objects").glob("*/program")
    runner.rename(runner.with_suffix(".real"))
    runner.write_text(TIMER)
    runner.chmod(0o755)
    runner.with_name("size").write_bytes(struct.pack("<Q", runner.stat().st_size))
    return env


def compare(paths, envs, source, args, release):
    commands = []
    for path, env in zip(paths, envs):
        if release:
            exe = str(Path(env["SQUID_CACHE"], "release"))
            _, _, build = execute([path, "build", source, "-o", exe],
                                  dict(env, SQUID_NATIVE="no"))
            print(path, source, "release build ms", build, flush=True)
            commands.append([exe, *args])
        else:
            commands.append([path, "run", source, "--", *args])
    rows = [[], []]
    outputs = set()
    for pair in range(6):
        for i in ([0, 1] if pair % 2 else [1, 0]):
            out, err, wall = execute(commands[i], envs[i])
            outputs.add(out)
            assert len(outputs) == 1 and out.strip(), outputs
            if source.endswith("scan.sq"):
                assert int(out) == 201 * int(args[0]), out
            elif source.endswith("sketch.sq"):
                assert int(out) == 1044 * int(args[0]), out
            run = wall if release else int(err)/1e6
            if pair:
                rows[i].append([round(run, 3), round(wall, 3)])
    med = [median(x[0] for x in row) for row in rows]
    print(json.dumps(dict(source=source, args=args, release=release, load=os.getloadavg(),
                          out=out.strip(), run_and_wall_ms=rows, medians=med,
                          reduction=1-med[1]/med[0])), flush=True)


def main(paths):
    for path in paths:
        print(path, hashlib.sha256(Path(path).read_bytes()).hexdigest(), flush=True)
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        envs = [prepare(path, Path(folder, str(i)).resolve()) for i, path in enumerate(paths)]
        for release in [False, True]:
            for case, args in [("sketch", ["300000"]), ("scan", ["8000", "65537"]),
                               ("scan", ["512", "1048576"]), ("brightness", ["8000"]),
                               ("flags", ["8000"])]:
                if release and case in ("flags", "brightness"):
                    continue
                compare(paths, envs, f"bench/simd/{case}.sq", args, release)


if __name__ == "__main__":
    main(sys.argv[1:])
