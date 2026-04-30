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
| 4.6 | Contracts (pre/post conditions) | pending | — |
| 4.7 | LSP (depends on Phase 4 JSON foundation) | pending | — |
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

## Phase 4.6 / 4.7 / 5 kickoff

Phase 4.5 (formatter) closed. Pick up next on whichever sub-phase makes sense:

- **Phase 4.6 (contracts)**: Pre/post conditions on fns. Big design round needed — boolean expressions only? Quantifiers? Checked at runtime, statically, or both? Do contracts participate in effect checking? Touches parser, AST, type_check, interpreter, and (if checked statically) a constraint solver.
- **Phase 4.7 (LSP)**: Build on the Phase 4 JSON foundation. Minimal scope: JSON-RPC over stdio, didOpen/didChange/didClose state, push diagnostics, hover for types. Depends on JSON diagnostics being stable (now done) and benefits from the Phase 4.5 formatter (textDocument/formatting handler).
- **Phase 5 (LLVM backend)**: Per `SQUID.md` original plan. Could come before 4.6/4.7 if perf is a bigger pressure than ergonomics.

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

## State of the repo right now

After Phase 4.5 close:
- `git log --oneline` shows Phase 0, Phase 1, Phase 2, Phase 3, Phase 4, and Phase 4.5 commits.
- Working tree clean (after Phase 4.5 commit).
- `zig build` and `zig build test` both green (**230 tests**: 19 lexer + 21 parser + 42 interpreter + 24 effect_check + 52 type_check + 24 cli + 5 diagnostics_codes + 43 formatter).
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

If any of those aren't true, fix that before starting Phase 4.6/4.7/5.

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
