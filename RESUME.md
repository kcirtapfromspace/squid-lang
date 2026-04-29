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
| 1 | Parser + tree-walking interpreter (`fib(30)` works) | next | — |
| 2 | Effect system | pending | — |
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

## Phase 1 kickoff

When the next session starts, the very first round is **Phase 1 Round 1: design**. Open the duck log with a `## Phase 1` header and:

1. **Claude drafts**: AST type design (`Expr`, `Stmt`, `FnDecl`, etc.), parser interface (`parse(allocator, tokens) ParseResult`), interpreter interface (something like `interpret(allocator, ast) Value`). Identify the open questions.
2. **Codex critiques** the AST + interfaces (read-only sandbox).
3. **Converge** on the design.
4. **Codex implements** the parser. (Workspace-write sandbox. Codex appends a Phase 1 Round 2 entry summarizing what it built.)
5. **Claude implements** the interpreter alongside.
6. **Build + test**: target program is `fib(30)` printing `832040`.
7. **Cross-review** rounds.
8. Commit, mark Phase 1 done in this file, /clear, repeat for Phase 2.

## Phase 1 acceptance criteria

- `examples/fib.sq` containing a recursive `fib` function compiles to AST and evaluates to `832040` for input 30.
- `squidc parse <file>` dumps the AST.
- `squidc run <file>` evaluates the program.
- All Phase 0 lexer tests still pass.
- New parser and interpreter test suites covering: literal exprs, binary ops with precedence, function calls, if/else, while, recursion, basic scoping.
- No effect system yet (that's Phase 2). Function effect annotations should *parse* but be ignored by the interpreter for now.

## State of the repo right now

- `git log --oneline` should show three commits (Phase 0 scaffold, Round 4 fixes, RESUME/CLAUDE docs).
- Working tree clean.
- `zig build` and `zig build test` both green.
- `./zig-out/bin/squidc lex examples/hello.sq` works.

If any of those aren't true, fix that before starting Phase 1.
