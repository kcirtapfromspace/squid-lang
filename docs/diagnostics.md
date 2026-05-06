# Squid diagnostics — JSON schema reference

Phase 4 introduced structured JSON diagnostics for `squidc check`. Tooling joins on `code` (a stable opaque ID); humans use `--format=text` for the Phase 3 text rendering.

This document is the source-of-truth for the JSON schema. Any change here must land alongside a corresponding change to `src/diagnostics_json.zig` and `tests/cli_test.zig`.

Schema identity for v0 is `squid-diagnostic-ndjson` with `schema_version: 1`, as pinned by
`tests/cases/diagnostics/json-schema.json`. Breaking wire-format changes after
v0 require a schema-version bump and a release-boundary note.

## Stream and format

- **Stream:** stderr. (Stdout is the success channel: lex tokens, parse tree, run result.)
- **Encoding:** NDJSON. One JSON object per line, terminated by `\n`. No enclosing array, no trailing comma. A clean module emits zero lines.
- **Default format:** JSON. `squidc check file.sq` defaults to JSON. `--format=text` opts out.
- **Scope:** `squidc check` only. `squidc run` does NOT accept `--format` in Phase 4 (runtime-error JSON is a separate contract, deferred).
- **Order:** diagnostics are emitted in checker emission order — lex first, then parse, then type, then effect. Within a phase, order matches the slice index. Text and JSON outputs are emitted in the same order.

## Top-level object shape

Keys are emitted in this fixed order:

```
{
  "severity": "error",
  "phase":    "lex" | "parse" | "import" | "type" | "effect" | "codegen",
  "code":     "<PHASE_PREFIX>_<KIND_UPPER>",
  "kind":     "<zig_enum_tag>",
  "message":  "<human-readable headline>",
  "primary":   { "start": <int>, "end": <int>, "file": <int>?, "label": "<string>" | null },
  "secondary": [ { "start": <int>, "end": <int>, "file": <int>?, "label": "<string>" | null }, ... ],
  "fields":    { ... kind-specific keys ... }
}
```

- `severity` is hardcoded `"error"` in v0. Reserved for `"warning"` / `"note"` later.
- `phase` is `"lex"`, `"parse"`, `"import"`, `"type"`, `"effect"`, or `"codegen"`. (`"runtime"` is reserved.)
- `code` is hand-curated, exhaustively switched in `src/diagnostics_json.zig`. Adding a new `*ErrorKind` enum variant without giving it a code is a compile error. `code` is the stable identifier — tools should pin to it. Format: `<PHASE_PREFIX>_<KIND_UPPER>` where prefix is `LEX_`, `PRS_`, `IMP_`, `TYP_`, `EFF_`, or `CGN_`.
- `kind` is the Zig enum tag (`@tagName`). Convenience for human reading; not a stable identifier across phases. Renames in Zig change `kind` but not `code`.
- `message` is a short headline. May reference type names (`` `i64` `` etc.), names (`` `Color` ``), or counts. Never byte spans — those live in `primary`/`secondary`.
- `primary` is exactly one span — the most useful single location. `label` is short (≤ 80 chars) or `null`.
- `secondary` is zero or more contextual spans, ordered most-relevant-first (e.g., the original declaration for a redeclaration, the fn name for a body error). Each has the same `{start, end, label}` shape as `primary`.
- `fields` is kind-specific. Empty `{}` is valid for kinds with no fields. Documented per-kind below.

Spans are byte offsets into the source file; `start` inclusive, `end` exclusive. UTF-8 boundaries respected by upstream lexer. Multi-file diagnostics may include `"file": N`; root file spans use FileId `0` and omit the field for backward compatibility.

## Stable codes — full list

Phase 25 totals: Lex 4 / Parse 20 / Type 44 / Effect 3 / Codegen 7 /
Import 4 = **82** stable diagnostic codes.

### Lex (`LEX_*`)

| `code` | `kind` | `fields` |
|---|---|---|
| `LEX_UNTERMINATED_STRING` | `unterminated_string` | (none) |
| `LEX_INVALID_CHAR` | `invalid_char` | `char` (the offending byte slice) |
| `LEX_INVALID_ESCAPE` | `invalid_escape` | `escape` (the offending escape sequence slice) |
| `LEX_SOURCE_TOO_LARGE` | `source_too_large` | (none) |

### Parse (`PRS_*`)

| `code` | `kind` | `fields` |
|---|---|---|
| `PRS_UNEXPECTED_TOKEN` | `unexpected_token` | `token` (the offending token slice) |
| `PRS_EXPECTED_IDENT` | `expected_ident` | (none) |
| `PRS_EXPECTED_CALLEE_IDENT` | `expected_callee_ident` | (none) |
| `PRS_EXPECTED_IDENT_BEFORE_DOT` | `expected_ident_before_dot` | (none) |
| `PRS_EXPECTED_LPAREN` | `expected_lparen` | (none) |
| `PRS_EXPECTED_RPAREN` | `expected_rparen` | (none) |
| `PRS_EXPECTED_RANGLE` | `expected_rangle` | (none) |
| `PRS_EXPECTED_LBRACE` | `expected_lbrace` | (none) |
| `PRS_EXPECTED_RBRACE` | `expected_rbrace` | (none) |
| `PRS_EXPECTED_ARROW` | `expected_arrow` | (none) |
| `PRS_EXPECTED_FAT_ARROW` | `expected_fat_arrow` | (none) |
| `PRS_EXPECTED_TYPE` | `expected_type` | (none) |
| `PRS_EXPECTED_EXPRESSION` | `expected_expression` | (none) |
| `PRS_EXPECTED_STATEMENT_TERMINATOR` | `expected_statement_terminator` | (none) |
| `PRS_EXPECTED_TOP_LEVEL_DECL` | `expected_top_level_decl` | (none) |
| `PRS_EXPECTED_IMPORT_PATH` | `expected_import_path` | (none) |
| `PRS_EXPECTED_EQ` | `expected_eq` | (none) |
| `PRS_EXPECTED_RETURN_VALUE` | `expected_return_value` | (none) |
| `PRS_INTEGER_TOO_LARGE` | `integer_too_large` | `literal` (the oversized integer text slice) |
| `PRS_FLOAT_LITERAL_NOT_FINITE` | `float_literal_not_finite` | `literal` (the non-finite float literal text slice) |

### Type (`TYP_*`)

| `code` | `kind` | `fields` |
|---|---|---|
| `TYP_TYPE_MISMATCH` | `type_mismatch` | `expected`, `actual` (formatted types) |
| `TYP_RETURN_TYPE_MISMATCH` | `return_type_mismatch` | `expected`, `actual` |
| `TYP_COND_MUST_BE_BOOL` | `cond_must_be_bool` | `actual` |
| `TYP_ARITH_REQUIRES_I64` | `arith_requires_i64` | (none) |
| `TYP_ARITH_TYPE_MISMATCH` | `arith_type_mismatch` | `lhs`, `rhs` |
| `TYP_BIT_OP_REQUIRES_INTEGER` | `bit_op_requires_integer` | (none) |
| `TYP_CMP_REQUIRES_I64` | `cmp_requires_i64` | (none) |
| `TYP_EQ_REQUIRES_SAME_TYPE` | `eq_requires_same_type` | `lhs`, `rhs` |
| `TYP_EQ_UNSUPPORTED_TYPE` | `eq_unsupported_type` | `actual`, optional `note` |
| `TYP_NEG_REQUIRES_I64` | `neg_requires_i64` | `actual` |
| `TYP_UNDEFINED_IDENTIFIER` | `undefined_identifier` | `name` |
| `TYP_UNDEFINED_FUNCTION` | `undefined_function` | `name` |
| `TYP_ARITY_MISMATCH` | `arity_mismatch` | `callee`, `expected` (int), `actual` (int) |
| `TYP_MAIN_MISSING` | `main_missing` | (none) |
| `TYP_MAIN_SIGNATURE_INVALID` | `main_signature_invalid` | `reason` (`has_value_params`, `wrong_return_type`, or `has_type_params`) |
| `TYP_MAIN_IN_NON_ROOT_FILE` | `main_in_non_root_file` | (none) |
| `TYP_UNKNOWN_TYPE` | `unknown_type` | `name` |
| `TYP_TYPE_ARG_ARITY_MISMATCH` | `type_arg_arity_mismatch` | `name`, `expected` (int), `actual` (int) |
| `TYP_DECL_REDECLARED` | `decl_redeclared` | `name`, `reserved_by_stdlib` (bool) |
| `TYP_ENUM_VARIANT_REDECLARED` | `enum_variant_redeclared` | `enum`, `variant` |
| `TYP_DUPLICATE_PARAM` | `duplicate_param` | `param` |
| `TYP_NOT_AN_ENUM` | `not_an_enum` | `name` |
| `TYP_UNKNOWN_VARIANT` | `unknown_variant` | `enum`, `variant` |
| `TYP_VARIANT_ARITY_MISMATCH` | `variant_arity_mismatch` | `enum`, `variant`, `expected` (int), `actual` (int) |
| `TYP_PATTERN_ARITY_MISMATCH` | `pattern_arity_mismatch` | `enum`, `variant`, `expected` (int), `actual` (int) |
| `TYP_MATCH_SCRUTINEE_MUST_BE_ENUM` | `match_scrutinee_must_be_enum` | `actual` |
| `TYP_NON_EXHAUSTIVE_MATCH` | `non_exhaustive_match` | `enum`, `missing_variant` |
| `TYP_UNREACHABLE_ARM` | `unreachable_arm` | (none) |
| `TYP_MATCH_ARM_TYPE_MISMATCH` | `match_arm_type_mismatch` | `expected`, `actual` |
| `TYP_CANNOT_INFER_VARIANT_TYPE` | `cannot_infer_variant_type` | `enum`, `variant` |
| `TYP_ASSIGN_TO_UNDEFINED` | `assign_to_undefined` | `name` |
| `TYP_ASSIGN_TYPE_MISMATCH` | `assign_type_mismatch` | `expected`, `actual` |
| `TYP_CONTRACT_NOT_BOOL` | `contract_not_bool` | `actual`, `clause_kind` |
| `TYP_CONTRACT_HAS_EFFECTS` | `contract_has_effects` | `effects`, `clause_kind` |
| `TYP_RESULT_OUTSIDE_ENSURES` | `result_outside_ensures` | (none) |
| `TYP_CANNOT_INFER_FN_TYPE_ARGS` | `cannot_infer_fn_type_args` | `callee`, `unconstrained` (array of type-param names) |
| `TYP_LAMBDA_NEEDS_ALLOCATOR` | `lambda_needs_allocator` | (none) |
| `TYP_HASHMAP_UNSUPPORTED_KEY` | `hashmap_unsupported_key` | `key_type`, optional `site_span` |
| `TYP_EQ_UNSUPPORTED_COLLECTION` | `eq_unsupported_collection` | `operand_type` |
| `TYP_TRAIT_CONSTRAINT_NOT_SATISFIED` | `trait_constraint_not_satisfied` | `trait_name`, `trait_name_span`, `type_arg` |
| `TYP_TRAIT_METHOD_AMBIGUOUS` | `trait_method_ambiguous` | `method_name`, `method_name_span` |
| `TYP_SHADOWED_BINDING` | `shadowed_binding` | `name`, `first_name_span` |
| `TYP_UNUSED_BINDING` | `unused_binding` | `name` |
| `TYP_FFI_TYPE_NOT_MARSHALABLE` | `ffi_type_not_marshalable` | `actual` |

### Effect (`EFF_*`)

| `code` | `kind` | `fields` |
|---|---|---|
| `EFF_MISSING_EFFECT` | `missing_effect` | `effect` (one of `alloc, ffi, fs, io, net, panic, proc, rand, time`) |
| `EFF_UNKNOWN_EFFECT` | `unknown_effect` | `effect` (the unknown effect-name slice) |
| `EFF_DUPLICATE_EFFECT` | `duplicate_effect` | `effect` |

### Codegen (`CGN_*`)

| `code` | `kind` | `fields` |
|---|---|---|
| `CGN_BACKEND_DISABLED` | `backend_disabled` | (none) |
| `CGN_BUILTIN_NOT_SUPPORTED` | `builtin_not_supported` | `name` |
| `CGN_RECURSIVE_ENUM` | `recursive_enum` | `enum_name` |
| `CGN_LLVM_VERIFY_FAILED` | `llvm_verify_failed` | `detail` |
| `CGN_INFINITE_INSTANTIATION` | `infinite_instantiation` | `fn_name`, `depth`, `chain` |
| `CGN_EQ_UNSUPPORTED_AT_INSTANTIATION` | `eq_unsupported_at_instantiation` | `instantiated_type`, `fn_name`, `type_args` |
| `CGN_C_EMIT_FAILED` | `c_emit_failed` | `detail` |

### Import (`IMP_*`)

| `code` | `kind` | `fields` |
|---|---|---|
| `IMP_NOT_FOUND` | `not_found` | `importing_file`, `requested_path` |
| `IMP_CIRCULAR` | `circular` | `importing_file`, `cycle_files` |
| `IMP_PATH_ESCAPES_ROOT` | `path_escapes_root` | `importing_file`, `requested_path`, `canonical_path`, `root_dir` |
| `IMP_UNUSED_IMPORT` | `unused_import` | `importing_file`, `requested_path` |

## Examples

### Effect error: missing `!io`

Source fixture: `tests/cases/diag-fixtures/EFF_MISSING_EFFECT.sq` (expected `EFF_MISSING_EFFECT`).

Default JSON output:

```
{"severity":"error","phase":"effect","code":"EFF_MISSING_EFFECT","kind":"missing_effect","message":"missing `!io` effect declaration","primary":{"start":23,"end":37,"label":"this call requires `!io`"},"secondary":[{"start":3,"end":7,"label":"add `!io` to fn `main`"}],"fields":{"effect":"io"}}
```

Text equivalent (`--format=text`):

```
effect error: missing_effect !io in fn `main` at 3..7
  call site: 23..37
```

### Type error: return type mismatch

Source: `fn main() -> i64 { return true }`

```
{"severity":"error","phase":"type","code":"TYP_RETURN_TYPE_MISMATCH","kind":"return_type_mismatch","message":"expected `i64`, got `bool`","primary":{...},"secondary":[...],"fields":{"expected":"i64","actual":"bool"}}
```

### Type error: non-exhaustive match

Source:
```
enum Color { red, green, blue }
fn main() -> i64 { let c = Color.red; return match c { Color.red => 1 } }
```

```
{"severity":"error","phase":"type","code":"TYP_NON_EXHAUSTIVE_MATCH","kind":"non_exhaustive_match","message":"non-exhaustive match: missing variant `Color.green`","primary":{...},"secondary":[...],"fields":{"enum":"Color","missing_variant":"green"}}
```

## Stability guarantees

- `code` strings will never be reused or renamed within Phase 4+. If a kind is split or reorganized, a new code is added; the old one becomes unused but is documented.
- `phase`, `severity`, and the top-level key set are stable.
- `fields` per-kind keys are documented above. Adding a new field is non-breaking; renaming or removing one is breaking and goes through a phase-boundary contract change.
- `kind` mirrors the Zig enum and is NOT stable across enum renames. Tooling that needs stability must pin to `code`.
- `message` wording is human-friendly and may be revised; tooling must not pin to message contents.

Phase 8 note: `TYP_DECL_REDECLARED` sets `fields.reserved_by_stdlib=true`
when the first declaration is a synthetic stdlib enum such as `Result` or
`FsError`. In that case `secondary` is empty because there is no user-source
span for the synthetic declaration.

Phase 10/20 note: `TYP_HASHMAP_UNSUPPORTED_KEY` is emitted when a concrete
`HashMap(K, V)` uses a key other than `i64`, `u64`, or `str`, including after generic
instantiation. `TYP_EQ_UNSUPPORTED_COLLECTION` is emitted for equality on a
collection handle or on a type that recursively contains one.

Phase 16 note: `TYP_LAMBDA_NEEDS_ALLOCATOR` is emitted when a lambda needs a
captured environment but the enclosing function has no allocator-typed
parameter from which the environment can be allocated.

Phase 24 note: `TYP_FFI_TYPE_NOT_MARSHALABLE` is emitted for extern function
parameter and return types that cannot cross the Phase 24 C ABI. Fix by using
one of the supported parameter types (`i64`, `u64`, `f64`, `bool`, `ptr`, `str`)
or return types (`i64`, `u64`, `f64`, `bool`, `ptr`, `unit`). `str` returns and
`unit` parameters are intentionally rejected.

## Related files

- `src/diagnostics_json.zig` — emitter implementation, exhaustive code switches.
- `src/main.zig` — `--format` flag parsing and dispatch.
- `tests/cli_test.zig` — subprocess schema/order spot-checks of the JSON wire format. Most assertions are substring matches (resilient to span values shifting); see `Code stability test` for the constant-table contract that locks the `code` strings byte-for-byte.
