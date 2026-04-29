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
| 3 | Real type system | next | — |
| 4 | LLM ergonomics (contracts, JSON diagnostics, formatter) | pending | — |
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

## Phase 3 kickoff

When the next session starts, the very first round is **Phase 3 Round 1: design**. Append a `# Phase 3` header to the duck log and:

1. **Claude drafts** the type-system design: HM-ish inference vs explicit annotations, how sum types and pattern matching are spelled, exhaustiveness rules, type-error diagnostic shape, how the existing `Expr.field` / `Expr.str_lit` pseudo-supports get retired, and the decision on Phase 1's deferred open-questions (`field_access_unsupported`, `string_unsupported`). Open questions to flag: monomorphization vs none for v0 (SQUID.md open question 1); how does the type checker plumb through builtins; how does `Result(T, E)` show up syntactically; what does the typechecker do at the boundary with the existing effect checker (a unified `check` pass, or a sequenced one)?
2. **Codex critiques** in read-only sandbox.
3. **Converge** on the locked design.
4. **Codex implements** the type checker as a new pass slotted between effect-check and run. Workspace-write sandbox, Round 2 entry to duck log.
5. **Claude implements** the diagnostic surface integration (extending `squidc check` to also report type errors), updates `examples/` to exercise types, and writes integration tests.
6. **Cross-review**, commit, mark Phase 3 done.

## Phase 3 acceptance criteria

- TBD when Phase 3 design locks. Skeleton: structural types for the existing primitives, a sum-type construct (probably `enum`-like or `Option(T)`/`Result(T, E)`-flavored), exhaustiveness for `match`, type errors surface from `squidc check` with structured diagnostics. Calling an undefined function (currently runtime `undefined_function`) becomes a compile-time error. Wrong-arity (currently runtime `arity_mismatch`) becomes a compile-time error.

## State of the repo right now

After Phase 2 close:
- `git log --oneline` shows Phase 0, Phase 1, and Phase 2 commits.
- Working tree clean (after Phase 2 commit).
- `zig build` and `zig build test` both green (90 tests: 15 lexer + 16 parser + 35 interpreter + 24 effect_check).
- `./zig-out/bin/squidc lex examples/hello.sq` works (Phase 0).
- `./zig-out/bin/squidc parse examples/fib.sq` works (Phase 1).
- `./zig-out/bin/squidc check examples/fib.sq` exits 0, silent (Phase 2 happy path).
- `./zig-out/bin/squidc check examples/hello.sq` exits 1 with `effect error: missing_effect !net in fn `broken`...` two-line diagnostic.
- `./zig-out/bin/squidc run examples/hello.sq` exits 1 with the same diagnostic — effect check gates the interpreter.
- `zig build -Doptimize=ReleaseSafe && ./zig-out/bin/squidc run examples/fib.sq` prints `832040` in 0.29s.

If any of those aren't true, fix that before starting Phase 3.

## Phase 2 errata (for posterity)

- The Round 1 lock listed test #15 as `fn main !net -> i64 { return get(1, 2) }` expecting `arity_mismatch` at runtime. This was wrong: builtins have no Phase 2 runtime implementation, so the interpreter fires `undefined_function` first. Round 4 fixed the test to use a user-defined callee. Future "wrong-arity at runtime" assertions need a user-defined fn until Phase 6 stdlib lands.
- `Effect` enum order is alphabetical (`alloc, fs, io, net, panic, rand, time`) so `EnumSet` iteration is also alphabetical. Adding new effects in future phases must preserve alphabetical insertion.
- `unknown_callee` is silently skipped by the effect checker — Phase 2 sanctioned unsoundness, expected to be closed by Phase 3's typechecker.
- Subprocess CLI tests for `cmdCheck`/`cmdRun` are deferred to Phase 4 (LLM ergonomics / JSON diagnostics) where the format will change anyway. The current text format is internally consistent and verified manually but not regression-tested at byte level.
