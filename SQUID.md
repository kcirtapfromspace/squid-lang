# Squid

A systems language designed so that **every effect is visible at the call site**.

Optimized for code that LLMs can write *and* verify without reading the whole codebase.

## Thesis

LLMs fail at non-local reasoning. They lose track of context >50 lines away, hallucinate hidden behavior, and confidently misuse APIs whose effects aren't in the signature.

Squid's single design rule: **reading a function signature must tell you everything that function can do.** No hidden control flow, no hidden allocations, no hidden I/O.

## Locked design choices

- **Host language**: Zig (comptime, no GC, clean LLVM-C interop)
- **Backend**: tree-walking interpreter first, LLVM later
- **Effects**: declared in signatures: `!io`, `!net`, `!fs`, `!alloc`, `!panic`, `!rand`, `!time`. Compiler enforces.
- **Memory**: explicit allocators passed as args (Zig-style), `defer` for cleanup, no GC
- **Errors**: result types `T | Err`, no exceptions
- **Nulls**: don't exist; use `Option(T)`
- **Formatter**: built into compiler, one canonical form
- **Diagnostics**: JSON output by default with stable error codes
- **Modules**: file = module, explicit imports, no globs
- **Syntax**: braces (LLMs repair brace-truncation better than indentation-truncation)

## Open design questions

Deferred until v0 ships. To revisit before v0.2.

1. **Generics** — monomorphization vs none for v0
2. **Effect polymorphism** — can `map` work with any callback effect
3. **Concurrency** — async/await, structured concurrency, or threads
4. **Memory safety** — borrow checker, regions, or stay manual
5. **FFI to C** — what does the boundary look like

## Phased roadmap

| Phase | Goal | Status |
|-------|------|--------|
| 0 | Scaffold + lexer | in progress |
| 1 | Parser + tree-walking interpreter (`fib(30)` works) | pending |
| 2 | Effect system (the differentiator) | pending |
| 3 | Real type system (HM-ish inference, sum types, exhaustiveness) | pending |
| 4 | LLM ergonomics (contracts, JSON diagnostics, formatter, LSP) | pending |
| 5 | LLVM backend | pending |
| 6 | Stdlib + benchmarks vs C/Rust/Zig | pending |

## Example (target syntax)

```squid
fn fetch(url: str) !net -> bytes {
    let resp = http.get(url)
    return resp.body
}

fn pure_add(a: i64, b: i64) -> i64 {
    return a + b
}

// Compiler error: pure_add has no `!net` in its signature
fn broken(a: i64) -> i64 {
    let _ = http.get("https://example.com")
    return a
}
```

## Development model

This project is being built collaboratively by Claude (Anthropic) and Codex (OpenAI) using a "rubber-duck" workflow: each design and code chunk is drafted by one, critiqued by the other, then converged before commit. Full conversation log lives in `docs/duck-log.md`.
