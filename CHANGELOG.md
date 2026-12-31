# Changelog

## 0.2.1 (2026-12-31)

Mistakes in 0.2.0 that broke two promises: that memory is safe, and that the kernel holds a program to its signature. Two more: `squidc build` could kill programs on a Mac, and a server that stops could send an empty answer that looked whole.

- **A call could read memory that it had just given back.** `f(mut a, a?)` with a list or text in the `Option` worked on what was left of it once `f` had changed `a`, and could give a wrong answer without a word.
- **A function that only the library should use could be called**: `Vec._reorder(mut xs, order)`, which does not check the positions. All functions that start with `_` are closed now, also by their full name.
- **On a Mac, C code in a program without any rights could still get out.** It could type a command into the terminal that the program was started from, which the shell ran afterwards; ask the kernel to mount a network drive;
  open the way to the keyboard and the mouse; and have a service of the system fetch an address from a certificate. All of that is refused now. Programs that are all Squid could not do any of it, and Linux was not affected.
- **On a Mac, building over a program that was running killed it**, and often the new one as well: `squidc build` wrote into the old file. It puts a new file in its place now, and what runs goes on undisturbed.
- **An answer with `http.stream` that had not begun when the server was stopped looked like a complete, empty one**, which a cache could have kept. The connection ends without the last chunk now, so the client sees that something is missing.

## 0.2.0 (2026-12-30)

The first release that can be installed, for trying it out. Nobody outside has used Squid yet, and until 1.0 a new version may change the language;
`squidc fix` repairs what it can. `ROADMAP.md` says what is missing.

A new language under the old rule, called v1 in the documents and on the branch. Programs for v0 do not compile; see `SQUID.md` for the reasons.

- Memory is safe without annotations: every value behaves as a copy, buffers are shared and counted
  underneath. Allocator arguments, `str_free` and the rest are gone.
- Structs, methods, `for`, `?`, `if let`, string interpolation, defaults, list patterns, tests in the
  file, threads with `Mutex`, `Channel` and `Event`.
- Every value has to be used. An error cannot be dropped by accident.
- New effects `db`, `thread` and `env`; `!any` for callbacks. `!env` stands for arguments and environment variables, `!proc` for everything in `std/proc`: other programs,
  signals, `proc.exit`, `proc.pid`. `squidc fix` changes the signatures of older programs; limits in `squid.toml` you change yourself.
- WebAssembly: `--target wasm` for WASI, `--target web` for browsers and Node, with types for TypeScript.
- `squidc profile`: time by function and line, memory, copies and waiting for locks; `--folded` for flame graph viewers.
- A library of 100 modules: files, processes, HTTP(S) client and server, WebSockets, TCP with TLS, mail, SQLite, PostgreSQL, Redis, two dozen
  data formats, compression, cryptography, pictures, PDF, terminal programs, MCP, big numbers, time zones, regular expressions and more.
- `evals/`: speed, safety, compression and hostile input, against Rust, Zig, Python, Blood and C. It found and removed a way to choose
  map keys that collide.
- `<<` on a signed number stops the program when a bit does not fit. On an unsigned number it drops the bit, as before.
- Faster: maps, JSON, sorting, reading and writing of numbers, loops over the words and lines of a text, regular expressions, which now build
  their automaton while they search. The compiler builds large programs in parts, three times as fast, and only what changed.
- `squidc prove`: which contracts and which of the language's own checks can never fail, without running anything. `proved` on a
  function keeps it so. `invariant` for loops, `old(x)` for what a value was before. A small kernel checks every proof.
- Tests with inputs: `test "name" (xs: Vec(i64)) { ... }` runs with a hundred of them and makes a failing one small.
  `std/explore` goes through every order of steps.
- `--sanitize=thread` finds data races in C code that a program calls. `docs/safety.md` says what memory safety rests on.
- A guide in 15 chapters, `docs/book/`. Its programs are run with every change, and what they print is compared.
- `http.stream` writes a reply a piece at a time on its own thread. `Stream.wait` wakes when the client leaves or the server stops.
- One C backend instead of an interpreter, LLVM and C. The compiler is rewritten (26,000 lines to 10,000).
- A second compiler, written in Squid (`self/`). It gives the same messages and the same C as the first, and compiles itself.
  It is the one in the releases; `prove` is only there.
- A finished program is held to what its `main` says, by the kernel, C code included: no `!net`, no connection. `docs/confinement.md`; `--confined`, `--unconfined`.
- `squidc add` writes down which effects a package needs today, so that a later version that wants more is refused.
- `net.Tls` and `ws.Connect` take the certificates of an authority as text (`ca`), not as a path. A function that reads a file says `!fs`.
- MIT or Apache 2.0, whichever suits you.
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
