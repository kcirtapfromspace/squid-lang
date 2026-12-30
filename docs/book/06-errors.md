# Errors

Something can fail, or something can be wrong. Squid keeps the two apart. A file that is not there is a value that you
handle. An index past the end is a mistake in the program, and the program stops there.

## A result is a value

A function that can fail gives a `Result`: `.ok(x)` holds what was wanted, `.err(e)` what went wrong.

```squid
fn half(n: i64) !alloc -> Result(i64) {
    if n % 2 != 0 { return .err(error("${n} is odd")) }
    .ok(n / 2)
}

fn main() !io !alloc {
    for n in [10, 7] {
        match half(n) {
            .ok(h) => print("half of ${n} is ${h}")
            .err(e) => print("no half: ${e}")
        }
    }
}
```

```output
half of 10 is 5
no half: 7 is odd
```

`Result(i64)` is short for `Result(i64, Error)`. An `Error` is a message, and that is enough for most programs. Nobody
can forget to look: a `Result` that is not used does not compile.

## Passing it on

Most code cannot do anything about an error but hand it to its caller. That is what `?` is for: it gives the value, or
leaves the function with the error.

```squid
fn half(n: i64) !alloc -> Result(i64) {
    if n % 2 != 0 { return .err(error("${n} is odd")) }
    .ok(n / 2)
}

fn quarter(n: i64) !alloc -> Result(i64) { half(half(n)?) }

fn main() !io !alloc -> Result(unit) {
    print(quarter(12)?)
    print(quarter(10).context("a quarter of 10")?)
    .ok
}
```

```output
3
error: a quarter of 10: 5 is odd
```

`main` may give a `Result` too. If it is an error, the program prints it and ends with exit code 1. `.context(text)`
puts words in front of the message on its way up.

## Errors that the caller tells apart

When the caller does different things about different errors, give them an enum. `?` finds the variant that holds the
error that arrives.

```squid
import "std/fs"

enum LoadError {
    file(fs.FsError)
    line(i64)
}

fn load(path: str) !fs !alloc -> Result(Vec(i64), LoadError) {
    let out: Vec(i64) = []
    for i, line in fs.read_text(path)?.lines() {
        let .some(n) = line.to_i64() else { return .err(.line(i + 1)) }
        out.push(n)
    }
    .ok(out)
}

fn main() !io !fs !alloc {
    match load("numbers.txt") {
        .ok(xs) => print("${xs.len()} numbers")
        .err(.file(_)) => print("there are no numbers yet")
        .err(.line(n)) => print("line ${n} is not a number")
    }
}
```

```output
there are no numbers yet
```

`fs.read_text` fails with an `FsError`, and `load` fails with a `LoadError`. As only one variant holds an `FsError`,
`?` knows where to put it.

## Nothing there

`Option` is for a value that may be missing when that is no error. `?` works here as well and gives `.none`. `??` puts
something in its place.

```squid
fn given(address: str) -> Option(i64) { address.split_once(":")?.after.to_i64() }

fn port(address: str) -> i64 { given(address) ?? 80 }

fn main() !io !alloc { print("${port("example.com:8080")} ${port("example.com")}") }
```

```output
8080 80
```

## Mistakes

An index past the end, a sum that does not fit, a division by zero, a key that is not in the map, a contract that does
not hold: in all these the program is wrong, not the world around it. It stops with file and line, and nothing in
the program can catch that. The lines after it say who called, the nearest one first. In a program from `squidc build`
some of them can be missing, because the C compiler puts small functions into their callers.

```squid
// trap
fn show() !io !alloc {
    let xs = [1, 2, 3]
    for i in 0..4 { print(xs[i]) }
}

fn main() !io !alloc { show() }
```

```output
1
2
3
main.sq:4:27: trap: index 3 is out of range; the length is 3
  in show
  from main
```

Where a missing element is no mistake, ask for it: `xs.get(i)`, `m.get(key)` and `text.to_i64()` give an `Option`.
`panic("...")` stops the program yourself, and functions that do so say `!panic`. `squidc prove` finds the places that
can never stop. See [contracts](07-contracts.md).
