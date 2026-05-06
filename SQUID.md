# Squid

A systems language designed so that **every effect is visible at the call site**.

Optimized for code that LLMs can write *and* verify without reading the whole codebase.

## Thesis

LLMs fail at non-local reasoning. They lose track of context >50 lines away, hallucinate hidden behavior, and confidently misuse APIs whose effects aren't in the signature.

Squid's single design rule: **reading a function signature must tell you everything that function can do.** No hidden control flow, no hidden allocations, no hidden I/O.

## v0 Frozen Surface

This section is the v0 release contract.

### Effects

Effects are written as `!name` in signatures and fn types.

- Effect names: 9, alphabetically listed in this spec (`alloc, ffi, fs, io, net, panic, proc, rand, time`).
- Source order: signatures preserve the author's order of effect markers; the formatter does not reorder them.
- Internal canonical order (effect-set comparison, JSON serialization, hover text): alphabetical.

| Effect | Meaning |
|---|---|
| `alloc` | May allocate, reallocate, or free memory through an explicit allocator. |
| `ffi` | May cross an `extern fn` C boundary. |
| `fs` | May read, write, create, or inspect filesystem state. |
| `io` | May intentionally write to stdout or inherited process I/O. |
| `net` | Reserved network effect; no v0 stdlib network builtin ships. |
| `panic` | Reserved fail-fast effect for future explicit panic/assert APIs. |
| `proc` | May spawn or wait for child processes. |
| `rand` | Reserved nondeterministic randomness effect. |
| `time` | May read wall or monotonic time. |

Caller rule: a function must list every effect any callee, closure construction, closure call, deferred expression, or synthetic stdlib helper callback can produce. Unknown effects and duplicate effects are diagnostics. Extern declarations must include `!ffi`.

### Primitive Types

| Type | ABI size | Literal forms | Equality |
|---|---:|---|---|
| `i64` | 8 bytes | Decimal integer only, e.g. `0`, `42`, with unary `-` as an operator. | Value equality. |
| `u64` | 8 bytes | Decimal integer with `u` suffix, e.g. `42u`. | Value equality; mixed `i64`/`u64` equality is rejected. |
| `f64` | 8 bytes | Decimal/scientific, e.g. `1.5`, `1e3`, `1.5e-3`. | IEEE 754 ordered `==`; unordered `!=`, so NaN is not equal to itself. |
| `bool` | 1 byte at C FFI boundary; native bool internally. | `true`, `false`. | Value equality. |
| `str` | 16 bytes (`ptr`, `len`). | Double-quoted byte string. | Bytewise equality. |
| `unit` | 0 bytes. | No standalone literal; returned by `unit` functions and unit variants. | Direct `==`/`!=` rejected. |
| `ptr` | 8 bytes on supported hosts. | `null_ptr()` builtin only. | Direct equality rejected; use `ptr_eq`/`ptr_is_null`. |
| `allocator` | Pointer-sized opaque handle. | `c_allocator()` builtin only. | Handle identity equality. |

Integer hex, binary, and octal literals are not in v0. Float hex literals, `nan`/`inf` literals, character literals, and `null` literals are not in v0.

### Generic Types

`Vec(T)` and `HashMap(K, V)` are opaque heap handles managed by compiler builtins. `HashMap` keys are sealed to `i64`, `u64`, and `str` through stdlib `Hash` + `Eq` impls; user impls do not extend key admission in v0. `Option(T)` and `Result(T, E)` are synthetic stdlib enums.

### Synthetic Stdlib Decls

There are 23 synthetic declarations injected at the root module. Details live in `docs/stdlib.md`.

| Name | Signature | Effects |
|---|---|---|
| `Result` | `enum Result(T, E) { ok(T), err(E) }` | none |
| `FsError` | `enum FsError { ...16 variants... }` | none |
| `Option` | `enum Option(T) { some(T), none }` | none |
| `option_unwrap_or` | `fn option_unwrap_or<T>(Option(T), T) -> T` | none |
| `option_is_some` | `fn option_is_some<T>(Option(T)) -> bool` | none |
| `option_is_none` | `fn option_is_none<T>(Option(T)) -> bool` | none |
| `result_unwrap_or` | `fn result_unwrap_or<T, E>(Result(T, E), T) -> T` | none |
| `result_is_ok` | `fn result_is_ok<T, E>(Result(T, E)) -> bool` | none |
| `result_is_err` | `fn result_is_err<T, E>(Result(T, E)) -> bool` | none |
| `NumError` | `enum NumError { invalid_format, overflow, underflow }` | none |
| `option_map` | `fn option_map<T, U>(Option(T), fn(T) -> U) -> Option(U)` | callback effects |
| `vec_map` | `fn vec_map<T, U>(allocator, Vec(T), fn(T) -> U) -> Vec(U)` | `!alloc` + callback effects |
| `vec_filter` | `fn vec_filter<T>(allocator, Vec(T), fn(T) -> bool) -> Vec(T)` | `!alloc` + callback effects |
| `vec_fold` | `fn vec_fold<T, A>(Vec(T), A, fn(A, T) -> A) -> A` | callback effects |
| `vec_each` | `fn vec_each<T>(Vec(T), fn(T) -> unit) -> unit` | callback effects |
| `Hash` | `trait Hash { fn hash(self: Self) -> i64 }` | none |
| `Eq` | `trait Eq { fn eq(self: Self, other: Self) -> bool }` | none |
| `impl Hash for i64` | `fn hash(self: Self) -> i64` | none |
| `impl Eq for i64` | `fn eq(self: Self, other: Self) -> bool` | none |
| `impl Hash for str` | `fn hash(self: Self) -> i64` | none |
| `impl Eq for str` | `fn eq(self: Self, other: Self) -> bool` | none |
| `impl Hash for u64` | `fn hash(self: Self) -> i64` | none |
| `impl Eq for u64` | `fn eq(self: Self, other: Self) -> bool` | none |

### Compiler Builtins

There are 43 compiler-known builtins in `src/builtins.zig`, machine-checked against `docs/stdlib.md`: `c_allocator`, `null_ptr`, `ptr_eq`, `ptr_is_null`, `int_to_str`, `print`, `read_file`, `now`, `str_at`, `str_concat`, `str_free`, `str_len`, `str_slice`, `vec_new`, `vec_push`, `vec_get`, `vec_len`, `vec_free`, `hashmap_new`, `hashmap_insert`, `hashmap_get`, `hashmap_len`, `hashmap_free`, `str_ends_with`, `str_index_of`, `str_split`, `str_starts_with`, `str_to_int`, `spawn_process`, `write_file`, `closure_free`, `str_codepoint_at`, `str_codepoint_byte_count`, `str_is_valid_utf8`, `str_codepoint_count`, `u64_to_i64`, `i64_to_u64`, `int_to_float`, `float_to_int`, `str_to_float`, `f64_inf`, `f64_neg_inf`, `f64_nan`.

### Operators

| Precedence, high to low | Operators | Associativity |
|---|---|---|
| Postfix call / construction / dispatch | `f(...)`, `Enum.variant(...)`, `Trait::method(...)`, `.`, `::` | left |
| Unary | `-x`, `~x` | right |
| Multiplicative | `*`, `/`, `%` | left |
| Additive | `+`, `-` | left |
| Shift | `<<`, `>>`, `>>>` | left |
| Bitwise AND | `&` | left |
| Bitwise XOR | `^` | left |
| Bitwise OR | `|` | left |
| Comparison/equality | `==`, `!=`, `<`, `<=`, `>`, `>=` | non-chaining |
| Assignment statement | `name = expr` | statement only |

There are no `&&`, `||`, or unary logical-not operators in v0; use `if`, `match`, and multiple contract clauses.

### Literals And Comments

Literals: decimal `i64`, decimal `u64` with `u`, decimal/scientific `f64`, strings, booleans, and unit-producing expressions. String escapes are `\\`, `\"`, `\n`, and `\t`; other escape sequences are diagnostics. Comments are `//` line comments only. Block comments and doc comments are not in v0.

### Control And Contracts

`defer expr` is frame-owned and lexical-scope-correct. Defers fire LIFO on lexical block exit and on returns, after `ensures`; runtime traps skip pending defers. The deferred expression is re-evaluated at firing time with identifier resolution bounded to the registration scope.

`requires` and `ensures` are runtime-checked contract clauses in the function signature. Predicates must be `bool` and effect-free. `result` is valid only inside `ensures` and refers to the returned value; ensures observe frozen argument snapshots.

### Closures And Fn Types

Lambdas use `|params| body`, with typed parameters. Fn types use `fn(T1, T2) -> R !effects`; effects are part of type identity. Closure values are two words `{fn_ptr, env_ptr}`. Zero-capture lambdas do not allocate. Capturing lambdas require an allocator-typed parameter in the enclosing function and allocate an environment; nested capturing lambdas transitively capture allocator reachability. `closure_free` manually frees captured environments.

### Traits

Traits use `trait`, impls use `impl Trait for Type`, and explicit dispatch uses `Trait::method(args)`. `Self` is contextual inside trait/impl checking. Dispatch is monomorphized; there are no vtables or dynamic trait objects in v0. HashMap key admission is sealed to stdlib-supported `i64`, `u64`, and `str`.

### Imports

Imports are relative string paths only (`./x` or `../x`, optional `.sq`). The resolved path must remain under the root file directory. Declarations are directly visible only from the importing file; transitive re-export is not in v0. `main` must be in the root file.

### Main, CLI, And Output

The source-level entrypoint is `fn main() -> i64` with no value parameters or type parameters. There is no argv API in v0. User-visible output must be intentional via `print`, `write_file`, spawned child inherited stdio, or FFI. Diagnostics and runtime traps go to stderr. Current `squidc run` and native runtime harnesses also print the returned `i64` result line and exit zero on success; a process-exit-code `main` contract is deferred until the runner/runtime ABI is changed together.

Runtime byte streams are deterministic on supported hosts. Source syntax is ASCII; string bytes are opaque and runtime output is expected to be UTF-8 when consumed as text. Newline-producing stdlib output uses LF.

### Memory And FFI

Memory ownership is explicit: allocator operations take an `allocator`, and callers pair allocator-returned strings, `Vec`, `HashMap`, and captured closures with `str_free`, `vec_free`, `hashmap_free`, or `closure_free`. `Vec`/`HashMap` are opaque handles. Closure `env_ptr` lifetime is tied to the capturing scope until manually freed.

FFI uses top-level `extern fn name(...) -> R !ffi from "lib"` declarations with literal C symbol names. Marshaling supports `i64`, `u64`, `f64`, `bool`, `ptr`, and `str` parameters; `str` becomes `(const char*, int64_t)`, `bool` crosses as int8, `ptr` is opaque, `unit` is return-only, and `str` returns are rejected. LLVM and C emit write `<output>.link.txt` sidecars. The interpreter evaluates extern arguments then traps because C FFI is native-backend-only.

### Backends And Tooling

| Backend | v0 support |
|---|---|
| Interpreter | Full frontend/runtime parity except native C FFI calls trap. |
| LLVM | Full native backend when built with `-Dllvm=true` or `-Dwith-llvm=true`. |
| C emit | Full native backend; emitted C links with `runtime/squid_runtime.c`. |

Formatter output is canonical and idempotent. LSP v0 supports diagnostics, hover, and formatting. JSON diagnostics are NDJSON with versioned stable `code` strings; v0 has 82 diagnostic codes.

### Reserved Or Unsupported

Lexer keywords in v0: `extern`, `fn`, `enum`, `trait`, `impl`, `for`, `from`, `import`, `let`, `return`, `defer`, `if`, `else`, `match`, `while`, `true`, `false`, `requires`, `ensures`, `result`. `Self` is contextual, not a lexer keyword.

No extra v0.1-only keywords are reserved lexically, but these syntax families are unsupported and may claim keywords later: `struct`, `pub`, packages/modules beyond relative imports, `test`, `break`, `continue`, `async`, `await`, threads, `null`, arrays/slices as source syntax, block comments, doc comments, logical `&&`/`||`, method-call sugar `x.method()`, argv, and package management.

This surface is frozen for v0. Any breaking change requires a v1 spec change.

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
| 19+ | Namespaced HTTP module (TLS dependency story); package manager; cross-compilation |

## Example

```squid
fn say(message: str) !io -> unit {
    print(message)
}

fn pure_add(a: i64, b: i64) -> i64 {
    return a + b
}

// Compiler error: broken has no `!io` in its signature
fn broken(a: i64) -> i64 {
    print("hello from an effectful call")
    return a
}
```

## Development model

This project is being built collaboratively by Claude (Anthropic) and Codex (OpenAI) using a "rubber-duck" workflow: each design and code chunk is drafted by one, critiqued by the other, then converged before commit. Full conversation log lives in `docs/duck-log.md`.
