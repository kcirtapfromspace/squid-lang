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
