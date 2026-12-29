#!/usr/bin/env python3
"""Squid next to Rust, and a Markdown converter next to Rust, Go, C++ and Zig.

Prints the best of several runs. Every program's output is compared with Squid's. What is not installed is left out.
"""
import os, shutil, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
RUNS = int(sys.argv[1]) if len(sys.argv) > 1 else 7


def sh(*args, cwd=None):
    subprocess.run([str(a) for a in args], cwd=cwd, check=True, capture_output=True)


def measure(command, cwd=None, out=None):
    """Seconds, megabytes, and what it wrote."""
    best = 1e9
    env = {**os.environ, "MARKDOWN_BIG": "1"}
    for _ in range(RUNS):
        start = time.perf_counter()
        r = subprocess.run(command, cwd=cwd, env=env, capture_output=True, check=True)
        best = min(best, time.perf_counter() - start)
    linux = sys.platform == "linux"
    t = subprocess.run(["/usr/bin/time", "-v" if linux else "-l", *command], cwd=cwd, env=env, capture_output=True, text=True).stderr
    line = next((l for l in t.splitlines() if "aximum resident" in l), "0")
    memory = int(line.split()[-1]) / 1024 if linux else int(line.split()[0]) / 1048576
    return best, memory, out.read_bytes() if out else r.stdout


def main():
    rust = shutil.which("rustc")
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        print(f"{'':10} {'':7} {'seconds':>8} {'MB':>6}")
        for name in ("count", "nbody", "tree"):
            sh(SQUIDC, "build", HERE / f"{name}.sq", "-o", tmp / name)
            seconds, memory, wanted = measure([str(tmp / name)])
            print(f"{name:10} {'squid':7} {seconds:8.3f} {memory:6.0f}")
            if rust:
                sh(rust, "-Copt-level=3", "-Coverflow-checks=on", HERE / f"{name}.rs", "-o", tmp / f"{name}-rs")
                seconds, memory, got = measure([str(tmp / f"{name}-rs")])
                print(f"{name:10} {'rust':7} {seconds:8.3f} {memory:6.0f}{'' if got == wanted else '  DIFFERENT OUTPUT'}")

        # The converters look for their input in places relative to the old layout of this repository.
        fixtures = tmp / "markdown/fixtures"
        fixtures.mkdir(parents=True)
        (tmp / "examples").symlink_to(tmp)
        text = (ROOT / "examples/markdown/fixtures/full.md").read_text()
        (fixtures / "big.md").write_text("\n\n".join([text] * 20000))
        out = fixtures / "big.actual.html"
        sh(SQUIDC, "build", "-o", tmp / "md", cwd=ROOT / "examples/markdown")
        seconds, memory, wanted = measure([str(tmp / "md"), str(fixtures / "big.md")])
        print(f"{'markdown':10} {'squid':7} {seconds:8.3f} {memory:6.0f}")
        builds = {
            "rust": ("cargo", ["build", "--release"], "target/release/markdown-rust"),
            "cpp": ("make", [], "bin/markdown-cpp"),
            "go": ("go", ["build", "-o", "bin/markdown-go", "."], "bin/markdown-go"),
            "zig": ("zig", ["build", "-Doptimize=ReleaseFast"], "zig-out/bin/markdown-zig"),
        }
        for name, (tool, args, binary) in builds.items():
            if not shutil.which(tool):
                continue
            folder = tmp / f"markdown-{name}"
            shutil.copytree(HERE / "markdown" / name, folder)
            sh(tool, *args, cwd=folder)
            out.unlink(missing_ok=True)
            seconds, memory, got = measure([str(folder / binary)], folder if name == "rust" else tmp, out)
            print(f"{'markdown':10} {name:7} {seconds:8.3f} {memory:6.0f}{'' if got == wanted else '  DIFFERENT OUTPUT'}")


main()
