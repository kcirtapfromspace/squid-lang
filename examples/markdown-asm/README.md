# Markdown Asm Appendix

This is the Phase 26 appendix port of the Markdown-to-HTML fixture driver in
aarch64 macOS assembly. It is intentionally close to the bottom of the stack:
one `src/main.S`, fixed buffers, manual parser state, and libc calls for all
OS-facing work.

Build and run from this directory:

```sh
make
./bin/markdown-asm
```

The program writes the shared fixture actuals:

- `../markdown/fixtures/hello.actual.html`
- `../markdown/fixtures/full.actual.html`
- `../markdown/fixtures/edge.actual.html`

It also tries the repo-root Squid paths first, so running
`./examples/markdown-asm/bin/markdown-asm` from the repository root works too.

## AArch64 PCS Notes

macOS on Apple Silicon uses the AArch64 procedure call standard at the C ABI
boundary:

- Arguments 1 through 8 are passed in `x0` through `x7`.
- Return values come back in `x0`.
- `bl _symbol` calls a libc function and writes the return address to `x30`.
- The stack pointer is kept 16-byte aligned before calls.
- `x19` through `x28` are callee-saved, so routines that use them save and
  restore them around calls.

Mach-O C symbols have a leading underscore, so libc calls are spelled `_open`,
`_read`, `_write`, `_close`, `_exit`, `_malloc`, `_free`, `_memcpy`,
`_memmove`, and `_strlen`.

## Why Libc

The port uses libc instead of raw Mach system calls because macOS does not
promise a stable public syscall-number ABI. Libc is the supported boundary for
portable user programs on Darwin, and `clang` handles the Mach-O assembly and
link step cleanly.

## Implementation

The parser is streaming rather than AST based. It scans input bytes, splits on
LF, strips at most one terminal CR from each line, and preserves every other
byte. Paragraph text is the only accumulated block; lists and fenced code are
rendered as soon as their block state is known.

Implemented subset:

- ATX headings `# ` through `###### `, with trailing space/tab trim only.
- Paragraphs, joining continuation lines with one ASCII space.
- Fenced code blocks using exact ```` ``` ```` open/close lines.
- One-level unordered lists using consecutive `- ` lines.
- Inline code spans.
- Bold `**text**` spans.
- Inline links `[text](url)`.
- HTML escaping for text, code, and href contexts per the Squid byte contract.
- CRLF normalization and literal mid-line CR preservation.
- BOM bytes treated as literal input bytes.

The source is expected to stay in the 1500-3000 LOC range for a fuller
hand-written assembly port. This appendix is smaller because it uses a streaming
block renderer and fixed 1 MiB input/paragraph buffers plus a 4 MiB output
buffer.

## Limits

The fixed buffers are deliberately pragmatic:

- Input: 1 MiB minus one byte.
- Paragraph accumulation: 1 MiB.
- Output: 4 MiB.

That is enough for the locked `hello`, `full`, and `edge` fixtures. Oversized
inputs are out of scope for the appendix.
