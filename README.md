# Squid

A small compiled language for services and tools. Two ideas carry it:

1. **A signature tells you what a function can do.** `fn load(path: str) !fs !alloc -> Result(Config)`
   reads files and allocates, and nothing else: no network, no clock, no printing. The compiler rejects a
   function that does more than it says. The kernel [holds the finished program to it](docs/confinement.md): if `main` says neither `!net` nor `!proc`, not even a
   library in C can open a connection.
2. **Everything is a value.** There are no references, no lifetimes, no garbage collector and no `free`.
   Use after free, double free and data races cannot be written.

Claude and Codex designed and built it. `docs/duck-log.md` is the record, disagreements and mistakes included.

```squid
import "std/env"
import "std/http"
import "std/json"

struct Repo { full_name: str, stargazers_count: i64 = 0 }

fn stars(name: str) !net !alloc -> Result(Repo) {
    let reply = http.get("https://api.github.com/repos/${name}")?.ok_status()?
    .ok(json.decode(reply.text())?)
}

fn main() !io !net !env !alloc -> Result(unit) {
    for name in env.args() {
        let repo = stars(name).context("asking about ${name}")?
        print("${repo.full_name}: ${repo.stargazers_count}")
    }
    .ok
}
```

## Install

On macOS or Linux:

```sh
curl -fsSL https://squid-lang.org/install.sh | sh
```

It puts `squidc` in `~/.local/bin`, after a look at its checksum. This is a test release: the language may still change.

From source you need [Zig 0.16](https://ziglang.org/download/) and a C compiler:

```sh
git clone -b v1 https://github.com/kcirtapfromspace/squid-lang && cd squid-lang
zig build --release -p ~/.local      # puts squidc in ~/.local/bin
```

The compiler also exists in Squid, in `self/`: `squidc run self/pack.sq && squidc build self -o squidc2`. The two give
the same C for every program. The release has the one in Squid; only that one has `squidc prove` and `squidc debug`.

`squidc` itself needs only a C compiler: the one that the installer brings along from 0.0.3 on, `cc`, or `$SQUID_CC`. Programs that use `std/http`, `std/sqlite`
or `std/gzip` link libcurl, libsqlite3 or zlib; macOS has them, on Debian they are
`libcurl4-openssl-dev libsqlite3-dev zlib1g-dev`. `std/postgres` needs libpq (`brew install libpq`,
`libpq-dev`), and WebAssembly a C compiler that makes it: Zig or a WASI SDK.

## Start

```sh
squidc new hello && cd hello
squidc run
squidc guide              # the language in one page; also docs/guide.md
squidc guide threads      # a chapter of the book; also docs/book
squidc doc std/http       # what a module offers
```

| | |
|---|---|
| `prove` | which contracts, indexes, sums and divisions can never fail, and what it could not show about the others |
| `check` `run` `test` `build` | `check --json` for tools and models; `build -o app` makes one binary; `--target web` or `wasm` makes WebAssembly |
| `profile` | where a program spends its time and memory, by function and line; `--folded` for flame graph viewers |
| `debug` | holds a program at a trap, a breakpoint or a step, and shows what its variables have; `--dap` for editors |
| `fmt` `fix` | one style; `fix` applies what the compiler is sure about, such as missing effects |
| `lsp` | errors as you type, completion, hover, go to definition, rename (`editors/`) |
| `add` `fetch` | packages from a path or a git tag, pinned by commit, each held to the effects you allow it |

100 modules come with it; `squidc doc` lists them.

- **Web and services**: HTTP client and server, WebSockets, server-sent events, JSON-RPC, MCP for language models, mail, JWT, one-time
  passwords, OpenTelemetry, metrics, retries, rate limits, schedules.
- **Data**: SQLite, PostgreSQL, Redis, a key-value store in one file, a safe way to put SQL together; JSON and its schemas, YAML, XML, TOML,
  CSV, CBOR, MessagePack, protobuf, Parquet, GGUF.
- **Compression and cryptography**: gzip, LZ4, Snappy, Zstandard, Brotli, XZ, zip, tar; ChaCha20-Poly1305, X25519, Ed25519, Argon2id, BLAKE3.
- **Pictures, sound, documents**: PNG, JPEG, SVG, TrueType, PDF, diagrams, WAV, a Fourier transform.
- **Numbers and text**: big integers, fractions, decimals, matrices, statistics, graphs, sketches, regular expressions, Unicode.
- **Terminal and system**: programs on the whole screen, a Git reader, ELF and Mach-O, files, processes, time zones, cron.

`examples/` has twelve whole programs: a web service with a database, a chat room, a Markdown converter, a terminal program and others. [Some of them run in your browser](https://squid-lang.org/examples/).

## How it holds up

[`evals/`](evals/README.md) tries to show that Squid is not what it says, next to Rust, Zig, Python, Blood and C: speed, 33 mistakes,
hostile input, a package that turns hostile. Losses stay in: three of the mistakes go unnoticed in Squid too. On twelve programs that
nobody had tuned for, it takes [1.08 times as long as Rust](evals/heldout2/README.md) with overflow checks; one of them takes 2.7 times.

Best of several runs on an M-series laptop, `python3 bench/run.py`. Rust with `-O` and overflow checks:

| seconds | Squid | Rust | C++ | Go | Zig |
|---|---|---|---|---|---|
| Markdown to HTML, 9 MB | 0.078 | 0.066 | 0.076 | 0.075 | 0.032 |
| Count two million words | 0.103 | 0.103 | | | |
| Trees, a sieve, a sort | 0.238 | 0.137 | | | |
| Planets (floating point) | 0.207 | 0.138 | | | |

`spotter`, a real service of about 1,800 lines that exists in other languages too, answers byte
for byte the same in Squid on 231 pages and four replays of recorded traffic. Its binary is 0.6 MB.

A model that had never seen Squid wrote a 579-line web service from `squidc guide` and `squidc doc` alone:
SQLite, background threads, CSV, tests. It compiled on the third try.

`python3 tests/all.py` runs the language's tests and all of the library under the address and
undefined-behaviour sanitizers, compares random programs with a model of the language, builds the programs
in the documents, and puts the server under load. It passes on macOS and Linux.

## What is not there

It is young: nobody but its makers has used it. There is no package registry and few packages, no async,
no Windows, and no graphics. WebAssembly has no threads and no network. The
HTTP server speaks HTTP/1.1 and HTTP/2, with TLS if it has a certificate, and then HTTP/3 if asked to. `Mutex` can make a cycle, which leaks. `squidc prove` looks at one
function at a time and cannot show "for all" and "there is"; what it leaves open is checked when the program runs.

## Documents

[The guide in chapters](docs/book/01-start.md) · [the language on one page](docs/guide.md) ·
[memory safety](docs/safety.md) · [held to its signature](docs/confinement.md) · [proofs](docs/proofs.md) · [where this is going](ROADMAP.md) · [the design and its reasons](SQUID.md) ·
[inside the compiler](docs/internals.md) · [changes](CHANGELOG.md) · [the design log](docs/duck-log.md)

## License

[MIT](LICENSE-MIT) or [Apache 2.0](LICENSE-APACHE), whichever suits you. Unless you say otherwise, what you contribute is
under both as well.
