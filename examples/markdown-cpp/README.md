# Markdown C++17 Port

This is the C++17 Phase 26 port of `examples/markdown`, the locked Squid
Markdown-to-HTML exemplar.

## Build

```sh
cd examples/markdown-cpp
make
```

The Makefile uses:

```sh
clang++ -std=c++17 -O2 -Wall -Wextra -Werror -o bin/markdown-cpp src/*.cpp
```

## Run

```sh
./bin/markdown-cpp
```

The driver is fixture-based and takes no arguments. It reads the same committed
fixtures as the Squid implementation and writes `*.actual.html` beside them:

- `examples/markdown/fixtures/hello.md`
- `examples/markdown/fixtures/full.md`
- `examples/markdown/fixtures/edge.md`

For the benchmark throughput fixture:

```sh
MARKDOWN_BIG=1 ./bin/markdown-cpp
```

That mode reads `examples/markdown/fixtures/big.md` and writes
`examples/markdown/fixtures/big.actual.html`.

## Supported Subset

- ATX headings: 1-6 leading `#` bytes followed by one ASCII space.
- Paragraphs: nonblank lines join with a single ASCII space.
- Bold: `**text**` renders as `<strong>text</strong>`.
- Inline code: backtick spans render as `<code>`.
- Fenced code: exact ``` fences, with unclosed fences running to EOF.
- Unordered lists: consecutive `- ` lines, one level only.
- Links: `[text](url)` with URL ending at the first `)`.
- HTML escaping follows the Squid byte contract for text, code, and href modes.

Unsupported Markdown syntax is rendered according to the literal line rules in
`examples/markdown/README.md`.

## Idiomatic Notes

The implementation uses `std::string`, `std::string_view`, and `std::vector`
only. Input and output files are opened in binary mode, line splitting is
byte-based, and no locale APIs are used.
