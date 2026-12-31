# Arrays of fixed size

`[T; N]`, on the branch `arrays`. What it is for the one who writes programs stands in `docs/book/03-types.md`; how the
generated code treats it in `docs/internals.md`. Here is why it is so, what the reviews said, and what was measured.

## The design

- **Bytes in the value.** In C it is `struct { T a[N]; }`: no header, no count, no pointer. With N = 0 it is one byte
  that nobody reads. Types are interned by element and length.
- **The length is a number or the name of a constant**, 0 to 65,536. Not `SIZE * 2` in place; a `const` for it works.
  The length is needed before anything is checked, so `constants.zig` / `constants.sq` work out constants made of whole
  numbers by themselves (`known`), with the types and the overflow of the running program. What would stop the program,
  or needs more than an `i64` on the way, has no value, and then the message says so. `tests/lengths.py` holds this
  against a model and against functions with the same expressions.
- **A known constant is written as a number** in the C now. That was free once the value was there.
- **A value with an array in it has 65,536 bytes at most.** What an enum holds is measured, its tag comes on top, so
  `Option([u8; 65536])` works. Only types with an array in them are looked at; nothing that compiled before is refused.
- **`[a, b]` is an array only where the type is known.** So no program changes its meaning. `[x; N]` always is one.
- **Reading in place.** A value with an array in it is looked at where it is (`Fun.pointer`), and above 64 bytes it goes
  to a function as `const T *`. One helper decides that for the definition, the prototype, thunks, closures, `show` and
  every caller (`Gen.byPointer`). If something later in the expression, or the call itself, changes the variable, the
  value is copied first, as for every other value.
- **Order.** `a[i] = v`: index, value, check, write. As for lists.
- **Equality** compares bytes only for whole numbers. Structs have gaps, and floats have two zeros.
- **Patterns.** The number of elements is checked by the compiler. Whether everything is covered is worked out only for
  the positions that some pattern names, so `[.., 0]` on 65,536 elements costs nothing.
- **`squidc prove`** knows `a.len()` is N, also for a parameter, after a write and after a `mut` call.
- `squidc fix` does nothing about arrays. It would have to know that a `Vec` never grows.

## What the review of the design changed

Codex read the design before the code. Taken:

- the exact arithmetic of the evaluator (mine passed no type into the right side of a shift, and refused valid zeros),
- one place that decides about `const T *`, and the two callers I had missed: `show` and the special case of `fold`,
- the pointer is taken where the value is read, not where it is used, so that `f(rows[i], change(mut i))` is right,
- one byte for N = 0, a bound for the payload of an enum, `memcmp` only for whole numbers,
- `PAT_ARITY` also in `match`, coverage by position, `sq_finite` through arrays, zero before a counted array is filled,
- `f<[i64; 2]>(a)` in the parser, equal lengths in `infer`, a test of the evaluator against a model, a test of recursion.

Not taken: warnings about large frames, and any promise about the stack beyond 64 KiB for a value. A stack that is full
stops the program with a message, in C, in our own machine code and on WebAssembly (tested with 64 KiB in each frame).
No array moves to the heap by itself.

## What the review of the code found

Three times the service that Codex runs on stopped a request as a possible security matter: for the design, for the code,
and for the repairs, after it had read for a while. Its message asks to put the question in other words. That was done,
in smaller parts, about programs that print the wrong thing, and all of them were answered: the design, the code in three
parts, and the repairs in two.

**Older than arrays, and fixed here:**

1. **`f(mut a, a?)` read freed memory**, with a plain `Option(Vec(i64))`. The value of `a?` lies in `a`, and nobody knew:
   `root` stopped at the `?`. The call set `a` to `.none`, and its other argument was gone. `tests/run/borrowed_try.sq`;
   the sanitizer reports `heap-use-after-free` with the compiler from before this branch. **0.2.0 has this.**
2. **`Vec._reorder(mut xs, order)` could be called from a program.** Functions that the library keeps to itself were only
   closed as methods, not by their full name, and this one believes its indexes. `tests/errors/hidden.sq`.
3. **Generic code called the wrong method** when a type had one of the same name as the trait: with
   `impl Cost for str { fn len(self) ... }`, `x.len()` in `fn f<T: Cost>(x: T)` was the length of the text. Now it is the
   trait's. `tests/run/trait_names.sq`. This changes what such a program prints.
4. In `put(mut a[i], b[i])` and `a[i] += b[i]` with texts the program stopped at `a[i]` when both indexes were wrong. It
   is `b[i]` now. `tests/run/trap_order4.sq` to `6`.
5. An element that is nothing was not looked for: `xs[5]` on an empty `Vec(unit)`, as a statement, went on.
   `tests/run/trap_unit.sq`.

**Mistakes of this branch, fixed:**

6. `let [a, .., b] = [1; 2]` was refused: a `..` that stands for nothing lost the elements after it.
7. Types that are too wide only for what a generic function is called with were not refused: `[Option(T); 5000]` with
   `T = i64`, `Vec([T; 9000])` in a struct.
8. `a[1 + 2]` and `a[-N]` were left to the running program.
9. An empty struct was counted with no bytes, and has one.
10. `0 << 63` was no length, `[0; 9223372036854775808]` was reported with another number, and two hints led nowhere
   (`.filled`, `.append`).
11. Weak tests: `flow.py` never got to a write into an array in its first 200 programs, the test of floats in `prove.py`
    could not fail, the property tests at the end of the random programs never ran, and nobody checked that what has no
    value as a constant really stops the program.
12. The first repair of point 3 remembered the trait by the place in the source, and a default of a generic struct
    (`f: fn(T) -> i64 = |a| a.len()`) could be looked at by somebody else before, or for other bounds after. Now each
    struct's defaults are checked by themselves before anybody uses them. `tests/run/trait_defaults.sq`.

**Not taken:**

- `if c { [1, 2] } else { [1; 2] }` is refused, and the other way round it works. The first branch decides, as with
  numbers. Say the type.
- `struct Stop { children: [Stop; 0] }` is endless. Rust says the same.
- The tag of an enum does not count (see above; the book says it now).
- `struct Box<T> { f: fn([T; 9000]) -> i64 }` may be named with `T = i64`. The function that would go in there is refused.
- What happens if the library has no `Vec._from_array`: the library is part of the compiler.

## What was found on the way

- Chains of constants are worked out without recursion now; 20,000 of them were too many for the stack of `squidc-self`.
- Two mistakes put into the generator on purpose were not noticed by the random programs at first. One of them is why
  `tests/run/arrays_late.sq` and `x_late` in `fuzz.py` exist. The other one, the order of two traps, only the written
  tests see: the model does not know which of two traps comes first.

## Speed

Three programs of our own, each in Squid and in Rust with the same algorithm, none of them from `evals/`. `squidc build`
against `rustc -O -C overflow-checks=on -C codegen-units=1`, five rounds, alternating, user time, on an M-series Mac that
had other work to do as well (a load of about 5). Best round of each, and the median of the five ratios; two runs.

| | Squid | Rust | best / best | median |
|---|---:|---:|---:|---:|
| `bits`: a trie, two links in the node, `[i64; 2]` | 0.220 / 0.202 s | 0.212 / 0.194 s | 1.04 / 1.04 | 1.07 / 1.04 |
| `nibbles`: a trie, 16 links, `[i64; 16]` | 0.271 / 0.209 s | 0.249 / 0.193 s | 1.09 / 1.08 | 1.07 / 1.09 |
| `turns`: products of 4×4 matrices by value | 0.212 / 0.210 s | 0.212 / 0.210 s | 1.00 / 1.00 | 1.00 / 1.00 |
| `bits` with a `Vec` for the two links | 0.861 / 0.613 s | | | |

The goal was 1.10. In `nibbles` the loop over the array is the same as Rust's, instruction for instruction; what is left
is in filling a `Vec(u8)`. With a `Vec` for the links the same trie takes three to four times as long. An earlier run
under a load of 40 gave the same ratios (1.00, 1.11, 1.02) and times three times as long.

`evals/heldout2/prefixes.sq` was not touched and not measured again. It has its links in a `Vec`, so nothing changes for
it until somebody writes it with an array, and then it is no blind trial any more.

The compiler itself takes as long as before (`check` of `self`: 0.05 s, five times each). The C of the 45 programs in
`evals/` differs from before; in the one that was looked at (`sort`) only in the library itself and its line numbers.

## Tests

- `tests/all.py`: 26 of 26 with `squidc`, 26 of 26 with `squidc-self`. `tests/self.py compare`: 295 of 295 programs the
  same, with the C for WebAssembly, for browsers and of the tests.
- `tests/native.py 150 9000`: all of it by way of our own machine code, without falling back.
- `tests/native_read.py`: nothing refused.
- `tests/kept.py` from `v1` (what 0.2.0 compiled still compiles), with both compilers of this branch: 156 programs, 1402
  signatures, 0 exceptions. It has no program that points 2 or 3 above would change.
- Random programs beyond the default ones: some 1,500 in all, with both compilers and both ways, none wrong at the end.
- Each new test was seen to fail: with the compiler from before, or with a mistake put in on purpose.

## Sentences for other files

- `CHANGELOG.md`, next: **Arrays of fixed size.** `[i64; 4]` is a type: four numbers that lie in the value itself, in a
  struct for instance, with no memory of their own. `[0; 4]` makes one. A trie with two links in each node is as fast as
  the same in Rust within 5%, and three times as fast as with a `Vec` for the links.
- `CHANGELOG.md`, next, fixed: `f(mut a, a?)` could read memory that the call had already given back. Generic code calls
  the method of the trait also where the type has one of the same name. Functions of the library that start with `_` can
  no longer be called by their full name.
- `ROADMAP.md`: point 2, arrays of fixed size, is done. The line about "one of twelve: 2.7" stays until the blind trial
  is measured again; nobody has changed `prefixes`, and it uses no array.
- `site/`: no sentence. Its pages are made from `docs/`, so what `site/tests` keeps of them has to be made again.
