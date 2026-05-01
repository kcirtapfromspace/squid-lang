# Squid Benchmarks

Phase 6 adds a small native-code benchmark corpus under `bench/`. The goal is a
baseline parity and native-code sanity check, not a definitive performance claim
against C, Rust, or Zig.

## Corpus

| Benchmark | What it exercises |
|---|---|
| `fib` | recursion, integer arithmetic; computes `fib(35)` |
| `sum` | loop and assignment; sums `1..1000000` |
| `matchopt` | generic enum construction and `match` dispatch |
| `wordcount` | `read_file`, `str_len`, `str_at`, byte classification |
| `scan` | file-backed scanner; sums integer tokens from bytes |

Each benchmark has four implementations: Squid, C, Rust, and Zig.

## Methodology

Run manually with LLVM enabled:

```sh
LLVM_CONFIG=/opt/homebrew/opt/llvm@21/bin/llvm-config zig build -Dwith-llvm=true bench
```

The harness:

- compiles each implementation with an optimized native toolchain,
- compiles Squid through `squidc compile <file> -o <out>.ll` and links with
  `clang <out>.ll runtime/squid_runtime.c`,
- runs each binary `N=5` times,
- asserts stdout byte-equality across all four implementations,
- records the minimum wall-clock time and peak RSS,
- writes `bench/results.tsv` and prints a Markdown table.

`zig build bench` is intentionally not part of `zig build test`; it depends on
host `cc`, `rustc`, `zig`, and `clang`.

## Results

This Round 2 implementation did not run the benchmark command. The acceptance
instructions explicitly reserve `zig build bench` as manual. The committed
`bench/results.tsv` contains the schema header and will be overwritten by the
first manual benchmark run.

| benchmark | impl | min time (ns) | peak RSS (bytes) |
|---|---:|---:|---:|
| _pending manual run_ | _pending_ | _pending_ | _pending_ |

Until a manual run populates the table, the claim is limited to compile/test
coverage and codegen parity fixtures, not measured performance.
