# Squid v1 design

v0 proved the effect system and little else. It has no structs, loops over collections, error
propagation, threads, network or tests, and its memory is unsafe: the checker accepts a double free.
v1 is the version you can write a service in. The yardstick is `spotter`, a real service that runs in
Blood today: ported to Squid, it must pass the same black-box tests.

## What stays

- The rule: **a signature tells you what a function can do.** Effects are `!name` between the
  parameters and the return type, and the compiler enforces them.
- Zig as the host language, braces, one formatter, stable JSON diagnostics, `requires`/`ensures`,
  `Option`/`Result`, no null, no exceptions, generics by monomorphization, `Vec(T)` type syntax.

## What changes, and why

| v0 | v1 | Why |
|---|---|---|
| Allocator arguments, `str_free`, `vec_free` | Values own their memory; nothing to free | Double free, use after free and leaks were all accepted |
| `Vec`/`HashMap` are shared handles | Values. A copy is a copy | Mutation is visible: `mut` in the signature and at the call |
| A dropped `Result` compiles | Every non-`unit` value must be used | A failed `write_file` went unnoticed |
| Interpreter, LLVM and C backends | C only | Three implementations of each feature |
| Imports merge all names | `import "./flights"` gives `flights.record` | You can see where a name comes from |
| Prints `main`'s result, exits 0 | `main`'s result is the exit code | |

## Memory: value semantics

Every value behaves as if copied on assignment. `str`, `Vec`, `HashMap`, closures and boxed enum
payloads are reference counted underneath, and a write to a shared buffer copies it first.

- Parameters are borrowed and read-only. `mut x: T` lets the callee change the caller's variable;
  the call says so: `f(mut x)`. A method's receiver is `mut` without the marker.
- There are no references in the type system: nothing can store, return or capture one. So there are
  no lifetimes, and use after free cannot be written.
- One call may not take two `mut` arguments rooted in the same variable.
- Closures capture by value. Assigning to a captured variable is an error.
- `for`, `match` and `if let` bindings are read-only.
- No global variables; `const` only.
- Counts turn atomic when the first thread starts. A thread can only write buffers it alone holds, so
  data races cannot be written either. Shared state goes through `Mutex(T)` and `Channel(T)`.
- Recursive enums box the recursive payload by themselves. Cycles are only possible through
  `Mutex`, and leak.
- `!alloc` stays, and is honest: string building, growing, and writes through a `Vec` (which may have
  to copy) all carry it. The compiler can add it for you.

Implementation notes for the C backend: by-value arguments are passed at +0. An argument read from a
variable is copied (+1) first if any later argument, or the call itself, can mutate that variable.
Right-hand sides are evaluated before the address of the left-hand side is taken. `for` and `match`
keep +1 on their subject if the body can mutate its root. An all-zero value is a valid empty value
whose drop does nothing, so a move is "copy the bits, zero the source".

## Effects

`alloc db ffi fs io net panic proc rand thread time`. New: `db` (database) and `thread` (tasks, locks,
channels). `proc` also covers arguments and environment variables.

- `panic` means the function can call `panic`, `unwrap`, `expect` or `assert`. Traps (integer
  overflow, index out of range, division by zero, a failed contract) stop the program with a location
  and are **not** effects. The spec says so plainly.
- `f: fn(T) !any -> U`, only as a parameter: the callback may have any effects, and they count at the
  call site. Such a parameter can be called or passed on to another `!any` parameter, not stored.
- `trusted fn` declares its effects without having them checked, to wrap C. Outside `std` a package
  must ask for it in its manifest.
- A manifest limits what a dependency may do: `csv = { path = "../csv", effects = ["alloc"] }`.

## Syntax

```squid
import "std/fs"
import "./rarity"

const LIMIT: i64 = 200

pub struct Flight {
    id: i64 = 0,
    callsign: str,
    seen: Vec(i64) = [],
}

pub enum LoadError { fs(fs.FsError), bad_line(i64) }

/// Methods are functions named after a type.
pub fn Flight.label(self: Flight) !alloc -> str {
    if self.callsign == "" { "flight ${self.id}" } else { self.callsign }
}

pub fn load(path: str, mut stats: rarity.Stats) !fs !alloc -> Result(Vec(Flight), LoadError) {
    let out: Vec(Flight) = []
    for i, line in fs.read_text(path)?.lines() {          // `?` wraps FsError in LoadError.fs
        let parts = line.split(",")
        if parts.len() != 2 { return .err(.bad_line(i)) }
        let id = parts[0].to_i64() ?? 0
        stats.add(id)
        out.push(Flight { id, callsign: parts[1] })
    }
    .ok(out)
}

test "labels" {
    assert_eq(Flight { callsign: "UAL1" }.label(), "UAL1")
}
```

- Integers `i8…i64`, `u8…u64`, checked; `f64`; `bool`; `str` (UTF-8, immutable); `unit`; `ptr`.
  A literal takes the type its context wants, else `i64` or `f64`. `x.to_u32()` converts, checked.
- `"${expr}"` interpolates any value; every type can be shown. `"""` for text over several lines.
- `if`, `match` and blocks are expressions. `if let .some(x) = v && x > 3 { }`, `while let`,
  `let .some(x) = v else { return }`, `for x in xs`, `for i, x in xs`, `for k, v in map`,
  `for i in 0..n`, `break`, `continue`, `+=`, `&&`, `||`, `!`, `defer`, `??`.
- `match` takes nested patterns, literals, `a | b`, and guards, and must cover every case.
- `?` returns early on `.err`/`.none`. If the error types differ, it wraps the error in the one
  variant of the function's error enum that holds that type, or shows it into `Error`.
  `Result(T)` means `Result(T, Error)`.
- `==`, hashing and showing are structural for every type without functions in it. Generic code says
  what it needs: `<T: Ord>`, also `Eq`, `Hash`, `Show` and your own traits.
- `.some(x)` where the type is known, `Option.some(x)` otherwise.
- `pub` exports. No tuples: name the fields. No operator overloading, macros or inheritance.

## Tools

`squidc new | check | build | run | test | fmt | fix | lsp | doc | add | fetch`. One C compiler is needed
to build (`cc`, or `$SQUID_CC`). `squid.toml` holds name, entry, dependencies (path or git, locked by
commit) and what each may do.

## Library

Written in Squid, over a small C runtime: `fs env io time proc math rand path json csv toml http net
sqlite proto task test`. HTTPS comes from libcurl and SQL from libsqlite3, linked only when used.

## Left out on purpose

Async, services with handlers (Blood's `provide`), a package registry, Windows, self-hosting.
