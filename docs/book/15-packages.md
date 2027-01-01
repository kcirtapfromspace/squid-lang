# Packages

A file can use the public names of another file with `import`. When two programs want the same files, put
them in a package and give it a name.

## A second file

A ride costs forty cents a stop, up to two dollars fifty. The ticket machine needs to know the fare.
It can leave the price of a single stop to the people who set the rates.

```squid
fn uncapped(stops: i64) -> i64 { stops * 40 }

pub fn fare(stops: i64) -> i64 { min(250, uncapped(stops)) }

fn main() !io {
    print(fare(3))
    print(fare(9))
}
```

```output
120
250
```

`pub` lets another file call `fare`. Leave it off `uncapped` and only code in this file can call it.
The same goes for types. The fields of a public struct are public too, except for names that start with `_`.

Start a project and put the first two functions above in `tickets/src/rates.sq`. Replace the `main.sq` that
`squidc new` wrote with a call to the new file.

```sh
squidc new tickets
cd tickets
cat > src/rates.sq <<'SQ'
fn uncapped(stops: i64) -> i64 { stops * 40 }

pub fn fare(stops: i64) -> i64 { min(250, uncapped(stops)) }
SQ
cat > src/main.sq <<'SQ'
import "./rates" as city

fn main() !io {
    print(city.fare(3))
    print(city.fare(9))
}
SQ
squidc run
```

The two fares come out as before. The dot in `"./rates"` means the folder of the file doing the importing.
Leave off the `.sq`. Without `as city` the call would read `rates.fare(3)`. Either way you can see at the
call which file to open.

## A package next door

Now the journey planner wants to quote the same fares. Move the two functions to a folder beside `tickets`.
The file a package offers to other packages is `src/lib.sq` by default.

```sh
mkdir -p ../rates/src
mv src/rates.sq ../rates/src/lib.sq
```

Write `../rates/squid.toml`. This file gives the package its name.

```toml
[package]
name = "rates"
```

In `src/main.sq` change `import "./rates" as city` to `import "rates" as city`. Tell the ticket machine where
to find `rates`, still working in `tickets`.

```sh
squidc add rates --path ../rates
squidc run
```

`add` writes a line under `[dependencies]` in the ticket machine's own `squid.toml`. The path is relative to
that file. A change to the fare in the next folder takes effect on the next run.

```toml
[dependencies]
rates = { path = "../rates", effects = [] }
```

The two functions only compute, so the package may do nothing else. `add` looked at what it needs today and wrote that down.
If a later version of `rates` opens a file, the ticket machine does not compile until you have changed this line.
To give the package room to make a list of fares, but still no files and no network, write `effects = ["alloc"]`.

## A particular version

For a package kept in Git, replace the path with the address of the repository and a `rev`. Use a tag or a
commit. Here the address stands for the repository where the city keeps its fares.

```toml
[dependencies]
rates = { git = "https://example.org/city/rates.git", rev = "v2", effects = ["alloc"] }
```

```sh
squidc fetch
```

Keep `squid.lock` with the program. It records the commit the tag named when the package was fetched.
Even if somebody moves the tag, another person with the lock file can fetch the same code. The import in
`main.sq` stays the same whichever way you get the package.

## What others see

Write `///` above a public name to say what it means. Give the file an introduction with the same three
slashes at the very top and a blank line after it.

```squid
/// Fares in cents.

/// The fare for one journey of any length.
pub fn fare(stops: i64) -> i64 { min(250, stops * 40) }

fn main() !io { print(fare(9)) }
```

```output
250
```

Save this one as `fare.sq` and ask for the whole file or for a single name.

```sh
squidc doc ./fare.sq
squidc doc ./fare.sq fare
```

The first command gives both comments and the signature of `fare`. The second leaves out the introduction.
Neither shows the body or the private `main`. `//!` is an ordinary comment in Squid. It stays in the file
and does not appear in the documentation.

## Calling C

`extern fn` gives the signature of a function whose body is elsewhere. Here `abs` comes from the C library.
Its argument and answer are both C `int`, here `i32`.

```squid
extern fn abs(n: i32) !ffi -> i32 from "c"

fn main() !ffi !io {
    let change: i32 = -7
    print(abs(change))
}
```

```output
7
```

You have to get the types right yourself. You also have to know which arguments C accepts. The most negative
`i32` has no positive counterpart that fits in an `i32`. One way to stay clear of it is to take a smaller
number and widen it before the call.

```squid
extern fn abs(n: i32) !ffi -> i32 from "c"

pub trusted fn distance(change: i16) -> i32 { abs(change.to_i32()) }

fn main() !io { print(distance(-7)) }
```

```output
7
```

Text goes to C as two arguments, where it begins and how many bytes there are, and nothing marks its end. A list
of numbers does the same with the number of its elements. A struct with nothing in it but numbers, `bool`, `ptr` and
other such structs is the same struct in C, and can also be what a function gives back.

```squid
struct Division { quot: i64, rem: i64 }

extern fn lldiv(a: i64, b: i64) !ffi -> Division from "c"
extern fn calloc(count: i64, size: i64) !ffi -> ptr from "c"
extern fn put(to: ptr, bytes: Vec(u8)) !ffi -> ptr from "c" as "memcpy"
extern fn number(text: ptr, end: i64, base: i32) !ffi -> i64 from "c" as "strtoll"
extern fn free(p: ptr) !ffi from "c"

fn main() !alloc !ffi !io {
    print(lldiv(47, 10))
    let digits = calloc(16, 1)
    let _ = put(digits, "250".bytes())
    print(number(digits, 0, 10))
    free(digits)
}
```

```output
Division { quot: 4, rem: 7 }
250
```

`as` gives the name in C when you want another one in Squid. Two functions may name the same symbol with different
arguments. The list belongs to Squid and C may only read it, during the call. `size_t` and `long` of C are `i64`
here, on every machine that Squid builds for except WebAssembly, where they have 32 bits.

On a Mac, `from "CoreGraphics.framework"` links a framework.

On a `trusted fn` the compiler takes your word for the effects. Here the caller sees a function with no
effects, though the body calls C. A dependency that contains either kind of declaration needs permission
in the program's `squid.toml`, even if the program never calls that function.

```toml
[dependencies]
rates = { path = "../rates", trusted = true, effects = ["alloc", "ffi"] }
```

The two settings do different jobs. The list allows the declared `!ffi` on `abs`. `trusted = true` says you
trust the declarations themselves. No list of effects can check what the C code actually does. The kernel can: before
a program starts, it gives up what its `main` does not mention, and C code cannot get it back. See
[held to its signature](../confinement.md).

If `main` says `!fs`, that is every file, and `!net` is every address, for C code too. The program's `squid.toml` can name the few that it needs.

```toml
[limits]
read = ["fares.txt"]
write = ["receipts"]
connect = ["bank.example:443"]
```

If one of the files is not there, or the kernel cannot hold the program to them, it does not start. C code gets no connection of its own then: the
program's go through `std/net`, `std/http` and `std/ws`. What only the
arguments tell can be limited later, with [`std/limits`](../confinement.md#less-than-every-file-and-every-address).

## Looking at the C

Save the first program that calls `abs` as `distance.sq`.

```sh
squidc build distance.sq --emit-c -o distance.c
```

Look near the end of `distance.c`, past the runtime. There is a C declaration for `abs` under a name of
its own, a function for the Squid `main` with an `int32_t` for the change, and a call to the runtime to
print the answer. The C `main` starts the runtime, sets up constants, calls your function and hands the
exit code back through the runtime.

See [memory safety](../safety.md).

## Moving to the next release

Releases are counted: 0.0.3, 0.0.4 and so on. The number says which came later and nothing else. The first two
were called 0.2.0 and 0.2.1 and keep their names, so 0.0.3 is newer than both. Each release brings `api-diff.txt`, the public functions,
types and constants that came, went or changed since the one before, and [the changelog](../../CHANGELOG.md) says the rest.

Starting with 0.2.0, we keep the whole programs from each guide and book, the examples,
the sample packages and the language tests that have expected output. Each new compiler
has to accept them, either as written or after `squidc fix`. Try that command on a copy
and read the changes before you keep them.

[tests/kept.py](../../tests/kept.py) runs those checks. It compares the answers printed
in the book and the tests, including the errors and traps they show. It checks the examples
and runs their tests. That covers the `squid.toml` files we ship with them. A server example
needn't start up and serve the same pages unless its tests ask it to.

The test also compares what `squidc doc` says about each public library name. New names
can appear and a function can need fewer effects. An old name, parameter or field default
can't quietly change. Only behaviour exercised by the programs is checked.

The language tests keep their exit codes. The book checks success or failure. Other messages,
the shape of `--json`, other uses of `squid.toml`, tool exit codes and speed can change.
Your own programs may use combinations we haven't tested.

There is no fixed number of releases after which we drop an old spelling. We test every
kept release. For an exception, look for `broken.md` in [your version's folder](../../tests/kept/).
It names the program or library item and tells you what to change. The test rejects an
exception once the old way works again.
