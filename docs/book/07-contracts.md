# Contracts and proofs

A contract says what a function needs and what it gives, in ordinary Squid. It is checked each time the function runs.
`squidc prove` goes further and shows, before anything runs, which of these checks can never fail.

## What a function needs and gives

`requires` is about the arguments and is the duty of the caller. `ensures` is about `result` and is the duty of the
function. Both stand between the signature and the body, and there may be several of each.

```squid
/// The middle one of an odd number of readings.
fn middle(xs: Vec(f64)) !alloc -> f64
    requires xs.len() % 2 == 1
{
    let sorted = xs
    sorted.sort()
    sorted[sorted.len() / 2]
}

/// The first word, without the spaces around it.
fn command(line: str) !alloc -> str
    ensures !result.contains(" ")
{
    line.words().first() ?? ""
}

fn main() !io !alloc {
    print(middle([21.5, 19.0, 20.5]))
    print(command("  push origin main"))
}
```

```output
20.5
push
```

When a contract does not hold, the program stops. A broken `requires` is the fault of the caller, so look at the line
that begins with `from`.

```squid
// trap
fn middle(xs: Vec(f64)) !alloc -> f64
    requires xs.len() % 2 == 1
{
    let sorted = xs
    sorted.sort()
    sorted[sorted.len() / 2]
}

fn summary(day: Vec(f64)) !alloc -> str { "middle ${middle(day)}" }

fn main() !io !alloc { print(summary([21.5, 19.0])) }
```

```output
main.sq:3:14: trap: a `requires` contract is broken
  in middle
  from summary
  from main
```

A contract may call functions, as long as they have no effect but `!alloc`. It costs what it computes, also with
`--release`: `xs.len()` is free, going through the list is not.

## Before and after

A method that changes something says how. `old(self)` in an `ensures` is the value that `self` had when the function
began. As values are copies, keeping it costs nothing until one of the two changes. `old(self).items.len()` keeps that number
alone, so the list below is never copied for its contract.

```squid
struct Shelf {
    room: i64
    items: Vec(str) = []
}

/// Puts an item on the shelf, or says that there is no room.
fn Shelf.put(mut self: Shelf, item: str) !alloc -> bool
    ensures self.items.len() == old(self).items.len() + (if result { 1 } else { 0 })
{
    if self.items.len() >= self.room { return false }
    self.items.push(item)
    true
}

fn main() !io !alloc {
    let shelf = Shelf { room: 2 }
    print([shelf.put("bolt"), shelf.put("nut"), shelf.put("screw")])
    print(shelf.items)
}
```

```output
[true, true, false]
["bolt", "nut"]
```

## Ask what can fail

`squidc prove` goes through every contract and also through the checks that the language makes by itself: indexes,
slices, sums, divisions, conversions, keys of a map, `panic`. Here is a function that looks harmless:

```squid
/// The share of `part` in `whole`, in percent.
fn percent(part: i64, whole: i64) -> i64
    requires 0 <= part && part <= whole
    ensures 0 <= result
{
    if whole == 0 { return 0 }
    part * 100 / whole
}

fn main() !io { print(percent(1, 3)) }
```

```prove
$ squidc prove main.sq
main.sq
  percent                          1 of 4 checks open
      main.sq:7:5: this may overflow: `part * 100`
          known here: 0 <= part, part <= whole

1 function, 0 without anything open; 3 of 4 checks proved
without contracts: 1 function, 1 without anything open; 1 of 1 check proved
```

It is right: for a `part` above 92 quadrillion the product does not fit into an `i64`, and the program would stop. The
other checks hold: `whole` is not zero where it divides, and the result is not negative.

The answer is about all arguments, not about those that a test has tried. What is open stays a check in the running
program, so you may leave it open and know where it is.

## Closing an open check

There are three ways, depending on where the reason lies.

- It can really happen: then the program needs another `if`.
- It cannot, because no caller does that: say so with `requires`. The question moves to the callers, and `prove` asks
  it there.
- It cannot, because of what another function gives: say that in the `ensures` of that function.

For `percent`, `requires whole <= 1_000_000_000` settles it. The next program needs the third way. `find_free` promises a
place inside the list, and with that `book` is safe.

```squid
fn find_free(seats: Vec(bool)) -> Option(i64)
    ensures match result { .some(i) => 0 <= i && i < seats.len(), .none => true }
    proved
{
    for i, taken in seats { if !taken { return .some(i) } }
    .none
}

fn book(mut seats: Vec(bool)) !alloc -> Option(i64)
    proved
{
    let i = find_free(seats)?
    seats[i] = true
    .some(i)
}

fn main() !io !alloc {
    let seats = [true, false]
    print([book(mut seats), book(mut seats)])
}
```

```output
[.some(1), .none]
```

```prove
$ squidc prove main.sq
main.sq
  find_free                        proved, 1 check
  book                             proved, 1 check

2 functions, 2 without anything open; 2 of 2 checks proved
without contracts: 1 function, 1 without anything open; 0 of 0 checks proved
```

## A promise that is kept

`proved` on a line of its own, after the contracts, says that nothing in this function may be open. If a later change
opens something, `squidc prove` ends with exit code 1. Run it where you run the tests:

```sh
squidc test && squidc prove
```

Building does not ask for it, and the checks stay in the program either way.

## Loops

In a loop, `prove` has to know what stays true from round to round. It guesses the usual things, such as `0 <= i` and
`i <= xs.len()`, and keeps those that it can show. What it does not guess you say with `invariant`. It is checked at the
start of every round and once at the end.

```squid
/// What is left of `total` after taking out each amount that still fits.
fn left_over(total: i64, amounts: Vec(i64)) -> i64
    requires total >= 0
    ensures 0 <= result && result <= total
    proved
{
    let left = total
    for a in amounts
        invariant 0 <= left && left <= total
    {
        if a > 0 && a <= left { left -= a }
    }
    left
}

fn main() !io !alloc { print(left_over(100, [60, 50, 30])) }
```

```output
10
```

```prove
$ squidc prove main.sq
main.sq
  left_over                        proved, 4 checks

1 function, 1 without anything open; 4 of 4 checks proved
without contracts: 1 function, 1 without anything open; 1 of 1 check proved
```

## Where it ends

- It is about one function at a time. What a call gives is what its `ensures` says. Small functions without one are
  looked into.
- It says nothing about whether a function ends, or how long it takes.
- It knows the ranges of floating point numbers, not their sums. It cannot show "for all" and "there is", so
  `ensures xs.contains(result)` is checked while running and stays open.
- It gives up after a fixed number of steps, counted and not timed, so every machine gives the same answer.

What "proved" rests on and how it was tested is on [a page of its own](../proofs.md). For a check with many inputs
instead of all, see [tests](08-tests.md).
