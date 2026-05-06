# Squid FFI

Phase 24 adds a narrow C FFI surface for calling existing C symbols from Squid.
The boundary is explicit in signatures and always carries the `!ffi` effect.

## Syntax

Extern declarations are top-level declarations with no body:

```squid
extern fn cos(x: f64) -> f64 !ffi from "m"
extern fn malloc(n: u64) -> ptr !ffi from "c"
```

The `from` string is required and must be non-empty. It names the C library used
for link sidecar emission. `"c"` means libc and is suppressed because the C
driver links it by default on supported hosts.

Normal Squid functions keep their existing effect position:

```squid
fn main() !ffi -> i64 {
    if cos(0.0) == 1.0 { return 42 }
    return 0
}
```

Calling an extern function charges the caller for `!ffi`. Omitting `!ffi` from
the extern declaration or from a caller that invokes it reports
`EFF_MISSING_EFFECT`.

## Marshalability

Only scalar and byte-slice values cross the boundary in Phase 24.

| Squid type | C ABI at parameter boundary | Return allowed |
|---|---|---|
| `i64` | `int64_t` | yes |
| `u64` | `uint64_t` | yes |
| `f64` | `double` | yes |
| `bool` | `uint8_t` / `int8_t`, zero is false | yes |
| `ptr` | `void*` / opaque pointer | yes |
| `str` | split into `(const char* ptr, int64_t len)` | parameter only |
| `unit` | not marshalable as a parameter | return only as `void` |

All other types, including `Vec(T)`, `HashMap(K, V)`, function values, tuples,
and enums, are rejected on extern signatures with
`TYP_FFI_TYPE_NOT_MARSHALABLE`. Returning `str` is rejected; use an explicit
pointer/length protocol when importing C APIs that allocate strings.

## Pointers

`ptr` is an opaque primitive type. It can be used in ordinary Squid functions,
generic instantiations, enum payloads, and extern signatures, but direct
`==`/`!=` on pointers or pointer-bearing enum payload trees is rejected. Use the
pure pointer builtins instead:

```squid
let p = null_ptr()
if ptr_is_null(p) { return 0 }
if ptr_eq(p, null_ptr()) { return 1 }
```

`HashMap(ptr, V)` is rejected through the existing unsupported-key diagnostic.

## Codegen And Linking

`squidc compile` emits LLVM external declarations with the exact C symbol name;
there is no `sq_` mangling for externs. `squidc emit-c` emits matching C
prototypes in the generated prelude.

Both backends flatten `str` parameters to pointer/length pairs, convert Squid
`bool` to an 8-bit C boolean at the boundary, convert C boolean returns back to
Squid `bool`, and lower `ptr` as an opaque pointer.

After successful `compile` or `emit-c`, the compiler writes a sidecar next to
the output:

```text
<output>.link.txt
```

The sidecar contains one linker argument per reachable extern library, sorted
and deduplicated:

```text
-lm
```

`from "c"` is suppressed. Test and local harnesses link by appending the sidecar
contents to `clang`:

```sh
clang out.c runtime/squid_runtime.c tests/ffi_helpers.c -Iruntime $(cat out.c.link.txt)
```

## Interpreter

The interpreter evaluates extern call arguments first and then traps with
`ffi_not_supported_in_interpreter`. The pure pointer builtins are implemented in
the interpreter using an opaque integer backing value where `0` is null.

## Example

```squid
extern fn squid_test_strlen(s: str) -> i64 !ffi from "c"

fn main() !ffi -> i64 {
    return squid_test_strlen("abcd")
}
```

The C symbol receives two arguments, `const char*` and `int64_t`, and returns
`4`.
