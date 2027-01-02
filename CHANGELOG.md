# Changelog

Squid is an early alpha. Its makers use it, and nobody else has for long. A release may still change the language, and `squidc fix`
repairs what it can. Releases are counted, and the newest is at the top: 0.0.3 is the third, and came after 0.2.1.

To install the newest, or to update:

```sh
curl -fsSL https://squid-lang.org/install.sh | sh
```

## Next

- **Adversarial decoder security & stdlib resource hardening.** Added a 364-case adversarial decoder harness (`evals/security/decoders.{sq,py}`, `claims/checks/input.py`) enforcing explicit wall-time and peak-RSS-delta bounds across 35 decoder entrypoints in 33 stdlib modules (optimised and under `--sanitize`). Hardened `std/gzip` (chunked inflation), `std/snappy` (chunked accumulation), `std/lz4` and `std/zstd` (power-of-two initial buffer reservation), and `std/svg` (capped `<use>` expansions and raised visit cost) so decompression and XML/SVG expansion bombs are rejected promptly within strict memory limits.
- **Stronger claims, macOS VM Metal confinement, and compiler parity.** Closed all 7 previously missed blind `memory` fault classes across `tests/alias.py`, `tests/shapes.py`, and `tests/run/memory_witnesses.sq`, added `claims/checks/twins.py` for automated Zig/self-hosted parity checks, split `[held]` into `[held_linux]` and `[held_macos]`, added `AppleParavirtDeviceUserClient` for virtualized Apple Silicon Metal confinement under `[limits] graphics = true`, fixed a Zig vs self-hosted diagnostic divergence on duplicate struct fields, stabilized `tests/cache.py` under slow CI VMs, and added 4 harder multi-file tasks to `evals/agents/` plus the blind 12-program `evals/heldout3` benchmark suite.
- **Faster vector loops in large programs.** Typed writes keep the element size visible to the C compiler across separate files. See `bench/split_loops` for a repeatable comparison.
- **Checked text and bulk edits.** `s.try_slice(from, to)` returns `.none` for invalid UTF-8 byte ranges. `Vec.copy_within` handles overlapping ranges and `Vec.copy_from` copies from another list. The bytes module gains `u16_le` and in-place little-endian writes for 16, 32 and 64 bits.
- **Local builds.** Large growing buffers retain less memory on macOS. The compiler trims old objects toward a 10 GB cache target, adjustable with `SQUID_CACHE_GB`. The optional `tools/squid-local` wrapper pins a compiler, previews edits and explains copy samples in text or JSON.
- **`m.entry(key, start)` and `m.entry_with(key, || ...)`** are `m[key]` that make the entry where `m[key]` would stop the program: `counts.entry(word, 0) += 1`, `lines.entry(word, []).push(i)`, `teams.entry_with(name, || Team { members: [] }).members.push(who)`. `entry` evaluates `start` eagerly; `entry_with` runs its closure only when the key is missing, both as a value and as a mutable place. Both look up the key once.
- **Zero-copy `let` views, partial closure captures, and jump-table `match`.** `let row = grid[i]` borrows in place when neither the binding nor its owner changes during its lifetime, and releases dead direct aliases (now across all managed non-resource types via a linear per-block scan) before subsequent copy-on-write mutations. Closures capture only referenced struct fields plus fields that keep open resources alive. Unguarded `match` expressions with four or more variant or integer arms emit a `switch` jump table (including in the self-hosted native reader).
- **Profiling, security, networking, confinement, and Wasm.** `squidc profile --exact-copies` counts every copy-on-write allocation (with fixed macOS `atos` symbolication). `hash.hidden` adds a constant-time optimizer barrier used by `std/crypto`. `std/net` sets `TCP_NODELAY` on connect and accept. `[limits]` adds `graphics = true` for macOS Metal confinement. WebAssembly buffer growth avoids byte-by-byte WASI `realloc`.
- **JSON `HashSet(T)` and function-effect joining.** `std/json` encodes and decodes `HashSet(T)` as JSON arrays. Unpinned function values and closures join their concrete effect sets cleanly across `if`, `match`, `??`, list literals, and generic calls without leaking `!any`.
- **Decoupled UI tooling and stronger self-hosted parity.** `tools/ui` builds directly with `squidc` and runs portable unit tests in CI. `tests/self.py` now compares `fmt`, `guide`, and `--target web` `.js`/`.d.ts` outputs byte-for-byte between the Zig and self-hosted compilers and expands self-hosted suite coverage (`cache`, `confine`, `steady`, `profile`, `wasm`, `views`).
- **Sorting is as fast as Rust's or faster, except `sort_by`.** `sort()` and `sort_by_key` take 0.5 to 0.75 of the time Rust takes for 300,000 numbers, keys or names (before: 1.6 to 3.9 times), and a list that is in order already is left alone. A heap in the order of its elements (`heap.new<i64>()`, `Heap.from`) and any heap of 32 KB or more take about what Rust's takes (before: 1.4 times). Every result is the same as before, for every input: `tests/run/sort_same` holds the new code to what the last release gives. `sort_by` is as it was.
- **A build without Zig.** `tools/bootstrap.sh` builds the compiler from itself as one C file, with a C compiler and nothing else, and `tests/bootstrap.py` holds the result to what the way through Zig gives. This changes nothing for users.
- **A printed line arrives when it is printed**, in a pipe or a file as in a terminal: `./server | tee log` shows the address at once, and two programs can talk through pipes line for line. A hundred lines go out one by one and one more for each hundredth of a second; faster ones gather and are sent before the program waits or ends, so two million lines take as long as before. `docs/book/10-programs.md` says when `io.flush()` is still yours to call.
- **`if x = 3`** is told that `=` gives a value and `==` compares.
- Tests: `tests/cfuzz.py` tries the C of the runtime that reads what strangers send (HTTP/1, HTTP/2, WebSockets, PostgreSQL results and statements, JSON, lines, gzip) inside real programs with the sanitizers, with inputs that libFuzzer picks by the code they reach (Linux; a Mac replays the saved ones). About fifteen hours of search on single processors, 36 million inputs over ten harnesses, found no fault.
- The random-program testers got a third maker, `tests/shapes.py`, whose programs have types of their own and are made of tables, so that a new shape is a line; and the claim `memory` has a check with a verdict, `claims/checks/memory.py`, with new seeds on every run. Of fourteen faults by somebody who had not seen it, it found seven at the first meeting, and two of the other seven were seen by no suite that was tried. It is prepared and not yet on the label.
- Fixed: `evals/heldout2/run.py` ended in a NameError when its limit was passed.

## 0.0.3 (2027-01-01)

- **Releases are counted from now on**: this one is 0.0.3, the third, and the next will be 0.0.4. 0.2.0 and 0.2.1 keep their names, and this one is newer than both. A number says which came later, and no longer looks as if it said how finished Squid is. The promise below holds as before.
- **A new home.** The repository is `github.com/bilateralco/squid-lang` and its trunk is `main`, so `git clone` needs no `-b v1`. The old address forwards. The website has a repository of its own, `bilateralco/squid-lang.org`, and its page of changes is `squid-lang.org/changelog/`.
- **`squidc run` and `squidc test` start at once.** They make machine code by themselves, for ARM and Intel, on macOS and Linux. A program of one line runs 0.01 s after an edit instead of 0.16 s, and the whole compiler, 26,000 lines, after 0.23 s instead of 3.
  Such a program takes about 1.7 times as long as the test build by C before it. `squidc build` still makes the fast one. What our machine code cannot do goes by way of C as before; `SQUID_NATIVE=no` sends everything there.
- **No C compiler to install.** The installer fetches one, LLVM as the Zig project builds it (50 MB, from ziglang.org), and `squidc` uses it for every program that needs no library of the system. `SQUID_CC` and `CC` still come first.
  `cc` is still needed for programs with curl, SQLite, zlib, PostgreSQL or C libraries of your own, for `--sanitize` and for `squidc profile`. `SQUID_LLVM=no` leaves it out.
- **What compiled with 0.2.0 compiles with this one**, as it is or after `squidc fix`: 156 programs and 1,402 signatures of the library are checked with every change. `docs/book/15-packages.md` says what is promised from now on and what is not.
  So do 227 tests of the old library, in the new one. `api-diff.txt`, next to the binaries, names the public functions, types and constants that came, went or changed since the last release.
- **Arithmetic that answers.** `a.checked_add(b)`, `checked_sub`, `checked_mul` and `checked_div` of an `i64` give `.none` where the operator would stop the program. `squidc new` also works in a folder that is there.
- **`db.write_transaction`** in `std/sqlite` takes the turn to write before it begins, for programs of which several use one file.
- **What we say has an age and a proof.** `claims/` holds it: since when it has held, and how many faults put in on purpose its check finds. `GUARANTEE.json`, next to the binaries and signed by GitHub, says what was tried on these very files, what failed, and what nobody checks. `ROADMAP.md` says where this is going.
- **The book is in the compiler.** `squidc guide threads` prints the chapter about threads, and `squidc guide` ends with the list of all fifteen.
- **Tasks that end together.** `task.group(|mut g| ...)` returns when every thread started in it has ended. Once it has its result, by the last line, `return` or `?`, it asks the rest to stop; `group_within(seconds, ...)` also does so
  when time is up. A stopped task sees what it sees when a time limit has passed, so there is nothing new to handle.
- **Arrays of fixed size.** `[i64; 4]` is a type: four numbers that lie in the value itself, in a struct for instance, with no memory of their own. `[0; 4]` makes one. A trie with two links in each node takes 1.04 times as long as the same in Rust,
  and three to four times as long when a `Vec` holds the links.
- **A debugger.** `squidc debug app.sq` holds a program at a line, at a function or when a condition is true, goes on by lines, and shows variables by their names, as `print` would. A trap stops at your line, with everything still there.
  It works with threads, and in VS Code, Neovim and other editors that speak the Debug Adapter Protocol (`editors/README.md`). `docs/book/08-tests.md` has a session.
- **Limits: folders, ports and hosts.** `!fs` was every file and `!net` every address. `[limits]` in `squid.toml` now names what may be read, written, listened on and connected to, and `std/limits` does the same once the arguments are read.
  It holds C code too. If the kernel cannot hold a program to them, it does not start. `docs/book/15-packages.md` and `docs/confinement.md` say more, also about what a Mac cannot do.
- **C takes lists of numbers and structs.** An `extern fn` of your own can be given a `Vec` of numbers, which goes as a pointer and a length like text, and can take and give back structs of numbers. `as "name"` after the library says what C
  calls the function, so one symbol can have several signatures. Fixed with it: of two files that gave the same C function different signatures, the second was called with the types of the first.
- **Variable fonts.** `face.at("wght", 700.0)` is the same font in bold, for any axis that it has; `face.axes()` lists them. `face.gap()` is the space that a font wants between two lines.
- **JPEGs are read about ten times as fast**, and come out the same bit for bit as with libjpeg-turbo, `smooth` or not. Files with 16-bit
  tables are read too. `image.size` says how large a picture is without decoding it.
- **`Vec.filled` is up to 80 times as fast** for long vectors: 4 MB of zeros take 0.05 ms.
- **Large structs are passed by address**, so a method of one costs no copy. Programs with many of them are up to a tenth faster.
- **Capitals everywhere.** `unicode.upper` and `unicode.lower` know all letters of Unicode: `ñ`, `ß`, `ж`. `str.upper` and `str.lower` still change `a` to `z` only.
- **WebP and GIF.** `std/image` reads both, and `std/webp` and `std/gif` do by themselves. What comes out of WebP, lossy or not, is the same bit for bit as with libwebp.
- **The web server speaks TLS, HTTP/2 and HTTP/3.** `http.Server { certificate: .some(http.certificate(chain, key)?) }` is a server with TLS, and the certificate can be replaced while it runs. HTTP/2 comes by itself, with TLS and without;
  `http2: false` turns it off. HTTP/3 comes with `http3: true` and needs OpenSSL 3.5; it is slow with many connections, so a busy site wants a proxy in front. The handler stays as it is. `docs/book/11-web.md` has it all.
- **Smaller programs.** A service of 1,800 lines takes 0.63 MB instead of 0.95, the smallest programs a quarter less, and the compiler itself 6.4 MB instead of 9.1. They run as fast as before.
- **Servers hold less memory.** Each thread keeps freed blocks for the next of their size, but a text that grew gave without taking, until there were thousands in every thread. The same service holds 17 MB under load instead of 26.
- **Terminal programs in a browser.** `std/term` and `std/tui` build for WebAssembly: their tables and screens are text, and work without a terminal.
- Fixed: on a Mac, the stack trace of a program made by `squidc build` could name functions that had not been called.
- Fixed: seven functions that the core library keeps to itself, such as `_from_bytes`, could be called from outside, although the notes of 0.2.1 said that all of those are closed.
- Fixed: a program that goes through a tree could run at half its speed, depending on where the linker had put the constant for an empty branch.
- Fixed: a module that needs one that WebAssembly does not have, such as `std/png`, is refused with the reason. It ended in errors of the C compiler or the linker before.
- Fixed: generic code calls the method of the trait, also where the type has one of the same name by itself. Such a program may print something else now.
- Fixed: an answer of `http.stream` with the status 205 could have a body.
- Fixed: the compiler stopped with a trap of its own, and no explanation, when a closure changed a part of something from outside, as in `each(|x| { xs[0] = x })`. It says now that a closure holds a copy. 0.2.1 has this fault.
- Fixed: a program with 500 warnings could be refused with "4 errors" and none of them shown. Warnings and errors have a limit each.
- Fixed: with Node.js 20 or 22 as the WebAssembly runtime (where wasmtime is not installed), `squidc run --target wasm` and `squidc test --target wasm` could end with a segmentation fault of Node once the program had taken some tens of megabytes of memory.
- `--sanitize` builds faster where C compilers were slow with long functions: 6 seconds instead of 40 for one of our tests, with Clang on Linux. The reports name the same functions and lines.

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
