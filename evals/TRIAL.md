# Speed and compression trial

## Review the rules first

* **The speed claim has two baselines.** Rule 3 calls overflow checks an extra. The refutation threshold requires checked Rust. Run both, publish both, and use checked Rust for the threshold. The claim about interpreters has no threshold at all. Neither does “small”.
* **Changing the denominator can change the verdict.** Adding JSON documents gives JSON extra votes. Counting threaded cases twice, dropping a failed build or picking only the most favourable inputs also changes the mean. Freeze the manifest and the weights before publishing. The report shows the paired geometric mean over single-threaded inputs, with three votes for JSON. It cannot settle the claim while pidigits is absent.
* **Same output admits less work.** A tree can count implicit leaves, a sort can discard payloads, and a program can print a known answer. Look for allocations at the leaves, actual lookups, complete records and a real JSON parse. Try new sizes and a second corpus before accepting the comparison. The sort here has two integer fields and no payload. The word list repeats ASCII words extracted from one JSON document. It says little about natural-language text or a large vocabulary.
* **Selection can favour the authors.** Older upstream code can face a freshly tuned port. The prohibition on handwritten SIMD and threads favours languages that put these in libraries. C lacks an analogous safe subset. C and Zig use PCRE2, C uses OpenSSL and json-c, and Python uses native libraries for several cases. These are application comparisons. Every local program still needs independent review under rule 1.
* **Startup, libraries and caches matter.** Short subprocess trials charge Python for startup every time. Dynamic libraries and interpreters disappear from stripped executable sizes. A native library can make both size and compilation look cheap. Compiler caches are isolated for timed builds, but installed dependencies, SDKs and the OS file cache remain warm. Peak RSS includes the runtime. Thread pools and available cores differ, and Python threads may share a GIL.
* **ABBA reduces linear drift.** It does little for thermal throttling, correlated samples, filesystem cache effects or jobs that start halfway through. Load average also counts our previous work. “Smaller than the spread” needs a specified spread. Here the larger of the two inclusive IQRs determines ties. A noisy implementation can hide a real loss. Inspect raw paired ratios and repeat close calls on another idle machine.
* **Compression needs a named reference, level and ratio budget.** Fast output that barely compresses can win a throughput test. Library defaults differ and the system gzip CLI varies by host. Squid calls the system zlib through `compiler/lib/runtime/gzip.c` (`deflateInit2`, default level). This tests a binding. Python's zlib may even be the same library. Shared defects could survive both directions. Silesia covers valid inputs only.
* **The other claims need sharper outcomes.** A wrong nonzero exit or an unlocated trap can evade the “silent” definition. A sanitizer finding in an implementation dependency needs attribution. A finite test set cannot prove isolation. Set time and memory budgets in advance, define which effects count as disclosed and count crashes separately from deliberate stops.

## Verification on the shared machine

* A fresh fetch verified 36 of 36 files. The full-size correctness sweep covered 17 inputs for each of Squid, Rust, checked Rust, Zig, Python, Blood and C. Of 119 checks, 97 matched byte for byte, 21 JSON outputs parsed to equal values and one Zig frequency used the other rounding at an exact tie.
* All five gzip drivers passed every direction for each of 12 Silesia files (211,938,580 bytes). That is 180 successful comparisons out of 180, excluding the reference CLI's checks against itself.
* The Zig referee and a locally built stage 1 agreed on 14 of 14 Squid files in each of three modes. The comparison included diagnostics, exit status and the actual files emitted by build and test. The three embedded tests and five harness tests passed.
* No quiet-machine timings or independent review yet. Review the output rules in `run.py`, the adapters in `ports.py` and the profiles below first.

## Running

From the repository root, put `zig-out/bin`, `/opt/homebrew/bin`, Cargo and Zig on PATH. Build Squid with `zig build`. Set `BLOOD`, `ZIG` or `PYTHON` to override individual executables. Blood regex also uses `BLOOD_SRC`, a local Blood checkout containing `pkg/regex` (tested at `af0c69cf4fff921597532bd862dc369fef6f787a`). Cargo runs offline. Its local registry must contain the versions in `run.py` and their dependencies. C needs json-c, libcrypto and PCRE2. Zig regex links PCRE2 too. The harness uses the Python standard library on macOS or Linux.

```sh
python3 evals/fetch.py
# Inspect the programs under evals/cache before running them.
python3 evals/run.py speed --check
python3 evals/run.py compression --check
python3 evals/run.py speed --only nbody --languages squid,rust,python --quick
python3 evals/run.py --rounds 10
python3 evals/run.py report evals/results/FILE.json
python3 evals/test_run.py
```

`--check` builds and verifies without collecting timings. `--quick` reduces speed inputs and defaults to two rounds. Compression always checks all twelve files. `--force` bypasses the one-minute load cutoff of half the logical CPU count. Forced and quick runs are diagnostics. A round runs every eligible program once. Odd rounds use the listed order, even rounds reverse it. Use even counts for balance. `rust` includes `rust-checked` for speed. Request `zig-fast` explicitly. Missing tools are announced. Failed rows stay visible and give a nonzero status. The reserved pidigits row waits for std/bigint.

The runner times process start through exit with file-backed stdin and stdout. It records wall nanoseconds, peak resident bytes per invocation, one from-scratch release build per program and stripped bytes from a copy. Python has neither a native build nor a stripped binary. The JSON records the input parameters, tool versions, command lines, Cargo resolution, source provenance and raw samples. The Markdown orders Squid losses by ratio to the baseline, worst first.

## What to inspect

`pins.json` records SHA-256 and source URLs, including the [Benchmarks Game mirror](https://github.com/Byron/benchmarksgame-cvs-mirror/tree/0077cab4253be9762f35b46bde22b331b3e9c2b4/bench) with its per-case BSD licences. No upstream program is vendored. `ports.py` supplies Zig 0.16 argument, I/O and allocator updates, widens k-nucleotide's display arithmetic, and handles Darwin C headers, the PBM byte and reverse-complement buffer sizing. The pinned upstream files remain unchanged. Locally written programs are marked **ours**. The Squid nbody and tree cases draw on the existing Squid bench work. Some upstream versions use threads, SIMD, unsafe code or incompatible APIs. Review the alternatives before treating any selection as fastest.

All speed rows compare candidates for the same task, with no claim of line-by-line identity. `expected.json` contains SHA-256 of the quick and full Python stdout for each non-JSON task. Threaded cases must reproduce the serial result. For k-nucleotide the full fixture has exactly 301375 T bases out of a million. Both nearest three-place renderings of 30.1375 are accepted and the raw hash is retained. JSON is checked against the input after parsing, preserving array order, booleans and numbers while allowing object order, escape and whitespace changes. Duplicate keys are refused.

* nbody reports both energies, spectral-norm uses ten power iterations, fannkuch-redux reports checksum and maximum, and mandelbrot writes the complete binary PBM. Mandelbrot sizes are multiples of eight.
* Binary trees include the stretch and long-lived trees. The local Rust and Squid programs allocate leaf nodes too. The threaded cases split depths or bands of rows.
* FASTA supplies the inputs to reverse-complement, k-nucleotide and regex-redux. The fixture is generated before measurement. Query scans and full k-mer maps can have very different memory costs.
* Each JSON document has a separate row. Words writes all sorted counts. Sort writes every sorted record. SHA-256 hashes the same generated file as words.
* To add a codec, add its CLI pair to `CODECS` and supply the corresponding language drivers under `compression/`. Drivers read stdin and take `c` or `d`. Tests check self round trip, reference decoding and decoding the reference. Timed decoders all get the same reference stream. Throughput uses uncompressed MiB both ways. Ratio is compressed bytes divided by original bytes. Rust gzip uses flate2's default miniz_oxide backend, Zig uses std.compress.flate and Blood uses std.compress.gzip.

## Profiles to review

These are diagnostic observations on a busy machine. No speed conclusion follows.

* `squidc profile evals/speed/regex-redux.sq` on FASTA 20000 put most samples in `Regex._search` and `Regex._add`. The nine `find_all` scans dominate. Allocator activity is prominent. Inspect the per-position state lists and the cost of constructing matches when only a count is needed.
* `squidc profile evals/speed/words.sq` on 30 repetitions of the word fixture pointed to `HashMap.get`, hashing and `str.words`. The loop probes once to read and again to write, and splitting materializes the words. A single-probe counter update and an iterator would be worth measuring separately.
