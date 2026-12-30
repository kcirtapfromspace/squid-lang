# Changelog

## v1 (unreleased)

A new language under the old rule. Programs for v0 do not compile; see `SQUID.md` for the reasons.

- Memory is safe without annotations: every value behaves as a copy, buffers are shared and counted
  underneath. Allocator arguments, `str_free` and the rest are gone.
- Structs, methods, `for`, `?`, `if let`, string interpolation, defaults, list patterns, tests in the
  file, threads with `Mutex`, `Channel` and `Event`.
- Every value has to be used. An error cannot be dropped by accident.
- New effects `db` and `thread`; `!any` for callbacks.
- WebAssembly: `--target wasm` for WASI, `--target web` for browsers and Node, with types for TypeScript.
- `squidc profile`: time by function and line, memory, copies and waiting for locks; `--folded` for flame graph viewers.
- A library of 26 modules: files, processes, HTTP(S) client and server, WebSockets, SQLite, PostgreSQL, JSON, CSV, TOML, protobuf,
  time zones, regular expressions, hashes, compression and more.
- `http.stream` writes a reply a piece at a time on its own thread. `Stream.wait` wakes when the client leaves or the server stops.
- One C backend instead of an interpreter, LLVM and C. The compiler is rewritten (26,000 lines to 10,000).
- A second compiler, written in Squid (`self/`). It gives the same messages and the same C as the first, and compiles itself.
- `new`, `run`, `test`, `fix`, `doc`, `guide`, `add`, `fetch`; a complete language server.

## v0 (2026-05-06)

First public release. Squid is an LLM-readable systems language with effects-in-signatures.

Headline features:
- 9 effects with caller-side propagation: alloc, ffi, fs, io, net, panic, proc, rand, time.
- 8 primitive types: i64, u64, f64, bool, str, unit, ptr, allocator.
- Generics + traits (monomorphized): Vec(T), HashMap(K, V), Option(T), Result(T, E), Hash, Eq.
- Closures with explicit allocator capture.
- Contracts (`requires`/`ensures`), `defer`, pattern matching.
- Multi-file imports (relative paths, direct visibility).
- FFI to C (extern fn).
- LLVM backend, C-source emit, tree-walking interpreter.
- LSP, formatter, JSON diagnostics.
- 82 diagnostic codes (machine-checked).
- LLM-friendliness benchmarks (SSC/CER/STR/DRR/HRS).

Per-phase breakdown (0-25):
- Phase 0: scaffold + lexer.
- Phase 1: parser + tree-walking interpreter (`fib(30)` works).
- Phase 2: effect system with caller-side propagation.
- Phase 3: type checking, enums, matches, exhaustiveness.
- Phase 4: JSON diagnostics and stable codes.
- Phase 4.5: canonical formatter.
- Phase 4.6: runtime contracts.
- Phase 4.7: LSP diagnostics, hover, and formatting.
- Phase 5: LLVM backend.
- Phase 6: allocator/string stdlib builtins.
- Phase 7: frame-owned `defer`.
- Phase 8: `Result(T, E)`, `FsError`, and Result-returning `read_file`.
- Phase 9: function generics, `Option(T)`, and stdlib helpers.
- Phase 10: `Vec(T)` and `HashMap(K, V)`.
- Phase 11: source-level imports.
- Phase 12: byte string operations and numeric parse errors.
- Phase 13: arithmetic and bit operators with checked traps.
- Phase 14: `write_file`, `spawn_process`, and `!proc`.
- Phase 15: Squid-to-C source emit.
- Phase 16: closures and first-class fn types.
- Phase 17: stdlib callback effect polymorphism.
- Phase 18: UTF-8 codepoint helpers.
- Phase 19: traits, impls, `Hash`, and `Eq`.
- Phase 20: `u64` and unsigned operations.
- Phase 21: `f64` and float conversions.
- Phase 22: LLM-friendliness benchmark foundation.
- Phase 23: DRR/HRS validation infrastructure.
- Phase 24: FFI to C.
- Phase 25: v0 release prep (exemplar + bug bash + spec lock).

Counts at v0 (machine-measured):
- Diagnostic codes: 82.
- Built-in stdlib functions: 43.
- Tests: 799.
- Synthetic stdlib decls: 23.
