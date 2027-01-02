#!/usr/bin/env python3
"""Benchmark harness for evals/heldout3 (Squid vs Rust)."""

from __future__ import annotations

import argparse
import json
import math
import os
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SQUIDC = Path(os.environ.get("SQUIDC") or (HERE.parents[1] / "zig-out/bin/squidc"))
RUST_FLAGS = ["-O", "-C", "overflow-checks=on", "-C", "codegen-units=1"]


def run_checked(cmd: list[str], env: dict[str, str] | None = None) -> bytes:
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        out = proc.stdout.decode("utf-8", errors="replace").strip()
        raise RuntimeError(
            f"command failed ({proc.returncode}): {' '.join(cmd)}\nstdout: {out}\nstderr: {err}"
        )
    return proc.stdout


def time_once(binary: Path, size: int) -> tuple[float, bytes]:
    t0 = time.perf_counter()
    proc = subprocess.run(
        [str(binary), str(size)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    dt_ms = (time.perf_counter() - t0) * 1000.0
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"{binary.name} failed ({proc.returncode}): {err}")
    return dt_ms, proc.stdout


def build_pair(name: str, tmpdir: Path, sq_env: dict[str, str]) -> tuple[Path, Path]:
    sq_src = HERE / f"{name}.sq"
    rs_src = HERE / f"{name}.rs"
    if not sq_src.exists():
        raise FileNotFoundError(f"missing Squid source: {sq_src}")
    if not rs_src.exists():
        raise FileNotFoundError(f"missing Rust source: {rs_src}")

    sq_bin = tmpdir / f"{name}-sq"
    rs_bin = tmpdir / f"{name}-rs"

    run_checked([str(SQUIDC), "build", str(sq_src), "-o", str(sq_bin)], env=sq_env)
    run_checked(["rustc", *RUST_FLAGS, str(rs_src), "-o", str(rs_bin)])
    return sq_bin, rs_bin


def bench_one(
    name: str, size: int, rounds: int, tmpdir: Path, sq_env: dict[str, str]
) -> dict[str, object]:
    sq_bin, rs_bin = build_pair(name, tmpdir, sq_env)

    # Warmup and strict stdout verification
    _, sq_out = time_once(sq_bin, size)
    _, rs_out = time_once(rs_bin, size)
    if sq_out != rs_out:
        raise RuntimeError(
            f"stdout mismatch for {name} (size={size}):\n"
            f"  squid: {sq_out!r}\n"
            f"  rust:  {rs_out!r}"
        )

    sq_samples: list[float] = []
    rs_samples: list[float] = []

    for r in range(rounds):
        if r % 2 == 0:
            sq_ms, out_s = time_once(sq_bin, size)
            rs_ms, out_r = time_once(rs_bin, size)
        else:
            rs_ms, out_r = time_once(rs_bin, size)
            sq_ms, out_s = time_once(sq_bin, size)

        if out_s != sq_out or out_r != rs_out:
            raise RuntimeError(f"non-deterministic stdout on round {r} for {name}")
        sq_samples.append(sq_ms)
        rs_samples.append(rs_ms)

    sq_med = statistics.median(sq_samples)
    rs_med = statistics.median(rs_samples)
    ratio = sq_med / rs_med if rs_med > 0.0 else float("inf")

    return {
        "name": name,
        "size": size,
        "squid_ms": round(sq_med, 3),
        "rust_ms": round(rs_med, 3),
        "ratio": round(ratio, 4),
        "squid_samples_ms": [round(x, 3) for x in sq_samples],
        "rust_samples_ms": [round(x, 3) for x in rs_samples],
        "stdout": sq_out.decode("utf-8", errors="replace").strip(),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Run heldout3 Squid vs Rust benchmarks.")
    parser.add_argument("--rounds", type=int, default=10, help="Measurement rounds per benchmark")
    parser.add_argument("--json", dest="json_path", type=str, default=None, help="Write JSON results")
    parser.add_argument("--only", type=str, default=None, help="Run only matching benchmark name(s)")
    args = parser.parse_args()

    if args.rounds < 1:
        print("error: --rounds must be >= 1", file=sys.stderr)
        return 2

    sizes_path = HERE / "sizes.json"
    sizes: dict[str, int] = json.loads(sizes_path.read_text(encoding="utf-8"))

    names = list(sizes.keys())
    if args.only:
        wanted = {part.strip() for part in args.only.split(",") if part.strip()}
        unknown = sorted(wanted - set(names))
        if unknown:
            print(f"error: unknown benchmark(s): {', '.join(unknown)}", file=sys.stderr)
            return 2
        names = [n for n in names if n in wanted]

    results: list[dict[str, object]] = []
    with tempfile.TemporaryDirectory(prefix="squid-heldout3-") as tmp:
        tmpdir = Path(tmp)
        sq_env = dict(os.environ)
        sq_env["SQUID_CACHE"] = str(tmpdir / "squid-cache")

        for name in names:
            res = bench_one(name, int(sizes[name]), args.rounds, tmpdir, sq_env)
            results.append(res)

    ratios = [float(r["ratio"]) for r in results]
    geomean = math.exp(sum(math.log(r) for r in ratios) / len(ratios)) if ratios else 0.0

    print("| Benchmark | Size | Squid (ms) | Rust (ms) | Ratio (Sq/Rs) |")
    print("| --- | ---: | ---: | ---: | ---: |")
    for r in results:
        print(
            f"| {r['name']} | {r['size']} | {r['squid_ms']:.2f} | "
            f"{r['rust_ms']:.2f} | {r['ratio']:.3f}x |"
        )
    print(f"| **Geomean** | | | | **{geomean:.3f}x** |")

    if args.json_path:
        payload = {
            "suite": "heldout3",
            "rounds": args.rounds,
            "squidc": str(SQUIDC),
            "rust_flags": RUST_FLAGS,
            "geomean_ratio": round(geomean, 4),
            "benchmarks": results,
        }
        out_path = Path(args.json_path)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
