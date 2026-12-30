# Five formats on the Silesia corpus

Twelve files, 212 MB: text, programs, databases, pictures, XML. Next to the reference program of each format, on one thread. Times are
medians of four rounds in turns, and the speeds are over all files together. Four is fewer than the ten rounds of our rules, because XZ is slow;
between the fastest and the slowest of the four lie 3 % in the median and at most 8 % in nine of ten rows. 30 December 2026, Apple M5 Max, macOS.
[All samples](../results/compression.json).

    python3 evals/run.py --quick --rounds 4 compression
    python3 evals/table.py evals/results/compression.json

|  |  | packed to | packs MB/s | unpacks MB/s | time to pack / reference | time to unpack / reference |
|---|---|---|---|---|---|---|
| gzip | Reference tool | 32.2 % | 54 | 863 | 1.00 | 1.00 |
| gzip | Squid | 32.2 % | 54 | 841 | 0.99 | 1.03 |
| gzip | Rust | 32.1 % | 59 | 460 | 0.90 | 1.88 |
| gzip | Zig | 32.4 % | 53 | 298 | 1.01 | 2.90 |
| gzip | Blood | 31.5 % | 233 | 1177 | 0.23 | 0.73 |
| gzip | Python | 32.2 % | 52 | 548 | 1.03 | 1.57 |
| zstd | Reference tool | 31.4 % | 395 | 1149 | 1.00 | 1.00 |
| zstd | Squid | 32.7 % | 203 | 497 | 1.95 | 2.31 |
| zstd | Rust | 31.4 % | 398 | 1017 | 0.99 | 1.13 |
| zstd | Blood | 31.1 % | 404 | 1109 | 0.98 | 1.04 |
| zstd | Python | 31.2 % | 324 | 568 | 1.22 | 2.02 |
| lz4 | Reference tool | 47.3 % | 734 | 2563 | 1.00 | 1.00 |
| lz4 | Squid | 46.9 % | 438 | 968 | 1.68 | 2.65 |
| lz4 | Rust | 48.0 % | 751 | 1387 | 0.98 | 1.85 |
| brotli | Reference tool | 28.7 % | 82 | 562 | 1.00 | 1.00 |
| brotli | Squid | 30.0 % | 77 | 220 | 1.07 | 2.56 |
| brotli | Rust | 31.3 % | 75 | 618 | 1.10 | 0.91 |
| xz | Reference tool | 26.3 % | 11 | 121 | 1.00 | 1.00 |
| xz | Squid | 27.7 % | 38 | 62 | 0.28 | 1.95 |
| xz | Rust | 26.3 % | 11 | 125 | 0.99 | 0.97 |
| xz | Python | 26.3 % | 11 | 115 | 0.99 | 1.05 |

The reference programs run as `gzip -6`, `zstd -3`, `lz4 -1`, `brotli -q 5` and `xz -3`, the levels nearest to what our library does; it has one level for each
format of its own. A number under 1 in the last two columns is faster than the reference. MB are millions of bytes of the file as it was.

**The claim holds.** Every file came back, the reference program read what we wrote, and we read what it wrote: 60 pairs of file and format, three
checks each. No file takes five times the reference's time. The worst is 3.7 times, unpacking `webster` from LZ4.

**Where Squid loses:**

- **Unpacking takes 2 to 2.7 times as long** as the reference in the four formats that are written in Squid. The reference programs are C with decades of
  work on just these loops, and ours check every index. Of the Rust programs, LZ4 and Brotli are Rust all the way; `zstd` and `xz` call the C libraries, as
  Python does.
- **Zstandard and LZ4 pack at half to two thirds of the reference's speed**, and Zstandard's result is 4 % larger.
- **Brotli and XZ come out 5 % larger.** XZ is three and a half times as fast at that, because it looks less far for a match. That is another trade, not a win.
- **Our programs hold the whole file in memory**, up to 120 MB in most formats and 305 MB for Brotli, where the reference needs 1 to 33 MB (Brotli: 959 MB).
- **Gzip is not ours.** `std/gzip` calls the system's zlib, so that row compares Apple with Apple. Blood packs it four times as fast.

Zig has no program for the other formats here, and Blood none for LZ4, Brotli and XZ; "no implementation" in the results says so.
