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
| 2 | Effect system | next | — |
| 3 | Real type system | pending | — |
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

## Phase 2 kickoff

When the next session starts, the very first round is **Phase 2 Round 1: design**. Append a `# Phase 2` header to the duck log and:

1. **Claude drafts** the effect-system design: how effects are declared, how the compiler tracks them, the per-callee inference rules, and the diagnostic shape when a function calls something with an effect not in its own signature. Open questions to flag: are effects sets or rows? Is `!alloc` always required for any heap allocation, including by stdlib? What does effect polymorphism look like (deferred SQUID open-question, but at least sketch)? How do builtins get effect annotations?
2. **Codex critiques** in read-only sandbox.
3. **Converge** on the locked design.
4. **Codex implements** the effect checker (a new pass over the AST after parse, before run). Workspace-write sandbox, Round 2 entry to duck log.
5. **Claude implements** the diagnostic surface in `squidc check <file>` plus integration into `squidc run` (refuse to run if effects aren't satisfied), and writes integration tests using `examples/hello.sq`-style programs that should be rejected.
6. **Cross-review**, commit, mark Phase 2 done.

## Phase 2 acceptance criteria

- A new `squidc check <file>` subcommand runs the effect-check pass and exits non-zero with a structured diagnostic if any function calls something whose effects aren't in its own signature.
- `examples/hello.sq`'s `broken` function (calls `get` without declaring `!net`) is rejected with a clean diagnostic naming the missing effect, the offending call site span, and the function whose signature would need to grow.
- `squidc run` invokes the effect check before evaluating; programs that fail the check don't run.
- All Phase 0 + Phase 1 tests still pass.
- New effect-checker test suite covering: declared effects allow matching calls; missing effect rejects; multiple missing effects reported in one pass; `main` with no effects rejects calls into effectful builtins; effect-free fib still passes.
- Phase 2 still ignores type-checking — calling an undeclared function or a wrong-arity call remains a runtime error, not a compile-time one. That's Phase 3.

## State of the repo right now

After Phase 1 close:
- `git log --oneline` shows the Phase 0 commits plus the Phase 1 commit.
- Working tree clean.
- `zig build` and `zig build test` both green (66 tests: 15 lexer + 16 parser + 35 interpreter).
- `./zig-out/bin/squidc lex examples/hello.sq` works (Phase 0).
- `./zig-out/bin/squidc parse examples/fib.sq` works.
- `zig build -Doptimize=ReleaseSafe && ./zig-out/bin/squidc run examples/fib.sq` prints `832040` in <1s. (Note: Debug build is too slow for fib(30) — recursion-heavy interpreter. Use ReleaseSafe for any meaningful run; tests already default to ReleaseSafe via `build.zig`.)

If any of those aren't true, fix that before starting Phase 2.
