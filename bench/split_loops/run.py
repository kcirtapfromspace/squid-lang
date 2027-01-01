"""Check vector loops, then compare retired instructions on macOS. No build cache shared with the project."""
import argparse
import hashlib
import json
from pathlib import Path
import os
import re
import statistics
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def run(args, **opts):
    return subprocess.run(args, text=True, check=True, stdout=subprocess.PIPE, **opts).stdout.strip()


def measure(binary, args):
    cmd = [binary, *args]
    if sys.platform != "darwin":
        return run(cmd), None
    p = subprocess.run(["/usr/bin/time", "-l", *cmd], text=True, capture_output=True, check=True)
    count = re.search(r"(\d+)\s+instructions retired", p.stderr)
    if not count:
        raise RuntimeError(p.stderr)
    return p.stdout.strip(), int(count[1])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("compiler", type=Path)
    ap.add_argument("--baseline", type=Path)
    ap.add_argument("--max-ratio", type=float, help="maximum instructions relative to baseline (macOS)")
    opts = ap.parse_args()
    if opts.max_ratio and (not opts.baseline or sys.platform != "darwin"):
        ap.error("--max-ratio requires a macOS baseline")
    compilers = {"new": opts.compiler.resolve()}
    if opts.baseline:
        compilers["base"] = opts.baseline.resolve()
    report = {}
    with tempfile.TemporaryDirectory() as tmp:
        wd = Path(tmp)
        (wd / "size.sq").write_bytes((HERE / "size.sq").read_bytes())
        (wd / "more.sq").write_text(run([sys.executable, HERE / "more.py", "400"]) + "\n")
        for name, cc in compilers.items():
            report[name] = {"version": run([cc, "version"]), "sha256": hashlib.sha256(cc.read_bytes()).hexdigest(), "counts": []}
            env = dict(os.environ, SQUID_CACHE=str(wd / ("cache-" + name)))
            run([cc, "build", wd / "size.sq", "--release", "-o", wd / name], env=env)
            if name == "new":
                run([cc, "build", HERE / "look.sq", "--release", "-o", wd / "look"], env=env)
        for i in range(5):
            for name in (list(compilers) if i % 2 else list(reversed(compilers))):
                answer, count = measure(wd / name, [])
                if answer != "23949303":
                    raise RuntimeError(f"{name}: wrong checksum {answer}")
                report[name]["counts"].append(count)
        if sys.platform == "darwin":
            for row in report.values():
                row["median"] = statistics.median(row["counts"])
            if opts.baseline:
                report["ratio"] = report["new"]["median"] / report["base"]["median"]
        report["bytes"] = [measure(wd / "look", ["x"] * n) for n in range(4)]
        if [out for out, _ in report["bytes"]] != ["3836366784", "2194924480", "2351781312", "1464801504"]:
            raise RuntimeError(f"wrong byte checksums {report['bytes']}")
        print(json.dumps(report, indent=2))
        if opts.max_ratio and report["ratio"] > opts.max_ratio:
            sys.exit("split build exceeds the instruction budget")


if __name__ == "__main__":
    main()
