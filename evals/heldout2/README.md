# Second held-out suite

Each program takes one positive size, generates deterministic input and prints a decimal checksum. Sizes are estimates by work count. Run `python3 run.py` to build, compare outputs and benchmark with the repository's zig-out/bin/squidc.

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
