# Squid Generics

Phase 10 keeps function-level generics from Phase 9 and enum generics from
Phase 8, and adds generic stdlib collection builtins. Generics are
declaration-site only; there is no call-site turbofish syntax.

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

Generic builtins use the same inference model. For example,
`vec_new(c_allocator())` needs return-context inference:

```squid
let v: Vec(i64) = vec_new(c_allocator())
```

`vec_push(v, 1)` infers `T` from the `Vec(T)` handle argument, and
`hashmap_insert(m, k, v)` infers both `K` and `V` from the handle.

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

Generic builtin call sites are also recorded by the checker. The interpreter
and LLVM backend use those records to recover substituted collection element,
key, and value types at runtime/codegen lowering sites.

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

There are no trait or interface bounds in Phase 10. A generic function body may
use operations that are valid for the type-parameter template, but some
operations have a later concrete check.

Equality has two checks. The typechecker rejects known collection-containing
types immediately with `TYP_EQ_UNSUPPORTED_COLLECTION`. For remaining generic
cases, LLVM lowering checks the concrete instantiation. If that concrete type
has no supported equality lowering, codegen emits
`CGN_EQ_UNSUPPORTED_AT_INSTANTIATION`.

`HashMap(K, V)` also has a concrete key bound in Phase 10: `K` must be `i64` or
`str`. If `K` is a type parameter, the checker defers the key validation until a
function, enum, or builtin instantiation materializes a concrete key.
Unsupported keys emit `TYP_HASHMAP_UNSUPPORTED_KEY`.

Phase 10 does not add effect polymorphism, higher-kinded types, first-class
functions, traits, imports, or call-site turbofish syntax.
