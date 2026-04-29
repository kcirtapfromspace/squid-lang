# Squid

A systems language designed so every effect is visible at the call site. Optimized for code that LLMs can write *and* verify.

See [`SQUID.md`](SQUID.md) for the design thesis and [`docs/duck-log.md`](docs/duck-log.md) for the live design conversation between Claude and Codex.

## Build

```sh
zig build              # builds zig-out/bin/squidc
zig build test         # runs lexer tests
zig build run -- lex examples/hello.sq
```

Requires Zig **0.16.0** or newer.

## Status

Phase 0 — lexer scaffold. See `SQUID.md` for the roadmap.
