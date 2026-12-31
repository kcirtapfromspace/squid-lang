# The debugger: `squidc debug`

## Design

### Who does what
Two processes. `squidc` has the sources, the tables and both faces (prompt, DAP), all in Squid: `self/src/debug.sq`,
`self/src/dap.sq`. The program has `runtime/debug.c`: threads that park, a bitmap of armed stops, and a service thread that
answers six questions over a socket pair. It knows nothing of lines, names or types.
The table of stops stays in `squidc`, which has just compiled the program; nothing of it goes into the program.

### What the generated code has more (`Options.debug`, `codegen.sq` only)
For functions of the program and of packages, not for `std/*` (as `SQ_MINE`): the library runs at full speed, `step` does not
go into it, and a trap in it is shown at the statement that called it.

```c
SQ_DEF SQ_MINE int64_t f35_avg(SqVec * xs_0) {
    SqFrame fr; void *fv[3]; sq_debug_enter(&fr, fv, 17, 6);     // first stop of this function, how many
    fv[0] = &xs_0;
    ...
    fr.at = 18; if (SQ_UNLIKELY(sq_debug_at[18])) sq_debug_stop(&fr);     // before each statement
    int64_t total_1; { ... } fv[1] = &total_1;                            // after a name is bound
    ...
    if (SQ_UNLIKELY(fr.leave)) sq_debug_leave(&fr, &t8);                  // after unwinding and `ensures`
    *fr.top = fr.up;
    return t8;
}
```
- `sq_debug_at` is one byte for each stop (`static SqFlag sq_debug_at[N]`, `typedef volatile uint8_t SqFlag`; the native reader knows it as `uint8_t`, since our back end never moves a load). Bits: 1 a breakpoint, 2 armed for stepping or halting, 4 the line on which stepping began.
- A stop is a statement, the last expression of a block, an arm of a `match` or a closure's body that is no block, an `else if`, and each new round of a `for` (which breakpoints ignore). A contract sets `fr.at` without stopping, with a scope of its own: `ensures` runs after the variables were dropped, so only parameters, `result` and `old(..)` are visible there.
- Names: a stop has the number of the innermost name visible, and each name (`Var`: name, type, slot, declared where) the one outside of it. The slot is the depth in that chain, so `fv` is as long as the deepest nesting. `defer` runs with the chain from where it was written: exactly what is not dropped yet.
- What a pattern, `for` or closure binds has no variable of its own in C, but an lvalue (`(*t5).u.v0.p0`, `t7[i_3]`, `env->c1`): the slot gets its address when it is bound. A `match` on a literal gets a temporary.
- `let m = acc` in a fold takes over the parameter without a count: its slot becomes null, "moved". The fusion of `let parts = s.split(",")` with the one loop over it is off, or `parts` would not exist.
- Types: `sq_debug_types[]`, one `&D12` for each type that a name or a result has.
- `init_constants` begins with `sq_debug_start(sq_debug_at, N, sq_debug_types)`. Constants themselves are worked out without frames of their own.

### The program's side: `debug.c`
- Frame `{ up, top, vars, at, first, count, depth, leave }`, a list for each thread. Thread records in a list under one mutex, taken out by a `pthread_key` destructor.
- `sq_debug_stop(frame)`: under the mutex: if everybody is halted, park; if it is a breakpoint, or this is the thread that steps and depth and line fit, become the one that stopped: set all bits 2, flush stdout, send STOPPED, park. A thread that parked only since others halted looks again when it wakes, so its own breakpoint is not lost.
- **All threads stop.** At their next statement; one that waits in C (a lock, a channel, the network) stays there and parks when it comes back. Reasons: what is shown cannot change meanwhile, `Mutex` values included; output does not run over the prompt; and what a race looks like is still there. While one thread steps, the others run, or a step over `join` or `lock` would never end.
- `next`: arms only the functions on this thread's stack from the current depth outwards (walk of the frames, memset for each), so what is called runs at normal debug speed. `step`: arms everything. `finish`, and leaving a function while stepping: `leave` in that one frame; it stops back in the caller, in the middle of its statement, and shows what the function gave.
- Pause (^C, DAP): arm everything; if nobody parked after 100 ms, all wait in C, and the service thread says so itself. The stacks can be read then too.
- `SIGINT` is blocked in the program (mask, so also for `proc.catch_stop`): ^C belongs to the debugger. `stop` sends SIGTERM, for programs that end by themselves.
- The service thread reads requests of 4 words (SET range bits, RESUME, PAUSE, THREADS, FRAMES, PEEK addr n, SHOW type addr) and answers. It allocates nothing and takes no lock but its own, so a thread parked or killed anywhere cannot block it. PEEK copies as trace.c does (`vm_read_overwrite`, or through a pipe), so a bad address gives an error.
- SHOW calls the program's own `show` and is run by the parked thread itself, with stops switched off for it; a trap in there comes back as text (longjmp).
- A trap: `sq_die` and `sq_on_fault` call `sq_debug_trap` first (`#define`d away without SQ_DEBUG). It reports and parks; after `continue` the program prints its last words and ends as always, with the same code.
- The descriptor comes in `SQUID_DEBUG_FD`, which is taken out of the environment before `main`. Confinement is as in `run`.
- EOF on the socket: `squidc` is gone, so the program ends.

### `squidc`'s side
- Values: read from the program's memory with PEEK, by the program's own descriptors (`SqType`, read the same way and kept). Types with a `show` go through SHOW, so everything looks as `print` shows it, with limits on length. Children (fields, elements, entries, payloads) for DAP and for `name.field[3]`.
- Conditions: parsed by our own parser, evaluated here: names, fields, indexes, `len()`, literals, comparisons, `&& || !`. A round trip for each time the breakpoint is reached.
- Starting: `native.c` forks, with the image and policy descriptors as in `run`, or the binary by way of C (`-DSQ_DEBUG`). A poll over socket, program's stdout and stderr (only DAP has pipes there), own stdin and ^C gives one event at a time; no threads in `squidc`.
- Breakpoint on a line: the stops with the smallest column on it, in every instance of a generic function; if the line has none, the next line that has.
- Prompt: the program shares the terminal; it reads it while it runs, we while it is stopped. Commands from a pipe are read byte by byte, so that nothing meant for the program is swallowed.
- DAP: compile at `launch`, then `initialized`, start at `configurationDone`. In the debug console a line goes to the program's stdin while it runs, and is evaluated while it is stopped.
