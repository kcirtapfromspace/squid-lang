# Squid formatter (`squidc fmt`)

Phase 4.5 deliverable. The formatter has one canonical output for every
syntactically valid Squid module: given an input that parses cleanly,
`squidc fmt` produces a single deterministic byte sequence that re-parses
to the same AST.

This is the source-of-truth reference for the format. Tests in
`tests/formatter_test.zig` lock every shape described here; if a rule
below changes, both this file and those tests change in the same commit.

## Goals

- **One canonical form.** The output is a function of the AST + comments.
  Source whitespace, blank-line counts, and incidental layout do not
  influence the formatted output.
- **Round-trip stable.** `fmt(s)` is parseable and `fmt(fmt(s)) == fmt(s)`
  byte-for-byte for every input that parses without errors.
- **LLM-friendly.** Brace-based, fixed shapes per construct, no
  width-aware heuristics. An LLM that emits Squid does not need to predict
  alignment or fill rules.

## CLI

```
squidc fmt <file.sq>             # write formatted output to stdout
squidc fmt --check <file.sq>     # exit 0 if formatted, 1 if would change
squidc fmt --write <file.sq>     # overwrite the file in place
squidc fmt --stdin               # read source from stdin, write to stdout
```

Flags:

- `--check`, `--write`, and `--stdin` are mutually exclusive.
- `--stdin` does not accept a path argument.
- `--check` and `--write` require a path.
- `fmt` does not accept `--format=json|text`. All `fmt` diagnostics are
  text on stderr (JSON is reserved for `squidc check`).

Exit codes:

| Code | Meaning |
|------|---------|
| 0    | Success (or `--check` confirmed already canonical) |
| 1    | `--check` would change the file, OR lex/parse/write error |
| 2    | Usage error (unknown flag, conflicting flags, missing path) |

On parse or lex errors, `fmt` refuses to emit a partial result. It prints
`cannot format file with parse errors` to stderr and exits 1. There is no
best-effort partial formatting — the parser's error-recovery shape is for
diagnostics, not for printing.

## Indentation

Hard-coded **4 spaces per level**. Tabs in input are not preserved; they
are normalized to the canonical indent. (The lexer treats tab as
whitespace.)

## Comments

Comments are captured by the lexer into a side-channel
(`LexResult.comments`) and bound by the formatter at emit time. The AST
is unchanged — the parser ignores comments.

The formatter places each comment into one of five positions:

1. **BOF** — comments before the first declaration. Emitted at column 0,
   each on its own line, immediately followed by the first decl. No blank
   line between BOF comments and the first decl.
2. **Leading** — a comment on its own source line, before an AST
   construct. Emitted at the construct's indent, on its own line, just
   above the construct.
3. **Trailing** — a comment that starts on the same source line as the
   previous significant token. Emitted on the same output line as the
   construct that ends with that token, separated by exactly one space.
4. **Before-closer** — a comment whose next significant token is a `}`
   or `)`. Emitted on its own line at the indent of the block/list
   contents.
5. **EOF** — comments after the last declaration. Emitted at column 0
   on their own lines. The file then ends with exactly one trailing `\n`.

### Comment text

The byte payload after `//` is preserved verbatim. The formatter does
**not** normalize whitespace inside comment text. The single-space rule
applies only to the gap between a construct and its trailing `//`:

```
return 0 // bye
         ^ exactly one space
```

### Comment kinds

Only `//` line comments are supported. `///` is not differentiated; it
is a `//` whose payload happens to start with `/`. `/* */` block comments
are not lexed in v0.

### `} else` chain-breaking

Normally `} else { ... }` and `} else if cond { ... }` stay on a single
line:

```
if x < 0 {
    return 0
} else if x == 0 {
    return 1
} else {
    return x
}
```

If the `}` has a trailing comment, the chain breaks across lines:

```
if x < 0 {
    return 0
} // mid
else {
    return x
}
```

This is the only case where the inline-`} else` shape is broken.

## Blank lines

Blank-line policy is **fully canonical** — source blank-line counts are
ignored.

- Between top-level decls: **always exactly one blank line.**
- Between statements within a block: **never any blank lines.**
- Between enum variants: never any blank lines.
- Between match arms: never any blank lines.
- BOF: no leading blank lines.
- EOF: exactly one trailing `\n`.

If users want vertical air for grouping, that will be a future grammar
feature (e.g. a `section` AST node) — not informally-preserved blanks.

## Per-construct shapes

### `FnDecl`

```
fn name(p1: T1, p2: T2) !eff1 !eff2 -> RetType {
    <body>
}
```

- Single space after `fn`.
- No space before `(`.
- Comma + single space between params.
- One space before each `!effect` (no space between `!` and the name).
- One space before `->`, one space after.
- One space before `{`.
- Body indented one level (4 spaces), each statement on its own line.
- `}` at the parent's indent on its own line.

Empty body:

```
fn noop() -> i64 {
}
```

### `EnumDecl`

Always vertical, always trailing comma:

```
enum Color {
    red,
    green,
    blue,
}
```

```
enum Option(T) {
    some(T),
    none,
}
```

### `Param`

`name: Type` — single space after `:`, no space before.

### `LetStmt`

```
let x = expr
let x: Type = expr
```

Single space around `=` and around `:`.

### `ReturnStmt`

```
return expr
```

Bare `return` is a parse error in v0; the formatter never emits it.

### `IfStmt`

```
if cond {
    <then>
} else if cond2 {
    <elif>
} else {
    <else>
}
```

### `WhileStmt`

```
while cond {
    <body>
}
```

### `AssignStmt`

```
name = expr
```

### `ExprStmt`

The expression on its own line.

### `BinaryExpr`

`lhs <op> rhs` — single space around the op (`+`, `-`, `==`, `!=`, `<`,
`<=`, `>`, `>=`).

Precedence parens are inserted automatically when an inner operator
binds looser than its parent context.

### `UnaryExpr`

`-operand` — no space.

### `CallExpr`

`callee(arg1, arg2)` — no space before `(`, comma + single space between
args.

### `VariantCtorExpr`

`Enum.variant` (nullary), `Enum.variant(arg1, arg2)` (with payload).
No spaces around `.`.

### `MatchExpr`

Always vertical, always trailing comma:

```
match scrutinee {
    Pattern1 => body1,
    Pattern2 => body2,
}
```

One space around `=>`. Patterns and bodies use their normal printers.

### Patterns

`_` for wildcard. `Enum.variant` for nullary. `Enum.variant(x, _)` for
binding patterns.

### Literals

- `int_lit`: decimal text (the lexed slice).
- `bool_lit`: `true` or `false`.
- `str_lit`: re-emit the lexed source slice between `"` quotes verbatim.
  The formatter does not re-encode escape sequences — `\n` in source
  stays `\n` in output.

## List wrapping (vertical-on-comment)

Most lists are short and emit horizontally. If a comment is bound to any
token inside a list's `(...)` range, the list is emitted vertically with
a trailing comma:

```
fn add(
    a: i64, // first
    b: i64,
) -> i64 {
    return a + b
}
```

This applies to: param lists, call argument lists, type argument lists,
and pattern binding lists. Enum variants and match arms are always
vertical regardless of comments.

The wrapping is monotonic: once a comment forces vertical layout, the
output stays vertical on subsequent runs (idempotency holds). Removing
the comment collapses back to horizontal on the next run.

## Idempotency contract

For every input `s` that parses without errors:

1. `fmt(s)` parses without errors.
2. `fmt(fmt(s)) == fmt(s)` byte-for-byte.

Enforced by the property test in `tests/formatter_test.zig` over every
file under `examples/` and `tests/cases/fmt-valid/`, including the deliberately
non-canonical `tests/cases/fmt-valid/unformatted_fib.sq`. Invalid fixtures live
under `tests/cases/fmt-invalid/` and must fail without stdout.

## Limitations

### Parenthesized grouping

Squid's parser drops generic grouping parens — `(1 + 2)` and `1 + 2`
parse to identical AST. Comments embedded inside grouping parens have no
AST anchor for the formatter to attach to.

In v0 the formatter recovers one specific case: a `return`, `let`,
`assign`, or `expr` statement whose value is a binary expression whose
source is immediately surrounded by `(...)`. In that one case, comments
inside the parens are preserved with vertical layout:

```
return (
    1 + // sum
    2
)
```

Other parenthesized-expression patterns (e.g. parens around a non-binary
expression, or parens nested inside another expression) lose their
grouping in the AST and the formatter cannot reconstruct the parens. The
comment will still be emitted — never silently dropped — but it is
demoted to the next binder slot the surrounding context provides
(typically the trailing position of the enclosing statement, or a leading
position before the enclosing block close). Idempotency holds across the
demotion: the demoted layout is itself canonical, so running fmt twice
produces the same output as running it once.

The clean fix is to introduce a `ParenExpr` AST node so the parser
preserves grouping spans. That is intentionally out of scope for v0 —
the case is rare, the workaround is to remove unneeded grouping parens.

### Block comments

`/* */` is not lexed in v0 and will never appear in input. Adding it
would require a lexer extension and a formatter rule; deferred until
there is a real need.

### Multi-file mode

`squidc fmt` operates on one file per invocation. There is no recursive
directory mode (`squidc fmt src/`); use shell glob expansion or a
wrapper script.

## Why no width-aware formatting?

Width-aware pretty-printing (Wadler/Leijen-style) requires a document IR
and a layout algorithm. For Squid's current grammar (8 statement kinds,
9 expression kinds, fn/enum decls), the rule-based approach has bounded
output shapes and a simpler idempotency proof.

Width-aware formatting can be retrofitted later if argument lists or
generics make the rule-based output unreadable. The migration cost is
small because the output already emits one element per line in vertical
mode; the visible diff for retrofitting would be limited to horizontal
collapses.
