# Squid: the design

How the language is meant and why. `docs/guide.md` teaches it, `docs/internals.md` explains the compiler.

**The rule: a signature tells you what a function can do.** Effects are `!name` between the parameters
and the return type, and the compiler enforces them. A *call* does not show them: to see what
`load(path)` may do, look at `load`'s signature, or hover over it.

v0 (tag `v0`) proved the effect system and little else. It had no structs, loops over collections, error
propagation, threads, network or tests, and its memory was unsafe: the checker accepted a double free.
v1 is the version you can write a service in. Its yardstick was `spotter`, a service that logs aircraft
and ran in Blood: HTTP both ways, SQLite, protobuf, threads, time zones. The port gives the same answers
byte for byte.

## What stayed from v0

- Zig as the host language (since 2026-12-29 there is a second compiler, in Squid; see below), braces, one formatter, stable JSON diagnostics, `requires`/`ensures`,
  `Option`/`Result`, no null, no exceptions, generics by monomorphization, `Vec(T)` type syntax.

- `invariant` checks a loop head, or the start of each body for a range.
- `proved` marks a function after its contracts and has no runtime effect.
- `old(x)` in `ensures` reads parameter `x` as it was on entry.

## What changed, and why

| v0 | v1 | Why |
|---|---|---|
| Allocator arguments, `str_free`, `vec_free` | Values own their memory; nothing to free | Double free, use after free and leaks were all accepted |
| `Vec`/`HashMap` are shared handles | Values. A copy is a copy | Mutation is visible: `mut` in the signature and at the call |
| A dropped `Result` compiles | Every non-`unit` value must be used | A failed `write_file` went unnoticed |
| Interpreter, LLVM and C backends | C only, compiled by LLVM since 2026-12-30 (duck log, Round 22) | Three implementations of each feature |
| Every list is a `Vec` | `[T; N]` besides it: N elements in the value itself, N a number or a constant | A node with two links needs no second block of memory |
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
- Evaluation goes from left to right. In `place = value` the indexes come first, then the value, then the
  place is looked up. An index that is read is checked there and then. `x += e` adds to what `x` is after
  `e` was worked out.
- Counts turn atomic when the first thread starts. A thread can only write buffers it alone holds, so
  data races cannot be written either. Shared state goes through `Mutex(T)` and `Channel(T)`.
- Recursive enums box the recursive payload by themselves. Cycles are only possible through
  `Mutex`, and leak.
- `!alloc` stays, and is honest: string building, growing, and writes through a `Vec` (which may have
  to copy) all carry it. The compiler can add it for you. One thing stays unsaid: a generic function that
  puts a `T` in an `Option` needs a block for it when that `T` contains an `Option(T)`.

Implementation notes for the C backend: by-value arguments are passed at +0. An argument read from a
variable is copied (+1) first if any later argument, or the call itself, can mutate that variable.
Right-hand sides are evaluated before the address of the left-hand side is taken. `for` and `match`
keep +1 on their subject if the body can mutate its root. An all-zero value is a valid empty value
whose drop does nothing, so a move is "copy the bits, zero the source".

## Effects

`alloc db env ffi fs io net panic proc rand thread time`. New: `db` (database), `thread` (tasks, locks,
channels) and, since 2026-12-30, `env` (arguments, environment variables, working folder), which `proc` covered before.

- `panic` means the function can call `panic`, `unwrap`, `expect` or `assert`. Traps (integer
  overflow, index out of range, division by zero, a failed contract) stop the program with a location
  and are **not** effects. The spec says so plainly.
- `f: fn(T) !any -> U`, only as a parameter: the callback may have any effects, and they count at the
  call site. Such a parameter can be called or passed on to another `!any` parameter, not stored.
- `trusted fn` declares its effects without having them checked, to wrap C. A dependency
  that has one is refused until the program's manifest says `trusted = true` for it.
- A manifest limits what a dependency may do: `csv = { path = "../csv", effects = ["alloc"] }`.

- The finished program is held to its `main` (since 2026-12-30): the kernel refuses what `main` does not mention, to C code too. `docs/confinement.md` says how far.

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
- `match` takes nested patterns, literals, `a | b`, lists (`[first, .., last]`) and guards, and must cover
  every case.
- `'a'` is the number 97. There is no character type: text is bytes that are valid UTF-8.
- Types can be written at a call, `json.decode<Config>(text)`, where nothing else tells them. `<` touches
  the name and `>` the parenthesis.
- A closure's result type follows from its body: from the first `?`, `return` or last line that says it.
- `?` returns early on `.err`/`.none`. If the error types differ, it wraps the error in the one
  variant of the function's error enum that holds that type, or shows it into `Error`.
  `Result(T)` means `Result(T, Error)`.
- `==`, hashing and showing are structural for every type without functions in it. Generic code says
  what it needs: `<T: Ord>`, also `Eq`, `Hash`, `Show` and your own traits.
- `.some(x)` where the type is known, `Option.some(x)` otherwise.
- `pub` exports. No tuples: name the fields. No operator overloading, macros or inheritance.

## Tools

`squidc new | check | build | run | test | fmt | fix | lsp | doc | add | fetch`. A C compiler is needed
to build: since 2026-12-30 the installer fetches one (LLVM), and `cc` or `$SQUID_CC` do as well. `squid.toml` holds name, entry, dependencies (path or git, locked by
commit) and what each may do.

## Library

Written in Squid, over a small C runtime: `bytes cli csv env fs gzip hash html http io json log math net
path proc proto rand regex sqlite task time toml url`. HTTPS comes from libcurl, SQL from libsqlite3 and gzip
from zlib, linked only when used.

## Limits

Nesting 256 deep, 500 links in one chain, strings inside strings 16 deep, 500 errors in one run: past
that the compiler says so instead of running out of stack.

## Left out on purpose

Async, services with handlers (Blood's `provide`), a package registry, Windows, tuples,
operator overloading, macros, inheritance.

## The compiler in Squid

Self-hosting stood in the list above until 2026-12-29, when the user asked for it. `self/` is the compiler
again, in Squid, and it compiles itself. The Zig compiler stays: it is what everything starts from, and it is
the referee. Both must give the same messages and the same C, byte for byte, for every program
(`tests/self.py`). So a change to the language is made twice, and a mistake in one of the two shows.
