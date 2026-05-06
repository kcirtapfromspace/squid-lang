# Markdown Python Port

This directory contains the Python 3.11+ port of the locked Squid Markdown example.
It uses only the Python standard library and keeps the core conversion path byte-strict:

```python
def convert(src: bytes) -> bytes
```

Run from this directory:

```sh
python3 main.py
```

The driver uses the same hardcoded shared fixture paths as the Squid example and writes:

- `examples/markdown/fixtures/hello.actual.html`
- `examples/markdown/fixtures/full.actual.html`
- `examples/markdown/fixtures/edge.actual.html`

For throughput mode, generate `examples/markdown/fixtures/big.md`, then run:

```sh
MARKDOWN_BIG=1 python3 main.py
```

That writes `examples/markdown/fixtures/big.actual.html`.

## Subset

The port matches the locked subset from `examples/markdown/README.md`:

- ATX headings with levels 1 through 6 and ASCII space after the marker.
- Paragraphs joined with one ASCII space across continuation lines.
- `**bold**`, backtick inline code, fenced code blocks, one-level `- ` lists, and inline links.
- Literal rendering for unsupported or malformed Markdown surfaces.
- HTML escaping according to the text, code, and href contexts.
- Input split on `\n`, with at most one trailing `\r` stripped from each line.
- Mid-line `\r` and leading UTF-8 BOM bytes preserved as literal content.

All file I/O is binary mode (`rb` and `wb`).
