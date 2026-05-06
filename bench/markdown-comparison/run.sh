#!/usr/bin/env bash
set -euo pipefail

# Prerequisites:
# - Run `zig build` at the repository root first; this harness requires the
#   prebuilt `zig-out/bin/squidc` and `zig-out/bin/squidc-markdown-tests`.
# - TypeScript expects `cd examples/markdown-ts && npm install` before a normal
#   run. In this sandbox the fallback can use cached npm packages under
#   `${HOME}/.npm`, but the npm cache is a tool cache, not a project artifact.
# - Build timings are project-clean, not truly cold: per-port build outputs are
#   removed, while compiler/tool caches are intentionally preserved.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HARNESS="$ROOT/bench/markdown-comparison"
BUILD_DIR="$HARNESS/.build"
RESULTS="$HARNESS/results.json"
SCORES="$HARNESS/scoring/scores.json"

export ROOT BUILD_DIR

if ! command -v python3 >/dev/null 2>&1; then
    echo "python3 is required to write results.json"
    exit 2
fi
PYTHON_BIN="$(command -v python3)"
export PYTHON_BIN

if [ ! -x "$ROOT/zig-out/bin/squidc" ] || [ ! -x "$ROOT/zig-out/bin/squidc-markdown-tests" ]; then
    echo 'run `zig build` first'
    exit 2
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"/{bench,build,correctness,logs,rss}

now_ns() {
    "$PYTHON_BIN" -c 'import time; print(time.monotonic_ns())'
}

json_write_timing() {
    local out="$1" name="$2" rc="$3" start="$4" end="$5"
    python3 - "$out" "$name" "$rc" "$start" "$end" <<'PY'
import json
import sys

out, name, rc, start, end = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
elapsed_ms = (end - start) / 1_000_000.0
with open(out, "w") as f:
    json.dump({"name": name, "status": "ok" if rc == 0 else "fail", "returncode": rc, "ms": elapsed_ms}, f, indent=2, sort_keys=True)
    f.write("\n")
PY
}

time_once() {
    local name="$1"; shift
    local out="$BUILD_DIR/build/$name.json"
    local log="$BUILD_DIR/logs/$name.log"
    local start end rc
    start="$(now_ns)"
    set +e
    "$@" >"$log" 2>&1
    rc=$?
    set -e
    end="$(now_ns)"
    json_write_timing "$out" "$name" "$rc" "$start" "$end"
    return "$rc"
}

bench_run_n() {
    local name="$1" warmups="$2" runs="$3"; shift 3
    local out="$BUILD_DIR/bench/$name.json"
    local log="$BUILD_DIR/logs/$name.log"
    local times=()
    local rc=0 t0 t1 i

    : >"$log"
    for i in $(seq 1 "$warmups"); do
        set +e
        "$@" >/dev/null 2>&1
        rc=$?
        set -e
        if [ "$rc" -ne 0 ]; then
            break
        fi
    done

    if [ "$rc" -eq 0 ]; then
        for i in $(seq 1 "$runs"); do
            t0="$(now_ns)"
            set +e
            "$@" >/dev/null 2>&1
            rc=$?
            set -e
            t1="$(now_ns)"
            if [ "$rc" -ne 0 ]; then
                break
            fi
            times+=( "$(( t1 - t0 ))" )
        done
    fi

    python3 - "$out" "$name" "$warmups" "$runs" "$rc" "${times[@]}" <<'PY'
import json
import math
import statistics
import sys

out, name = sys.argv[1], sys.argv[2]
warmups, runs, rc = int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
times = [float(v) / 1_000_000.0 for v in sys.argv[6:]]
data = {
    "name": name,
    "status": "ok" if rc == 0 and len(times) == runs else "fail",
    "returncode": rc,
    "warmups": warmups,
    "runs_requested": runs,
    "runs_completed": len(times),
    "times_ms": times,
    "median_ms": None,
    "stddev_ms": None,
}
if times:
    data["median_ms"] = statistics.median(times)
    mean = sum(times) / len(times)
    data["stddev_ms"] = math.sqrt(sum((x - mean) ** 2 for x in times) / len(times))
with open(out, "w") as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write("\n")
PY
    return "$rc"
}

# bench_run <name> <command...>
# 3 warmup runs, 30 timed runs, output median + stddev in ms.
bench_run() {
    local name="$1"; shift
    bench_run_n "$name" 3 30 "$@"
}

run_with_timeout() {
    local seconds="$1"; shift
    python3 - "$seconds" "$@" <<'PY'
import subprocess
import sys

timeout = float(sys.argv[1])
cmd = sys.argv[2:]
try:
    proc = subprocess.run(cmd, timeout=timeout)
except subprocess.TimeoutExpired:
    sys.exit(124)
sys.exit(proc.returncode)
PY
}

remove_actuals() {
    rm -f "$ROOT"/examples/markdown/fixtures/{hello,full,edge,big}.actual.html
}

check_correctness() {
    local name="$1"
    python3 - "$ROOT" "$BUILD_DIR/correctness/$name.json" <<'PY'
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
out = Path(sys.argv[2])
fixtures = root / "examples" / "markdown" / "fixtures"
data = {}
for stem in ("hello", "full", "edge"):
    expected = fixtures / f"{stem}.html"
    actual = fixtures / f"{stem}.actual.html"
    if actual.exists():
        try:
            actual.chmod(0o644)
        except OSError:
            pass
    data[stem] = "pass" if actual.exists() and expected.read_bytes() == actual.read_bytes() else "fail"
out.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
PY
}

rss_run() {
    local name="$1"; shift
    local out="$BUILD_DIR/rss/$name.stderr"
    set +e
    /usr/bin/time -l "$@" >/dev/null 2>"$out"
    local rc=$?
    set -e
    if ! grep -q "maximum resident set size" "$out"; then
        "$PYTHON_BIN" - "$out" "$@" <<'PY'
import platform
import resource
import subprocess
import sys

out = sys.argv[1]
cmd = sys.argv[2:]
proc = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
if platform.system() != "Darwin":
    rss *= 1024
with open(out, "w") as f:
    f.write(f"{rss} maximum resident set size\n")
sys.exit(proc.returncode)
PY
        rc=$?
    fi
    printf '%s\n' "$rc" >"$BUILD_DIR/rss/$name.rc"
}

write_squid_big_main() {
    cat >"$ROOT/examples/markdown/.bench-big-main.sq" <<'SQ'
import "./render"

fn main() !fs !alloc -> i64 {
    let a = c_allocator()
    return match read_file(a, "examples/markdown/fixtures/big.md") {
        Result.ok(src) => {
            defer str_free(a, src)
            let html = convert(src)
            defer str_free(a, html)
            match write_file(a, "examples/markdown/fixtures/big.actual.html", html) {
                Result.ok(_) => 0,
                Result.err(_) => 2,
            }
        },
        Result.err(_) => 1,
    }
}
SQ
}

build_squid_c_big() {
    mkdir -p "$ROOT/examples/markdown/bin"
    rm -f "$ROOT/examples/markdown/bin/markdown-squid-c-big"
    "$ROOT/zig-out/bin/squidc" emit-c "$ROOT/examples/markdown/.bench-big-main.sq" -o "$BUILD_DIR/squid-big.c"
    clang -O2 "$BUILD_DIR/squid-big.c" "$ROOT/runtime/squid_runtime.c" -I"$ROOT/runtime" -o "$ROOT/examples/markdown/bin/markdown-squid-c-big"
}

build_typescript() {
    cd "$ROOT/examples/markdown-ts"
    rm -rf dist
    rm -f "$BUILD_DIR/build/typescript.note"
    if run_with_timeout 20 npx tsc -p .; then
        printf 'npx tsc -p .\n' >"$BUILD_DIR/build/typescript.note"
        return 0
    fi

    local npm_cache="${NPM_CONFIG_CACHE:-${HOME}/.npm}"
    local cached_tsc=""
    local cached_types=""
    local candidate
    for candidate in "$npm_cache"/_npx/*/node_modules/typescript/bin/tsc; do
        if [ -x "$candidate" ]; then
            cached_tsc="$candidate"
            break
        fi
    done
    for candidate in "$npm_cache"/_npx/*/node_modules/@types; do
        if [ -d "$candidate/node" ]; then
            cached_types="$candidate"
            break
        fi
    done
    if [ -x "$cached_tsc" ] && [ -d "$cached_types" ]; then
        printf 'npx tsc timed out/unavailable; used cached TypeScript compiler and @types under %s.\n' "$npm_cache" >"$BUILD_DIR/build/typescript.note"
        node "$cached_tsc" -p . --typeRoots "$cached_types"
        return $?
    fi
    printf 'npx tsc failed and cached fallback under %s was unavailable; run `cd examples/markdown-ts && npm install` first.\n' "$npm_cache" >"$BUILD_DIR/build/typescript.note"
    return 1
}

cd "$ROOT"
"$HARNESS/gen-big.sh" >/dev/null
write_squid_big_main

mkdir -p "$ROOT/examples/markdown/bin"

time_once squid-interp true || true
# Project-clean build timings remove only generated outputs owned by each port.
# Compiler/tool caches such as LLVM, cargo registry, Zig global cache, Go module
# cache, and npm cache are intentionally preserved.
time_once squid-c-emit bash -lc 'cd "$ROOT" && mkdir -p examples/markdown/bin && rm -f examples/markdown/bin/markdown-squid-c && zig-out/bin/squidc emit-c examples/markdown/main.sq -o "$BUILD_DIR/squid-main.c" && clang -O2 "$BUILD_DIR/squid-main.c" runtime/squid_runtime.c -Iruntime -o examples/markdown/bin/markdown-squid-c' || true
build_squid_c_big >"$BUILD_DIR/logs/squid-c-emit-big.log" 2>&1 || true
time_once cpp bash -lc 'cd "$ROOT/examples/markdown-cpp" && make clean && make' || true
time_once zig bash -lc 'cd "$ROOT/examples/markdown-zig" && rm -rf zig-out .zig-cache && ZIG_GLOBAL_CACHE_DIR="$ROOT/.zig-cache/global" zig build -Doptimize=ReleaseFast' || true
time_once rust bash -lc 'cd "$ROOT/examples/markdown-rust" && cargo clean && cargo build --release' || true
time_once go bash -lc 'cd "$ROOT/examples/markdown-go" && rm -f bin/markdown-go && GOCACHE=/private/tmp/squid-go-build-cache go build -o bin/markdown-go .' || true
time_once python bash -lc 'cd "$ROOT/examples/markdown-python" && find . -type d -name __pycache__ -prune -exec rm -rf {} + && "$PYTHON_BIN" -m py_compile main.py lexer.py parser.py render.py' || true
time_once typescript build_typescript || true
time_once asm bash -lc 'cd "$ROOT/examples/markdown-asm" && make clean && make' || true

run_port() {
    local name="$1"; shift
    remove_actuals
    bench_run "$name-e2e" "$@" || true
    check_correctness "$name"
    rss_run "$name" "$@"
}

run_big() {
    local name="$1"; shift
    rm -f "$ROOT/examples/markdown/fixtures/big.actual.html"
    bench_run_n "$name-big" 3 5 "$@" || true
    if [ -f "$ROOT/examples/markdown/fixtures/big.actual.html" ]; then
        cp "$ROOT/examples/markdown/fixtures/big.actual.html" "$BUILD_DIR/correctness/$name.big.actual.html"
    fi
}

run_port squid-interp bash -lc 'cd "$ROOT" && zig-out/bin/squidc-markdown-tests run examples/markdown/main.sq'
run_big squid-interp bash -lc 'cd "$ROOT" && zig-out/bin/squidc-markdown-tests run examples/markdown/.bench-big-main.sq'

run_port squid-c-emit bash -lc 'cd "$ROOT" && ./examples/markdown/bin/markdown-squid-c >/dev/null'
run_big squid-c-emit bash -lc 'cd "$ROOT" && ./examples/markdown/bin/markdown-squid-c-big >/dev/null'

run_port cpp bash -lc 'cd "$ROOT/examples/markdown-cpp" && ./bin/markdown-cpp'
run_big cpp bash -lc 'cd "$ROOT/examples/markdown-cpp" && MARKDOWN_BIG=1 ./bin/markdown-cpp'

run_port zig bash -lc 'cd "$ROOT/examples/markdown-zig" && ./zig-out/bin/markdown-zig'
run_big zig bash -lc 'cd "$ROOT/examples/markdown-zig" && MARKDOWN_BIG=1 ./zig-out/bin/markdown-zig'

run_port rust bash -lc 'cd "$ROOT/examples/markdown-rust" && ./target/release/markdown-rust'
run_big rust bash -lc 'cd "$ROOT/examples/markdown-rust" && MARKDOWN_BIG=1 ./target/release/markdown-rust'

run_port go bash -lc 'cd "$ROOT/examples/markdown-go" && ./bin/markdown-go'
run_big go bash -lc 'cd "$ROOT/examples/markdown-go" && MARKDOWN_BIG=1 ./bin/markdown-go'

run_port python bash -lc 'cd "$ROOT/examples/markdown-python" && "$PYTHON_BIN" main.py'
run_big python bash -lc 'cd "$ROOT/examples/markdown-python" && MARKDOWN_BIG=1 "$PYTHON_BIN" main.py'

run_port typescript bash -lc 'cd "$ROOT/examples/markdown-ts" && node dist/main.js'
run_big typescript bash -lc 'cd "$ROOT/examples/markdown-ts" && MARKDOWN_BIG=1 node dist/main.js'

run_port asm bash -lc 'cd "$ROOT/examples/markdown-asm" && ./bin/markdown-asm'
python3 - "$ROOT" "$BUILD_DIR/bench/asm-big.json" <<'PY'
import json
import sys

out = sys.argv[2]
with open(out, "w") as f:
    json.dump({"name": "asm-big", "status": "not_available", "reason": "R2d asm appendix has no MARKDOWN_BIG throughput mode.", "median_ms": None, "stddev_ms": None}, f, indent=2, sort_keys=True)
    f.write("\n")
PY

python3 - "$ROOT" "$BUILD_DIR" <<'PY'
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
build_dir = Path(sys.argv[2])
correctness_dir = build_dir / "correctness"
ref = correctness_dir / "squid-c-emit.big.actual.html"
ports = ["squid-interp", "squid-c-emit", "cpp", "zig", "rust", "go", "python", "typescript"]
big_expected = root / "examples" / "markdown" / "fixtures" / "big.html"

if ref.exists():
    big_expected.write_bytes(ref.read_bytes())

for port in ports:
    actual = correctness_dir / f"{port}.big.actual.html"
    if not ref.exists():
        data = {"status": "fail", "reason": "missing Squid C-emit big reference"}
    elif not actual.exists():
        data = {"status": "fail", "reason": "missing big.actual.html after throughput run"}
    elif actual.read_bytes() == ref.read_bytes():
        data = {"status": "pass", "reference": "squid-c-emit"}
    else:
        data = {"status": "fail", "reason": "throughput correctness fail", "reference": "squid-c-emit"}
    (correctness_dir / f"{port}-big.json").write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")

(correctness_dir / "asm-big.json").write_text(
    json.dumps({"status": "not_available", "reason": "R2d asm appendix has no MARKDOWN_BIG throughput mode."}, indent=2, sort_keys=True) + "\n"
)
PY

python3 - "$ROOT" "$BUILD_DIR" "$RESULTS" "$SCORES" <<'PY'
from __future__ import annotations

import glob
import json
import math
import os
import platform
import re
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(sys.argv[1])
BUILD_DIR = Path(sys.argv[2])
RESULTS = Path(sys.argv[3])
SCORES = Path(sys.argv[4])


def read_json(path: Path, default=None):
    if not path.exists():
        return default
    return json.loads(path.read_text())


def cmd_version(argv: list[str], timeout: float = 5.0) -> str | None:
    if shutil.which(argv[0]) is None:
        return None
    try:
        proc = subprocess.run(argv, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return "present (version timed out)"
    except Exception:
        return "present"
    lines = proc.stdout.splitlines()
    return lines[0].strip() if lines else "present"


def cpu_name() -> str:
    try:
        proc = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=2)
        return proc.stdout.strip() or "Apple M-series"
    except Exception:
        return "Apple M-series"


def files_for(patterns: list[str]) -> list[Path]:
    out: list[Path] = []
    for pattern in patterns:
        out.extend(Path(p) for p in glob.glob(str(ROOT / pattern), recursive=True))
    return sorted(p for p in out if p.is_file() and "node_modules" not in p.parts and "dist" not in p.parts and "target" not in p.parts)


def loc(paths: list[Path]) -> int:
    return sum(len(path.read_text(errors="ignore").splitlines()) for path in paths)


def source_bytes(paths: list[Path]) -> int:
    return sum(path.stat().st_size for path in paths)


def size_sum(paths: list[Path]) -> int | None:
    existing = [p for p in paths if p.exists()]
    if not existing:
        return None
    return sum(p.stat().st_size for p in existing)


def binary_size(spec: dict) -> int | None:
    if spec["port"] == "squid-interp":
        return None
    if spec["port"] == "python":
        return source_bytes(files_for(["examples/markdown-python/*.py"]))
    if spec["port"] == "typescript":
        return size_sum(sorted(Path(p) for p in glob.glob(str(ROOT / "examples/markdown-ts/dist/**/*.js"), recursive=True)))
    path = spec.get("binary")
    return (ROOT / path).stat().st_size if path and (ROOT / path).exists() else None


def rss_mb(path: Path) -> float | None:
    if not path.exists():
        return None
    text = path.read_text(errors="replace")
    match = re.search(r"(\d+)\s+maximum resident set size", text)
    return None if not match else int(match.group(1)) / (1024.0 * 1024.0)


def status_from(path: Path) -> str:
    data = read_json(path, {})
    return data.get("status", "missing")


def median_from(path: Path) -> float | None:
    data = read_json(path, {})
    return data.get("median_ms")


def stddev_from(path: Path) -> float | None:
    data = read_json(path, {})
    return data.get("stddev_ms")


def build_ms(port: str) -> float | None:
    data = read_json(BUILD_DIR / "build" / f"{port}.json", {})
    return data.get("ms") if data.get("status") == "ok" else None


def throughput_mbs(port: str) -> float | None:
    ms = median_from(BUILD_DIR / "bench" / f"{port}-big.json")
    if not ms or ms <= 0:
        return None
    bytes_in = (ROOT / "examples/markdown/fixtures/big.md").stat().st_size
    return bytes_in / ((ms / 1000.0) * 1024.0 * 1024.0)


def big_correctness_status(port: str) -> str:
    data = read_json(BUILD_DIR / "correctness" / f"{port}-big.json", {})
    return data.get("status", "missing")


def throughput_status(port: str) -> str:
    status = status_from(BUILD_DIR / "bench" / f"{port}-big.json")
    big_status = big_correctness_status(port)
    if status == "ok" and big_status == "fail":
        return "throughput_correctness_fail"
    return status


score_data = read_json(SCORES, {"ports": {}})
score_ports = score_data.get("ports", {})

specs = [
    {"port": "squid-interp", "language": "Squid interp", "source": ["examples/markdown/*.sq"], "binary": None, "deps": "squidc-markdown-tests interpreter runner", "unsafe": "Explicit allocator and defer calls; interpreter/runtime own execution details."},
    {"port": "squid-c-emit", "language": "Squid C emit", "source": ["examples/markdown/*.sq"], "binary": "examples/markdown/bin/markdown-squid-c", "deps": "single native binary linked with squid_runtime.c", "unsafe": "Squid source is allocator-visible; emitted C/runtime contains manual memory machinery."},
    {"port": "cpp", "language": "C++17", "source": ["examples/markdown-cpp/src/*.cpp", "examples/markdown-cpp/src/*.hpp"], "binary": "examples/markdown-cpp/bin/markdown-cpp", "deps": "libc++/standard library", "unsafe": "Manual byte indexing plus std::string/std::vector ownership; no raw new/delete in converter."},
    {"port": "zig", "language": "Zig", "source": ["examples/markdown-zig/src/*.zig"], "binary": "examples/markdown-zig/zig-out/bin/markdown-zig", "deps": "single native binary", "unsafe": "Allocator ownership is explicit; arena temporaries and caller-owned rendered buffer."},
    {"port": "rust", "language": "Rust", "source": ["examples/markdown-rust/src/*.rs"], "binary": "examples/markdown-rust/target/release/markdown-rust", "deps": "single native binary", "unsafe": "No unsafe blocks observed; ownership enforced by Rust."},
    {"port": "go", "language": "Go", "source": ["examples/markdown-go/*.go"], "binary": "examples/markdown-go/bin/markdown-go", "deps": "Go runtime in native binary", "unsafe": "GC-managed slices/strings; byte indexing is bounds-checked."},
    {"port": "python", "language": "Python", "source": ["examples/markdown-python/*.py"], "binary": None, "deps": "python3 standard library", "unsafe": "GC-managed bytes/list objects; no manual memory management."},
    {"port": "typescript", "language": "TypeScript", "source": ["examples/markdown-ts/src/*.ts"], "binary": None, "deps": "node runtime; compiled JS in dist", "unsafe": "GC-managed Buffer slices; byte indexing is explicit but runtime-checked."},
    {"port": "asm", "language": "aarch64 asm appendix", "source": ["examples/markdown-asm/src/*.S"], "binary": "examples/markdown-asm/bin/markdown-asm", "deps": "macOS libc", "unsafe": "Manual registers, fixed buffers, libc calls, and explicit branch error paths."},
]

ports = {}
for spec in specs:
    port = spec["port"]
    src_files = files_for(spec["source"])
    bytes_value = source_bytes(src_files)
    score = score_ports.get(port, {})
    axes = score.get("axes")
    total_14 = score.get("total_14")
    correctness = read_json(BUILD_DIR / "correctness" / f"{port}.json", {})
    note = None
    if port == "typescript" and (BUILD_DIR / "build" / "typescript.note").exists():
        note = (BUILD_DIR / "build" / "typescript.note").read_text().strip()
    ports[port] = {
        "language": spec["language"],
        "loc": loc(src_files),
        "files": len(src_files),
        "source_bytes": bytes_value,
        "tokens": int(round(bytes_value / 4.0)),
        "build_ms": 0.0 if port == "squid-interp" else build_ms(port),
        "build_status": "ok" if port == "squid-interp" else status_from(BUILD_DIR / "build" / f"{port}.json"),
        "build_note": note,
        "run_e2e_ms_median": median_from(BUILD_DIR / "bench" / f"{port}-e2e.json"),
        "run_e2e_ms_stddev": stddev_from(BUILD_DIR / "bench" / f"{port}-e2e.json"),
        "run_status": status_from(BUILD_DIR / "bench" / f"{port}-e2e.json"),
        "throughput_mbs": throughput_mbs(port),
        "throughput_status": throughput_status(port),
        "throughput_correctness": big_correctness_status(port),
        "rss_mb": rss_mb(BUILD_DIR / "rss" / f"{port}.stderr"),
        "binary_bytes": binary_size(spec),
        "deps": spec["deps"],
        "unsafe_surface": spec["unsafe"],
        "correctness": correctness,
        "axes": axes,
        "total_14": total_14,
        "score_reasoning": score.get("reasoning"),
    }

host = {
    "os": f"{platform.system()} {platform.release()}",
    "arch": platform.machine(),
    "cpu": cpu_name(),
    "tools": {
        "clang": cmd_version(["clang", "--version"]),
        "clang++": cmd_version(["clang++", "--version"]),
        "zig": cmd_version(["zig", "version"]),
        "rustc": cmd_version(["rustc", "--version"]),
        "cargo": cmd_version(["cargo", "--version"]),
        "go": cmd_version(["go", "version"]),
        "python3": cmd_version(["python3", "--version"]),
        "node": cmd_version(["node", "--version"]),
        "npx": cmd_version(["npx", "--version"]),
        "hyperfine": cmd_version(["hyperfine", "--version"]),
    },
}

out = {
    "schema_version": 1,
    "captured_at": datetime.now(timezone.utc).isoformat(),
    "host": host,
    "methodology": {
        "timing": "custom bash timing with python time.monotonic_ns",
        "timer_precision": "timings are reported in milliseconds; 1ms median differences are not significant and ordering claims should use at least a 5ms threshold",
        "build_semantics": "project-clean build: per-project generated artifacts are removed, but compiler/tool caches are not cleared",
        "preserved_caches": ["LLVM/toolchain caches", "cargo registry/cache", "Zig global/stdlib cache", "Go module/build cache", "npm cache", "installed runtimes/toolchains"],
        "e2e_runs": 30,
        "e2e_warmups": 3,
        "throughput_runs": 5,
        "throughput_warmups": 3,
        "throughput_input": "examples/markdown/fixtures/big.md = full.md repeated 100 times",
        "throughput_correctness": "Squid C-emit big output is copied to big.html and used as the byte-equal reference for all MARKDOWN_BIG ports",
        "throughput_units": "bytesIn / (median seconds * 1024 * 1024)",
        "rss": "/usr/bin/time -l maximum resident set size bytes / 1024 / 1024; fallback writes Python resource.getrusage(RUSAGE_CHILDREN).ru_maxrss when time -l is sandbox-blocked",
        "tokens": "rough LLM proxy: source bytes / 4",
    },
    "ports": ports,
}
RESULTS.write_text(json.dumps(out, indent=2, sort_keys=True) + "\n")
print(f"wrote {RESULTS}")
PY
