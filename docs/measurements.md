# Measurements

What Squid v1 measured in December 2026, on a MacBook with an M5 that also ran the clients.

## A real service

About 1,800 lines that log aircraft: they poll a feed in protobuf over HTTP, keep a SQLite database, serve
web pages, and work with time zones and threads.

| | |
|---|---|
| Building from nothing | 1.9 s |
| Binary, with the libcurl and SQLite of the system | 0.4 MB |
| Replaying recorded traffic | 0.03 s |
| Memory while serving | 16 MB |

Requests a second, medians of five rounds:

| | Connections | SQLite of macOS | SQLite from Homebrew |
|---|---|---|---|
| Health page | 1 | 70,000 | 70,000 |
| | 16 | 240,000 | 243,000 |
| | 64 | 219,000 | 219,000 |
| List page, 75 kB | 1 | 34,000 | 35,000 |
| | 16 | 117,000 | 118,000 |
| | 64 | 129,000 | 130,000 |
| Page read from the database | 1 | 29,000 | 31,000 |
| | 16 | 53,000 | 61,000 |
| | 64 | 55,000 | 62,000 |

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
