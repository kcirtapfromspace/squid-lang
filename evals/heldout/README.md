# Twelve programs that nobody tuned for

The programs in [speed/](../speed/README.md) are the ones we worked on until they were fast. A good mean over them says how well we did
that, and little about your program. So these twelve pairs were written without a look at the compiler's code, and they were
committed before one of them was timed. Both sides use the plain, safe form and the same algorithm. Rust is `rustc -O` with overflow checks.

    python3 evals/heldout/run.py --rounds 10 --json out.json
    python3 evals/table.py out.json

## The first run counts

Milliseconds, medians of ten rounds, 30 December 2026, Apple M5 Max, a busy machine. The compiler that was public then came to a mean of **1.21**,
the one with that day's work on the other programs to **1.19**. [All samples](../results/heldout-blind.json).

|  | Squid | Rust | Squid / Rust |
|---|---|---|---|
| wordfreq-structs | 158 | 79.0 | 2.00 |
| matmul | 221 | 128 | 1.73 |
| dijkstra | 163 | 105 | 1.55 |
| lru | 154 | 103 | 1.50 |
| queens | 83.1 | 64.2 | 1.30 |
| particles | 159 | 130 | 1.23 |
| sieve | 123 | 112 | 1.10 |
| life | 118 | 109 | 1.08 |
| huffman | 109 | 108 | 1.01 |
| levenshtein | 122 | 128 | 0.96 |
| calc | 62.6 | 82.7 | 0.76 |
| groupby | 56.8 | 81.5 | 0.70 |

Geometric mean 1.19

So most of what we had gained on the programs we knew did not carry over.

## After we had seen it

From here on the set is not blind any more. We looked at why it lost and changed the compiler and the library, never a program. [All samples](../results/heldout.json).

|  | Squid | Rust | Squid / Rust |
|---|---|---|---|
| dijkstra | 122 | 86.9 | 1.41 |
| queens | 74.8 | 58.3 | 1.28 |
| lru | 107 | 85.7 | 1.25 |
| sieve | 97.1 | 87.1 | 1.11 |
| particles | 123 | 113 | 1.09 |
| life | 102 | 95.4 | 1.07 |
| wordfreq-structs | 74.3 | 69.9 | 1.06 |
| huffman | 95.6 | 95.0 | 1.01 |
| levenshtein | 104 | 111 | 0.94 |
| calc | 57.6 | 73.2 | 0.79 |
| groupby | 52.3 | 70.3 | 0.74 |
| matmul | 25.2 | 106 | 0.24 |

Geometric mean 0.93

- **`matmul` flatters us.** The compiler keeps the rows at hand, and then the C compiler can use vector instructions; Rust checks the index of the row
  at every step. Written with iterators, the Rust program takes 20 ms where ours takes 26. Without this row the mean is 1.05.
- **`dijkstra`, `queens` and `lru` are still 25 to 40 % slower.** Rust's heap and map are `unsafe` inside and tuned for years. Our heap is ordinary Squid with
  every check in it, and our map keeps the order of insertion, which costs a second look into memory. In `queens`, `(x - c).abs()` has to ask whether
  a signed number still fits; the Rust program uses `abs_diff` on unsigned ones, which always does.
- The next honest number needs programs that we have not seen. If you write some, we would like to have them.
