# Markdown Go Port

This directory is the Go 1.22+ port of `examples/markdown`.

It intentionally implements only the locked Phase 26 Markdown subset and uses
the shared fixtures under `examples/markdown/fixtures`.

## Build and Run

From the repository root:

```sh
cd examples/markdown-go
go build -o bin/markdown-go .
./bin/markdown-go
```

The runner writes:

- `examples/markdown/fixtures/hello.actual.html`
- `examples/markdown/fixtures/full.actual.html`
- `examples/markdown/fixtures/edge.actual.html`

Diff against the expected fixtures from the repository root:

```sh
diff -u examples/markdown/fixtures/hello.html examples/markdown/fixtures/hello.actual.html
diff -u examples/markdown/fixtures/full.html examples/markdown/fixtures/full.actual.html
diff -u examples/markdown/fixtures/edge.html examples/markdown/fixtures/edge.actual.html
```

## Throughput Mode

When `MARKDOWN_BIG=1` is set, the runner reads
`examples/markdown/fixtures/big.md` and writes
`examples/markdown/fixtures/big.actual.html`.

```sh
MARKDOWN_BIG=1 ./bin/markdown-go
```

## Contract

- `convert(src []byte) []byte` is the core conversion function.
- Input is split on LF, then at most one terminal CR is stripped per line.
- Mid-line CR bytes are preserved as literal bytes.
- Output uses LF line terminators and one trailing LF when at least one block is emitted.
- HTML escaping follows the Squid renderer's text, code, and href modes.
- No third-party dependencies are used.
