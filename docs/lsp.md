# Squid Language Server (`squidc lsp`)

Phase 4.7 deliverable. The Squid compiler ships with a built-in Language
Server Protocol implementation that any LSP-aware editor can talk to over
stdio. The server reuses the Phase 4 structured diagnostic schema and the
Phase 4.5 formatter; LSP is the editor-facing wrapper around those, not a
new ergonomics surface.

This file is the source-of-truth reference. Tests in
`tests/lsp_test.zig` lock the Phase 4.7 acceptance surface — capabilities
advertisement, lifecycle gates, document state transitions, diagnostic
shape (including `relatedInformation` and UTF-16 position encoding for
non-ASCII), hover for the locked AST node classes, and formatting
refusal-on-error. Some narrative behavior described below (the full
protocol error catalogue, JSONL log shape, request-id type
preservation) is exercised through manual smokes rather than locked
unit tests; see the duck log Round 4 entries for the coverage trade.

## CLI

```
squidc lsp [--log <path>]
```

- No path argument. The server reads JSON-RPC from stdin and writes
  responses to stdout.
- `--log <path>` (optional) opens the file once at start and writes one
  JSONL entry per inbound/outbound message. Useful for editor-integration
  debugging. The log file is the **only** sink — stderr stays silent
  during protocol operation, so the channel cannot be polluted.

Exit codes:

| Code | Meaning |
|------|---------|
| 0    | `shutdown` was received; `exit` then terminated cleanly |
| 1    | `exit` was received without prior `shutdown`, OR stdin reached EOF without prior `shutdown` |
| 2    | Usage error (unknown flag, missing `--log` value, unexpected positional arg) |

## Transport

JSON-RPC 2.0 over stdio with the standard LSP framing:

```
Content-Length: <bytes>\r\n
\r\n
<JSON body>
```

Headers other than `Content-Length` are ignored. The body must parse as
valid UTF-8 JSON. Multiple messages can be batched on stdin; the server
processes them in arrival order, synchronously.

The server is **single-threaded and blocking**. Concurrent requests are
not supported. Editors that send overlapping requests (typical when the
user is typing fast) will see them processed in order, with each
response landing before the next request begins. At Squid's current
scale this is not a noticeable lag.

## Lifecycle

| Method | Direction | Notes |
|--------|-----------|-------|
| `initialize` | client → server | Request. Returns capabilities. Must come exactly once before any other request. |
| `initialized` | client → server | Notification. Server transitions to "ready to push diagnostics" state. |
| `shutdown` | client → server | Request. Server returns null and refuses subsequent non-`exit` requests. |
| `exit` | client → server | Notification. Server terminates the process. |
| `$/cancelRequest` | client → server | Notification. Silently ignored — requests are processed synchronously. |

Pre-`initialize` rule: any non-`exit` request before `initialize`
succeeds returns error `-32002 Server not initialized` (and gets no
response if the request was a notification).

Post-`shutdown` rule: any non-`exit` request after `shutdown` returned
yields error `-32099 Unknown request after shutdown`.

EOF behavior: if stdin closes before `exit` arrives, the server
terminates as if `exit` had been received. Exit code follows the
`shutdown_received` flag.

## Capabilities

The server advertises (response to `initialize`):

```json
{
  "capabilities": {
    "textDocumentSync": 1,
    "hoverProvider": true,
    "documentFormattingProvider": true,
    "positionEncoding": "utf-16"
  }
}
```

- **textDocumentSync = 1** (Full). The client must re-send the entire
  document text on every change. Incremental sync is not implemented in
  v0.
- **hoverProvider**.
- **documentFormattingProvider**.
- **positionEncoding = "utf-16"**. See "Position encoding" below.

## Document state

The server keeps an in-memory map of open documents:

```
URI → { source: bytes, version: i64? }
```

Lifecycle:

- `textDocument/didOpen`: insert (or replace) the entry. Run pipeline.
  Push `publishDiagnostics`.
- `textDocument/didChange`: replace `source` with `contentChanges[0].text`
  (Full sync). Run pipeline. Push `publishDiagnostics`.
- `textDocument/didClose`: remove entry. Push empty `publishDiagnostics`
  to clear the editor's per-document squiggles.

The pipeline (lex → parse → typecheck/effect-check) is re-run on every
hover and formatting request that needs structured information. We do
not cache parse trees across requests — Squid programs are small enough
that re-running is cheap and the server stays trivially correct.

## Diagnostics

Diagnostics are **pushed** by the server (`textDocument/publishDiagnostics`)
on every `didOpen` / `didChange` and on `didClose` (empty list). Diagnostic
shape:

```json
{
  "range": {"start": {"line": L1, "character": C1},
            "end":   {"line": L2, "character": C2}},
  "severity": 1,
  "code": "TYP_RETURN_TYPE_MISMATCH",
  "source": "squidc",
  "message": "expected `i64`, got `bool`",
  "relatedInformation": [
    {"location": {"uri": "...", "range": {...}},
     "message": "first declared at"}
  ]
}
```

- `severity = 1` (Error) for all diagnostics. Squid has no warnings or
  hints today.
- `range` derived from the structured diagnostic's primary span via the
  shared `src/source_map.zig` byte ↔ Position helper.
- `code` is the same stable string the JSON CLI emits (`LEX_*`, `PRS_*`,
  `TYP_*`, `EFF_*`). Pinned by `tests/diagnostics_codes_test.zig`.
- `source = "squidc"`.
- `message` is a complete, human-readable sentence.
- `relatedInformation` carries each secondary span: redeclaration's
  original site, the call site that needs an effect, etc. The location
  always uses the same URI as the primary diagnostic — Squid is
  single-file in v0.

The structured-diagnostic adapter lives in `src/diagnostics.zig` and is
shared with `src/diagnostics_json.zig`. The CLI's JSON output and the
LSP's `Diagnostic` are two views of the same source-of-truth shape.

### Diagnostic ordering

The server emits diagnostics in pipeline order:

1. Lex errors first. If any are present, parse and check are skipped.
2. Parse errors next. If any are present, check is skipped.
3. Type errors next. If any are present, effect checking is skipped.
4. Effect errors last.

The same gating that `squidc check` uses (a clean type-check is
required before effect-check runs) applies here.

### Empty document

An empty document still produces a diagnostic: `TYP_MAIN_MISSING`
("module has no `main` function"). This matches `squidc check` behavior
on an empty file.

## Hover

`textDocument/hover` returns plaintext type information for the AST
node at the cursor.

```json
{
  "contents": {"kind": "plaintext", "value": "i64"},
  "range": {"start": {...}, "end": {...}}
}
```

If no typed node is at the position, returns `null`.

### Hover scope (locked v0)

| Cursor on... | Hover returns |
|---|---|
| Expression node (literal, ident, binary, unary, call, ctor, match) | The type of the Expr (from the typecheck side-table) |
| Function declaration name (`fn fib(...)` — on `fib`) | The function signature as `fn name(...) !effs -> RetType` |
| Function call callee (`fib(1)` — on `fib`) | Same fn signature as above (CallExpr.callee special case) |
| Enum declaration name (`enum Option(T)` — on `Option`) | The enum type (`EnumName(typeArgs...)`) |
| Variant constructor name (`Option.some` — on `some` or `Option`) | If the ctor expression has an inferred type, that type. Otherwise, the ctor signature: `EnumName.variant(payloadTypes...)` |
| Param declaration name (in fn signature) | **null in v0** |
| Let-binding declaration name (`let x = ...` — on `x`) | **null in v0** |
| Type-expression name in annotations (`let x: Foo = ...` — on `Foo`) | **null in v0** |

Use sites of params and lets ARE covered: a use is an `ident` Expr; its
type is in the side-table. Only declaration-site hover is deferred.

### Hover prerequisite — the `expr_types` side-table

Hover requires the typechecker to retain per-Expr types. `StaticCheckResult`
exposes:

```
expr_types: AutoArrayHashMapUnmanaged(*const Expr, *const Type)
typeOf(expr) ?*const Type
```

Lifetime contract: the `ParseResult` whose Expr pointers populate the
side-table must outlive the `StaticCheckResult`. The map is arena-backed.

Replacement semantics: variant inference may re-type an Expr with a
more-instantiated Type during the second pass; the side-table's `put`
overwrites, last-write-wins.

## Formatting

`textDocument/formatting` calls `src/formatter.zig:format` directly. It
returns a list of `TextEdit`. v0 always returns exactly one edit
covering the full document:

```json
{
  "result": [{
    "range": {"start": {"line": 0, "character": 0},
              "end":   {"line": L, "character": C}},
    "newText": "<canonical formatted source>"
  }]
}
```

If the document has lex OR parse errors, the server returns an empty
edit list (`"result": []`). This mirrors `squidc fmt`'s refuse-on-error
contract.

The formatter ignores the client's `tabSize` and `insertSpaces`
options; Squid is locked to 4 spaces (see `docs/fmt.md`). Editors that
configure those options can still submit them; the server discards
them.

## Position encoding

The server declares `positionEncoding = "utf-16"`, which is the LSP 3.16
default. All `Position.character` fields count UTF-16 code units, NOT
bytes.

Squid source code is overwhelmingly ASCII (every keyword, identifier,
operator, and brace fits in a single byte). For ASCII sources, UTF-16
code unit counts coincide with byte counts, so the conversion is a
no-op. Non-ASCII characters in string literals are supported but the
position math handles surrogate pairs correctly via
`src/source_map.zig:byteToPosition`.

LSP 3.17 added per-encoding negotiation via `positionEncodings`. The v0
server skips negotiation and always declares utf-16. Modern clients
default to utf-16 if the server doesn't advertise otherwise, so this is
universal compat.

## Protocol error catalogue

| Code | Name | Trigger |
|---|---|---|
| -32700 | Parse error | Inbound JSON is malformed; respond with `id=null` |
| -32600 | Invalid Request | Inbound is not a JSON-RPC 2.0 request shape |
| -32601 | Method not found | Method not in the handler table |
| -32602 | Invalid params | Method known, params shape wrong |
| -32603 | Internal error | Handler raised an unexpected error |
| -32002 | Server not initialized | Any non-`exit` request before `initialize` succeeded |
| -32099 | Unknown request after shutdown | Any non-`exit` request after `shutdown` returned |

Request ID type is preserved in responses: a string id stays a string,
a number id stays a number, missing/null id stays null. Notifications
never receive a response.

## Minimal client config

### Neovim (built-in client)

```lua
vim.lsp.start({
  name = 'squidc',
  cmd  = { 'squidc', 'lsp' },
  root_dir = vim.fs.dirname(vim.api.nvim_buf_get_name(0)),
})
```

### VS Code (with `vscode-languageclient`)

```ts
const serverOptions: ServerOptions = {
  command: 'squidc',
  args: ['lsp'],
};
const clientOptions: LanguageClientOptions = {
  documentSelector: [{ scheme: 'file', language: 'squid' }],
};
new LanguageClient('squidc', 'Squid LSP', serverOptions, clientOptions).start();
```

### Debug log

```
squidc lsp --log /tmp/squidc-lsp.jsonl
```

Each line is a JSONL record:

```json
{"ts":0,"dir":"in","summary":"<inbound message body>"}
{"ts":0,"dir":"out","summary":"<outbound message body>"}
```

(The `ts` field is reserved for future timestamping. v0 emits 0.)

## Limitations

The following LSP features are **not** implemented in v0:

- Incremental document sync (`TextDocumentContentChangeEvent.range`).
- `textDocument/definition`, `textDocument/references`,
  `textDocument/rename`.
- `textDocument/completion`, `textDocument/signatureHelp`.
- `textDocument/codeAction`, `textDocument/codeLens`.
- `textDocument/semanticTokens`, `textDocument/documentSymbol`.
- Workspace-level requests (`workspace/*`). Squid is single-file in v0.
- Server-initiated requests (`window/showMessage`, etc.). The server
  only ever responds to client requests and pushes diagnostics.
- Configuration via `workspace/didChangeConfiguration`. Defaults are the
  only mode.
- `MarkupContent` (markdown) hover. Hover is plaintext only.
- Diagnostics-on-save vs diagnostics-on-change distinction. Diagnostics
  are pushed on every change.

The hover scope is narrow by design (see "Hover scope" above) — no
declaration-site hover for params, let bindings, or type names. Use
sites are covered through Expr hover.

Markdown hover, semantic tokens, and goto-definition are the natural
extensions for a future "Phase 4.7+" iteration.
