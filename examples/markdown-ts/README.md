# Markdown TypeScript Port

This directory is the TypeScript Phase 26 port of the Squid Markdown exemplar.
It targets Node 22+, uses ESM, and has no runtime dependencies.

Build and run from this directory:

```sh
npm install
npx tsc -p .
node dist/main.js
```

The driver uses the same logical fixture paths as the Squid version:

- `examples/markdown/fixtures/hello.md`
- `examples/markdown/fixtures/full.md`
- `examples/markdown/fixtures/edge.md`

When run from `examples/markdown-ts`, those paths resolve to the shared
`../markdown/fixtures` directory and write the matching `*.actual.html` files.

For throughput runs, generate `examples/markdown/fixtures/big.md` from the
benchmark harness, then run:

```sh
MARKDOWN_BIG=1 node dist/main.js
```

The core API is `convert(src: Buffer): Buffer` in `src/render.ts`. File I/O in
`src/main.ts` uses `fs.readFileSync(path)` without an encoding and
`fs.writeFileSync(path, buf)`, so inputs and outputs stay byte-oriented.

The supported Markdown subset is the locked subset from `examples/markdown`:
ATX headings, paragraphs, `**bold**`, backtick inline code, exact triple-backtick
fences, one-level `- ` lists, links, CRLF normalization, and context-specific
HTML escaping. Unsupported Markdown remains literal according to the shared
fixtures.
