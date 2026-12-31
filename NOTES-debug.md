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
