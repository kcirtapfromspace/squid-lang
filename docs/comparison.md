# Squid and Blood

Blood is the closest language to Squid: compiled, effects in signatures, values instead of references,
made with models in mind. It comes from another team and is further along. This page says where the two
stand, as of Blood 0.0.24 and Squid v1 in December 2026. Every number and verdict was measured, not read.

## The same service in both

A service of about 1,800 lines that logs aircraft: it polls a feed in protobuf over HTTP, keeps a SQLite
database, serves web pages, and works with time zones and threads. Both versions pass the same black-box
tests, and answer the same bytes on 231 pages and 4 replays of recorded traffic (2,487 rows).

| | Squid | Blood |
|---|---|---|
| Building from nothing | 1.9 s | 9.6 s |
| Binary | 0.4 MB | 7 MB |
| Replaying recorded traffic | 0.03 s | 0.05 s |
| Memory while serving | 16 MB | 17 MB |

Squid's binary uses the system's libcurl and SQLite; Blood's carries its own.

Requests a second, on a MacBook that also ran the clients (medians of five rounds in turns):

| | Connections | Squid | Squid, SQLite from Homebrew | Blood |
|---|---|---|---|---|
| Health page | 1 | 70,000 | 70,000 | 36,000 |
| | 16 | 240,000 | 243,000 | 209,000 |
| | 64 | 219,000 | 219,000 | 221,000 |
| List page, 75 kB | 1 | 34,000 | 35,000 | 24,000 |
| | 16 | 117,000 | 118,000 | 100,000 |
| | 64 | 129,000 | 130,000 | 111,000 |
| Page read from the database | 1 | 29,000 | 31,000 | 21,000 |
| | 16 | 53,000 | 61,000 | 55,000 |
| | 64 | 55,000 | 62,000 | 59,000 |

The SQLite that comes with macOS makes two system calls for each row that is looked up, which nothing turns
off. A Mac that reads a lot can be given another one: `SQUID_CFLAGS="-I…/include -L…/lib"`.

## The same mistakes in both

| Mistake | Squid | Blood |
|---|---|---|
| A function does something its signature does not say | refused | refused |
| An error is ignored | refused | refused |
| A `match` misses a case | refused | refused |
| One variable is changed through two names | refused | refused |
| A thread changes a local variable | refused | refused |
| A missing value is used as if it were there | refused | refused |
| Whole and floating numbers are mixed | refused | refused |
| A list changes while it is read | fine: the loop reads the old one | refused |
| A value is used after it was given away | fine: there is no giving away | refused |
| A sum overflows, an index is out of range | stops with the place | stops with the place |
| `300` becomes a `u8` | stops with the place | gives 44 |
| A value that must be closed is forgotten | cannot be said | refused |

## What Blood has and Squid does not

- **Libraries.** About 90 packages by its makers. Squid has 26 modules and no packages: nothing for
  Redis, HTTP/2 or QUIC, graphics or terminal interfaces.
- **Targets.** Shared libraries and, as an experiment, Windows. Squid makes executables for macOS and Linux,
  and WebAssembly.
- **Linear types**, for what must be closed exactly once. In Squid a handle closes when its last copy goes.
- **Structured concurrency** with cancellation and a scheduler for tests. Squid has threads, locks,
  channels and events.
- **Services with replaceable handlers**, to give a test a false clock or file system. In Squid you pass a
  function.
- **Tools**: a benchmark harness, an installer that manages versions.
- **Speed at the top**: vector instructions and control over allocation.
- **Users.**

## What Squid has and Blood does not

- Less to learn: no moves, views, shared or linear types. The guide is one page.
- C as the output, readable with `build --emit-c`, for any machine with a C compiler.
- Numbers that never change silently: a conversion that does not fit stops the program.

Both limit in the manifest what a dependency may do.
