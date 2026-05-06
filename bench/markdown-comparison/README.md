# Markdown Comparison Harness

This directory holds the Phase 26 cross-language markdown comparison harness.
R2a only establishes infrastructure; language ports land in later R2 batches.

## Layout

- `run.sh`: discovers available ports, runs correctness checks and benchmarks,
  and writes `results.json`.
- `gen-big.sh`: generates `examples/markdown/fixtures/big.md` from `full.md`
  repeated 100 times with blank-line separators. `big.md` is ignored because it
  is generated benchmark input.
- `scoring/rubric.md`: manual A1..A7 scoring rubric.
- `scoring/score.py`: source-fact helper that emits TODO score JSON. It does
  not auto-score.
- `results.json`: machine-readable benchmark output.
- `results.md`: narrative benchmark report.

## Requirements

Run `zig build` at the repository root before invoking the harness. `run.sh`
requires the prebuilt `zig-out/bin/squidc` and
`zig-out/bin/squidc-markdown-tests`; if either is missing it prints
``run `zig build` first`` and exits `2`.

The harness also detects port toolchains:

- Squid: `zig-out/bin/squidc`, with `zig` for project-clean build timing.
- C++17: `clang++`.
- Zig: `zig`.
- Rust: `rustc` and `cargo`.
- Go: `go`.
- Python: `python3`.
- TypeScript: `node` plus `npx tsc`; run
  `cd examples/markdown-ts && npm install` first for a normal local install.
  The sandbox fallback may use cached npm packages under `${HOME}/.npm`.
- Asm appendix: `clang`.

Missing toolchains are recorded as `not_run` only when the matching port
directory exists.

## Port Contract

Ports live under `examples/markdown-*`. The shared reference fixtures are in
`examples/markdown/fixtures`.

Each port should provide:

- A no-argument runner that reads `hello.md`, `full.md`, and `edge.md`, then
  writes `hello.actual.html`, `full.actual.html`, and `edge.actual.html`.
- A project-clean build command for the measured artifact.
- A big-mode runner or build flag that reads generated `big.md` and writes
  `big.actual.html`.
- Source files only in the port directory, with generated artifacts ignored.

The R2a harness special-cases the existing Squid reference implementation and
leaves future port command slots explicit for R2b/R2c/R2d.

## Measurements

`run.sh` records:

- Project-clean build time in seconds, timed with Python
  `time.monotonic_ns()`.
- E2E runtime with 3 warmups and 30 measured runs.
- Correctness by byte-diffing `hello`, `full`, and `edge` expected HTML against
  the `*.actual.html` outputs.
- Throughput on generated `big.md`, reported in MB/s from the median of 5
  measured runs after 3 warmups.
- Throughput correctness by copying Squid C-emit's `big.actual.html` to the
  generated reference `big.html`, then byte-diffing every other `MARKDOWN_BIG`
  output against that reference. The asm appendix has no big mode.
- RSS via `/usr/bin/time -l`, parsing `maximum resident set size` as bytes and
  normalizing to MiB.
- LOC via `tokei` when available, else `wc -l`.
- LLM token proxy as source bytes divided by 4. This is a rough context-size
  approximation, not a tokenizer.

Project-clean means only per-port generated outputs are removed before timing:
Squid emitted binaries in `examples/markdown/bin`, C++ `bin/`, Zig `zig-out`
and local `.zig-cache`, Rust `target/`, Go `bin/markdown-go`, Python
`__pycache__`, TypeScript `dist/`, and asm `bin/`. Compiler/tool caches are not
cleared, including LLVM/toolchain caches, cargo registry/cache, Zig global or
stdlib cache, Go module/build cache, npm cache, and installed runtimes. A truly
cold run would require rebuilding or isolating the toolchains themselves, which
is out of scope for this comparison.

Timing precision is millisecond-scale. Treat 1ms median differences as noise;
use at least a 5ms threshold for ordering claims.
