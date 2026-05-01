# Squid Stdlib

This document is the Phase 8 source of truth for compiler-known stdlib
builtins. The stdlib is not source-imported in v0; these names are registered in
`src/builtins.zig`.

## Builtins

| Builtin | Effects | Notes |
|---|---|---|
| `c_allocator() -> allocator` | none | returns the single v0 C/libc allocator handle |
| `str_len(s: str) -> i64` | none | byte length |
| `str_at(s: str, i: i64) -> i64` | none | byte at `i`; traps on out-of-bounds |
| `int_to_str(a: allocator, n: i64) -> str` | `!alloc` | allocates decimal bytes |
| `str_concat(a: allocator, x: str, y: str) -> str` | `!alloc` | allocates `x ++ y` |
| `str_slice(a: allocator, s: str, start: i64, end: i64) -> str` | `!alloc` | allocates half-open byte slice `[start, end)`; traps on out-of-bounds |
| `str_free(a: allocator, s: str) -> unit` | `!alloc` | frees allocator-owned strings |
| `read_file(a: allocator, path: str) -> Result(str, FsError)` | `!fs !alloc` | reads entire file into allocator-owned bytes on `Result.ok`; filesystem errors return `Result.err(FsError.*)` |
| `print(s: str) -> unit` | `!io` | writes bytes and newline |
| `now() -> i64` | `!time` | monotonic nanoseconds |
| `get(url: str) -> str` | `!net` | still unsupported at runtime/codegen as of Phase 8 |

`allocator` is a primitive type, spelled lowercase like `i64`, `bool`, `str`,
and `unit`. `c_allocator` is a zero-argument function call, not a bare value.

## Ownership

`str` carries only `{ptr, len}`. It has no provenance bit and no ownership tag.

`str_free(a, s)` is valid only when `s` was returned by one of these builtins
using the same allocator `a`:

- `int_to_str`
- `str_concat`
- `str_slice`
- `read_file` when it returns `Result.ok(s)`

Freeing a string literal, freeing with the wrong allocator, or double-freeing is
undefined behavior in v0. The type system does not enforce this precondition.

Prefer registering the free immediately after the allocation:

```squid
fn main() !alloc -> i64 {
    let a = c_allocator()
    let s = int_to_str(a, 123)
    defer str_free(a, s)
    return str_len(s)
}
```

The same pattern applies to `str_concat`, `str_slice`, and `read_file` success
results:

```squid
fn main() !fs !alloc -> i64 {
    let a = c_allocator()
    return match read_file(a, "data.txt") {
        Result.ok(s) => {
            defer str_free(a, s)
            str_len(s)
        },
        Result.err(_) => 0,
    }
}
```

## Runtime Errors

Stdlib traps are fail-fast runtime errors. Interpreter and compiled code render
the same fixed messages:

```text
runtime error: str_at oob: index <i> len <n>
runtime error: str_slice oob: start <s> end <e> len <n>
runtime error: alloc_failed
```

All messages include a trailing newline and exit with status `1` in compiled
code. `read_file` no longer traps on filesystem errors; it returns
`Result.err(FsError.<variant>)`. Allocator OOM during `read_file` still traps as
`alloc_failed`, matching the other allocator-returning builtins.

## File Errors

`FsError` is a synthetic stdlib enum with these variants, in variant-index
order: `not_found`, `permission_denied`, `is_directory`, `not_directory`,
`name_too_long`, `out_of_memory`, `io`, `too_many_open_files`,
`too_many_open_files_system`, `symlink_loop`, `no_space`, `busy`,
`file_too_large`, `no_device`, `already_exists`, `other`.

`Result` and `FsError` are reserved stdlib type names. User declarations with
those names produce `TYP_DECL_REDECLARED` with `reserved_by_stdlib=true`.

## Byte Strings

String operations are byte-oriented, not Unicode-scalar or grapheme-aware.
Squid also has no character-literal syntax in v0. Programs that scan strings
compare `str_at` results to integer byte values, for example `32` for space,
`10` for newline, and `48..57` for ASCII digits.
