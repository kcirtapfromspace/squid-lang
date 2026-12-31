# Effects

You can tell from the first line of a function whether it can open a file or send something over the network.
What it can do, itself or through anybody it calls, stands between the parameters and the return type.

## Reading a signature

Here are three things a till does with a price. Only the last one needs the terminal.

```squid
fn total(price: i64, count: i64) -> i64 { price * count }

fn label(cents: i64) !alloc -> str { "${cents} cents" }

fn main() !io !alloc {
    let due = total(20, 3)
    print(label(due))
}
```

```output
60 cents
```

`total` has no effects. Give it the price and the count and it has all it needs. It cannot look up today's price
in a database, read the clock or even write a line to a log. A change that did any of those things would show up
in the signature, all the way back to `main`.

`label` makes text, so it says `!alloc`. `main` has that effect from calling `label` and `!io` from calling `print`.
There is nothing to write at either call. If all you want is the number, `print(due)` takes only `!io`.

## What counts

`!io` is for the terminal, including standard input. Files have an effect of their own, `!fs`. Here the till can
keep a receipt even when nobody wants a copy on paper.

```squid
import "std/fs"

fn save(path: str, receipt: str, echo: bool) !alloc !fs !io -> Result(unit) {
    fs.write_text(path, receipt)?
    if echo { print(receipt) }
    .ok
}

fn main() !alloc !fs !io -> Result(unit) {
    let dir = fs.temp_dir()?
    defer { let _ = fs.remove_all(dir) }
    let path = "${dir}/sale"
    save(path, "3 stamps", false)?
    print(fs.read_text(path)?)
    .ok
}
```

```output
3 stamps
```

`save` has `!io` even though the only call passes `false`. The compiler goes by what the body can do. It looks
at both arms of an `if`. The effects say nothing about how often something happens, or whether it succeeds.
It is the `Result` that tells the caller how the write went.

`!net` is for the network and `!db` for databases. A call can have both. `!time` reads the clock or waits,
`!rand` draws random numbers and `!thread` covers threads, locks and channels. `!env` reads the program's
own arguments, its environment and its working folder. `!proc` starts other programs, handles signals and ends
this one early. `!ffi` is for calls to C.

Passwords and tokens often sit in environment variables. A package that suddenly asks for `!env` deserves a look, and one that has `!net` as
well could send them away.

## Getting the list right

Write the body first. Save it as `sale.sq` and let the compiler fill in the effects and format the file.

```sh
squidc fix sale.sq
squidc check sale.sq
```

The list should be exact. Leave an effect out and the program does not compile. Put one in that the function
never uses and you get a warning. `fix` takes that one out too.

One place where `!alloc` comes as a surprise is a write to a list. Here the number of seats never changes.

```squid
fn book(mut seats: Vec(bool), seat: i64) !alloc {
    seats[seat] = true
}

fn main() !alloc !io {
    let seats = [false, false]
    let before = seats
    book(mut seats, 1)
    print(before)
    print(seats)
}
```

```output
[false, false]
[false, true]
```

Until the write, the two lists can share the same memory. The write has to leave `before` alone, so it needs
room for a copy. Even a caller that keeps no copy sees `!alloc` on `book`. That it can change the caller's
variable is a separate matter, settled by `mut`.

## What a callback does

A function that goes through a list may know nothing about what happens to each item. Write `!any` on the
parameter that does that part.

```squid
fn overdue(days: Vec(i64), visit: fn(i64) !any -> unit) {
    for n in days {
        if n > 0 { visit(n) }
    }
}

fn main() !alloc !io {
    overdue([0, 3, -1, 7], |n| print("${n} days late"))
}
```

```output
3 days late
7 days late
```

`overdue` has no effects of its own. The effects of the callback count where you give it, here in `main`.
That is how the same walk can print a report in one place and write a file in another. A parameter with
`!any` can be called or passed on to another such parameter. You cannot put it away in a list for later.

## Stopping

`!panic` means that there is a call to `panic`, `assert`, `unwrap` or `expect`, perhaps several calls down.

```squid
fn gate(ticket: str) !panic -> i64 {
    ticket.strip_prefix("G").and_then(|s| s.to_i64()).expect("bad gate")
}

fn main() !io !panic { print(gate("G12")) }

test "two digits" { assert_eq(gate("G12"), 12) }
```

```output
12
```

Tests may do anything. There is no list of effects on a `test`, even though `assert_eq` itself can stop the
program. And a function without `!panic` can still stop. The multiplication in `total` can overflow and the
seat in `book` can be out of range. The checks Squid makes by itself are not effects.

## A limit on a package

Suppose you get the arithmetic from somebody else. Give the package the count. Keep the file
and the terminal to yourself.

```sh
mkdir -p prices/src
echo 'pub fn total(n: i64) -> i64 { n * 20 }' > prices/src/lib.sq
squidc new till
echo 'import "prices"

fn main() !io {
    print(prices.total(3))
}' > till/src/main.sq
```

Put this in `prices/squid.toml`.

```toml
[package]
name = "prices"
```

Add these lines to `till/squid.toml`.

```toml
[dependencies]
prices = { path = "../prices", effects = ["alloc"] }
```

```sh
squidc run till
```

The till prints `60`. The list here is an allowance. The package may make text even though it does no such
thing yet. Add a `print(n)` to `total` and declare `!io` on it. The compiler now refuses the package even
though the till itself already has `!io`.

See [errors](06-errors.md).
