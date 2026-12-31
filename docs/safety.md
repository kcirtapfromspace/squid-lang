# Memory safety

A Squid program that calls no C of its own cannot read or write memory that is not its own. No use after
free, no double free, no read past an end, no read of something that was never set, no null, and no two threads in
one variable. If it compiles, that holds. There is no unsafe corner of the language to keep an eye on.

It is the promise that Rust makes for code without `unsafe`, kept in another way: Rust lets you hand out
references and proves that they end in time. Squid has no references. A value belongs to one variable, `=`
copies it, and the copy is made only when one of the two changes. That costs some counting while the program
runs, and it leaves nothing to annotate.

## What can go wrong elsewhere

| | In Squid | Because |
|---|---|---|
| Use after free, a reference to something gone | cannot be written | There are no references and no `free`. Memory goes back when the last variable that holds it is gone. |
| Freed twice, or never | cannot be written | The compiler counts. One exception under "Not promised". |
| Reading or writing past an end | the program stops, with file and line | Every index and slice is checked. `squidc prove` says which checks can never fail. |
| A sum that wraps round and becomes a small size | the program stops | `+ - *` and conversions are checked. |
| Null | cannot be written | A missing value is `Option`, and `match` asks for both cases. |
| A variable before it has a value | cannot be written | Each has one from the start. |
| A list that changes while a loop goes through it | the loop sees the list as it was | Values. |
| Two threads writing one variable | cannot be written | A thread gets copies. What is shared is behind a `Mutex`, `Channel` or `Event`. |
| A value read as another type | cannot be written | Enums and `match`; no casts between types of data. |
| Too many nested calls | the program stops, with a message | A page after the stack that nobody may touch, in every thread. |
| Text that is not UTF-8 | cannot be made | Checked where bytes become text; a slice through the middle of a character stops the program. |
| A file or socket used after closing, now belonging to someone else | an error value | The number stays taken until the last copy is gone. |

"The program stops" is safe, but it is still a fault. `requires`, `ensures` and [`squidc prove`](proofs.md) are there
to find those before the program runs.

## C

`extern fn` calls C and has the effect `!ffi`; `trusted fn` wraps such calls and says which effects they really have.
Neither can be checked, so you decide who may use them. A dependency that has either does not compile until your
`squid.toml` says `trusted = true` for it. There you can also limit what else it does:
`csv = { path = "../csv", effects = ["alloc"] }` is a `csv` that cannot open files or use the network. `squidc add` writes such a line with
what the package needs today.

Behind that stands the kernel. A program whose `main` does not say `!net` has no network, whatever its C code tries, and the same goes for
files and other programs: [held to its signature](confinement.md).

## What it rests on

The promise is as good as what is under it:

- the compiler, which puts in the counting and the checks;
- the runtime, 10,000 lines of C. 2,700 of them are in every program: memory, text, lists, maps, threads, stopping. The others come
  with the module that needs them (`http`, `postgres`, `ws` ...);
- the C compiler and the system.

The Squid compiler, this website and everything else in the repository that is written in Squid have no
`extern` of their own.

## Not promised

- That a program never stops. It stops at a broken check, when memory runs out, and at `panic`.
- That it never waits for ever. Two threads can wait for each other's lock.
- That steps belong together: read under a lock, let go, write under a lock, and somebody may have been there in
  between. `std/explore` finds such orders in a model of your program.
- That all memory comes back: a `Mutex` that holds itself, through a closure or a struct, stays until the
  program ends. Plain values cannot form a circle.
- Anything about C that you call, except that it stays within what `main` says ([how far](confinement.md)).

## How we test it

- **Every kind of test also runs under the sanitizers** (`--sanitize`): AddressSanitizer, undefined behaviour, and a count
  at the end that finds memory never given back. `--sanitize=thread` looks for data races.
- **Two programs write programs.** `tests/fuzz.py` compares results with a model in Python, `tests/flow.py`
  the order of things: early exits, closures, aliases, `mut` arguments that are also read. 2,000 of the
  second kind in the last round, all as the model says, under the sanitizers.
- **We attacked it by hand**: 100 million nested calls; dropping a chain of 5 million nodes; JSON nested 3 million deep;
  `xs.extend(xs)`, `s += s`, `m[k] = m[j]`, `xs[0] = grow(mut xs)`; changing a list from inside its own loop;
  eight threads on one lock; reaching for the library's private parts. Nothing got through.
- **We read the runtime** line by line, Claude one half and Gemini the other, looking for this only. Five faults, all in
  paths that hardly ever run: a WebSocket that could outlive the server that handed it over, a null pointer when a
  PostgreSQL server gives a senseless answer, wrong bookkeeping when a server cannot start its threads, error
  texts shared between threads, and a copy of zero bytes from a null pointer. The thread sanitizer found one more,
  in the profiler. All are repaired, with tests in `tests/audit.py` and `tests/threads.py`.

- **Trials with other languages** in [`evals/`](../evals/README.md): 33 usual mistakes and 26 attacks from outside, each also in
  Rust, Zig, Python and Blood. They found one hole in Squid: keys chosen to collide made a `HashMap` slow. Every
  process now mixes its own random number into the hash. The table shows the three mistakes that Squid lets pass in silence, too.

Nobody outside the project has reviewed it yet, and the runtime itself is tested and read, not proved.
