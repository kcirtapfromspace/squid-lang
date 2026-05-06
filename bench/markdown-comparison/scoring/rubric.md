# Markdown Port Rubric

This rubric is manual by design. R2.5 records a score for each port, but the
score is not a universal language ranking. It is a compact way to state how much
the implementation exposes important facts to a reader and to the compiler or
runtime.

Each axis is scored `0`, `1`, or `2`.

- `0`: absent or mostly hidden.
- `1`: partially visible, convention-based, or enforced only in some places.
- `2`: fully visible and enforced for the port's normal style.

Total score is `sum(A1..A7) / 14`. There is no cross-language aggregate beyond
the per-port total.

## A1: Type Visibility In Source

- `0`: Function inputs and return values are not visible in signatures.
- `1`: Some signatures expose types, but important helpers or public entrypoints
  rely on inference or comments.
- `2`: Function signatures consistently show argument and return types.

## A2: Static Enforcement Of A1

- `0`: Type claims are comments, docstrings, or runtime checks only.
- `1`: Some checks are static, but broad escape hatches or unchecked surfaces
  remain in the port's core converter.
- `2`: The toolchain enforces the visible types before execution.

## A3: Failure Visibility

- `0`: Failures are implicit, undocumented, or surface as ambient exceptions /
  process exits with no signature hint.
- `1`: Major failure modes are visible in comments, return codes, or local
  conventions, but not consistently in function boundaries.
- `2`: File, allocation, parse, or other expected failures are visible in
  signatures, declared exceptions, result types, or equivalent call-site syntax.

## A4: Allocation And Lifetime Visibility

- `0`: Allocation and lifetime behavior is hidden from the source reader.
- `1`: Allocation is sometimes visible through constructors, ownership comments,
  or obvious library calls, but lifetime responsibility is mixed.
- `2`: Allocation, ownership, and lifetime responsibilities are explicit at
  call sites or enforced by the language model.

## A5: I/O Visibility At Call Site

- `0`: I/O can happen behind ordinary-looking calls with no local signal.
- `1`: I/O is visible by naming convention or library type, but not enforced by
  signatures or effects.
- `2`: I/O is explicit at call sites through effects, monads, async markers,
  syscall boundaries, checked return types, or similarly strong syntax.

## A6: Mutability Visibility

- `0`: Mutability is generally implicit.
- `1`: Mutability is visible for local bindings or data structures, but not
  consistently at function boundaries.
- `2`: Mutability is consistently marked and enforced for bindings, parameters,
  references, or equivalent source constructs.

## A7: Low Documentation Burden

A7 uses the same polarity as the other axes: higher is better.

- `0`: Correct use needs multi-line docstrings, external docs, or substantial
  comments because signatures and syntax do not carry enough information.
- `1`: Correct use needs signatures plus short comments or naming conventions.
- `2`: The signature and local syntax are self-evident enough that no extra
  docstring is needed for normal use.

## Asm Appendix Rubric

Asm is appendix-only and does not use A1..A7. Score it separately with:

- B1: Calling convention documented.
- B2: Register usage commented.
- B3: Struct layout documented.
- B4: Error paths documented.
