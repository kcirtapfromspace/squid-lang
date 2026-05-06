# Squid

A systems language designed so that **every effect is visible at the call site**.

Optimized for code that LLMs can write *and* verify without reading the whole codebase.

## Thesis

LLMs fail at non-local reasoning. They lose track of context >50 lines away, hallucinate hidden behavior, and confidently misuse APIs whose effects aren't in the signature.

Squid's single design rule: **reading a function signature must tell you everything that function can do.** No hidden control flow, no hidden allocations, no hidden I/O.

## Locked design choices

- **Host language**: Zig (comptime, no GC, clean LLVM-C interop)
- **Backend**: tree-walking interpreter first, LLVM later
- **Effects**: declared in signatures: `!alloc`, `!ffi`, `!fs`, `!io`, `!net`, `!panic`, `!proc`, `!rand`, `!time`. Compiler enforces.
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
5. **FFI to C** — landed in Phase 24 with explicit `extern fn ... from "lib"` declarations, `ptr`, and `!ffi`

## Phased roadmap

### Shipped (host-language compiler in Zig)

| Phase | Goal | Status |
|-------|------|--------|
| 0 | Scaffold + lexer | done |
| 1 | Parser + tree-walking interpreter (`fib(30)` works) | done |
| 2 | Effect system (the differentiator) | done |
| 3 | Real type system (HM-ish inference, sum types, exhaustiveness) | done |
| 4 | LLM ergonomics (JSON diagnostics + Phase 3 errata) | done |
| 4.5 | Formatter (lexer comment side-channel + `squidc fmt`) | done |
| 4.6 | Contracts (`requires` / `ensures` runtime-checked) | done |
| 4.7 | LSP (`squidc lsp`, JSON-RPC stdio, diagnostics + hover + formatting) | done |
| 5 | LLVM backend (`squidc compile`, opaque-pointer LLVM-C) | done |
| 6 | Stdlib (allocator + 8 builtins + real `read_file`) + benchmarks corpus | done |
| 7 | `defer` keyword (frame-owned, lexical-scope-correct under shadowing) | done |
| 8 | `Result(T, E)` + `FsError` + `read_file` returning `Result` | done |
| 9 | Function-level generics (monomorphization) + `Option(T)` + 6 stdlib helpers + length-prefix mangling | done |
| 10 | Collections: `Vec(T)` + `HashMap(K, V)` as opaque heap handles + 10 generic builtins + realloc ABI | done |

### Path to self-hosting (Squid compiler written in Squid)

The current Zig implementation is ~6500 LOC. To rewrite the compiler in Squid we need, at minimum: generic collections (`Vec`/`HashMap`), source-level imports, richer string and arithmetic ops, and an FFI or alternate backend. Phases 8–9 landed `Result` and fn-generics; phases 10–15 are the remaining gating sequence.

| Phase | Goal | Why it gates self-hosting |
|-------|------|---------------------------|
| 8 | `Result(T, E)` + builtins-returning-enums | **Done.** Replaces `read_file`'s fail-fast trap model; gives idiomatic error propagation. Widened `BuiltinTypeRef` past primitives. |
| 9 | Function-level generics (monomorphization) | **Done.** Tagged `Type.type_param.owner`, lazy monomorphization, length-prefix mangling, 6 stdlib helpers. |
| 10 | Collections: `Vec(T)`, `HashMap(K, V)` | **Done.** Opaque heap handles, 10 generic builtins, SquidAllocator realloc ABI extension, HashMap K constrained to {i64, str}, FNV-1a hash, end-of-typecheck fixpoint pass for K validation across fn + enum + builtin instantiation chains. |
| 11 | Source-level `import` (file = module) | Today everything is one file. The Zig compiler is ~25 files; Squid compiler will be similar. |
| 12 | String ops: `split`, `find`, `index_of`, codepoint iteration | Needed for tokenization, parsing, error rendering. Today only byte-level `str_at`. |
| 13 | Arithmetic + bit ops: `*`, `/`, `%`, `&`, `\|`, `^`, `<<`, `>>` | Needed for hashing, type encoding, span arithmetic. Currently only `+`/`-`/`==`/`!=`/`<`/`>`/etc. |
| 14 | `write_file`, `spawn_process`, `Result`-returning fs | Compiler driver needs to write `.ll` and shell out to `clang`. |
| 15 | Backend choice: FFI to LLVM-C **OR** Squid→C source emitter | LLVM-C bindings need a real FFI story (open question #5 in this doc). C-source emission sidesteps it but is a separate codegen. |

### Stretch (post-self-hosting v1)

| Phase | Goal |
|-------|------|
| 16+ | Closures / first-class functions; method syntax; traits or interfaces |
| 17+ | Concurrency (open question #3); memory safety beyond manual `defer` (open question #4) |
| 18+ | Effect polymorphism (open question #2); `errdefer`; block-form `defer { ... }` |
| 19+ | Real `get` / HTTP (TLS dependency story); package manager; cross-compilation |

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
