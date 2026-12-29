# Inside squidc

`compiler/main.zig` (commands) → `project.zig` (finds files, packages, `std/*`) → `lexer.zig`,
`parser.zig` (→ `ast.zig`) → `sema.zig` (declarations), `check.zig` (bodies → `tir.zig`) →
`codegen.zig` (one C file) → `cc`. `diag.zig` holds the diagnostics; every one has a stable code, and a
`fix` when the change is certain. The program's C file starts with `lib/runtime/squid.h` and `squid.c`,
then the C parts of the `std` modules it imports, then the generated code: one translation unit, all
of it `static` where possible.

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

### Tests

`squidc test compiler/lib/std/NAME.sq` runs the `test "..." { }` blocks in the module itself. Keep them:
they are the module's proof and its examples. `python3 tests/run.py` runs the language's own tests,
each built with the address and undefined-behaviour sanitizers and a count of blocks that were never
freed. `squidc test --sanitize PATH` does the same for one file. Both must be clean.
