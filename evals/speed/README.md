# 18 measurements in six languages

`python3 evals/run.py --rounds 10 speed` builds and measures them. Every program gives the same output before anything is timed. Milliseconds
from start to exit, medians of ten rounds in turns, one computer (Apple M5 Max, macOS), 30 December 2026. All samples, versions and flags are in
[the results](../results/speed.json); `python3 evals/table.py evals/results/speed.json` makes these tables, and `evals/run.py report` shows spread,
memory and size.

|  | Squid | Rust | Zig | Blood | Python | C | Squid / Rust |
|---|---|---|---|---|---|---|---|
| fasta | 50.2 | 42.0 | 18.4 | 45.0 | 319 | 38.0 | 1.20 |
| k-nucleotide | 26.0 | 22.2 | 24.0 | 54.3 | 237 | 21.6 | the same |
| nbody | 19.8 | 17.7 | 16.9 | 12.8 | 1098 | 18.5 | 1.12 |
| regex-redux | 25.9 | 23.4 | 297 |  | 242 | 295 | 1.10 |
| sort | 31.2 | 28.3 | 53.2 | 27.6 | 570 | 93.4 | 1.10 |
| mandelbrot-threaded | 61.6 | 61.2 | 61.4 | 61.7 | 8713 | 45.2 | the same |
| mandelbrot | 149 | 148 | 148 | 123 | 8199 | 117 | 1.01 |
| spectral-norm | 8.4 | 8.6 | 9.6 | 8.6 | 708 | 9.6 | the same |
| binary-trees-threaded | 42.1 | 45.5 | 44.2 | 42.9 | 1102 | 39.8 | the same |
| reverse-complement | 6.2 | 6.7 | 6.2 | 5.6 | 21.7 | 4.8 | 0.92 |
| json/citm_catalog | 6.3 | 7.4 | 7.7 | 5.6 | 26.1 | 10.3 | 0.85 |
| json/canada | 12.7 | 15.1 | 17.3 | 10.8 | 63.6 | 18.8 | 0.84 |
| fannkuch-redux | 102 | 134 | 133 | 127 | 1624 | 159 | 0.76 |
| json/twitter | 4.7 | 6.1 | 6.0 | 4.5 | 22.7 | 6.9 | 0.76 |
| words | 37.5 | 52.7 | 58.3 | 78.3 | 242 | 52.3 | 0.71 |
| binary-trees | 108 | 161 | 157 | 74.0 | 717 | 126 | 0.67 |
| pidigits | 1721 | 3072 | 2635 |  | 2763 |  | 0.56 |
| sha256 | 14.7 | 54.3 | 17.2 | 17.2 | 29.1 | 15.1 | 0.27 |

"Rust" is safe Rust with overflow checks, which promises what Squid promises. "The same" is a difference smaller than the spread.

| Squid takes, as a mean over the programs with one thread | all | without `sha256` and `pidigits` | the other is faster in |
|---|---|---|---|
| next to Rust with overflow checks | 0.83 | 0.93 | 6 of 16 |
| next to Zig, `ReleaseSafe` | 0.76 | 0.77 | 4 of 16 |
| next to Blood | 0.98 | 0.99 | 9 of 14 |
| next to Python | 0.11 | 0.09 | 0 of 16 |
| next to C | 0.72 | 0.71 | 5 of 15 |

**The claim holds**: the mean next to Rust stays under 1.5. Read it with this in mind:

- **These are the programs we worked on.** On the morning of the same day the means were 1.09 and 1.25, and Rust was faster in 11 of 16. We then
  went through the rows where we lost. [Twelve other programs](../heldout/README.md), written without a look at the compiler, said 1.19 at a
  moment when this table already said 0.94. Trust those more.
- **Rust is still faster by 10 to 20 % in five rows**: `fasta`, `k-nucleotide` (within the spread this time), `nbody`, `regex-redux`, `sort`.
- **Blood is faster in 9 of the 14 programs** that we have for it with one thread, though the mean is the same. `binary-trees` takes it 74 ms and us 108:
  Squid counts references.
- **Two rows flatter us.** `std/hash` calls the system's library for `sha256`, on a Mac Apple's, so that row is not Squid's code at all. Rust's `sha2`
  uses the processor's instructions for it only with the feature `asm`, which is off unless you ask. `pidigits` measures
  a library, not a language, and we rewrote ours *because* it lost here: before that it took 14 seconds.
- C is not the fastest in every row because its programs are not all from specialists: `sort` calls `qsort`, `regex-redux` uses PCRE2, as does the one in Zig.
- At the first measurement of all the mean was 1.76, over the 15 inputs that there were then, on a busy machine. The claim was refuted, so we worked on
  what it showed. That is what such a table is for.
- Blood has no whole numbers of any size in its library, and we wrote no C for `pidigits`. Blood's `regex-redux` needs its source tree, which we did not have.
- A browser was open during the run and used about one of eighteen cores.
