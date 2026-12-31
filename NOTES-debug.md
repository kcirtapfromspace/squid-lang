# The debugger: `squidc debug`

For the duck log, the roadmap and the changelog. How it works is in `docs/internals.md`, how to use it in `docs/book/08-tests.md`, editors in
`editors/README.md`.

## Design

Two processes. `squidc` has the sources, the tables and both faces; the program has a stop at each statement, a list of its calls for each
thread, and one thread more that answers over a socket. It knows nothing of lines, names or types.

| | |
|---|---|
| `self/src/codegen.sq`, "for the debugger" | the stops, and which names have a value where (`Options.debug`) |
| `self/src/stops.sq` | the tables that this fills |
| `compiler/lib/runtime/debug.c` | holding, stepping and answering, in the program; only with `SQ_DEBUG` |
| `compiler/lib/runtime/native.c`, last part | starts the program, feeds it, waits for whatever comes first |
| `self/src/session.sq` | values, breakpoints, conditions |
| `self/src/debug.sq`, `self/src/dap.sq` | the prompt; the Debug Adapter Protocol |

Decisions, with the reason for each:

- **All threads stop when one does**, each at its next statement; one that waits in the library stays there. What is shown must not change while
  one reads it, a `Mutex` included; the prompt is not overrun by output; and what a race looks like is still there. While one thread steps the
  others run, or a step over `join` would never end.
- **The library is one step.** It runs at full speed, and a trap in it is shown at the line that called it.
- **Values are read from outside**, by the descriptors that `print` uses, so a value whose memory is broken cannot break the debugger. Only a type
  with its own `show` is shown by the program itself; that is given up after 2 seconds at its next statement, and never done after a fault.
- **The program gets a terminal of its own.** So what is typed at the prompt never goes to the program and the other way round, also while a
  thread of the program is in the middle of reading; ^C is ours. Commands from a pipe leave the program an empty input.
- **`next` goes by the number of the call**, not by its depth: a function that has ended and another one in its place are different.
- **The program ends when `squidc` is gone.**

## First review by Codex, of the design: 42 findings

Taken: names are withdrawn before what they name goes away, on every way out and again after each `defer` (1, 2, 3); a value that moves on hides its
name (4, 11); names of a `let` pattern appear only when they are bound (5); guards have a place of their own (6); loops stop each round (7, 8);
"stopped" is a state with one owner, and a breakpoint of a thread that only waited is not lost (14 to 17); nothing is flushed with a lock held (18); a
fault takes no lock (19); numbers for calls (23); a frame is off the list before "it gave" (24); atomic flags (26); guarded reading by pages (28);
nothing the program says is trusted (29); a handshake (32); descriptors and signals (33, 35); a terminal of its own (36); `terminate` lets the program
tidy up (37); arrays without elements (38).

Not taken:

- *Do not call `show`* (20, 41). Then a `Decimal` or a date would look other than with `print`, which the brief asks for. It is limited as said above.
- *Layouts from the compiler instead of the program's descriptors* (30). A second description of the same thing would have to be kept right for
  two ways to machine code. What is read is checked instead.
- *A wait that times out proves nothing* (15). It does not claim to: the prompt says "waiting for something, or busy in the library".
- *The runtime's text must not change* (39). See "Same C" below.

## Second review, of the code: 28 findings

Ten with the greatest effect, all repaired and each with a test that fails without the repair unless it says otherwise:

1. A stop that came while `squidc` waited for an answer was thrown away. (`editor_busy`)
2. A stack overflow while a breakpoint was being told of hung the program. I had just found the same by trying it. Now the stack is probed before
   anything is locked. The compiler had shrunk the first version of the probe from 48 KB to 48 bytes. (`deep_condition`)
3. Conditions worked with texts cut for display: `s.len() == 10000` was false for such a text. (`texts`)
4. `finish` wrote into the frame of a thread that might be running. Now a flag of the program says that calls have to report their end.
5. The program's `show` could be given a value of a running thread. Now only of one that is held; otherwise the fields are shown. (no test)
6. After a `show` that nobody waited for any longer the program could go on under it. Now going on waits for it. (tried by hand, no test: takes 10 s)
7. Changing the breakpoints of one file removed those of all others for a moment. (`editor_busy`)
8. The terminal stayed raw after `SIGTERM` or `SIGHUP`. (`ended_by_others`)
9. A thread that prints without end kept messages and keys from being read. Now the bytes that were there before a message are counted. (`editor_noise`)
10. A program in a folder named `std` had no stops, and the prompt trapped. (`folder_std`)

Also: `pausing` atomic (3), `who` after the end of a thread (5), the text of a fault (8), limits for tables and maps from a broken program (11, 12), NaN
(15), keys before ^C in one piece (18), editors that count from 0, UTF-16 columns (20), parts of a list or struct (21), half a character at the end
(23), "it gave" only for its own thread (24), a thread that is gone (25), nonsense for a length (26), no work for the scopes when nobody debugs (28).
My own find on the way: ^C could be lost while a condition was being looked at.

Not taken, or only in part:

- *`show` left in the middle leaks what it had* (7). True. Squid has no unwinding, a trap ends a program. It is memory of a program that is being
  debugged, and nothing else is wrong afterwards.
- *Quitting leaves processes that the program has started* (17). Those in its group now end too. `proc.run` makes a group for each, which ^C under
  `squidc run` does not reach either.
- *`allThreadsStopped` is not true for a thread that waits in the library* (22). An editor that is told so shows no stack for it, and it is held as soon
  as it comes back.
- *Long lists are cut at 1,000 when an editor asks for all* (21). The rest is said to be there ("500 more"). An editor that asks by parts gets all.
- *The C is not the same byte for byte* (27). See below.

## Same C

What is generated from a program is byte for byte what it was, and the compiler in Zig, which knows nothing of the debugger, still gives the
same (`tests/self.py compare`). The text of the runtime that stands in front of it is longer: two type names in `squid.h` that nobody else uses, and
three places in `squid.c` between `#ifdef SQ_DEBUG` and `#endif`, as the profiler has them. After the preprocessor only the type names are left.

## How it was tested

`tests/debug.py` (in `tests/all.py`): 9 written sessions; a terminal (waiting for input, ^C, single keys, the end of `squidc` by others); threads; an
editor; the sessions in the book; every program of `tests/run` with the same output, the same messages and the same end as without; and 120 steps
through each of them with every name read at every step. All of it twice, by our own machine code and by way of C.

"See each test fail": 33 things were broken on purpose, each in a copy. 27 were noticed at once. For four the tests were rewritten and notice it now
(names during a long drop, output without an end of line, a thread that ends while it steps, the probe of the stack). One change only made `next`
slower, which no test is for. For the last one, output that never ends, I found no way to make the old behaviour fail for certain.

Rights: `sq_may` is the same with and without the debugger for the 67 programs of `tests/run`, `examples`, `self` and `site`.

By hand: the extension in a real VS Code (F5 without a `launch.json`, a condition, a step, a trap, output, stop); a web server with a breakpoint in its
handler; `squidc debug self`; on Alpine, with the settings from `editors/README.md`, Neovim 0.12 with nvim-dap (condition, step, trap, output) and Helix
25.07 (start, breakpoint, stop; no further, its keys were hard to press from a script).

Found on the way by running it elsewhere: on Intel with glibc the value of a `Mutex` was read 8 bytes too far (by way of C only); and under emulation, so
slowly that it showed, ^C right before `squidc` began to wait was not noticed until the next key.

On a machine with much to do: a thread told of its stop before it counted as held, and a value then came by its fields and not by its own `show`
(`editor_at_once`, which failed every time before the repair).

With nothing but the installer (`tools/install.sh`, in bare containers with musl and with glibc, no `cc`, `gcc` or `clang` in them): all of
`tests/debug.py`. `squidc` alone, without the LLVM that the installer fetches and without `cc`, cannot debug, as it cannot `run` either: the runner has to
be built once.

## Numbers

On an M-series Mac with other work going on (load 8 to 14), the best of five, two rounds. "Ours" is our own machine code, "C" is by way of C with `-O1`.

| | `run`, ours | `debug`, ours | | `run`, C | `debug`, C | |
|---|---|---|---|---|---|---|
| calls (`fib(36)`) | 0.061 s | 0.174 s | 2.8 times | 0.036 s | 0.159 s | 4.5 times |
| loops (a sieve) | 0.078 s | 0.170 s | 2.2 times | 0.073 s | 0.144 s | 2.0 times |
| words (text, lists, a map) | 0.031 s | 0.034 s | 1.1 times | 0.024 s | 0.027 s | 1.1 times |

The other round, with more load, gave 3.8 and 6.1 times for the calls. That is a program that does nothing but call.

Until the prompt is there: one line 0.007 s (C 0.005 s), the compiler itself 0.45 s (C 0.16 s, from the cache). The first time of all, with an empty
cache: one line 1.2 s (C 0.5 s), the compiler 1.8 s (C 4.1 s); after an installation in a container 1.9 s. `run` has the same first time, but the installer
has it behind it already. It could do the same for `debug`.

A condition that does not hold costs about 65 µs each time, since `squidc` answers it: 20,000 times 1.3 s. In a hot loop that is slow.

Without the debugger: programs are what they were. `squidc` itself retires 0.2 to 1.9 % more instructions than before (C of the compiler +0.6 %, C of `site`
+1.6 %, `run` of one line +1.5 %, `help` +1.9 %). In time that is below what I can tell from noise.

## What it does not do

- Change a value, call a function, watch a value, stop in a test (`squidc test`), attach to a program that runs, WebAssembly.
- Step into the library. `const`s of the program cannot be printed.
- The prompt has no history and no editing of the line. A program that uses the whole screen draws over the prompt.
- Threads that wait in the library show their values field by field, without their own `show`.
- Zed needs an extension for any debugger, and the one for VS Code is not published: it is installed from `editors/vscode`.

## For ROADMAP.md

> **A debugger**: `squidc debug` holds a program at a trap, a breakpoint or a step and shows what its variables have, in the terminal and in editors
> (`--dap`). Nothing else has to be installed. Open: changing values, stopping in tests, line editing at the prompt.

## For CHANGELOG.md

> - `squidc debug`: breakpoints with conditions, `step`, `next`, `finish`, who called whom, and the values of all names, as `print` shows them. It stops at a
>   trap before the program ends. `squidc debug --dap` speaks the Debug Adapter Protocol; the VS Code extension starts it with F5.

## For the site

> **It stops where it breaks.** `squidc debug` holds a program at the trap, with everything still there to look at. It needs no other debugger.
