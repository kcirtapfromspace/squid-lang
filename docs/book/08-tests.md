# Tests

A test lives in the same file as the code it tries. You can give it an example, or tell Squid what sort of inputs
to try and say what should hold for all of them.

## One example

A parcel up to and including 500 grams goes for 90 cents. The two weights worth trying are a gram apart.

```squid
fn postage(grams: i64) -> i64 { if grams <= 500 { 90 } else { 150 } }

fn main() !io { print(postage(500)) }

test "last light parcel" { assert_eq(postage(500), 90) }

test "first heavy parcel" { assert_eq(postage(501), 150) }
```

```output
90
```

Save this as `post.sq`. `squidc run` runs `main`. `squidc test` runs the tests instead. Give `--filter` part of
a name to run only the tests that have it. Here the last command runs one test.

```sh
squidc run post.sq
squidc test post.sq
squidc test post.sq --filter heavy
```

`assert_eq` takes what you found first and what you wanted second. If they differ, you get both values and the
line that asked for the comparison. Use `assert` when all you have is a condition.

## A hundred examples

The last order delivered is the one at the end of the list. There is no need to think up a list to try it on.

```squid
fn main() {}

test "last delivery" (orders: Vec(i64))
    requires orders.len() > 0
{
    assert_eq(orders.last(), .some(orders[orders.len() - 1]))
}
```

The names in parentheses are inputs. Squid makes up values of those types and runs the body a hundred times.
`requires` on a test throws away an input and asks for another. Here an empty list would stop the program at
the index before the two sides could be compared.

There is a limit to throwing inputs away. For a hundred runs you get a thousand tries. If too few get through,
the test fails. When you need a list of exactly two orders, ask for two numbers and make the list yourself.

## Seeing a failure again

Save the last program as `queue.sq`. To see a failure, replace `.some(orders[orders.len() - 1])` with
`orders.first()` and pick a seed.

```sh
squidc test queue.sq --seed 42
```

```text
FAIL last delivery (input 2 of 100)
     queue.sq:3
     | queue.sq:6:5: panic: not equal
     |   found:  .some(0)
     |   wanted: .some(1)
     |   in test "last delivery"
     smallest input
       orders = [1, 0]
     again: squidc test queue.sq --seed 42 --samples 100
0 passed, 1 failed
```

On the second input the two ends differed. Squid went on trying smaller inputs, keeping changes that still
made the test fail. Two numbers suffice. With one number the ends would agree.

Copy the command after `again` to get the same run. Ordinarily the seed comes from the source of the test,
so editing it can change the inputs. `--seed` takes a hexadecimal number. `--samples` says how many inputs
to try. Once you have found a mistake, keep the small example as a test of its own.

## A folder of its own

A log writer has two jobs, creating the file on the first write and keeping the old entries on the next.
Start with a new folder so that yesterday's run cannot have left the file there.

```squid
import "std/fs"

fn record(path: str, event: str) !alloc !fs -> Result(unit) {
    fs.append_text(path, "${event}\n")?
    .ok
}

fn main() {}

test "keep earlier entries" {
    let dir = fs.temp_dir()?
    defer { let _ = fs.remove_all(dir) }
    let path = "${dir}/events"
    record(path, "packed")?
    record(path, "sent")?
    assert_eq(fs.read_text(path)?, "packed\nsent\n")
}
```

`?` in a test fails the test with the error. Put the `defer` right after making the folder so that even a
return on the first write takes the folder away. A panic stops the program without running that cleanup.

## Two people at the same counter

A sender puts a parcel on a shelf and a driver takes one away. There is room for two. To try every order in
which the two can work, give `std/explore` the moves each can make from any one state.

```squid
import "std/explore"

fn moves(n: i64) !alloc -> Vec(explore.Step(i64)) {
    let out: Vec(explore.Step(i64)) = []
    if n < 2 { out.push(explore.Step { name: "leave", to: n + 1 }) }
    if n > 0 { out.push(explore.Step { name: "collect", to: n - 1 }) }
    out
}

fn main() {}

test "room on the shelf" {
    let r = explore.explore(0, moves, |n| 0 <= n && n <= 2, 8)
    assert(r.finished)
    assert_eq(r.broken, .none)
    assert_eq(r.states, 3)
}
```

At one parcel either move is possible. The search follows both. Once it has seen a state it need never start
from there again. So three states cover even a day with a thousand deliveries.

Eight is the most states the search may keep, including the empty shelf. Check `finished` before taking
`.none` for an answer. If the rule fails, `broken` holds a shortest way to get there. Change `n < 2` to
`n <= 2` and three moves called `leave` take you past the limit.

The search tries the model. If two senders can each see a free place before either puts a parcel down,
looking and putting must be separate moves in the model too.

## Stopping to look

A test says that something is wrong, and often you would like to see what the program had in its hands at that
moment. This one weighs a parcel that is not there.

```squid
// trap: there is one parcel too many
struct Order { name: str, grams: i64 }

fn price(orders: Vec(Order), at: i64) -> i64 {
    let order = orders[at]
    if order.grams <= 500 { 90 } else { 150 }
}

fn total(orders: Vec(Order)) -> i64 {
    let sum = 0
    for i in 0..orders.len() + 1 { sum += price(orders, i) }
    sum
}

fn main() !io !alloc {
    print("weighing")
    print(total([Order { name: "bulbs", grams: 420 }, Order { name: "seed", grams: 900 }]))
}
```

Save it as `parcels.sq` and give it to `squidc debug`. You get a prompt, and nothing runs yet. Everything
after `(squid)` is typed.

```text
$ squidc debug parcels.sq
parcels.sq:15: `main`. `run` starts it, `help` says what else there is.
(squid) run
weighing
trap: index 2 is out of range; the length is 2
price at parcels.sq:5
>    5 |     let order = orders[at]
(squid) where
> 0  price at parcels.sq:5
  1  total at parcels.sq:11
  2  main at parcels.sq:17
(squid) locals
orders = [Order { name: "bulbs", grams: 420 }, Order { name: "seed", grams: 900 }]
at = 2
(squid) up
total at parcels.sq:11
>   11 |     for i in 0..orders.len() + 1 { sum += price(orders, i) }
(squid) print sum
240
(squid) print orders[1].grams > 500
true
(squid) quit
```

The program stops at the trap, before it ends, with all its values still there. `where` lists who called whom,
`locals` every name that can be seen in this place, and `up` goes to the caller. `print` takes a name, a field,
an index, `len()`, arithmetic and comparisons. It calls no functions of yours, but for a
type with a `show` of its own.

You need not wait for a trap. Set a breakpoint on a line or a function, with a condition if you like.

```text
$ squidc debug parcels.sq
parcels.sq:15: `main`. `run` starts it, `help` says what else there is.
(squid) break price if at == 1
breakpoint 1: price at parcels.sq:5
(squid) run
weighing
breakpoint 1
price at parcels.sq:5
>    5 |     let order = orders[at]
(squid) next
price at parcels.sq:6
>    6 |     if order.grams <= 500 { 90 } else { 150 }
(squid) print order
Order { name: "seed", grams: 900 }
(squid) finish
it gave 150
total at parcels.sq:11
>   11 |     for i in 0..orders.len() + 1 { sum += price(orders, i) }
(squid) quit
```

`next` goes to the next line, `step` goes into the functions that are called on the way, and `finish` runs to
the end of this one and shows what it gave. An empty line does the last thing again, and `help` lists the rest.
Ctrl-C stops a program that is busy or waits for something.

When one thread stops, so do the others, each at its next statement. `threads` lists them and `thread 2` looks at
another one. A thread that waits for a lock or for the network stays where it waits.

A name that has no value yet, or has given its value away, says so. The library is one step: a trap inside of it
stops at your line that called it. What you type while the program runs goes to the program.

`squidc debug parcels.sq -- a b` gives it arguments. The program runs somewhat slower than with `run`: two to
five times if it does little but call functions and count, hardly at all if it works with text and lists.
`editors/README.md` in the repository says how to do the same from VS Code and others.

## Checking a run

For extra checks on memory accesses, undefined behaviour and leaks, run the native tests with `--sanitize`.
For data races run them again with `--sanitize=thread`. These checks see what happened on that run.

```sh
squidc test post.sq --sanitize
squidc test post.sq --sanitize=thread
```

See [threads](09-threads.md).
