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
| 4 | LLM ergonomics (contracts, JSON diagnostics, formatter) | next | — |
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

## Phase 4 kickoff

When the next session starts, Phase 4 (LLM ergonomics) is the next focus area. Per `SQUID.md` the goal is contracts, JSON diagnostics, formatter, and LSP. Specific deferrals from Phase 3 that should land here:

- **JSON diagnostics**: The Phase 3 text renderer in `src/main.zig` (`writeTypeError`, `writeEffectError`) is internally consistent but ad-hoc text. Phase 4 should switch to a structured JSON format with stable error codes (per SQUID.md "Diagnostics: JSON output by default with stable error codes"), and the renderer becomes the dual surface (`--format text|json`).
- **`pattern_arity_mismatch` payload widening**: Phase 3 ships only the variant name in the payload; Phase 4 should add `enum_name_span` so the diagnostic disambiguates when two enums share a variant name.
- **`non_exhaustive_match` rendering**: Phase 3 text output dereferences `module.decls[enum_decl_index]` at render time. Phase 4 JSON contract should snapshot the enum + variant names into the payload at typecheck time, decoupling rendering from AST liveness.
- **CLI byte-format regression tests**: Currently deferred — `cmdCheck` / `cmdRun` text output is verified manually only. Phase 4's JSON format is the right time to lock byte-level expectations via subprocess tests.

## Phase 3 acceptance criteria — closed

All ten acceptance criteria from the Round 1 lock are covered by `tests/type_check_test.zig` (49 cases) plus `tests/parser_test.zig` (5 new) and `tests/interpreter_test.zig` (7 new). See `### Claude (Round 4 — fix-up in response to Codex review)` in `docs/duck-log.md` for the final test-count table and which Codex Round 4 callouts were resolved.

## State of the repo right now

After Phase 3 close:
- `git log --oneline` shows Phase 0, Phase 1, Phase 2, and Phase 3 commits.
- Working tree clean (after Phase 3 commit).
- `zig build` and `zig build test` both green (152 tests: 15 lexer + 21 parser + 42 interpreter + 24 effect_check + 50 type_check).
- `./zig-out/bin/squidc lex examples/hello.sq` works (Phase 0).
- `./zig-out/bin/squidc parse examples/fib.sq` works (Phase 1).
- `./zig-out/bin/squidc check examples/fib.sq` → exit 0 silent (full pipeline clean).
- `./zig-out/bin/squidc check examples/option.sq` → exit 0 silent (Phase 3 enum + match end-to-end clean).
- `./zig-out/bin/squidc check examples/hello.sq` → exit 1 with `effect error: missing_effect !net in fn \`broken\`...` (Phase 2 headline preserved post-typecheck).
- `./zig-out/bin/squidc run examples/hello.sq` → exit 1 same diagnostic (typecheck and effect-check gate the interpreter).
- `zig build -Doptimize=ReleaseSafe && ./zig-out/bin/squidc run examples/fib.sq` → `832040`.
- `zig build -Doptimize=ReleaseSafe && ./zig-out/bin/squidc run examples/option.sq` → `49`.

If any of those aren't true, fix that before starting Phase 4.

## Phase 2 errata (for posterity)

- The Round 1 lock listed test #15 as `fn main !net -> i64 { return get(1, 2) }` expecting `arity_mismatch` at runtime. This was wrong: builtins have no Phase 2 runtime implementation, so the interpreter fires `undefined_function` first. Round 4 fixed the test to use a user-defined callee. Future "wrong-arity at runtime" assertions need a user-defined fn until Phase 6 stdlib lands.
- `Effect` enum order is alphabetical (`alloc, fs, io, net, panic, rand, time`) so `EnumSet` iteration is also alphabetical. Adding new effects in future phases must preserve alphabetical insertion.
- `unknown_callee` is silently skipped by the effect checker — Phase 2 sanctioned unsoundness, closed by Phase 3's typechecker (`undefined_function` is now a compile-time error before effect-check runs).
- Subprocess CLI tests for `cmdCheck`/`cmdRun` are deferred to Phase 4 (LLM ergonomics / JSON diagnostics) where the format will change anyway. The current text format is internally consistent and verified manually but not regression-tested at byte level.

## Phase 3 errata (for posterity)

- `tests/effect_check_test.zig` calls `squid.checkEffects` (the renamed Phase 2 narrow API), NOT `squid.check` (the new full-pipeline entry). The narrow API skips typecheck, which is why those 24 cases still accept `print(1)` etc. — `print`'s real Phase 3 builtin signature is `(str) -> unit`, but effect-check doesn't care about types. If a future test wants to exercise both passes, use `squid.check` and prepare for typecheck rejecting wrong-typed builtin calls.
- `print` / `read_file` / `get` / `now` builtins now have `BuiltinTypeRef` signatures; updating one means touching `src/builtins.zig` and (likely) any `tests/effect_check_test.zig` source that exercises it, since those sources still need to type-check under any future test that switches to `squid.check`.
- The Round-3 renderer in `src/main.zig` (`writeTypeError`) is hand-rolled per-kind text. Phase 4 should not extend this any further — replace with the structured-diagnostic emit path instead.
- Renderer convention: redeclaration-family kinds (`decl_redeclared`, `enum_variant_redeclared`, `duplicate_param`) headline the OFFENDING (second) span and reference the original on the `first declared at:` detail line. Per Codex's Round 4 callout. Locked by `decl_redeclared payload spans` test in `tests/type_check_test.zig`.
