# Inside squidc

`compiler/main.zig` (commands) → `project.zig` (finds files, packages, `std/*`) → `lexer.zig`,
`parser.zig` (→ `ast.zig`) → `sema.zig` (declarations), `check.zig` (bodies → `tir.zig`) →
`codegen.zig` (one C file) → `cc`. `diag.zig` holds the diagnostics; every one has a stable code, and a
`fix` when the change is certain. The standalone C file starts with `lib/runtime/squid.h` and `squid.c`,
then the C parts of the `std` modules it imports, then the generated code: one translation unit, all
of it `static` where possible.

`check.zig` checks a generic function once by itself, for its errors, and once for each set of types it is
used with. The second pass makes the typed tree, so the backend never sees a type parameter.

Loop nodes carry their invariants in source order. Both function trees keep `proved`.
The checked body pairs each parameter used by `old` with a snapshot local. The backend retains
these before preconditions and releases them after deferred actions and postconditions.

## Native builds

Both drivers give the same C and argument lists to `compiler/lib/runtime/native.c`. The Zig
executable links that file directly. The compiler in Squid calls it through `std/native`.
`--emit-c` always writes the complete translation unit. WebAssembly also takes that path.

For native builds the comments `// native trace`, `// native modules`, `// types` and
`// bodies` delimit sections. The splitter relies on the generator's layout. A function
starts at column zero with its signature on one line. Its closing brace either ends that
line or stands at column zero. Keep that convention when changing the backend.

* One object holds the core runtime, trap walker and optional profiler. The imported C modules
  share another object so their private helpers and state stay together. The driver extracts
  prototypes for `sqx_` entry points and the helpers listed in `nb_export`. When adding a
  runtime helper used across that boundary, check both the split build and standalone C.
* The common header holds types, prototypes, immutable descriptions, sites and small functions
  (up to 24 lines, or 100 for release builds with at least 45,000 lines in the body section). `SQ_DEF` gives generated functions static linkage in standalone C and hidden
  visibility across parts. `SQ_MINE` still keeps developer builds' frames separate. Only the
  first program part defines mutable constants, the entry wrapper and `sq_trace_names`.
* Count the lines of the remaining functions. Each 4,500 lines adds a part, up to 12, so the same
  source gives the same parts on every machine. As many C compilers run at once as there are
  cores; `SQUID_JOBS` can lower that. Functions stay in order and boundaries fall between bodies. Below 4,500 lines
  ordinary release builds retain whole-file optimization. Development, sanitizer and profile
  builds still reuse the runtime even with one program part.

Under the existing cache's `build/objects`, each object key includes the source and common
header bytes, compiler path and file metadata, compiler arguments and relevant environment.
`SQUID_CC` takes precedence over `CC`, then the compiler that came along (`$SQUID_HOME/cc`, by default below
`~/.local/share/squid`), then `cc`. The one that came along is left aside for programs that link a library of the system, for
sanitizers and for the profiler: it knows C and nothing else. `tools/install.sh`
fetches it from the Zig project and checks it against `tools/llvm.sums`, which goes with each release; we pass nothing of it on.
Each version has a folder of its own, and `cc` names that folder and is new with every installation, so the keys below notice a change. Link keys include the ordered objects and
link arguments. A builder locks just the entry it is filling and checks again after locking.
It renames a completed output into place, then records its size. A missing or short file is a
miss. Each compiler runs in a process group so interruption can stop its descendants too.
Clear the build cache when changing system headers or libraries in place.

A body edit that leaves the common header and boundaries alone normally changes one object.
Function, type and site numbers still follow discovery order. Adding a declaration, changing
a small inline body or moving source locations can invalidate every program part.

`squidc build` leaves out what nobody calls (`-dead_strip` or `--gc-sections`, by what the C compiler says it builds for).
A place in the source has no symbol (`SQ_NAMELESS`), and a constant that is read as a whole begins at a multiple of 64 (`SQ_WHOLE`),
as one that lies across two pages can halve the speed of a loop.

## Memory

A shared block begins with its count. Generated code looks at the count in place and calls `sq_str_gone`, `sq_vec_gone` and
their like only for the last owner; a copy of that path in each place made programs a quarter larger and none faster. Boxes keep it in place.
Blocks of up to 128 bytes wait, by size, in a store of each thread for the next of their size. Whoever frees one must know the size it was made with,
and a small block that grows goes through `sq_block_grow`, not through `realloc`: that would take from one size and give to another.
With `--sanitize` there is no store, and the tools see every block.

## Our own machine code

`squidc run` and `squidc test` do not start a C compiler for each program (`App.machine` in `self/src/main.sq`; only the
compiler in Squid has it, the one in Zig goes by C). `codegen.sq` stays the one place that says what a program does:

1. `native_read.sq` reads the C that it wrote into a tree with types. It knows the C that `codegen.sq` writes and nothing else, and
   refuses the rest. What the runtime offers it knows from `native_protos.sq`, which `tools/native_protos.py` makes.
2. `native_lower.sq` turns that into blocks and registers (`native_ir.sq`). `native_check.sq` holds a module to the rules, and
   `native_print.sq` writes the tree as C again, so that each step can be tried by itself (`tests/native_read.py`).
3. `native_regs.sq` gives out registers, `native_arm64.sq` and `native_x64.sq` write instructions, `native_blob.sq` the image.
4. The runner (`runner.c`, with the whole runtime in it) maps the image, confines itself and starts it. The C compiler builds it once
   and `build/objects` keeps it; a program with curl, SQLite, zlib or libpq gets one with those modules. Its table of functions comes
   from `tools/native_symbols.py`. A number made from the runtime's sources is in both, and an image with another one is refused.

The image and what the program may do reach the runner by two files that have no name. What the program may do never comes from
the image. The kernel holds the program before its first instruction runs; on a Mac also where all of it is Squid.

What this cannot do goes by way of C, without a word: `env.program`, since there is no file to start again, C in a package,
`--sanitize`, `--confined`, `--unconfined` and `SQUID_CFLAGS`. `SQUID_NATIVE=no` sends everything there. `SQUID_NATIVE=only` makes an
error of it and says why, which is what the tests use: `python3 tests/native.py [COUNT]`. After a change to the runtime's functions run
both tools. `NOTES-native.md` and `NOTES-read.md` say what was measured and what is left.

## The same in Squid

`self/src/` has one file for each of those, with the same functions in the same order and nearly the same names,
so that the two can be read side by side. What is different:

- A pointer into the tree is a value. Copies are counted, so handing out a subtree costs one addition.
- Zig's checker, constants and backend share a `*Sema`. Here one of them has it at a time: `s.take()` moves the
  tables into a checker (`Ctx`), and they go back when it is done. That keeps every buffer at one holder, or each
  `push` would copy it.
- `self/pack.sq` writes the library, the runtime and the guide into `src/library.sq`, as Zig's `@embedFile` does.
  That file is generated and not in the repository.

```sh
squidc run self/pack.sq            # from the root of the repository
squidc build self -o squidc2       # squidc2 can do the same again
python3 tests/self.py              # all of what is said below; `compare`, `proof` or `suites` for a part
```

`compare` runs both compilers over every program and package in the repository, good and broken ones, and wants
the same bytes: diagnostics as text and as JSON, and the C. Types are numbered in the order in which they are first
asked for, and the numbers are in the C, so equal C means that both went the same way through the program. `proof`
builds the compiler with itself twice; the second and the third must write the same C. `suites` runs the tests
below with the compiler that built itself.

## Memory in the generated code

`codegen.zig` begins with the rule: every value is either *borrowed*, when someone else holds the count, or
*owned*, when it is in a C variable that the innermost frame will drop. An all-zero value holds nothing, so
moving means copying the bits and zeroing the source.

- Arguments go borrowed. So `len(xs)` costs no counting.
- A read of a variable stays C text until something later in the same expression could change that variable.
  Then it is copied first (`Fun.steady`). There are no references in the language, so "could change it" is a
  look at the tree: an assignment to the variable, or a `mut` argument rooted in it (`Mutates`). A field, an element
  and what `a?` gives still belong to the variable (`root`).
- `for` and `match` look into their subject in place, unless the body can change it.
- A place such as `xs[i].name` is worked out in two steps: the indexes in reading order, then, after the right
  side, the address. Taking the address gives every buffer on the way a single holder (`sq_vec_own`), so no
  address is ever kept while other code runs.
- `m.entry(k, start)` is such a place where it is changed (`entry` in the tree, `made` in the backend): key and
  `start` are worked out with the indexes, and the entry is made with the address (`sq_map_mut_or`). Read as a value
  it is an ordinary call. The checker knows it by the method of `core.sq` that the call resolves to, not by its
  name: a trait of the program that gave a map type an `entry` of its own keeps it (`ownEntry`), and what a call
  meant when its code was first checked, by itself, is what it means in every use of that code.
- An array is a struct in C with the elements in it (`struct { int64_t a[4]; }`), so a copy is an assignment. A value
  with one in it is not copied only to be looked at: it is borrowed by its address (`Fun.pointer`). While an array with
  counted parts is filled, what is not there yet is zero.
- A value of more than 64 bytes goes to a function as a `const T *` (`Gen.byPointer`). In `f(a, change(mut a))` that
  would show the new `a`, so there it is copied before, like any other value.
- Counts are plain until `sq_threads` is set, atomic after. That happens before the first thread exists.
- Freeing goes 100 values deep by recursion; the rest waits in a list (`sq_later`), so a long chain cannot run
  out of stack.

`tests/fuzz.py` exists because of these rules. It writes programs that read and change values in the same
breath, and compares what they print with a model that copies everything. Change anything here, and run it
with a few thousand: `python3 tests/fuzz.py 3000 1`. `tests/shapes.py` does the same with types that differ from
program to program and with most of the library, and is where a new shape goes: one line in its table `LIB`,
or one function `s_...` or `x_...` with its model. `claims/checks/memory.py` runs all of them with new seeds.

## The standard library

`compiler/lib/std/NAME.sq` is `import "std/NAME"`. What Squid cannot do itself is in
`compiler/lib/runtime/NAME.c`, reached through `extern fn ... from "squid"`. Both are listed in
`project.zig`. If the C needs a library, its first line is `// link: sqlite3`. `core.sq` is what every
file has without an import.

Write as much as possible in Squid and as little as possible in C. Names, wording and brevity as in
`core.sq`. Every public item has a `///` comment that says what a caller must know and nothing else.
A function whose name starts with `_`, and a field whose name starts with `_`, is private to its file.
Effects must be exact and honest, also on `extern fn`: the compiler believes them.

### Calling C

`extern fn _read(path: str, mut out: Vec(u8)) !fs !alloc -> i32 from "squid"` in `std/fs.sq` calls

```c
static int32_t sqx_fs__read(SqStr path, SqVec **out);
```

- The name is `sqx_<module>_<name>`; `File._close` becomes `sqx_fs_File__close`. (`core` has no module part.)
- `i64` … `f64`, `bool` go as themselves, `str` as `SqStr`, `Vec(T)` as `SqVec *` (null when empty),
  `HashMap` as `SqMap *`, `handle` as `SqHandle *`, a function as `SqFn`, `unit` returns as `void`. Structs
  and enums cannot be named in C, so pass their parts.
- By-value arguments are **borrowed**: do not free them; retain (`sq_str_retain`, `sq_retain`) what you keep.
- `mut` parameters are pointers to the caller's variable, which always holds a valid value. Drop the old
  value when you replace it. Before writing into a `Vec`, make it yours: `sq_vec_own(out, more, type)`.
- Results are **owned** by the caller: return a fresh `SqStr`/`SqVec`, or one you retained.
- For `fn f<T>(x: T, ...)`, `x` goes as `const void *`, and one `const SqType *` for each type parameter follows
  the arguments. A returned `T` goes out through a first parameter `void *out`.
- `from "squid:site"` adds a last parameter `const SqSite *site`, for `sq_trap(site, "...")`.
  `from "squid:spawn"`: it can start another program. So can C whose `extern fn` says `!proc`. A program in which nothing like that can be reached is held even if its `main` says `!proc`.
  `from "squid:move"`: arguments of type `T` are given to you, owned, as `void *`.
- `T` cannot be made in C out of nothing: hand it back in a `mut out: Vec(T)`.

Text from outside must be checked: use `sq_str_lossy(p, n)`, or give bytes back and let Squid call
`str.from_utf8`. `sq_cstr(s)` gives a C string to `free`, or null when there is a zero byte inside.
Every `str` in the program must be valid UTF-8.

A system call that fails gives back `errno` (0 for success), and the Squid side builds the error: C
never prints and never stops the program because of something outside it. Restart on `EINTR`. Open
everything with `O_CLOEXEC`.

### Things that must be closed

```c
typedef struct { SqHandle h; int fd; } SqFile;
static void sq_file_drop(SqHandle *h) { close(((SqFile *)h)->fd); free(h); }
... SqFile *f = sq_handle_new(sizeof *f, sq_file_drop);
```

```squid
pub struct File { _h: handle }
```

A handle is counted like everything else and closes itself when the last copy goes. Copies share it.
Handles can be used from several threads at once, so what is behind one must be safe for that: take a
lock, or say so and trap.

Blocking calls are fine: threads are real ones. `sq_threads` is false until the first thread starts;
only `std/task` changes it.

## The profiler

`squidc profile` builds with `-DSQ_PROFILE`, `-g` and `#line` before every line of C, so that the system's
own `atos` or `addr2line` turns an address into the Squid functions and lines around it, inlined ones too.
(With Clang on Linux, install LLVM's `llvm-addr2line` as well: GNU's gets lines wrong in what Clang writes.)
`runtime/profile.c` takes the samples: on a Mac a thread stops each running thread for a moment every
millisecond, on Linux each thread has a timer that counts its processor time. It follows frame pointers and
writes the addresses into a file that `profile.zig` reads afterwards, so a program may end in any way.
`sq_profile_note` counts things other than time; without `SQ_PROFILE` it is nothing.

## The debugger

Only the compiler in Squid has `squidc debug`. There are two processes. The program is generated with `Options.debug`: each function of
the program and its packages has an `SqFrame` with the number of the statement it is at and the addresses of its variables, and before
each statement a byte is tested (`sq_debug_at`). The library has nothing of it. Without the option the C is what it always was.
`runtime/debug.c`, included with `-DSQ_DEBUG`, parks the threads and has one of its own that answers over a socket: arm these stops, go
on, who is there, which frames, copy this memory, show this value. It knows no lines and no names.

All of those are in `squidc`: `stops.sq` is the table that `codegen.sq` fills, `session.sq` reads values by the descriptors that the
program has for `print`, `debug.sq` is the prompt and `dap.sq` the protocol for editors. `runtime/native.c` starts the program, on a
pseudo-terminal of its own so that ^C and typed lines go where they are meant to.

- A stop's number is all that generated code stores, so what can be seen where is worked out in `codegen.sq`: `reveal` when a name has
  its value, `hide` when the value moves on, `withdraw` before a frame gives its variables back. Whoever adds a way out of a scope or a
  way to bind a name has to think of these; `tests/debug.py` walks through `tests/run` and reads every name at every step.
- `next` compares the numbers that calls get when they begin, not how deep they are: a function that has ended and another one in its
  place are not the same.
- A fault (stack overflow, a bad pointer) is told of by the signal handler, which takes no lock. Nothing of the program runs after that,
  so values are read but no `show` is called.
- `tests/debug/X.txt` is a session as it looks; `python3 tests/debug.py --write` writes them again. Look at the difference.

## Held to its signature

`may()` in `codegen.zig`, and in `codegen.sq`, sums up what `main` says and what the program contains in ten bits, `sq_may`, and beside it stand the limits of `squid.toml` as text, `sq_limits`. `runtime/confine.c`, compiled at the end of each native
program, makes a seccomp filter and Landlock rules from them, or a sandbox profile on a Mac. What users see is in [confinement.md](confinement.md).

- On Linux with glibc it runs from `.preinit_array`, before the start code of any library. musl ignores that, so there `main` begins with it, and a Mac has nothing like it.
- What a libc needs to live is found out by trying: after a change run `tests/confine.py` on macOS, with glibc and with musl, and once in a container whose seccomp profile
  refuses `landlock_*`.
- `runtime/gate.c` is there only if the program has limits (`sq_may >= 64`), and always in the runner. The gate is a process that starts before anything is given up, and ends when the program's end of a socket is closed. It opens connections:
  each wish goes over a pair of sockets of its own, whose other end the program sends there, and the connection comes back the same way. curl gets it from `tls_gate` in `tls.c`. `dial.c` is what both the gate and an unlimited program connect with.
- On a Mac a process has one sandbox for its life. So for `limits.files` and `limits.network` the profile allows files and TCP to whoever holds an *extension*; the program begins with one for everything, and gives it back. Narrow ones for folders come from a second gate, which makes them once.
- `tests/confine/older.c` makes a new kernel say that its Landlock is an old one.
- `SQ_LAST_CALL` is the newest Linux system call that was looked at. Look at the new ones before you raise it.

## Native traps

Only on a trap does `runtime/trace.c` walk the frame pointers. The kernel copies each pair of saved
registers, so the walk can stop at a bad pointer even on the signal stack. The executable's Mach-O or
ELF symbols give the C names. The compiler writes a table of those names and their Squid spellings,
without taking function addresses. The Squid entry point stays separate from the C wrapper. `run` and `test` build with `-DSQ_DEV`, which
keeps every function of the program apart, and without tail calls, so the list is whole. In an optimised
program inlining, tail calls and unrolling remove frames. Counts are of surviving frames.
Stripping the local symbols leaves the original diagnostic. The profiler's `#line` marks would still
need debug information and an external tool to turn return addresses into lines.

On an arm64 Mac, median user CPU time in milliseconds over 16 runs per binary, alternating which
ran first. The baseline was the compiler before traces. `build` already selects release mode, so the
first pair used `SQUID_CFLAGS=-O1` to match ordinary `run`. Markdown read 5,000 copies of `full.md`.

| Program | -O1 before | after | --release before | after |
|---|---:|---:|---:|---:|
| examples/search | 0.55 | 0.56 | 0.53 | 0.56 |
| examples/markdown | 19.34 | 19.52 | 17.80 | 17.79 |
| bench/count | 96.17 | 95.56 | 93.87 | 92.69 |
| bench/nbody | 315.79 | 309.07 | 212.51 | 213.91 |
| bench/tree | 259.11 | 260.07 | 241.12 | 243.71 |

The executable for `fn main() {}` grew from 74,352 to 74,688 bytes at -O1 and from 74,384 to
74,736 in release mode.

## What was printed

`print` and `write` put their text into stdio's buffer and end in `sq_out_line` (`squid.c`). It sends the buffer at
once if a count allows: a hundred lines, and one more for each hundredth of a second. Otherwise the line stays, and
`sq_out.held` says so. While it is set, a line costs a load and a count of the thread's own; the clock is asked after
1, 3, 7, … 511 lines that passed. `io.write_bytes` only sets it.

What was left must not wait with the program, so whoever is about to block calls `sq_settle()` first: sleeps, reads
of standard input, network waits, a name that is looked up, the lock, channels, events, `join`, other programs and
what their callbacks printed. A file of a disk is no wait; a pipe with a name or a device is, so `fs.c` asks what a
file is, but only while something is held (`sq_file_settle`, `sq_path_settle`). Four rules for a new wait:

- Once for each wait, before it, and not in every round of a loop that wakes now and then. A thread that waits
  while another prints would otherwise do nothing but send, and the one that prints would be held up by it.
- Not with a lock that others need, as the reader of standard output may be slow: unlock, send, lock, and look again
  at what is waited for (`sq_task_send` in `task.c`).
- Not where the program only might wait, or waits for a moment. Before a call that is made a million times a second,
  such as taking a lock that is free or a value that is there, it would make each printed line a write of its own. A
  thread that takes from a channel waits a millisecond of its wait first (`sq_task_nap`): one that prints what another
  sends it took twice the processor time without that.
- A lock of the runtime that its holder keeps while it waits for the outside, as that of a connection, of an open file
  or of standard input while another thread reads, is taken with `sq_lock_settled`: waiting for it is waiting for the
  outside too, and it costs nothing when the lock is free.

Not seen at all: a wait inside foreign code, SQLite's five seconds for a database that another program holds, and
a file that the system calls an ordinary one and that waits all the same, as `/proc/kmsg` does on Linux.
A flush that a signal interrupts is tried again on Apple's C library, which still has the bytes; glibc and musl have
dropped them by then, so there the failure stays marked and the program ends with 1, as after any interrupted `print`.

The threads of a server wait in many places, so there its accepting thread does it, which wakes every 10 ms anyway,
and after a stop the thread that waits for the last answers, every 50 ms.
Everything that ends a program sends the buffer as before: `sq_finish`, `proc.exit`, `sq_die`. The handler for a
full stack does not, as before: stdio may not be called from a signal handler, least of all by a thread that may be
in the middle of a `print`. So the lines that were held then are lost. What did arrive is the beginning of what was
printed, with nothing in it twice; it can end inside a line, where the buffer was full the last time.
`tests/output.py` has a case for each kind of wait and of end.

## Locks and the server

`Mutex` and `sqlite.Db` use `SqLock` in `squid.c`: about two threads spin for 40 µs, the others sleep, and
once in a millisecond the one that has waited longest gets the lock.

The server has one thread that accepts and gives each connection to a worker, which waits for all of its own
with one kqueue or epoll. `http_plan` decides how many workers have connections: all of them, unless there are
more than ten thousand small requests a second. Then few busy threads often do more than many that wake each
other, so it tries for 0.4 s at a time how it goes with fewer, or with more. Fewer stay if they do as much, more
if they do 3% more. When the load changes much, it tries at once what all of them do. Each attempt that fails
makes the next one of its kind rarer, up to one in ten seconds.

Every 50 ms a worker looks for others that have been busy for 20 ms, in a handler by now, and takes over their
other connections. When the server stops, it still answers what has come, says `Connection: close`, and gives
downloads and WebSockets ten seconds. Then it cuts them off, even while a handler runs on, and begins no new one.

`http.upgrade` (used by `std/ws`) and `http.stream` both take over a connection. Once the head is out, the
worker forgets the descriptor and a new thread owns it. The accepting thread joins these threads as they
finish. A thread costs little while it waits: a thousand open WebSockets take about 32 MB.

Over HTTP/1, a stream sends one chunk per nonempty write, or just the bytes for HTTP/1.0. It says
`Connection: close` and closes when the writer returns. HEAD, 204 and 304 need no writer. A lock keeps a
whole chunk together. When the socket fills, the writer waits for progress for up to `Server.idle` seconds.
Both the writer and `Stream.wait` watch the socket and the same stop pipe as WebSockets. They discard
pipelined input to see when the client leaves. Stopping wakes both at once. As with WebSockets, the
handler must return before its thread can join.

TLS is in `ssl.c`, a file of its own, because only programs with a certificate need OpenSSL: `extern fn … from "squid:ssl"` brings in
both. `http.c` and `ws.c` know nothing of it but a table of six functions that hangs on the certificate, and an `HttpTls` for each
connection. OpenSSL is told to do no more than the socket allows, and each call holds that connection's lock, so one thread can
read while another writes. A whole record is asked for each time: then nothing is left in OpenSSL that the kernel would not wake anybody for.
A write that found no room must be repeated with the same bytes. A certificate is one `SSL_CTX`; `replace` makes another, and what is open
keeps the one that it began with.

HTTP/2 is written in Squid. `std/_h2.sq` has one value `Conn` for each connection: bytes go in, requests and bytes come out. It
knows no socket, no thread and no clock, so its tests need none either. `_hpack.sq` packs and unpacks heads. `_h2.c` has the rest: it
keeps the `Conn` as memory that it cannot read, and calls `_h2.sq` with it under the lock of that connection. A worker
waits for the connection as for any other, but whoever has something for it sends that: the worker an answer, a writer its next piece.

Each worker has a list of requests that wait for a handler. While handlers take less than 0.1 ms, it runs them itself, and the answers
for one connection go out together. Otherwise it wakes threads that have nothing to do, and these take from its list. The accepting
thread looks every 10 ms for what is stuck: requests behind a handler that took longer than anybody expected, and connections
whose worker is in one. Those it reads and writes itself, so that with `threads: 1` a PING is answered and a download goes on.

Reading never waits for writing, as the client's permission to write is in what it sent. So everything that a client can cause without
asking for something has a price, in `_h2.sq`: `PATIENCE` is what it has, and it gets it back with time and with useful work. A
request keeps its place, one of a hundred, until its handler has returned, even when the client gave it up at once. Bodies
over 64 KB take all that they can still need from an account for the connection, or wait; so those that began can also end.

HTTP/3 has the same `Conn`. QUIC is OpenSSL's, and `quic.c` looks at its streams and speaks to Squid in frames like those of HTTP/2: DATA
with what came on a stream, WINDOW with how much more may come or go. `_h3.sq` finds the frames of HTTP/3 in that, `_qpack.sq` the heads, and a request is
then what it is in `_h2.sq`, with the same limits, answers and writers. We offer no table for heads, so no stream ever waits for one. One thread, for all
connections, calls OpenSSL; handlers run where those of HTTP/2 do and ring a bell when they have something. The functions are looked up while the
program runs (`dlsym`), so that a program that was built with an older OpenSSL, or runs with one, can say what is missing.

OpenSSL keeps what is under way until the client has it, so `quic.c` decides how much that is: 448 KB for a stream, and 1 MB for a connection, shared by those
that have much to send. It gives a client room for another stream as soon as we take one, not when that one is over; so we take a hundred, and the rest waits.
A stream that nobody wants to read may only be let go once the client has stopped sending, or what it still sends is missing for ever from the room of its connection.
So up to 1 MB of that is read and forgotten, and after that the connection says goodbye when its requests are done.

A Close goes out after the message that is on its way, and before anything else. From then on nobody waits to
send, and `receive` waits `ping_timeout` for the answer (30 s in a client). Two things start that time again:
bytes of a message, and the other side still taking what was sent before the Close. Pings and empty parts of a
message do not, or anybody who sends them without a pause could keep a thread for ever. When the time is over,
what has come by then is still read, as the program may just have been late. All this is there so that nobody
waits for ever. It is no exact line: what comes a moment too late can still be delivered; `ws_close_over` in
`ws.c` is the only place that decides it.

`bench/lock.sq` measures the lock, and `examples/load.sq` a server.

## WebAssembly

The same C goes through `zig cc`, a WASI SDK or `$SQUID_WASM_CC`; `main.zig` picks one. `sema.zig` refuses the
modules that need threads, sockets or a library of the system (`unsupportedWasm`), at the `import`. In the
runtime, `__wasi__` leaves out what WASI preview 1 does not have. A `Mutex` stays, without a thread to wait for.

`--target web` adds `web.zig`: one C function for each `pub fn`, and a JavaScript module that checks every
argument, copies text and bytes in and out, and supplies the few WASI calls that the runtime makes. A trap
becomes a JavaScript error and ends the instance, because its memory may be half changed.

## Tests

`zig build test` runs the compiler's own; `python3 tests/all.py` the suites below. Independent suites share a four-job budget. Load and timing tests run separately.

| | |
|---|---|
| `run.py` | `tests/run/*.sq` must print `*.out`; `tests/errors/*.sq` must give the errors written in them; `tests/fmt` |
| `std.py` | the `test` blocks inside the modules of the library, all in one program with the sanitizers, then each module alone; with `--alone` each alone with the sanitizers |
| `fuzz.py` | random programs about reading and changing values, against a model |
| `flow.py` | random programs about order: early exits, `defer`, `?`, `&&`, `match` inside other expressions |
| `shapes.py` | random programs with types of their own, made of tables of shapes: a method of the library is a line, a statement a short function; `--census` says which of them run |
| `lengths.py` | constants that are lengths of arrays, which the compiler works out before it checks anything: random expressions against a model and against the same in a running function |
| `regex.py` | random patterns and texts, against Python's `re` |
| `cli.py` `lsp.py` | every command and exit code; the language server's answers |
| `output.py` | what a program prints is in the pipe or the file before the program waits, and all of it however the program ends |
| `self.py` | the compiler in Squid against the one in Zig, and against itself |
| `confine.py` | a hostile C library in programs that say little, and what it still can do |
| `docs.py` | the whole programs in `README.md` and `docs/guide.md`, and `examples/` |
| `http_stress.py` | the server under load, with broken and slow clients, and when it stops |
| `http2.py` | HTTP/2: what the rules say, what an attacker would try, random frames, and other people's clients |
| `http3.py` | the same for HTTP/3, with a client made of OpenSSL (`quic.py`), and over a network that loses packets; needs OpenSSL 3.5 |
| `https.py` | the same server with a certificate: the cases of `http_stress.py` and `ws.py` over TLS, and handshakes that go wrong |
| `debug.py` | sessions with `squidc debug` from a pipe, a terminal and an editor; the programs of `tests/run` do not notice it |
| `profile.py` | `squidc profile` names the function and the line that a program was made to be slow in |
| `wasm.py` | the programs of `tests/run` print the same under WebAssembly, and `pub fn`s called from Node; skipped without a compiler for it and Node |
| `postgres.py` | `std/postgres` against a real server that it starts, and against a false one that breaks off or falls silent; skipped without PostgreSQL |
| `ws.py` | `std/ws` against a client and a server written in Python from the RFC, frame by frame |
| `scripts.py` | the Python scripts of the project read no name that nothing binds, such as a module that was never imported |
| `cfuzz.py` | the C of the runtime that reads what strangers send (`http.c`, `_h2.c`, `ws.c`, `postgres.c`, `json.c`, `net.c`, `gzip.c`), inside real programs with the sanitizers: replays the inputs in `tests/cfuzz`; `cfuzz.py SECONDS` lets libFuzzer look for new ones by the code they reach (Linux) |

Programs are built with the address and undefined-behaviour sanitizers, and a count of blocks never freed.
`squidc test --sanitize PATH` and `squidc run --sanitize FILE` do the same for one file.

### Generated inputs

The checker gives test parameters ordinary immutable locals. The backend owns
each drawn value in the outer frame. False preconditions unwind that frame and
mark the trial rejected. Each distinct input type gets a draw function. It uses
the same field offsets, boxes and element descriptions as the generic printer.

The runner fills 256 words with SplitMix64 seeded by FNV-1a of the test source
or the supplied hexadecimal seed. Missing words read as zero. After failure it
tries sparse prefixes, deletes spans and reduces words, replaying the whole
test including its filters. Native trials fork and record their inputs before
the body runs. WASI resumes the search from the trap handler on the same stack.
