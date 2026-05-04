# Squid contracts

Phase 4.6 deliverable. Squid functions can declare **contracts** —
preconditions and postconditions that become part of the visible
signature and are checked at runtime.

The thesis: every effect is visible at the call site, AND every
precondition / postcondition is visible at the signature. A function
whose effects, parameters, return type, AND contracts are part of its
written shape is one whose entire interface a reader (LLM or human) can
understand without opening the body.

This file is the source-of-truth reference. Tests in
`tests/parser_test.zig`, `tests/type_check_test.zig`,
`tests/interpreter_test.zig`, `tests/formatter_test.zig`,
`tests/cli_test.zig`, and `tests/lsp_test.zig` lock the Phase 4.6
acceptance surface — keyword tokenization, parse shape, the three
TYP_* diagnostic codes, runtime semantics for both `requires` and
`ensures` (including the frozen-args postcondition snapshot), CLI JSON
+ text rendering, formatter canonical layout, and the locked corpus
fixtures. Recursion-limit interaction with predicate calls is
structural (every predicate goes through the same `evalExpr` path that
counts depth) and not asserted by a dedicated test.

## Syntax

```
fn divide_by(a: i64, b: i64) -> i64
    requires b != 0
    ensures result == a
{
    return a
}
```

Rules:
- `requires` and `ensures` are **reserved keywords**.
- Each clause takes a single expression — the predicate.
- Clauses appear AFTER the return type and BEFORE the body's `{`.
- Multiple clauses may appear in any order; semantics is conjunction (implicit AND).
- Each clause is a **single line**. A newline between the keyword and
  the predicate is a parse error. The newline at end-of-line terminates
  the clause.
- Source order is preserved in the AST and in formatter output.
- `result` is a **reserved keyword** valid only inside `ensures`
  predicates. It refers to the function's return value. Outside an
  `ensures` clause, `result` is a compile error
  (`TYP_RESULT_OUTSIDE_ENSURES`).

When NO contracts are present, the body's `{` stays inline:

```
fn add(a: i64, b: i64) -> i64 {
    return a + b
}
```

When ANY contracts are present, the body's `{` is pushed to its own
line at the same indent as the `fn` keyword (the formatter enforces
this; see "Formatting" below).

## Static checks

The typechecker enforces three rules on every contract clause:

1. **Predicate type must be `bool`.** A clause like `requires n + 1`
   (predicate type `i64`) emits `TYP_CONTRACT_NOT_BOOL` with the actual
   inferred type in the diagnostic's `actual` field.
2. **Predicate must be pure.** A clause whose expression invokes any
   effect (`!alloc`, `!fs`, `!io`, `!net`, `!panic`, `!proc`, `!rand`, `!time`)
   emits `TYP_CONTRACT_HAS_EFFECTS` with the effect set in alphabetical
   order in the diagnostic's `effects` field.
3. **`result` is bound only in `ensures` clauses.** The `result`
   keyword can appear anywhere an expression is allowed (parser emits
   `Expr.result_ref`); the typechecker rejects every occurrence outside
   an `ensures` clause with `TYP_RESULT_OUTSIDE_ENSURES`. Trying to
   USE `result` as a binding name (e.g. `let result = 1`) is a parse
   error, because `result` no longer tokenizes as an `ident` — only as
   `kw_result`.

The three new type-error codes (`TYP_CONTRACT_NOT_BOOL`,
`TYP_CONTRACT_HAS_EFFECTS`, `TYP_RESULT_OUTSIDE_ENSURES`) are pinned by
`tests/diagnostics_codes_test.zig`.

## Runtime semantics

When the interpreter calls a function with contracts:

1. Bind params to argument values.
2. Snapshot the param values into an immutable `args_env`.
3. Evaluate `requires` clauses **in source order** against `args_env`.
   Each clause's predicate must evaluate to `true`. If any clause
   evaluates to `false`, the interpreter halts with a runtime error of
   kind `contract_violation` and `contract_kind = .requires_`. The
   error span points at the **predicate expression** (not the `requires`
   keyword).
4. Evaluate the body. If it terminates with a `return`, capture the
   return value.
5. Build `ensures_env = args_env + result_binding`. The `result`
   identifier in ensures clauses resolves from this environment.
   Critically, `ensures_env` uses the **original argument values** of
   params, NOT any mutations the body made via assignment.
6. Evaluate `ensures` clauses in source order against `ensures_env`.
   Same `false` → `contract_violation` rule applies, with
   `contract_kind = .ensures_`.
7. Decrement the recursion-depth counter and return the captured value.

Predicate evaluation uses the same recursive descent as body code, so
recursion limit applies uniformly to predicates that call helpers.

### Frozen-args postcondition semantics

`ensures` clauses see the **original** argument values, not the values
in the local frame at the moment of return. Example:

```
fn snapshot(n: i64) -> i64
    ensures result == n
{
    let original = n
    n = 99
    return original
}

fn main() -> i64 { return snapshot(5) }
```

The body mutates `n` to 99, but the ensures predicate `result == n`
references `n` from the frozen `args_env` — so `n` resolves to the
original argument 5. The body returns 5, and the predicate `5 == 5`
holds.

This is intentional: contracts are signature-level facts about the
relationship between INPUTS and OUTPUTS. If `ensures` saw mutated
locals, contracts could lie about a function's interface.

### Always-on at runtime

Contracts are always checked, regardless of build mode (`Debug`,
`ReleaseSafe`, etc.). There is no `--no-contracts` flag in v0; eliding
contracts silently would be a footgun. If contract evaluation becomes a
performance bottleneck for a specific use case, future phases can
introduce an explicit opt-out.

## Multi-clause and implicit AND

Squid has no `&&` or `||` operator (yet). Compound conditions are
expressed via multiple clauses, which the runtime treats as conjunction:

```
fn checked_add(a: i64, b: i64) -> i64
    requires a >= 0
    requires b >= 0
    ensures result >= 0
    ensures result == a + b
{
    return a + b
}
```

Source order is preserved — `requires` and `ensures` may interleave,
and the formatter never reorders them. The runtime evaluates clauses
top-to-bottom and stops at the first false predicate, so error spans
point at the FIRST violated clause.

If `&&` and `||` operators land in a future phase, multi-clause
contracts will continue to work as-is — they're just a stylistic choice
for splitting independent conditions across lines.

## Formatting

The formatter renders contracts canonically:

- Each clause on its own line.
- Indent = `fn`-indent + 4 (typically 4 spaces from column 0 for
  top-level fns).
- The keyword (`requires` / `ensures`) followed by a single space and
  the predicate.
- Source order preserved (no alphabetization, no requires-before-ensures).
- When contracts are present, the body's `{` appears on its own line at
  `fn`-indent.

Comments around clauses follow the existing comment-binder rules:

```
fn pos(n: i64) -> i64
    // input must be non-negative
    requires n >= 0 // checked at runtime
    ensures result >= 0
{
    return n
}
```

A leading comment binds to the next clause; a trailing comment binds to
the preceding clause's line.

## CLI integration

`squidc check`:
- `TYP_CONTRACT_NOT_BOOL`, `TYP_CONTRACT_HAS_EFFECTS`,
  `TYP_RESULT_OUTSIDE_ENSURES` are emitted as JSON diagnostics with
  stable codes (default format) or text (with `--format=text`).
- JSON `fields` for `TYP_CONTRACT_NOT_BOOL`:
  `{clause_kind: "requires"|"ensures", actual: "<type>"}`.
- JSON `fields` for `TYP_CONTRACT_HAS_EFFECTS`:
  `{clause_kind: "requires"|"ensures", effects: ["alloc", "fs", ...]}`.
  Effects are listed in alphabetical order (matching `EnumSet`
  iteration).
- JSON `fields` for `TYP_RESULT_OUTSIDE_ENSURES`: `{}` (no extra fields;
  the diagnostic's primary span points at the offending `result`).

`squidc run`:
- A failing contract produces exit code 1 with a stderr text:
  `runtime error: contract_violation requires at <span>` or
  `... ensures at <span>`. The runtime kind tag stays
  `contract_violation` for stability.

`squidc parse`:
- The s-expression output adds `(contracts (requires <expr>) (ensures
  <expr>) ...)` after `(effects ...)` when contracts are present.

`squidc lex`:
- Tokens `kw_requires`, `kw_ensures`, `kw_result` appear in the lex
  output for any source containing those keywords.

`squidc fmt`:
- Renders the canonical contract layout described above.

## LSP integration

`textDocument/publishDiagnostics`:
- The three new `TYP_CONTRACT_*` codes flow through the shared
  `src/diagnostics.zig` builder, so LSP `Diagnostic` records carry the
  same structured information as the JSON CLI output (mapping `primary`
  → `range`, `secondary` → `relatedInformation`, `code` → `code`).

`textDocument/hover`:
- Hover on a contract predicate expression returns its inferred type
  (typically `bool`).
- Hover on `result` inside an ensures clause returns the function's
  return type, via the typechecker's `expr_types` side-table.
- Hover on the function name returns the function's full signature
  including contract clauses, each on its own indented line in the
  plaintext hover content. `src/lsp.zig:fnSignature` renders contracts
  immediately after the return type.

`textDocument/formatting`:
- Calls `src/formatter.zig:format`, which already renders contracts
  canonically. No LSP-specific formatting code.

## Limitations (v0)

- **No static verification.** Contracts are runtime-checked only. A
  failing contract aborts the program at the moment of violation;
  static proof of contract satisfaction (Dafny / Spark / refinement
  types) is deferred to a future phase.
- **No quantifiers.** `∀` / `∃` over collections, strings, etc. are not
  supported. Predicates are scalar boolean expressions.
- **No `old()` for postcondition pre-state.** Postconditions see frozen
  argument values plus `result`; there is no syntax for referencing a
  param's value at some intermediate point. Squid's value semantics
  make this manageable today.
- **No `&&` / `||` operators.** Compound conditions use multiple
  clauses (implicit AND). Disjunctions can be expressed by inverting:
  `requires not_a OR not_b` becomes
  `requires (not_a) || (not_b)` once the operators land. Until then,
  user-defined helper fns can encapsulate compound conditions.
- **No contract inheritance / refinement.** Contracts attach to fn
  declarations only. Squid has no traits / classes / protocols today.
- **No contracts on closures or anonymous fns.** Squid has neither.
- **Recursive predicate calls count toward the recursion limit.** A
  contract that calls a helper that calls itself can hit
  `recursion_limit_exceeded` like any other body code.
- **Contract failure span = whole predicate expression.** For a
  multi-clause contract, the span points at the FIRST failing
  predicate. For a single complex predicate, the span covers the entire
  predicate (not the failing sub-expression). The implicit-AND
  multi-clause idiom gives finer granularity by splitting independent
  conditions.

## Examples

Clean contract that always passes:

```
fn pos_or_zero(n: i64) -> i64
    requires n >= 0
    ensures result >= 0
{
    return n
}
```

Contract that fires `requires` on negative input:

```
fn pos(n: i64) -> i64
    requires n >= 0
{
    return n
}

fn main() -> i64 { return pos(0 - 1) }
```

`squidc run` on this exits 1 with
`runtime error: contract_violation requires at <span>`.

Contract that fires `ensures` when the body returns the wrong shape:

```
fn neg() -> i64
    ensures result >= 0
{
    return 0 - 1
}

fn main() -> i64 { return neg() }
```

`squidc run` exits 1 with
`runtime error: contract_violation ensures at <span>`.

A pure helper used in a contract:

```
fn is_valid(n: i64) -> bool { return n >= 0 }

fn pos(n: i64) -> i64
    requires is_valid(n)
    ensures result >= 0
{
    return n
}

fn main() -> i64 { return pos(7) }
```

Calls to `is_valid` count toward the recursion limit. The typechecker
verifies `is_valid` has no effects; if it ever gains `!io` or other
effects, the call site in `requires` would emit
`TYP_CONTRACT_HAS_EFFECTS`.

## Phase 7 Defer Interaction

Phase 7 locks `defer` ordering for contracts: `ensures` clauses fire before
function-body defers. An `ensures` failure is a `contract_violation` trap and
skips defer execution, matching the v0 rule that all traps skip pending defers.
