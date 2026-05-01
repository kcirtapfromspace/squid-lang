# Squid Defer

`defer` registers one expression to run when the current lexical block exits.
It is the v0 cleanup primitive for allocator-owned values.

```squid
fn main() !alloc -> i64 {
    let a = c_allocator()
    let s = str_concat(a, "hello, ", "world")
    defer str_free(a, s)
    return str_len(s)
}
```

## Syntax

```squid
defer <expr>
```

The deferred expression is expression-statement shaped: its value is discarded.
There is no block form, no `errdefer`, and no special type restriction. Pure
expressions such as `defer 42` are accepted and are silent no-ops.

`defer return x` is intentionally not a special parser case. It produces the
same recovery shape as any statement keyword in an expression slot:
`PRS_EXPECTED_EXPRESSION` and `PRS_EXPECTED_STATEMENT_TERMINATOR` at the
`return` token.

## Ordering

Defers fire in LIFO order. The last defer registered in a scope runs first.

On normal block fall-through, only that block's local defers fire before control
continues after the block. A `while` body is a fresh block on every iteration, so
defers inside the loop body fire at the end of each iteration.

On `return expr`, Squid evaluates `expr` first, runs any `ensures` clauses, then
fires active defers in reverse registration order before returning control to the
caller.

## Contracts

Phase 7 locks the v0 contract-snapshot rule: `ensures` clauses run before
function-body defers. If a `requires` or `ensures` clause fails with
`contract_violation`, pending defers do not run.

This rule keeps contracts as the executable check of the return value that the
caller observes. It is not a general heap-state invariant model; future
reference or collection semantics may need richer snapshot machinery.

## Traps

All runtime traps skip pending defers. This includes `contract_violation`,
integer overflow, string out-of-bounds traps, allocation failure, and filesystem
failure. In compiled code these helpers exit immediately; in the interpreter the
runtime error propagates without firing cleanup expressions.

## Evaluation Time

Squid uses Zig-like evaluation-time semantics, not Go-like argument snapshots.
The AST expression is re-evaluated when the defer fires, against the bindings
that were in lexical scope at the *defer registration site* — inner-scope `let`
shadows that are still alive at firing time (because an early `return` skipped
their normal scope-pop) do not leak through.

```squid
fn main() !io -> i64 {
    let s = "first"
    defer print(s)
    s = "second"
    return 0
}
```

This prints `second`, then the `main` result.

Shadowing example: an outer `defer print(s)` plus an inner `let s = "inner"`
inside an early-returning block prints `outer`, not `inner`. The defer captures
the binding stack as of the defer keyword; firing-time lookup is bounded to
that stack.

```squid
fn main() !io -> i64 {
    let s = "outer"
    defer print(s)
    if true {
        let s = "inner"
        return 0
    }
    return 0
}
```

## Effects

Effects from a deferred expression count exactly as if the expression appeared
inline at the block exit point. For example, `defer str_free(a, s)` requires the
enclosing function to declare `!alloc`, and `defer print(s)` requires `!io`.
