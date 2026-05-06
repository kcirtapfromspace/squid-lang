# Markdown Example

This directory is a small Markdown-to-HTML converter written in Squid. It is an exemplar for imports, enums, `Vec(T)`, pattern matching, `read_file`, and `write_file`.

Prerequisites: run `zig build` first so `zig-out/bin/squidc` exists.

Run from the repository root:

```sh
squidc run examples/markdown/main.sq
./examples/markdown/test.sh
```

`main.sq` uses hardcoded fixture paths and writes `hello.actual.html`, `full.actual.html`, and `edge.actual.html`. The committed expected HTML fixtures use one trailing LF, and the renderer writes the same trailing LF.

## Supported Subset

| Markdown surface | Supported | Rule |
| --- | --- | --- |
| ATX headings | Yes | Lines beginning with 1-6 `#` followed by a space become `<h1>` through `<h6>`; heading bodies trim trailing ASCII spaces and tabs only, then are HTML-escaped. |
| Paragraphs | Yes | Nonblank lines are grouped until a blank line or block boundary; continuation lines join with a single space. |
| Bold | Yes | `**text**` becomes `<strong>text</strong>`; unmatched `**` is literal. Nested inline parsing inside bold is out of scope. |
| Inline code | Yes | Backtick-delimited spans become `<code>` and escape `<`, `>`, and `&`; unmatched backticks are literal. |
| Fenced code | Yes | Exact ``` fences start and end blocks; unclosed fences run to EOF and are normalized to end with one newline. Code escapes `<`, `>`, and `&` only and preserves whitespace after CRLF normalization. |
| Unordered lists | Yes | Consecutive `- ` lines form one `<ul>`; blank lines or first non-list lines end the list. One level only. |
| Links | Yes | `[text](url)` emits `<a href="url">text</a>`. URL stops at `)`. In `href`, `"` becomes `&quot;`, `&` becomes `&amp;`, and `<` becomes `&lt;`; other URL chars pass through. Link text uses paragraph escaping. Missing `]`, `(`, or `)` renders literally. |
| HTML escaping | Yes | Regular text escapes `<`, `>`, `&`, `"`, and `'`. |
| CRLF input | Yes | Input splits on `\n` and strips at most one trailing `\r` from each line before parsing. Other `\r` bytes are literal text. |
| Italic | No | `*text*` remains literal. |
| Ordered lists | No | Render as paragraphs. |
| Nested lists | No | Render according to one-level line rules. |
| Tables | No | Render as paragraphs. |
| Blockquotes | No | Render as paragraphs. |
| Images | No | Render as literal/link text. |
| Reference-style links | No | Render as paragraphs. |
| Setext headings | No | Render as paragraphs. |
| Hard line breaks | No | Paragraph continuation lines join with a space. |
| Horizontal rules | No | Render as paragraphs or list items according to line prefix. |
| Autolinks | No | Render as escaped text. |

## Edge Fixture Notes

`fixtures/edge.md` locks byte-level behavior that is easy for ports to drift on:

- The file starts with bytes `EF BB BF`. They are not stripped as a BOM because the converter treats input as bytes; they render as literal paragraph text after `<p>`.
- The first paragraph mixes CRLF and LF line endings. Splitting on `\n` and stripping one terminal `\r` joins the two text lines with one paragraph space.
- `lone\rcarriage byte` keeps the mid-line `\r` byte; output line terminators are LF, but literal input `\r` bytes pass through.
- `[foo]` has no following `(`, and `[foo](http://example.com` has no closing `)`, so both render literally.
- `# title\rmore # \t ` is a heading because it starts with `# `. The trailing space/tab/space is trimmed, while the mid-line `\r` remains literal.
- `ends with bold **` has no closing `**`, so the marker is literal.
- `ends with code \`` has no closing backtick, so the marker is literal.
- The final ``` fence has no closing fence before EOF. The remaining bytes form one code block, normalized to end with one LF inside `<code>`.

## Byte Contract

- Output uses LF-terminated lines. Renderers do not emit CRLF line terminators and do not add an output BOM.
- Input is split on `\n`; each split line strips at most one trailing `\r`.
- Mid-line `\r` is preserved as a literal byte.
- HTML escaping covers exactly `<`, `>`, `&`, `"`, and `'` according to the inline/code/href context rules above.
- Comparisons are not locale-dependent; the markdown subset treats control syntax as ASCII bytes.
- Heading trim removes ASCII space (`0x20`) and tab (`0x09`) only.
