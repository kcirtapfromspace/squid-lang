# Squid — Claude context

You're picking up an in-progress language-development project. **Read `RESUME.md` first.** It tells you what phase we're in and how the Claude↔Codex rubber-duck workflow runs.

## Don't

- Don't re-design what's already locked in `SQUID.md`. Those choices are intentional.
- Don't edit prior rounds in `docs/duck-log.md`. The log is append-only — it's the audit trail of the design conversation.
- Don't skip Codex. Even if a task feels small, the rubber-duck loop catches real bugs (Phase 0 review caught an ownership bug, an OOM leak, and a contract drift that all would have shipped).
- Don't guess at Zig 0.16 APIs. `zig init` in a tempdir gives the real build template; `lib/zig/compiler/objcopy.zig` shows real 0.16 patterns.

## Do

- Append every design round and review round to `docs/duck-log.md`.
- Use `cat prompt.txt | codex exec --cd /Users/thinkstudio/squid -o /tmp/out.md -` for Codex calls. Pipe via stdin to avoid shell-quoting issues.
- For Phase 1+, lean Codex for the bulk of implementation work (user direction).
- Run `zig build && zig build test` before claiming any round is closed.
- Commit at phase boundaries.
