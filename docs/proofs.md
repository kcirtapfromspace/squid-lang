# Proofs

`squidc prove` says, before a program runs, which of its checks can never fail: contracts, indexes, slices,
sums that might overflow, divisions, conversions, missing map keys, `panic`.

```squid
fn search(xs: Vec(i64), x: i64) -> Option(i64)
    ensures match result {
        .some(i) => 0 <= i && i < xs.len() && xs[i] == x
        .none => true
    }
    proved
{
    let low = 0
    let high = xs.len()
    while low < high {
        let middle = low + (high - low) / 2
        if xs[middle] == x { return .some(middle) }
        if xs[middle] < x { low = middle + 1 } else { high = middle }
    }
    .none
}
```

```
$ squidc prove examples/search.sq --filter search
examples/search.sq
  search                           proved, 9 checks
```

Start `high` one too far, at `xs.len() + 1`, and it says what is wrong and what it knew there:

```
  search                           1 of 10 checks open, but it says `proved`
      search.sq:13:12: the index may be out of range: `xs[middle]`
          known here: high <= xs.len() + 1, 0 <= high, low <= high, low < high
```

## The rules

1. **No second language.** What is proved is what `requires`, `ensures` and `invariant` say, in ordinary
   Squid, plus every check the language makes by itself.
2. **Proved, or checked while running.** Every check stays in the program, proved or not. So one can begin
   with one function and take for granted what others promise: if they break it, the program stops there.
3. **The search is not trusted.** It hands over a proof, and a small kernel goes through it step by step.
   "Proved" means that the kernel agreed.
4. **Nobody has to write anything.** Without contracts it still proves what it can: 27 of the 27 checks in the
   functions of [examples/markdown](../examples/markdown) that have none. Two functions there have contracts,
   because their callers need to know what they give; with those, all 42 are proved.

## Using it

- `squidc prove [PATH]` shows the functions with contracts in full and the rest as a sum. `--all` shows
  everything, `--filter NAME` some, `--json` one object per check for tools.
- `proved`, on a line of its own after the contracts, is a promise: if anything in that function is open,
  `squidc prove` ends with exit code 1. Put it into the checks that run before a merge. Building does not
  need it.
- A check stays open for one of two reasons. It can fail: then the program needs another `if`. Or it cannot,
  and the reason lies outside the function: then say so with `requires`, which moves the question to the
  callers, or let the function it comes from say what it gives with `ensures`.
- Loops: `squidc` guesses what stays true from round to round (`0 <= i`, `i <= xs.len()`, `low <= high`, two
  lists of equal length, a place between two characters) and keeps what it can show. What it does not guess is
  an `invariant`.

## What "proved" covers

If the function's `requires` holds and the checks before it passed, this check passes, for all inputs, all
lengths and all paths, each time it is reached.

It says nothing about whether the function ends, or whether memory and stack suffice. It is about one function
at a time: what a call gives is what its `ensures` says; small functions without one are looked into.

It knows nothing of floating point beyond the ranges of types, nothing of what is behind a `Mutex` or a socket, and
no "for all" and "there is": `ensures xs.contains(result)` is checked while running but not proved. A search
that runs out of steps leaves the check open. The steps are counted, not timed, so the answer is the same on every
machine.

## What it rests on

"Proved" is as good as these parts. Everything else, the search above all, may be wrong without harm.

| | |
|---|---|
| The kernel, `self/src/logic.sq`, 830 lines | Terms, nine kinds of steps, and the statements that always hold for lengths, elements, slices, division, bits, characters. No quantifiers, no floating point. A sum that does not fit into 64 bits ends the attempt. |
| The walk, `self/src/prove.sq`, 2,200 lines | Turns a function into facts and questions: what a variable is after an assignment, what both ways of an `if` have in common, what a loop may change. The largest part, and the one where mistakes happened. |
| 29 library functions described by hand | Those written in C: `Vec.push`, `insert`, `remove`, `truncate`, `str` slices, `find` and the like. |
| The compiler, the C compiler, the machine | They run what was proved. |
| Lengths up to 2^62-1 | No memory holds a longer list. |

A step of the kernel is one of these: a statement that always holds for a term; one side of an `and`; what is left of
an `or`; inequalities added up; `<=` and `>=` make `==`; `!=` means above or below; equal arguments give equal
results; a chain of equalities; and at the end two facts that contradict each other, or two cases that both do.

## How we look for mistakes in it

A wrong "proved" is the worst thing it can do, so there is a program that tries to make it happen.
`tests/prove_fuzz.py` writes random functions full of indexes, slices, loops, early exits, maps and contracts, asks
`squidc prove` about them, and runs each with 60 inputs. A check called proved must never stop a run.

- 7,500 programs, 696,000 checks called proved, 2.6 million runs. In three programs such a check stopped a run,
  and each time the prover was right and the compiler was not: where two parts of an expression could both stop
  the program, the second could run first. That is repaired in both compilers, and 6,000 programs since then
  found nothing.
- Would it notice? We planted 19 mistakes in the prover, one at a time, such as "an index may be the length" or
  "`break` changes nothing". 18 are caught within 100 programs. The one that is not, about `mut` arguments of
  functions that call themselves, had no test at all before we looked; now `tests/prove.py` catches it.
- `tests/prove.py`: 47 functions where everything must be proved, and 95 checks that must stay open, each with an
  input that makes it fail.
- Codex went through the walk and each rule of the kernel as a reviewer who trusts nothing, and found two ways
  to a wrong "proved" that the random programs had missed: a bound of a narrow type that held on one path only,
  and a function called through a value that gave different results for the same arguments. The argument for
  each rule is in the [log](duck-log.md).

None of this is a proof that the prover is right.
