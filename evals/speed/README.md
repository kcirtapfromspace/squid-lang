# 18 measurements in six languages

`python3 evals/run.py --rounds 10 speed` builds and measures them. Every program gives the same output before anything is timed. Milliseconds
from start to exit, medians of ten rounds in turns, one computer (Apple M5 Max, macOS), 30 December 2026. All samples, versions and flags are in
[the results](../results/speed.json); `python3 evals/run.py report evals/results/speed.json` shows spread, memory and size.

| | Squid | Rust | Zig | Blood | Python | C | Squid / Rust |
|---|---|---|---|---|---|---|---|
| regex-redux | 69.1 | 23.3 | 297 |  | 240 | 297 | 2.97 |
| binary-trees-threaded | 86.7 | 46.2 | 45.1 | 43.0 | 1107 | 39.5 | 1.88 |
| k-nucleotide | 41.6 | 22.2 | 25.0 | 55.2 | 249 | 22.1 | 1.87 |
| sort | 49.4 | 28.9 | 53.1 | 27.8 | 573 | 94.0 | 1.71 |
| words | 88.4 | 53.5 | 58.6 | 80.9 | 247 | 52.7 | 1.65 |
| spectral-norm | 11.2 | 8.5 | 9.9 | 8.8 | 731 | 9.8 | 1.32 |
| binary-trees | 180 | 160 | 157 | 71.5 | 716 | 126 | 1.13 |
| fasta | 48.0 | 42.9 | 19.0 | 45.4 | 332 | 38.1 | 1.12 |
| nbody | 19.8 | 17.7 | 17.0 | 13.1 | 1100 | 18.5 | 1.11 |
| json/canada | 17.1 | 15.7 | 17.7 | 11.2 | 65.1 | 19.5 | 1.09 |
| json/citm_catalog | 8.2 | 7.5 | 7.6 | 5.5 | 26.0 | 10.3 | 1.09 |
| mandelbrot-threaded | 61.7 | 61.2 | 62.1 | 61.9 | 8742 | 45.1 | the same |
| mandelbrot | 149 | 148 | 148 | 123 | 8472 | 117 | 1.01 |
| reverse-complement | 6.7 | 7.1 | 6.5 | 5.5 | 22.2 | 5.2 | the same |
| json/twitter | 5.5 | 6.0 | 6.1 | 4.5 | 23.0 | 6.8 | 0.91 |
| fannkuch-redux | 105 | 134 | 133 | 127 | 1689 | 160 | 0.78 |
| pidigits | 1721 | 3067 | 2633 |  | 2767 |  | 0.56 |
| sha256 | 15.9 | 55.0 | 17.7 | 17.5 | 29.4 | 15.5 | 0.29 |

"Rust" is safe Rust with overflow checks, which promises what Squid promises. What Cargo builds by itself is as fast, within 5 % in every row.

| Squid takes, as a mean over the programs with one thread | all | without `sha256` and `pidigits` |
|---|---|---|
| next to Rust with overflow checks | 1.09 | 1.25 |
| next to Zig, `ReleaseSafe` | 1.00 | 1.03 |
| next to Blood | 1.25 | 1.28 |
| next to C | 0.96 | 0.95 |
| next to Python | 0.14 | 0.12 |

**The claim holds**: the mean next to Rust stays under 1.5. Read it with this in mind:

- **Squid is slower than Rust in 12 of 18 rows**, one of them by 1 %, and takes three times as long in `regex-redux`. `std/regex` never takes exponential time, and is written in
  Squid. Rust's `regex` has had more than ten years of work. Counting in a map (`k-nucleotide`, `words`) looks each key up twice.
- **Blood is faster in 11 of the 14 programs** that we have for it with one thread. `binary-trees` takes it 71 ms and us 180: Squid counts references.
- **Two rows flatter us.** `std/hash` calls the system's library for `sha256`, on a Mac Apple's, so that row is not Squid's code at all. Rust's `sha2`
  uses the processor's instructions for it only with the feature `asm`, which is off unless you ask. `pidigits` measures
  a library, not a language, and we rewrote ours the same day *because* it lost here: before that it took 14 seconds.
- C is not the fastest in every row because its programs are not all from specialists: `sort` calls `qsort`, `regex-redux` uses PCRE2.
- `binary-trees-threaded` takes 1.9 times as long as Rust. Once a program has started a thread, its counts of references change
  atomically, which costs more, and trees are all references.
- At the first measurement the mean was 1.76, over the 15 inputs that there were then, on a busy machine. The claim was refuted, so we worked on what it showed:
  regular expressions, reading numbers, sorting, maps. That is what such a table is for. It also means that these programs are now the ones
  we know best, and yours may do worse.
- Blood has no whole numbers of any size in its library, and we wrote no C for `pidigits`. Blood's `regex-redux` needs its source tree, which we did not have.
