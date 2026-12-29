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
| Building from nothing | 1.8 s | 9.6 s |
| Binary | 0.4 MB | 7 MB |
| Replaying recorded traffic | 0.03 s | 0.05 s |
| Memory while serving | 15 MB | 17 MB |
| Health page, requests a second, 16 connections | 148,000 | 205,000 |
| List page, the same | 94,000 | 99,000 |
| Page read from the database, the same | 37,800 | 54,400 |
| Health page, one connection | 21,300 | 20,900 |

Squid's binary uses the system's libcurl and SQLite; Blood's carries its own.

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

- **Libraries.** About 90 packages by its makers. Squid has 23 modules and no packages: nothing for
  regular expressions, PostgreSQL, Redis, WebSockets, HTTP/2 or QUIC, graphics or terminal interfaces.
- **Targets.** Shared libraries, WebAssembly and, as an experiment, Windows. Squid makes executables for macOS and Linux.
- **Linear types**, for what must be closed exactly once. In Squid a handle closes when its last copy goes.
- **Structured concurrency** with cancellation and a scheduler for tests. Squid has threads, locks,
  channels and events.
- **Services with replaceable handlers**, to give a test a false clock or file system. In Squid you pass a
  function.
- **Tools**: a profiler, a benchmark harness, an installer that manages versions.
- **Speed at the top**: vector instructions, control over allocation, and more requests a second when many
  connections wait for one lock.
- **Users.**

## What Squid has and Blood does not

- Less to learn: no moves, views, shared or linear types. The guide is one page.
- C as the output, readable with `build --emit-c`, for any machine with a C compiler.
- Numbers that never change silently: a conversion that does not fit stops the program.

Both limit in the manifest what a dependency may do.
