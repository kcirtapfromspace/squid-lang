# Heldout3 Benchmark Suite (Squid vs Rust)

This directory contains 12 self-contained algorithmic and systems benchmarks comparing Squid against Rust (`rustc -O -C overflow-checks=on -C codegen-units=1`).

## Blind Authoring Protocol

All 12 Squid/Rust benchmark pairs in `evals/heldout3/` were authored **strictly blind** using only `docs/guide.md`, `docs/book/*.md`, and `squidc doc`:

- No compiler internals, self-hosted code, existing benchmark suites, or prior evaluation results were read or inspected.
- Neither Squid nor Rust implementations were timed, profiled, or tuned during authoring.
- Verification prior to the first measurement run consisted solely of clean compilation (zero warnings/errors) and byte-for-byte identical stdout between Squid and Rust on each benchmark's `sizes.json` input.
- Both languages implement the exact same algorithm, PRNG (`SplitMix64`), data structures, and checked/wrapping arithmetic semantics using safe, idiomatic code with no external crates or FFI.

## Programs

| # | Program | Domain | Algorithm & Data Structures | Default `size` |
| --- | --- | --- | --- | ---: |
| 1 | `dijkstra_grid` | Graph / shortest paths | Multi-source Dijkstra over a CSR weighted 2D road grid with highway shortcuts using a binary min-heap on `Vec` | `320` |
| 2 | `expr_eval` | Text / parsing / tokenization | Lexer (`str` slicing), recursive-descent parser into a recursive enum AST, and tree evaluator over synthetic expressions | `20000` |
| 3 | `interval_sweep` | Interval / scheduling / sweep-line | Struct sorting (`sort_by`), overlapping span merge, sweep-line bandwidth peak & integral, and binary-search point queries | `150000` |
| 4 | `multi_pattern` | String / pattern matching | Aho-Corasick trie (`Vec` of nodes with `[i64; 16]` transitions), BFS failure links, and multi-pattern haystack scan | `2000000` |
| 5 | `lz77_codec` | Compression / encoding | LZSS/LZ77 hash-chain sliding-window compressor, overlapping-match decompressor, and exact roundtrip verification | `300000` |
| 6 | `pagerank_csr` | Numerical / linear algebra | Pull-based CSR sparse matrix-vector multiply (`Vec<f64>`) with dangling mass redistribution over 24 PageRank iterations | `40000` |
| 7 | `lru_cache` | Cache / eviction DS | Index-backed doubly-linked list (`Vec` + free list) and `HashMap(i64, i64)` under a hot/cold Zipf-like get/put/remove workload | `300000` |
| 8 | `segtree_range` | Tree / spatial index | Recursive lazy-propagation segment tree supporting range-add, point-set, range-sum, and range-max queries | `80000` |
| 9 | `proto_frames` | Protocol state machine | Chunked streaming binary frame parser, lookup-table CRC32 (`[u32; 256]`), preamble resync, and connection lifecycle FSM | `40000` |
| 10 | `par_prime_sieve` | Concurrency / multi-threading | 4-thread parallel L1-segmented odd prime sieve (`std/task` vs `std::thread` + `Arc`) with cross-boundary twin-prime stats | `24000000` |
| 11 | `merkle_proofs` | Cryptography / Merkle tree | Pure-arithmetic SHA-256 (`[u32; 8]` digests), binary Merkle tree construction, inclusion proof verification, and tamper checks | `16384` |
| 12 | `myers_diff` | Diff / dynamic programming | Myers O(ND) shortest edit script with compact flat trace, backward traceback, and patch roundtrip verification | `1200` |

## Running

```sh
python3 evals/heldout3/run.py --rounds 10 --json /tmp/heldout3.json
```

## First Timing Run

Measured on Apple Silicon macOS (10 alternating rounds, median wall-clock, `squidc build` from `main` @ `35e11b0` vs `rustc -O -C overflow-checks=on -C codegen-units=1`, raw samples in `evals/results/heldout3-blind.json`). No benchmark was modified after timing.

| Benchmark | Size | Squid (ms) | Rust (ms) | Ratio (Sq/Rs) |
| --- | ---: | ---: | ---: | ---: |
| `dijkstra_grid` | 320 | 122.67 | 67.54 | 1.816x |
| `expr_eval` | 20000 | 33.78 | 29.66 | 1.139x |
| `interval_sweep` | 150000 | 59.26 | 39.94 | 1.484x |
| `multi_pattern` | 2000000 | 33.68 | 30.68 | 1.098x |
| `lz77_codec` | 300000 | 13.77 | 11.27 | 1.222x |
| `pagerank_csr` | 40000 | 29.06 | 24.91 | 1.167x |
| `lru_cache` | 300000 | 22.97 | 20.65 | 1.112x |
| `segtree_range` | 80000 | 142.23 | 69.92 | 2.034x |
| `proto_frames` | 40000 | 17.93 | 16.63 | 1.078x |
| `par_prime_sieve` | 24000000 | 13.76 | 12.72 | 1.082x |
| `merkle_proofs` | 16384 | 78.52 | 75.89 | 1.035x |
| `myers_diff` | 1200 | 35.43 | 25.60 | 1.384x |
| **Geomean** | | | | **1.273x** |

**Verdict against the `fast` claim (`<= 1.10x` geomean, `<= 1.50x` max):** **Does not hold.** All 12 benchmarks compiled cleanly and produced byte-for-byte identical stdout; 8 of 12 ran within `1.03x–1.22x` of Rust, while `segtree_range` (`2.034x`), `dijkstra_grid` (`1.816x`), `interval_sweep` (`1.484x`), and `myers_diff` (`1.384x`) point to the main remaining codegen/runtime gaps (recursive/indexed `mut Vec` access, binary-heap swaps, and comparator `sort_by`).
