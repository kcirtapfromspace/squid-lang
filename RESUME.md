# Resume

Squid is built phase-by-phase. Each phase runs in a fresh Claude Code conversation. This file is the entry point — read it first, then act.

## Read order for the next session

1. `SQUID.md` — design thesis and locked choices
2. `RESUME.md` — this file (phase status, workflow, next-up tasks)
3. `docs/duck-log.md` — full conversation log (skim previous phase only; deeper history rarely matters)
4. The relevant `src/*.zig` for whatever phase you're continuing

## Phase status

| Phase | Goal | Status | Closed in |
|-------|------|--------|-----------|
| 0 | Scaffold + lexer | done | commits up to Round 4 |
| 1 | Parser + tree-walking interpreter (`fib(30)` works) | done | Phase 1 commit |
| 2 | Effect system | done | Phase 2 commit |
| 3 | Real type system | done | Phase 3 commit |
| 4 | LLM ergonomics: JSON diagnostics + Phase 3 errata closeouts | done | Phase 4 commit |
| 4.5 | Formatter (lexer comment side-channel + `squidc fmt`) | done | Phase 4.5 commit |
| 4.6 | Contracts (`requires` / `ensures` runtime-checked) | done | Phase 4.6 commit |
| 4.7 | LSP (`squidc lsp`, JSON-RPC stdio, diagnostics + hover + formatting) | done | Phase 4.7 commit |
| 5 | LLVM backend | pending | — |
| 6 | Stdlib + benchmarks | pending | — |

## Workflow

This project is built by **Claude (Anthropic) ↔ Codex (OpenAI)** rubber-ducking. Each phase has rounds:

- **Design rounds**: one drafts, the other critiques, converge.
- **Impl rounds**: implement to the converged design.
- **Review rounds**: independent code review by the partner who didn't write it.

Append every round to `docs/duck-log.md`. Append-only — never edit prior rounds.

### Workflow tweak for Phase 1+

User direction: lean Codex harder for implementation work. Codex has more token headroom.

Default split going forward:
- **Claude** owns design rounds, AST/type/effect schemas, the duck log, integration tests, and final review.
- **Codex** owns the bulk of implementation (parser, interpreter, codegen). Claude implements the smaller / glue pieces.
- Both still review each other's code in independent passes.

## How to invoke Codex

Codex is at `/opt/homebrew/bin/codex` (`codex-cli`). Non-interactive form:

```sh
cat /tmp/codex-prompt.txt | codex exec \
  --cd /Users/thinkstudio/squid \
  --sandbox <read-only|workspace-write> \
  --skip-git-repo-check \
  -o /tmp/codex-output.md \
  -
```

Use `read-only` for design critique and review rounds. Use `workspace-write` when Codex is implementing. Always pipe the prompt via stdin (not as a shell argument — long prompts hit shell quoting issues).

Each `codex exec` is a separate process — Codex has no memory across calls. The duck log is the shared state both of us read.

## Phase 5 / 6 kickoff

Phase 4 ergonomics surface is now fully closed (4.5 formatter + 4.6 contracts + 4.7 LSP). Pick up next:

- **Phase 5 (LLVM backend)**: Per `SQUID.md` original plan. Per-Expr type info exposed via `StaticCheckResult.expr_types` (Phase 4.7 prerequisite) — useful for codegen. Contracts (Phase 4.6) compile to runtime asserts in the LLVM emit; the existing args_env snapshot pattern translates to "save params at fn entry, refer to them in postcondition emit."
- **Phase 6 (stdlib + benchmarks)**: After LLVM. Comparison vs C/Rust/Zig per `SQUID.md` thesis.

Specific Phase 4 deferrals that the next phase should pick up:
- **`cannot_infer_variant_type` JSON still borrows source slices** — Claude Round 4 review flagged this. Other kinds were widened to arena-owned snapshots; this one was missed. Cheap follow-up.
- **`pattern_arity_mismatch` text emitter has a tiny redundancy** — message uses arena-owned `x.enum_name`/`x.variant_name`, but secondary block slices source for the same variant. Functionally fine; cosmetic.
- **No JSON-validity test in the suite** — `tests/cli_test.zig` uses substring matches. Adding `std.json.parseFromSliceLeaky` smoke for one canonical case would catch malformed JSON regressions.

Specific Phase 4.5 deferrals that a future phase should pick up:
- **Generic parenthesized-expression comments** — formatter only recovers the statement-level binary case (`return (a + // c\nb)`). Comments in other parenthesized positions get demoted to the next valid binder slot. Clean fix is a `ParenExpr` AST node so grouping spans survive parsing. See `docs/fmt.md` "Limitations".
- **Multi-file fmt mode** — `squidc fmt src/` not supported in v0; one file per invocation.
- **Block comments `/* */`** — not lexed; deferred until there's a real need.
- **Width-aware formatting** — rule-based v0 may want a Wadler/Leijen-style document IR if generics make argument lists unreadable. Migration cost discussed in `docs/fmt.md`.
- **`runSquidcStdin` sequential pipe drain** — fine for current outputs; switch to concurrent pipe draining if a future test exercises large stderr.

Specific Phase 4.6 deferrals that a future phase should pick up:
- **Static verification via SMT** — runtime-only in v0. A future static prover (Dafny/Spark-style) would consume the same `ContractClause` AST.
- **Quantifiers (∀ / ∃)** — predicates are scalar boolean expressions only. Adding quantifiers needs a constraint-solver-grade backend.
- **`&&` / `||` boolean operators** — multi-clause implicit-AND covers conjunction; disjunction needs the operators (defer until real demand surfaces).
- **`old()` for two-state postconditions** — Squid is value-semantics-only across calls today; nothing mutates that needs `old()`. Revisit if/when reference semantics arrive.
- **Contracts on closures / traits / classes** — Squid has none of those constructs.
- **Release-mode contract elision** — always-on at runtime by design. A `--no-contracts` flag would be a footgun without strong static-prover backing.
- **Predicate failure span below clause level** — multi-clause provides user-controllable grain; sub-expression blame would need a richer evaluation outcome shape.
- **`evalContracts` ensures-skip on body fall-through** — `interpreter.zig:182` returns `.value = .unit` when body completes without `return`, silently skipping ensures. Reachable only for unit-returning fns; structurally fine; worth a one-line clarifying comment in a future cleanup.
- **`collectEffectsInExpr` rebuilds fn_table per call** — O(decls × clauses) work. Lift the table to the typechecker arena for O(decls + clauses).

Specific Phase 4.7 deferrals that a future phase should pick up:
- **Declaration-site hover for params, let-bindings, and type names** — locked v0 scope skips these. Use sites are covered through Expr hover. Adding them needs a small AST walk extension (see `docs/lsp.md` "Hover scope").
- **Notifications-with-id null response** — current `didOpen` / `didChange` / `didClose` / `initialized` handlers send a null result if the client supplies an id (LSP spec says these are notifications and shouldn't carry one). Spec-compliant clients are unaffected; demote to no-op for spec-purist polish.
- **`logMessage` JSONL `ts` field** — currently always `0`. A 5-line patch to call `std.time.milliTimestamp()` would materially improve debug signal.
- **`MarkupContent` hover** — plaintext only in v0. Markdown hover with code fences would be a small future addition.
- **Incremental document sync** — Full sync only in v0. Acceptable for current file sizes.
- **`textDocument/definition`, `textDocument/references`, `textDocument/rename`, `textDocument/completion`, `textDocument/semanticTokens`** — none in v0. See `docs/lsp.md` "Limitations" for the full list.
- **Variant ctor hover non-instantiated case** — when the ctor has no inferred type at the position (rare; happens if the surrounding context is itself errored), hover falls back to the variant signature. Could expose better info if `StaticCheckResult` retained partial inference results on errored expressions.

## Phase 4 acceptance criteria — closed

All ten acceptance criteria from the Phase 4 Round 1 lock are covered by `tests/cli_test.zig` (16 cases), `tests/type_check_test.zig` (52 cases — added 2 payload-sensitive tests), and the new `tests/diagnostics_codes_test.zig` (5 cases pinning all 53 stable codes). See `### Claude (Round 4 — fix-up in response to Codex review)` in `docs/duck-log.md` for the final test-count table and which Codex Round 4 callouts were resolved.

## Phase 4.5 acceptance criteria — closed

All locked Phase 4.5 acceptance criteria covered:
- Lexer side-channel `LexResult.comments` populated, parser tests unchanged (4 new lexer cases).
- `squidc fmt` four modes (stdout/--check/--write/--stdin) with locked exit codes (8 new CLI cases).
- 17 corpus fixtures under `tests/cases/fmt/` (12 comment-preservation positions + 1 unformatted_fib + 4 added Round 4: leading-before-stmt, leading-between-decls, comment_in_call_arg_list, comment_in_type_arg_list, comment_in_pattern_binding_list).
- 17 per-construct unit tests + 17 byte-asserted comment-preservation tests + 4 acceptance-shape tests + 2 idempotency walking property tests over `examples/` and `tests/cases/fmt/`.
- `docs/fmt.md` source-of-truth reference for the formatter.
- `examples/option.sq` reformatted to canonical vertical enum (still produces 49 at runtime).

Test count delta: 175 → 230 (+55 across Phase 4.5: +4 lexer, +8 cli, +43 formatter).

## Phase 4.7 acceptance criteria — closed

All locked Phase 4.7 acceptance criteria covered:
- Shared structured-diagnostic layer (`src/diagnostics.zig`) with per-kind builders consumed by both `src/diagnostics_json.zig` (CLI) and `src/lsp.zig` (LSP). Phase 3 text renderer unchanged.
- New `src/source_map.zig` helper: `LineStarts.build`, `byteToPosition`, `positionToByte` with utf-8 / utf-16 / utf-32 encodings, surrogate-pair-aware. Formatter migrated to consume this; LSP uses utf-16.
- `StaticCheckResult.expr_types: AutoArrayHashMapUnmanaged(*const Expr, *const Type)` + `typeOf` accessor. Arena-backed; replace-on-write semantics for variant inference re-types.
- `src/lsp.zig` LSP server (~1170 LOC): JSON-RPC 2.0 framing, lifecycle (initialize / initialized / shutdown / exit) with -32002 / -32099 gates, Full document sync, push diagnostics on every didOpen/didChange/didClose, hover with HoverTarget tagged union (Expr / fn_name / enum_name / variant_ctor) and CallExpr.callee + VariantCtorExpr.enum_name/variant_name special cases, formatting via `src/formatter.zig:format` with refusal-on-lex-or-parse-errors.
- `squidc lsp [--log <path>]` CLI subcommand; usage updated to per-mode listing for `fmt` flags too.
- 26 LSP test cases in `tests/lsp_test.zig`: subprocess end-to-end (initialize, lifecycle, diagnostics for lex/parse/type/effect, didChange re-publish, didClose clear, hover for int_lit/fn-name/no-typed-node/variant-ctor, formatting canonical and parse-error, EOF-with-and-without-shutdown, post-shutdown -32099, decl_redeclared with relatedInformation, non-ASCII UTF-16 surrogate-aware position) + 4 direct-unit `findHoverTarget` tests.
- `docs/lsp.md` source-of-truth reference (CLI, transport, lifecycle, capabilities, doc state, diagnostic shape, hover scope, formatting refusal contract, position encoding rationale, protocol error catalogue, minimal Neovim/VS Code config snippets, debug log format, locked v0 limitations).

Test count delta: 230 → 256 (+26 LSP cases).

## Phase 4.6 acceptance criteria — closed

All locked Phase 4.6 acceptance criteria covered:
- New keywords `requires`, `ensures`, `result` reserved in lexer + token. Parser produces `Expr.result_ref` for `kw_result` in expression position.
- AST: `FnDecl.contracts: []const ContractClause` (single tagged slice, source order preserved). `ContractKind { requires_, ensures_ }`. `ContractClause { kind, expr, span }`.
- Parser: contracts between return type and body's `{`. Single-line constraint enforced (newline between keyword and predicate is a parse error). Trailing comments after a clause work via the existing comment side-channel.
- Type-check: predicate must be `bool` (`TYP_CONTRACT_NOT_BOOL`), predicate must be pure (`TYP_CONTRACT_HAS_EFFECTS`), `result` only in ensures (`TYP_RESULT_OUTSIDE_ENSURES`).
- Effect collector (`effect_check.collectEffectsInExpr`) used for purity check.
- Interpreter: args snapshot on entry → `requires` against snapshot → body → `ensures` against snapshot+`result` (frozen-args postcondition semantics). New runtime-error kind `contract_violation` with `contract_kind` tag.
- Formatter: contract clauses on their own lines at fn-indent + 4; `{` pushed to fn-indent line when contracts present.
- LSP: `fnSignature` includes contract clauses in plaintext hover. Hover on `result` returns fn return type. Hover on contract predicate expression returns its inferred type. New TYP codes flow through `src/diagnostics.zig` with no new LSP diagnostic code.
- CLI: `squidc check` JSON for the 3 new codes (with `clause_kind`, `actual`/`effects` fields). `squidc run` text-renders `contract_violation` with `requires`/`ensures` distinction. `squidc parse` output includes `(contracts (requires <expr>) (ensures <expr>) ...)` after `(effects ...)`.
- Corpus fixtures: `tests/cases/fmt/contracts_basic.sq`, `contracts_multi_clause.sq`, `contracts_with_leading_comment.sq`, `contracts_with_trailing_comment.sq` — all canonical, picked up by the formatter idempotency walk.

Test count delta: 256 → 295 (+39 across Phase 4.6: +1 lexer + +7 parser + +6 interpreter + +7 type-check + +5 cli + +6 lsp + +7 formatter).

## State of the repo right now

After Phase 4.6 close:
- `git log --oneline` shows Phase 0, Phase 1, Phase 2, Phase 3, Phase 4, Phase 4.5, Phase 4.7, and Phase 4.6 commits.
- Working tree clean (after Phase 4.6 commit).
- `zig build` and `zig build test` both green (**295 tests**: 20 lexer + 28 parser + 48 interpreter + 24 effect_check + 59 type_check + 29 cli + 5 diagnostics_codes + 50 formatter + 32 lsp).
- `./zig-out/bin/squidc lex examples/hello.sq` works (Phase 0); now also prints `comment <start>..<end> "<text>"` lines after EOF token (Phase 4.5).
- `./zig-out/bin/squidc parse examples/fib.sq` works (Phase 1).
- `./zig-out/bin/squidc check examples/fib.sq` → exit 0 silent (full pipeline clean, default JSON format).
- `./zig-out/bin/squidc check examples/hello.sq` → exit 1, NDJSON line on stderr with `EFF_MISSING_EFFECT` (Phase 4 default JSON).
- `./zig-out/bin/squidc check --format=text examples/hello.sq` → exit 1, Phase 3 text diagnostic on stderr (text opt-out).
- `./zig-out/bin/squidc check examples/option.sq` → exit 0 silent.
- `./zig-out/bin/squidc fmt examples/fib.sq` → exit 0, canonical fib on stdout (Phase 4.5).
- `./zig-out/bin/squidc fmt --check examples/fib.sq` → exit 0 silent (already canonical).
- `./zig-out/bin/squidc fmt --check examples/option.sq` → exit 0 silent (reformatted to vertical enum in Phase 4.5).
- `./zig-out/bin/squidc fmt --check tests/cases/fmt/unformatted_fib.sq` → exit 1 silent (would change).
- `printf 'fn main()->i64{return 0}\n' | ./zig-out/bin/squidc fmt --stdin` → canonical form on stdout, exit 0.
- `./zig-out/bin/squidc fmt --check --write file.sq` → exit 2 (mode conflict).
- `./zig-out/bin/squidc run examples/hello.sq` → exit 1 with the Phase 3 text diagnostic (run does NOT accept `--format` in Phase 4).
- `./zig-out/bin/squidc run --format=json examples/hello.sq` → exit 2 (usage rejection).
- `zig build -Doptimize=ReleaseSafe && ./zig-out/bin/squidc run examples/fib.sq` → `832040`.
- `zig build -Doptimize=ReleaseSafe && ./zig-out/bin/squidc run examples/option.sq` → `49`.
- `./zig-out/bin/squidc lsp` reads JSON-RPC from stdin (Phase 4.7). The full session `initialize → initialized → didOpen(<broken hello.sq>) → shutdown → exit` produces `EFF_MISSING_EFFECT` diagnostic with `relatedInformation` and exits 0.
- `./zig-out/bin/squidc check` on a fn with `requires n + 1` (predicate type i64) emits JSON `TYP_CONTRACT_NOT_BOOL` with `clause_kind: "requires"` and `actual: "i64"` (Phase 4.6).
- `./zig-out/bin/squidc run` on a fn whose `requires n >= 0` is violated by negative input prints `runtime error: contract_violation requires at <span>` to stderr and exits 1 (Phase 4.6).
- `./zig-out/bin/squidc fmt` renders contract clauses canonically (each on its own indented line, `{` pushed to fn-indent line when contracts are present).

If any of those aren't true, fix that before starting Phase 5/6.

## Phase 2 errata (for posterity)

- The Round 1 lock listed test #15 as `fn main !net -> i64 { return get(1, 2) }` expecting `arity_mismatch` at runtime. This was wrong: builtins have no Phase 2 runtime implementation, so the interpreter fires `undefined_function` first. Round 4 fixed the test to use a user-defined callee. Future "wrong-arity at runtime" assertions need a user-defined fn until Phase 6 stdlib lands.
- `Effect` enum order is alphabetical (`alloc, fs, io, net, panic, rand, time`) so `EnumSet` iteration is also alphabetical. Adding new effects in future phases must preserve alphabetical insertion.
- `unknown_callee` is silently skipped by the effect checker — Phase 2 sanctioned unsoundness, closed by Phase 3's typechecker (`undefined_function` is now a compile-time error before effect-check runs).
- Subprocess CLI tests for `cmdCheck`/`cmdRun` are deferred to Phase 4 (LLM ergonomics / JSON diagnostics) where the format will change anyway. The current text format is internally consistent and verified manually but not regression-tested at byte level.

## Phase 3 errata (for posterity)

- `tests/effect_check_test.zig` calls `squid.checkEffects` (the renamed Phase 2 narrow API), NOT `squid.check` (the new full-pipeline entry). The narrow API skips typecheck, which is why those 24 cases still accept `print(1)` etc. — `print`'s real Phase 3 builtin signature is `(str) -> unit`, but effect-check doesn't care about types. If a future test wants to exercise both passes, use `squid.check` and prepare for typecheck rejecting wrong-typed builtin calls.
- `print` / `read_file` / `get` / `now` builtins now have `BuiltinTypeRef` signatures; updating one means touching `src/builtins.zig` and (likely) any `tests/effect_check_test.zig` source that exercises it, since those sources still need to type-check under any future test that switches to `squid.check`.
- The Round-3 renderer in `src/main.zig` (`writeTypeError`) is hand-rolled per-kind text. Phase 4 should not extend this any further — replace with the structured-diagnostic emit path instead. (Closed in Phase 4 — JSON path is the new structured surface; text renderer is preserved for `--format=text` and is no longer extended.)
- Renderer convention: redeclaration-family kinds (`decl_redeclared`, `enum_variant_redeclared`, `duplicate_param`) headline the OFFENDING (second) span and reference the original on the `first declared at:` detail line. Per Codex's Round 4 callout. Locked by `decl_redeclared payload spans` test in `tests/type_check_test.zig`.

## Phase 4 errata (for posterity)

- **Default `--format` is `json`** for `squidc check` (per `SQUID.md:22`). Humans pass `--format=text`. CI/tooling consumers get NDJSON without flag-flipping. This is a breaking change relative to Phase 3 (which output text by default).
- **`squidc run` does NOT accept `--format`**. Runtime-error JSON is a separate contract, deferred to a later phase. `run` continues to use Phase 3 text output for diagnostics (effect / type errors caught before invoking the interpreter).
- **All diagnostics are on stderr**, JSON or text. Stdout is the success channel only (lex tokens, parse tree, run result).
- **`tests/cli_test.zig` is subprocess-based** and depends on the installed `zig-out/bin/squidc` binary. `build.zig` injects `SQUIDC_BIN=<absolute path>` via `setEnvironmentVariable`; tests fall back to `zig-out/bin/squidc` for ad-hoc `zig test` runs from repo root. The CLI test suite WRITES to a per-test `std.testing.tmpDir()` and resolves the absolute path via `tmp.dir.realPathFile`.
- **Stable code strings** (`LEX_*`, `PRS_*`, `TYP_*`, `EFF_*`) are pinned by `tests/diagnostics_codes_test.zig`. A regression that renames `TYP_RETURN_TYPE_MISMATCH` (or any of the other 52 codes) fails this test. The hand-curated mapping lives in `src/diagnostics_json.zig`'s four `pub fn codeFor*ErrorKind` switches, which are exhaustive (no `else` arm).
- **JSON `unknown_effect.fields.effect` strips the leading `!`** for consistency with `missing_effect`/`duplicate_effect` which use `@tagName(x.effect)`. Caught in Round 4; see `Bonus: emitter inconsistency surfaced and fixed` in the duck log.
- **`docs/diagnostics.md`** is the source-of-truth schema reference. Tooling joins on `code`. The doc must stay in sync with `src/diagnostics_json.zig` per-kind `fields` content; Codex's Round 4 critical caught a drift in the lex/parse/effect tables — fixed.
- **CLI test path resolution.** `tmp.dir.realPathFile` is used to get an absolute path of the per-test source. Without it, the test depends on Zig's tmpDir layout (`.zig-cache/tmp/<sub>/`). Don't reintroduce the layout-dependent reconstruction.
