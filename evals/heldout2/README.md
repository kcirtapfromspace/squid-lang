# Twelve more programs that nobody tuned for

The [first twelve](../heldout/README.md) are not blind any more: we saw where they were slow and worked on it. So here are others. Codex chose and wrote them from the
guide alone, was not to look at the compiler or at what we had measured, and was not to time them. They were committed before anybody ran them against a clock. The rules are the same: the plain form
in both languages, the same algorithm, safe code, no packages; Rust with `-O` and overflow checks.

    python3 evals/heldout2/run.py --rounds 10 --json out.json

## The first run counts

Milliseconds, medians of ten rounds, 30 December 2026, Apple M5 Max, with the compiler that was public then (1dd14bd). [All samples](../results/heldout2-blind.json).

|  | Squid | Rust | Squid / Rust |
|---|---|---|---|
| prefixes | 97.3 | 36.1 | 2.70 |
| limiter | 32.7 | 27.1 | 1.21 |
| runs | 39.4 | 36.9 | 1.07 |
| folders | 35.2 | 33.5 | 1.05 |
| replicas | 33.7 | 33.2 | 1.01 |
| packets | 25.4 | 25.1 | 1.01 |
| trials | 39.6 | 39.1 | 1.01 |
| ledger | 22.8 | 23.6 | 0.97 |
| filter | 74.3 | 78.1 | 0.95 |
| heat | 105 | 113 | 0.93 |
| paths | 106 | 114 | 0.93 |
| catalog | 43.1 | 48.6 | 0.89 |

Geometric mean 1.08

On the first twelve the mean was 1.19 before we had looked at them. These are other programs, so the two numbers do not prove that the work in between
carried over, but they do not speak against it.

- **`prefixes` takes 2.7 times as long**, and that is no matter of tuning. Each node of its tree has two links. Rust keeps them inside the node, `[usize; 2]`. Squid has no arrays of fixed size, so
  they are a `Vec` somewhere else in memory, for each node. Without this row the mean is 1.00.
- **`limiter`** takes a client out of a map, changes it and puts it back. Ours looks for the client twice, with `get` and with `clients[id] = bucket`; Rust's `entry(id).or_insert(...)` looks once. (This line said that both search twice. That was wrong, and it is the reason for the row.)
  Maps have `m.entry(key, start)` since then. A copy of the program written with it takes as long as Rust's: 59.5 ms against 59.7, where the program as it stands took 71.5, sixteen rounds in turns on a busy machine. The program here stays as it was written, and so does its row.
- Whoever wrote them wrote down what was awkward: no way to change an entry of a map or make it, many conversions between `u8` and `i64`, no array of two, no swap of two variables, and a search
  for where `args` lives and which effect it has (`!proc`, of all things; since the next day it is `!env`).

## What they do

| Program | Work per size unit |
| --- | --- |
| ledger | Attempt a transfer between two accounts, enforcing available funds. |
| limiter | Apply a per-client token bucket to a timestamped request. |
| catalog | Price an order line against a product map with bulk discounts. |
| replicas | Merge a versioned update into a key-value replica, ignoring stale writes. |
| paths | Normalize a generated file path with dot and parent components. |
| packets | Encode a variable-length integer into a byte stream, then decode the stream. |
| runs | Generate a run of grayscale pixels and run-length encode the combined image. |
| folders | Add a folder with a local byte count and walk the tree to compute subtree totals. |
| prefixes | Insert a network prefix in a binary trie and perform one longest-prefix lookup after construction. |
| trials | Simulate one day of inventory demand in each of four independent worker threads. |
| filter | Apply a 32-tap finite impulse response filter to one more signal sample. |
| heat | Advance a 512-cell rod by one explicit heat diffusion step. |
