# Proofs

Status: design, 30 December 2026. Not built yet.

`squidc prove` shows, before a program runs, that its contracts hold and that nothing in it traps.

```squid
fn middle(xs: Vec(i64), low: i64, high: i64) -> i64
    requires 0 <= low && low < high && high <= xs.len()
    ensures low <= result && result < high
{ low + (high - low) / 2 }
```

```
$ squidc prove search.sq
middle     proved: 1 contract, 3 traps
find       proved: 2 traps
           left to check: search.sq:21  `n + 1` may overflow
             known here: 0 <= n
```

## Rules

1. **No second language.** What is proved is what `requires`, `ensures` and `invariant` say, in ordinary Squid.
2. **Proved, or checked while running.** A contract or a trap that nobody can prove stays a check in the
   program. So everything a proof takes for granted (a callee's `ensures`, a caller's `requires`) is true
   whether it was proved or not, and one can start with one function.
3. **The search is not trusted.** It hands over a certificate, and a small kernel goes through it step by
   step. "Proved" means that the kernel agreed.
4. **It says what it does not cover.** Proofs are about what happens if a function comes to its end: not that
   it ends, not that memory or stack suffice, not what C code does.

## Why it is easy here

- Values, not references: nobody else can change what a function holds. There is no aliasing to reason about.
- Effects in signatures: a function without effects other than `!alloc` gives the same result for the same
  arguments. A contract can call it, and a proof can treat it as a function in the sense of mathematics.
- Integers that trap: `a + b` is the sum, or the program stops. No wrapping in the formulas.

## New in the language

- `invariant COND` after the head of a `while` or `for` loop, several if need be. Checked like the other contracts:
  before each round and at the end.
- `proved` after the contracts of a function: it does not compile unless everything in it is proved. That is what
  a reviewer looks for.
- `xs.all(|x| ...)` and `xs.any(|x| ...)` in contracts are what other systems call quantifiers.

## Inside

`self/src/logic.sq`: terms, each stored once and numbered; formulas; the kernel. A certificate refutes
"facts and not goal". Its steps:

| Step | Kernel checks |
|---|---|
| `split(f, a, b)` | `a` refutes with `f` added, `b` with its opposite |
| `sum([(fact, factor)])` | the inequalities, times factors that are not negative, add up to `0 >= 1` |
| `round(fact, d)` | all coefficients divide by `d`; the bound is rounded, as all are integers |
| `same(f, xs, ys)` | the arguments are equal, so the results are |
| `rule(n, terms)` | an instance of one of about 40 rules on lengths, elements, fields, variants, division |
| `open(call)` | a pure function's result is its body with the arguments put in |

Numbers in it are 128 bits wide, and too large ones end the attempt.

`self/src/prove.sq`: goes through the checked tree (`tir.sq`) and carries a term for each variable and a list of
facts for the way there. Where ways meet, variables that differ become new unknowns with what both ways know.
A loop: forget what its body changes, take the invariants, go through once, show the invariants again. Before
that it guesses: `v >= start`, `v <= limit`, `xs.len()` as before, and keeps the guesses that survive.
`for i in a..b` and `for i, x in xs` bring their bounds along.

`self/src/solve.sq`: looks for certificates: equalities (congruence), linear arithmetic (simplex with cuts),
cases. It has a budget in steps, not in seconds, so that the answer is the same everywhere.

## How we know that it tells the truth

- The two fuzzers write programs. Each check that is proved stays in the program all the same, and must never fire.
- A list of false statements that look true, each with the wrong step that would "prove" it.
- The compiler proves parts of itself.
