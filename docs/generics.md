# Squid Generics

Phase 9 adds function-level generics and keeps enum generics from Phase 8.
Generics are declaration-site only; there is no call-site turbofish syntax.

## Syntax

Generic functions put type parameters after the function name and before value
parameters:

```squid
fn id<T>(x: T) -> T {
    return x
}

fn unwrap_or<T, E>(r: Result(T, E), default: T) -> T {
    return match r {
        Result.ok(x) => x,
        Result.err(_) => default,
    }
}
```

Calls use the ordinary function-call syntax:

```squid
let n = id(42)
let s = id("hi")
```

The parser accepts a trailing comma in type-parameter lists, so
`fn f<T,>() -> i64` is valid. Empty `<>` is rejected.

## Inference

Function type arguments are inferred from three places:

- Expected return type context, such as `let x: Option(i64) = none()`.
- Value arguments, such as `id(42)`.
- Mixed argument and return context, such as `let r: Result(i64, FsError) = ok_as(9)`.

The checker first seeds any known slots from the expected return type. It then
checks arguments whose templates are fully known with their substituted expected
types. Arguments that still mention unknown type parameters are checked without
an expected hint, then their actual types are used to fill more slots. Deferred
arguments are checked again after all slots are known.

If any function type parameter is still unknown after arguments and return
context are processed, checking emits `TYP_CANNOT_INFER_FN_TYPE_ARGS`.

## Monomorphization

The interpreter executes generic function bodies directly. Runtime `Value`s are
already concrete after typecheck, so it does not need special generic dispatch.

The LLVM backend monomorphizes lazily. Each concrete instantiation is cached by:

```text
(fn_decl_index, type_args)
```

Generic functions are skipped during module-level lowering and emitted only when
a reachable call site demands them. Nested generic calls are lowered under an
active substitution context so a caller's `T` can become the callee's concrete
type argument.

Codegen tracks the in-flight instantiation chain. If the chain exceeds 64
entries, it reports `CGN_INFINITE_INSTANTIATION`. The interpreter instead uses
its normal runtime recursion-depth guard.

## Mangling

LLVM function symbols use length-prefix mangling:

```text
sq_<L>_<base>[_<L>_<arg>]*
```

Examples:

```text
fn id<T>(x: T) -> T, instantiated at i64  => sq_2_id_3_i64
fn unwrap_or_i64() -> i64                 => sq_13_unwrap_or_i64
fn unwrap_or<T>(x: T) -> T at i64         => sq_9_unwrap_or_3_i64
```

The length prefixes prevent delimiter collisions between source names and
monomorphized type-argument suffixes. `fn main() -> i64` is the ABI exception
and remains `sq_main` so `runtime/squid_runtime.c` can call it directly.
Generic `main<T>` is rejected by typecheck.

## Operations

There are no trait or interface bounds in Phase 9. A generic function body may
use operations that are valid for the type-parameter template, but some
operations have a backend-specific concrete check.

Equality is the important Phase 9 case. The typechecker accepts `x == y` when
both sides have the same type parameter. LLVM lowering then checks the concrete
instantiation. If that concrete type has no supported equality lowering, codegen
emits `CGN_EQ_UNSUPPORTED_AT_INSTANTIATION`.

Phase 9 does not add effect polymorphism, higher-kinded types, first-class
functions, traits, collections, imports, or call-site turbofish syntax.
