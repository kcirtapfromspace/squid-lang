# Markdown Rust Example

This is the Phase 26 Rust port of `examples/markdown`. It mirrors the locked
Squid subset with a byte-oriented `convert(src: &[u8]) -> Vec<u8>` pipeline and
uses only Rust `std`.

Run from this directory:

```sh
cargo build --release
./target/release/markdown-rust
```

The runner reads the shared fixtures in `../markdown/fixtures` and writes
`hello.actual.html`, `full.actual.html`, and `edge.actual.html` beside them.

Throughput mode uses the generated `big.md` fixture:

```sh
MARKDOWN_BIG=1 ./target/release/markdown-rust
```

Supported behavior is intentionally the same as the Squid reference:

- Split input on `\n`, strip at most one trailing `\r` per line, and preserve
  mid-line `\r` bytes.
- Treat the leading UTF-8 BOM fixture bytes as literal paragraph content.
- Support ATX headings, paragraphs, exact fenced code blocks, one-level `- `
  lists, `**bold**`, backtick inline code, and `[text](url)` links.
- Escape exactly the same bytes in regular text, code spans/blocks, and href
  attributes as the reference renderer.
- Emit LF line endings and one trailing LF when at least one block renders.
