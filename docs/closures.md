# Squid Closures

Phase 16 adds lambda expressions and first-class function types. This document is
the source of truth for the v0 surface.

## Syntax

Lambda parameters are always typed:

```squid
let inc: fn(i64) -> i64 = |x: i64| x + 1
let add: fn(i64, i64) -> i64 = |x: i64, y: i64| x + y
let forty_two: fn() -> i64 = || 42
```

A lambda body is either a single expression or a value-yielding block. The block
form reuses match-arm block syntax: statements first, then a final expression.

```squid
let f: fn(i64) -> i64 = |x: i64| {
    let y = x + 1
    y
}
```

Function types are written in type positions:

```squid
fn(i64) -> i64
fn(i64, str) -> bool !io
fn() -> unit !alloc
```

Effects are part of source-level function types. Two user-written function
types match only when their parameter types, return type, and effect set match
structurally.

Immediate invocation of a lambda is not in v0. Calls still use an identifier
callee, so `(|x: i64| x)(1)` is a parse error.

## Capture Semantics

Closures capture outer locals by value. Capturing a `Vec(T)` or `HashMap(K, V)`
copies the opaque handle; the backing storage remains user-managed.

Zero-capture lambdas do not allocate. They lower to a closure value with a
function pointer and a null environment pointer, and construction has no
`!alloc` effect.

Capturing lambdas allocate an environment and therefore construction is `!alloc`.
The enclosing function must have an allocator-typed parameter. If no allocator is
available, typecheck reports `TYP_LAMBDA_NEEDS_ALLOCATOR`.

Nested capturing lambdas use transitive allocator capture. If a lambda body
constructs an inner lambda that captures anything, the outer lambda captures the
outermost function's allocator implicitly so the inner environment can be
allocated later.

```squid
fn run(a: allocator) !alloc -> i64 {
    let outer = |x: i64| {
        |y: i64| x + y
    }
    let inner = outer(40)
    let out = inner(2)
    closure_free(a, inner)
    closure_free(a, outer)
    return out
}
```

Local fn-typed bindings shadow top-level functions and builtins at call sites.
If a local binding named `print` has a function type, `print(...)` calls the
closure while that binding is in scope.

## Effects

Lambda construction contributes only its construction effect: empty for
zero-capture lambdas, `!alloc` for capturing lambdas. A lambda body's effects are
part of the resulting `fn(...) -> ... !effects` type and are charged when the
closure is called.

Phase 17 makes the stdlib callback helpers effect-polymorphic internally. Their
callback parameters accept any callback effect set. At each helper call site,
the helper's effects are:

```text
helper declared effects union callback effects
```

| Helper | Callback |
|---|---|
| `option_map<T, U>(opt, f)` | `fn(T) -> U` |
| `vec_map<T, U>(a, v, f)` | `fn(T) -> U` |
| `vec_filter<T>(a, v, pred)` | `fn(T) -> bool` |
| `vec_fold<T, A>(v, init, f)` | `fn(A, T) -> A` |
| `vec_each<T>(v, f)` | `fn(T) -> unit` |

This is an internal stdlib marker, not user syntax. User functions still declare
concrete effect sets explicitly.

## ABI

Closure values are two words:

```c
typedef struct { void (*fn_ptr)(); void* env_ptr; } SquidClosure;
```

The `fn_ptr` field uses function-pointer storage, not `void*`. Call sites cast it
to a concrete function-pointer type before invoking it.

LLVM lowers each lambda to:

```text
static R sq_lambda_<id>(ptr env, <typed user params>)
```

C lowers each lambda to:

```c
static R sq_lambda_<id>(void* env_raw, <typed user params>) {
    SquidLambdaEnv_<id>* env = (SquidLambdaEnv_<id>*)env_raw;
    ...
}
```

Each capturing lambda gets a generated `SquidLambdaEnv_<id>` struct containing
the captured values. Zero-capture closures use `env_ptr = NULL`.

## Freeing

`closure_free<F: fn_typed>(a: allocator, c: F) -> unit !alloc` frees the heap
environment for capturing closures. It is a no-op for zero-capture closures.
Like `vec_free`, `hashmap_free`, and `str_free`, this is manual in v0. Missing
`closure_free` leaks silently; there is no runtime ownership tracker.
