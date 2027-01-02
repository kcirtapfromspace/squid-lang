# Values

Every variable in Squid holds a value of its own. Assigning a number, a string, a list or a map copies it, as far as
the program can observe. There are no pointers to local variables, no references and no null.

## Numbers

Squid has signed integers (`i8`, `i16`, `i32`, `i64`), unsigned integers (`u8`, `u16`, `u32`, `u64`), `f64` for
floating point, and `bool`. Lengths and indexes are always `i64`.

Number types never mix implicitly. A literal adapts to the type required by its context, defaulting to `i64` or `f64`
when nothing constrains it. Convert between numeric types explicitly with methods such as `.to_f64()`, `.to_i64()` and
`.to_u8()`. Checked conversions stop the program if the number does not fit in the target type, including `NaN` or
out-of-range floats. When bit truncation is intended, use `.wrap_u8()` or the matching width, and use `.wrapping_add`
or `.wrapping_mul` for modular arithmetic.

```squid
fn main() !io !alloc {
    let items = 7
    let boxes = 2
    let exact = items.to_f64() / boxes.to_f64()
    let low_byte = 260.wrap_u8()
    print("${items / boxes} full, ${exact.to_fixed(1)} exact, byte ${low_byte}")
}
```

```output
3 full, 3.5 exact, byte 4
```

Integer division truncates toward zero, so `7 / 2` is `3`. Arithmetic checks for overflow on `+`, `-`, `*`, unary `-`
on the smallest signed value, and dividing that value by `-1`. Division or remainder by zero, and shifting by a count
at least as large as the type's width, stop the program as well. `<<` on a signed number multiplies, so its result has to
fit too; on `u8` to `u64` it moves bits, and those that leave are gone.

```squid
// trap
fn main() !io {
    let limit: u8 = 250
    let step: u8 = 10
    print(limit + step)
}
```

```output
main.sq:5:11: trap: integer overflow
  in main
```

Where an overflow is something that your program has to answer for, such as a calculator, ask first: `checked_add`, `checked_sub`,
`checked_mul` and `checked_div` of an `i64` give `.none` where the operator would stop the program.

```squid
fn main() !io {
    let most = 9223372036854775807
    print(most.checked_add(1) ?? 0)
    print(most.checked_sub(1) ?? 0)
    print(7.checked_div(0).is_none())
}
```

```output
0
9223372036854775806
true
```

## Text

A `str` is always valid UTF-8 and cannot be modified in place. Methods that measure or locate positions, such as
`s.len()`, `s.byte(i)`, `s.find(part)` and slicing `s[a..b]`, count bytes rather than characters. Either end of a slice
can be left out: `s[..3]` starts at 0 and `s[3..]` runs to the end. Slicing inside a multi-byte character stops the
program; `s.is_boundary(i)` checks whether an index falls between characters.

There is no character type. `s.count_chars()` counts Unicode scalar values, `s.chars()` returns a list of
single-character strings, and `'Z'` is the integer literal `90`, matching `s.byte(0)`.

`"${expr}"` formats any value into a string; escape a literal brace sequence as `\${`. Multiline strings start and end
with `"""`, and the indentation of the closing `"""` is removed from every line. `+` joins two strings, and `s += part`
appends in place when nothing else shares the buffer.

```squid
fn main() !io !alloc {
    let city = "Zürich"
    print("${city.len()} bytes, ${city.count_chars()} chars")
    print("${city[..3]} | ${city[3..]}")
    print(city.chars().join(" "))
    print(city.byte(0) == 'Z')
}
```

```output
7 bytes, 6 chars
Zü | rich
Z ü r i c h
true
```

## Lists and maps

`Vec(T)` is a growable list written with square brackets: `["a", "b"]`. An empty list has no elements to infer from, so
give the variable a type (`let xs: Vec(i64) = []`). `xs[i]` stops the program when `i` is out of range; `xs.get(i)`
returns an `Option`. A list slice `xs[a..b]` copies that subrange into a new `Vec`.

`HashMap(K, V)` starts with `HashMap.new()`. A key type can be any value that contains no `f64`, map or function.
`m[k] = v` inserts or replaces, `m.get(k)` returns an `Option`, and `m[k]` or `m[k] += 1` traps if `k` is missing. A
map keeps keys in insertion order until `m.remove(k)` removes one, moving the last key into that slot.

Often the key may or may not be there yet: a word is counted for the first time, a list gets its first element.
`m.entry(k, start)` is `m[k]` for that case. A missing key is put into the map with `start`, and then the entry is
changed like any other place. The key is looked for once.

```squid
fn main() !io !alloc {
    let log = "WARN ERROR WARN INFO ERROR WARN"
    let counts: HashMap(str, i64) = HashMap.new()
    let lines: HashMap(str, Vec(i64)) = HashMap.new()
    for i, word in log.words() {
        counts.entry(word, 0) += 1
        lines.entry(word, []).push(i + 1)
    }
    for level, n in counts {
        print("${level}: ${n} ${lines[level]}")
    }
}
```

```output
WARN: 3 [1, 3, 6]
ERROR: 2 [2, 5]
INFO: 1 [4]
```

`start` is worked out whether the key is there or not. `0`, `[]` and a struct of numbers cost nothing. A list with
something in it or text that is put together is made and thrown away each time the key is there; where that is nearly
always, use `m.entry_with(k, || [first])`, which calls the closure only when the key is missing (or ask first:
`if !m.contains(k) { m[k] = [first] }`).

Read as a value, `m.entry(k, start)` and `m.entry_with(k, || start)` give a copy of what is there and still make the
entry, so the map must be one that you may change. To look without changing the map, write `m.get(k) ?? start`.

## Copies and why there are no references

Assigning a collection with `=` produces an independent value. Mutating the new variable never changes the original:

```squid
fn main() !io !alloc {
    let planned = ["gate", "taxi", "takeoff"]
    let actual = planned
    actual.push("holding")
    print("planned: ${planned.join(", ")}")
    print("actual:  ${actual.join(", ")}")
}
```

```output
planned: gate, taxi, takeoff
actual:  gate, taxi, takeoff, holding
```

Copying does not duplicate elements immediately. Strings, lists and maps keep a reference count on their heap buffer, so
`let actual = planned` increments that count and shares the memory. When `actual.push("holding")` runs while the count
is greater than one, the runtime allocates a fresh buffer, copies the elements, and writes into the new copy. If only
one variable holds the buffer, the write happens in place. Because any mutation of a list or map may need to copy,
`push`, `xs[i] = x` and `m[k] = v` carry `!alloc`.

`let row = grid[i]` or `let style = page.styles[n]` makes no copy at all, not even of a large struct, if nothing changes the name or the variable
it was taken from as long as the name is still read. So `let old = grid[i][j]` before `grid[i][j] = new` costs nothing, and the list changes in place.
Any change of that variable counts, also of another field: in a method, `self.count += 1` between `let row = self.rows[i]` and the last use of `row` makes
the copy. A name that is read in a `defer` of the same block always gets its copy. And if the type keeps something open, like a file, the name counts as read until its block ends.

Squid leaves references out of the type system so that no value can hold a pointer into another variable. Without
references, code cannot produce dangling pointers, aliasing writes or data races, and functions need no lifetime
annotations or garbage collector to keep memory safe.

## Constants, blocks and if

Every `let` binding can be reassigned later; there is no separate keyword for mutable local variables. Declaring a
second `let` with the same name in the same block is an error, and every local variable and non-`unit` expression must
be used. Prefix an intentionally unused name with `_`, or discard a return value with `let _ = ...`.

There are no global variables. Top-level values are `const` declarations. A `const` can be any value whose initialiser
uses at most `!alloc` and no other effects, and its type may be written or inferred.

Blocks `{ ... }` and `if` expressions evaluate to their last line:

```squid
const FREEZING = 0.0
const BOILING: f64 = 100.0

fn state(temp: f64) -> str {
    if temp <= FREEZING {
        "ice"
    } else if temp >= BOILING {
        "steam"
    } else {
        "water"
    }
}

fn main() !io !alloc {
    for temp in [-4.0, 21.5, 102.0] {
        let line = {
            let kind = state(temp)
            "${temp.to_fixed(1)} C: ${kind}"
        }
        print(line)
    }
}
```

```output
-4.0 C: ice
21.5 C: water
102.0 C: steam
```

## Loops

Squid provides `while`, `while let`, and `for` loops, along with `break` and `continue`. `for` iterates over elements
of a list (`for x in xs` or `for i, x in xs`), pairs in a map (`for k, v in m`), or a half-open integer range
(`for i in 0..n`, which stops before `n`).

Loop variables are read-only. Because values act as copies, a `for` loop iterates over the list as it stood when the
loop started. Pushing to the list inside the loop changes the variable for later code without altering the current
pass:

```squid
fn main() !io !alloc {
    let queue = ["mail", "resize"]
    for i, job in queue {
        if job == "resize" { queue.push("notify") }
        print("pass ${i}: ${job}")
    }
    let done: Vec(str) = []
    while let .some(job) = queue.pop() {
        done.push(job)
    }
    for slot in 0..done.len() {
        print("slot ${slot}: ${done[slot]}")
    }
}
```

```output
pass 0: mail
pass 1: resize
slot 0: notify
slot 1: resize
slot 2: mail
```

See [types](03-types.md).
