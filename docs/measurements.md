# Measurements

What Squid v1 measured in December 2026, on a MacBook with an M5 that also ran the clients.

## A real service

About 1,800 lines that log aircraft: they poll a feed in protobuf over HTTP, keep a SQLite database, serve
web pages, and work with time zones and threads.

| | |
|---|---|
| Building from nothing, as a release | 0.61 s |
| Binary, with the libcurl and SQLite of the system | 0.63 MB |
| Replaying recorded traffic | 0.02 s |
| Memory while serving | 16 MB |

Requests a second on 31 December 2026, medians of five rounds of a second, asked by [`evals/load.c`](../evals/load.c):

| | Connections | SQLite of macOS | SQLite from Homebrew |
|---|---|---|---|
| Health page | 1 | 71,000 | 72,000 |
| | 16 | 227,000 | 234,000 |
| | 64 | 237,000 | 237,000 |
| List page, 75 kB | 1 | 40,000 | 40,000 |
| | 16 | 107,000 | 102,000 |
| | 64 | 109,000 | 107,000 |
| Page read from the database, 5.6 kB | 1 | 23,000 | 26,000 |
| | 16 | 34,000 | 40,000 |
| | 64 | 35,000 | 40,000 |

The MacBook was in use, with a browser that took one core. An earlier version of this page had 240,000, 117,000 and 53,000 at 16 connections, from another load program
and with another page from the database. So the compiler of that day built the service once more, and the two ran in turns: the health and the
list page came out the same, and the one from the database was 11 % faster with the new one. The binary was 0.44 MB then, and the memory 17 MB.

In between, they were 0.95 MB and 26 MB, and this page blamed TLS, HTTP/2 and HTTP/3 for it. That was a guess, and mostly wrong: the new protocols are 0.08 MB. The rest was code for
freeing memory that had been copied into every place that needs it, and freed blocks that no thread used again. Both are repaired; round 33 of [the log](duck-log.md) has the
bytes by module. What remains of the difference are those protocols and other things that the library has learned.

The SQLite that comes with macOS makes two system calls for each row that is looked up, which nothing turns
off. A Mac that reads a lot can be given another one: `SQUID_CFLAGS="-I…/include -L…/lib"`.

The same service also exists in Rust and in Blood. All three pass the same black-box tests, and Squid's and
Blood's answer the same bytes on 231 pages and 4 replays of recorded traffic (2,487 rows). An earlier version
of this page, in the history of the repository, sets the numbers side by side.

## Compression

On the Silesia corpus, a release build of Squid reads the file before starting the timer. The figures
below are medians of seven calls on one thread, in millions of uncompressed bytes per second.
They include frame handling and checksum verification where the input carries a checksum.

| Decoding dickens (10,192,446 bytes) | MB/s |
|---|---:|
| LZ4 | 811 |
| Zstandard | 432 |
| Snappy framed | 431 |
| Brotli | 218 |
| XZ | 55 |

`zstd.compress` searches up to 8 MiB back across blocks. It tries four-byte and seven-byte prefixes,
then checks the next position before committing to a short match. Each 128 KiB block can use its own
Huffman and FSE tables. A block that would grow is stored as raw bytes with a three-byte header.

| Encoding | MB/s | Squid bytes | `zstd -3` bytes |
|---|---:|---:|---:|
| dickens | 107 | 3,888,832 | 3,664,984 |
| mozilla | 140 | 18,977,925 | 18,281,292 |
| mr | 129 | 3,642,549 | 3,548,071 |

With these files in `evals/cache`, `python3 tests/libs_packing.py zstd` checks the frames with
both Squid and the reference decoder. Set `SQUID_CORPUS` to use another directory.
