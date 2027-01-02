# Speed

Measure the program with the work you want it to do. When it takes too long, `squidc profile` tells you where
the time went and which lines made copies.

## A release build

A recorder keeps the last ten minutes of readings, fifty a second. Here a loop supplies the thirty thousand
numbers so that there is no waiting for the instrument.

```squid
fn add(readings: Vec(i64), n: i64) !alloc -> Vec(i64) {
    let out = readings
    out.push(n)
    out
}

fn main() !io !alloc {
    let readings: Vec(i64) = []
    for i in 0..30000 { readings = add(readings, i % 100) }
    print(readings.len())
}
```

```output
30000
```

Save it as `readings.sq`. Both `build` and `profile` already turn on release optimizations, so `--release`
on `build` is optional. Run the file it made to leave compilation out of the measurement.

```sh
squidc build --release readings.sq -o readings
time ./readings
squidc profile readings.sq
```

## Reading the profile

Here is one run. The first line is the program's own answer.

```text
30000

0.06 s of processor time in 0.06 s, 1 thread, 42 samples

   self   total  function
  93.6%   93.6%  add                              readings.sq:1
   6.4%  100.0%  main                             readings.sq:7

time by line, with what the standard library did for it
  93.6%  readings.sq:3            out.push(n)   [copying a Vec 100%]
   6.4%  readings.sq:9            for i in 0..30000 { readings = add(readings, i % 100) }   [malloc and free 100%]

below the program's functions
  93.6%  copying a Vec
   6.4%  malloc and free

memory asked for: 6867 MB in 29573 blocks
 100.0%  readings.sq:3            out.push(n)

copied because a value was changed while something else held it: 3433 MB in 29738 copies (sampled)
 100.0%  readings.sq:3            out.push(n)   [copying a Vec 100%]
```

`total` counts the time in a function and everything it called. That gives `main` the whole run. Look down
`self` to find who did the work. Nearly all of it went to `add`. The next table takes it down to a line and
counts the work of the library with the line that asked for it.

The profiler looks in on the program from time to time. With only 42 samples the percentages will vary quite
a bit. The interesting number here is further down. A list of thirty thousand eight-byte numbers takes
240,000 bytes for the numbers. Over three thousand megabytes went into copying them.

The memory figures too are estimates. They add up work over the run. A program can ask for a great deal of
memory this way and never hold much at once.

For a short run or many small copies, try `squidc profile readings.sq --exact-copies`. Here it counts
29,999 copies at `out.push(n)`, a total of 3,599,880,000 bytes. The first push starts an empty list.
Each later push copies one more number than the last. Look at the names and closures that still need
the old value at the line shown. The profiler can point to the write, but cannot tell you who kept a share.

This counts each time a write needs a new block because the old one is shared. It counts the bytes of
the elements of a `Vec`, the UTF-8 bytes of a string, or the entries of a `HashMap` including their padding.
It leaves out spare capacity, the map index and the contents of any blocks those values point to. Growing a
block with one holder and explicitly slicing a list are outside this count. Recording each copy can slow
the program down. Use the ordinary profile for timing.

With `--json`, read `copy_totals` for `bytes`, `count` and whether the figures were `sampled`. The `copies`
array breaks them down by file and line where a line was found. A nonzero `lost_records` means the profile
is incomplete. The report follows the program's own output. `--folded` still records processor time alone.

## Who else holds the list

`let out = readings` costs very little. It gives the same block of memory another holder. The trouble comes
one line later. `push` has to leave the argument alone, so it copies all the numbers into a new block before
putting one more at the end.

The caller throws away the old list as soon as it gets the new one. By then the copy has been made. For
twice as many readings there are twice as many calls, each copying twice as much on average.

Give `add` the caller's variable to change.

```squid
fn add(mut readings: Vec(i64), n: i64) !alloc { readings.push(n) }

fn main() !io !alloc {
    let readings: Vec(i64) = []
    for i in 0..30000 { add(mut readings, i % 100) }
    print(readings.len())
}
```

```output
30000
```

On the same machine the second run finished before the profiler got a single sample of processor time.
Run with `--exact-copies` again and the count is zero. There is still work to do when the list runs out
of room. But most calls can put the number straight into a spare place at the end.

The same question comes up in a `fold` that builds a map or a list. Start the closure with `let m = acc` and do not
mention `acc` again. The total then belongs to `m` alone and grows in place.

```squid
fn main() !alloc !io {
    let words = "the tide the moon the tide".words()
    let empty: HashMap(str, i64) = HashMap.new()
    let counts = words.fold(empty, |acc, w| {
        let m = acc
        m[w] = (m.get(w) ?? 0) + 1
        m
    })
    print(counts)
}
```

```output
{"the": 3, "tide": 2, "moon": 1}
```

With `acc.get(w)` in the second line the old total is still needed, so every step copies the whole map. A plain
`for` loop over `words` that writes to its own variable never has to ask.

## Making room

When you know the count, `reserve(n)` makes room for `n` more elements. It leaves the length alone. Here the
first reading is already in when the next batch arrives.

```squid
fn main() !alloc !io {
    let readings = [18]
    readings.reserve(3)
    print(readings.len())
    for n in 19..22 { readings.push(n) }
    print(readings)
}
```

```output
1
[18, 19, 20, 21]
```

If you want to write by index from the start, `Vec.filled(4, 0)` gives you four places you can write to.
Reserving four on an empty list would still leave index zero out of range.

## A few that belong together

Every `Vec` is a block of memory of its own. Inside of a struct that means one more place to look for each struct, and
one more block to ask for. If the number is always the same, use an array, whose elements lie in the struct:

```squid
struct Node { next: [i64; 2], count: i64 }

/// Counts the numbers below 16 in a tree with one step for each of their four bits.
fn add(mut nodes: Vec(Node), n: i64) !alloc {
    let at = 0
    for bit in 0..4 {
        let side = (n >> (3 - bit)) & 1
        if nodes[at].next[side] == 0 {
            nodes[at].next[side] = nodes.len()
            nodes.push(Node { next: [0, 0], count: 0 })
        }
        at = nodes[at].next[side]
    }
    nodes[at].count += 1
}

fn main() !io !alloc {
    let nodes = [Node { next: [0, 0], count: 0 }]
    for n in [3, 11, 3] { add(mut nodes, n) }
    print("${nodes.len()} ${nodes[4].count}")
}
```

```output
9 2
```

A tree like this one, with a million and a half nodes, took 0.20 s with `next: [i64; 2]` and 0.61 s with
`next: Vec(i64)`. A copy of an array copies its elements, though. For hundreds of them that are handed around and
rarely written, a `Vec` is the better choice.

## What a read costs

Passing a list to a function that reads it costs no copy of its elements. The function borrows the value for
the call. A slice of text shares the bytes too. A slice of a list copies the part you asked for.

```squid
fn station(line: str) -> str {
    let .some(i) = line.find(",") else { return line }
    line[..i]
}

fn main() !io {
    print(station("North Pier,18"))
    print(station("Hill"))
}
```

```output
North Pier
Hill
```

Keeping the name this way can keep the whole line alive. Squid counts who holds the bytes and gives them
back when the last holder goes. Taking and dropping a share costs a change to that count. Once threads
start, those changes are atomic.

The checks on indexes, slices and arithmetic still apply in a release build. A check that the C compiler can
see always passes can cost nothing. Writing `proved` on a function does not turn checks off.

## Timing part of a program

`time.monotonic()` gives seconds from an unspecified start. Subtract two readings. Put the preparation before
the first and the printing after the second.

```squid
import "std/time"

fn main() !alloc !io !panic !time {
    let readings: Vec(i64) = []
    let start = time.monotonic()
    readings.reserve(30000)
    for i in 0..30000 { readings.push(i % 100) }
    let seconds = time.monotonic() - start
    assert(seconds >= 0.0)
    print(readings.len())
}
```

```output
30000
```

Replace the assertion with `print(seconds)` and remove `!panic` to see the time. Keep the length as well so you
know how much work got done. For a short job, time a batch and divide by the number of jobs. Run several
batches before deciding that a change helped.

See [packages](15-packages.md).
