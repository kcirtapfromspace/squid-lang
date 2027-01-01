"""Build and verify the suite, then alternate execution order in each pair."""
import argparse
import json
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SQUIDC = HERE.parents[1] / "zig-out/bin/squidc"
RUST_FLAGS = ["-O", "-C", "overflow-checks=on", "-C", "codegen-units=1"]
LANGS = ("squid", "rust")


def build(directory, name, size):
    squid = directory / (name + "-sq")
    rust = directory / (name + "-rs")
    for command in ([SQUIDC, "build", name + ".sq", "-o", squid],
                    ["rustc", *RUST_FLAGS, name + ".rs", "-o", rust]):
        result = subprocess.run(command, cwd=HERE, capture_output=True)
        if result.returncode:
            raise SystemExit(f"{name} failed to build with {Path(command[0]).name}")
    return {"squid": [squid, str(size)], "rust": [rust, str(size)]}


def verify(name, commands):
    expected = subprocess.check_output(commands["squid"])
    if subprocess.check_output(commands["rust"]) != expected:
        raise SystemExit(f"{name} output mismatch")
    return expected


def measure(name, commands, expected, rounds):
    samples = {lang: [] for lang in LANGS}
    for turn in range(rounds):
        for lang in (LANGS if turn % 2 == 0 else LANGS[::-1]):
            start = time.perf_counter_ns()
            output = subprocess.check_output(commands[lang])
            elapsed = time.perf_counter_ns() - start
            if output != expected:
                raise SystemExit(f"{name} {lang} output changed")
            samples[lang].append(elapsed / 1_000_000)
    row = {"output": expected.decode()}
    for lang, times in samples.items():
        row[lang] = dict(samples_ms=times, median_ms=statistics.median(times),
                         min_ms=min(times))
    row["ratio"] = row["squid"]["median_ms"] / row["rust"]["median_ms"]
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", type=int, default=10)
    parser.add_argument("--json", type=Path, metavar="FILE")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    sizes = json.loads((HERE / "sizes.json").read_text())
    rows = {}
    with tempfile.TemporaryDirectory(dir=HERE) as tmp:
        commands = {k: build(Path(tmp), k, n) for k, n in sizes.items()}
        outputs = {k: verify(k, pair) for k, pair in commands.items()}
        print("Program              Squid med/min ms    Rust med/min ms    Squid/Rust")
        for name, pair in commands.items():
            row = measure(name, pair, outputs[name], args.rounds)
            row["size"] = sizes[name]
            rows[name] = row
            columns = [f"{row[l]['median_ms']:9.3f} {row[l]['min_ms']:8.3f}"
                       for l in LANGS]
            print(f"{name:18} {columns[0]} {columns[1]} {row['ratio']:12.4f}",
                  flush=True)
    mean = statistics.geometric_mean(r["ratio"] for r in rows.values())
    print(f"Geometric mean of Squid/Rust ratios {mean:.4f}")
    if args.json:
        report = dict(rounds=args.rounds, programs=rows, geometric_mean=mean)
        args.json.write_text(json.dumps(report, indent=2) + "\n")
    # The claim `fast` in claims/claims.toml. It does not hold, and says so until it does.
    slow = [f"{k} {r['ratio']:.2f}" for k, r in rows.items() if r["ratio"] > 1.5]
    if mean > 1.10 or slow: sys.exit(f"More than 1.10 in the mean, or 1.5 for one: {mean:.2f}; {', '.join(slow)}")


if __name__ == "__main__":
    main()
