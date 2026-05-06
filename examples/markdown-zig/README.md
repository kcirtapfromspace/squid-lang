# Markdown Zig Port

Zig 0.16 port of the Squid Markdown exemplar in `examples/markdown`.

The implementation keeps the same pipeline shape:

```text
lexer -> parser -> render -> main
```

It implements only the locked Phase 26 subset and treats Markdown as bytes.
Input is split on `\n`, one terminal `\r` is stripped from each line, and any
other `\r` byte is preserved as literal output data. Expected outputs are the
shared fixtures in `examples/markdown/fixtures`.

Build and run from this directory:

```sh
ZIG_GLOBAL_CACHE_DIR=/Users/thinkstudio/squid/.zig-cache/global zig build
./zig-out/bin/markdown-zig
```

The driver writes:

- `examples/markdown/fixtures/hello.actual.html`
- `examples/markdown/fixtures/full.actual.html`
- `examples/markdown/fixtures/edge.actual.html`

When run from `examples/markdown-zig`, the binary uses the same shared fixture
paths via a `../../` fallback.

Throughput mode is enabled with `MARKDOWN_BIG=1`. With no argument it reads the
shared `big.md` fixture and writes `big.actual.html`; with one argument it
writes the sibling `*.actual.html` path.

```sh
MARKDOWN_BIG=1 ./zig-out/bin/markdown-zig
MARKDOWN_BIG=1 ./zig-out/bin/markdown-zig big.md
```
