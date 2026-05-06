# Squid Stdlib

This document is the v0 source of truth for compiler-known stdlib
builtins. The stdlib is not source-imported in v0; these names are registered in
`src/builtins.zig`.

Synthetic stdlib declarations are injected only when parsing the root file.
Imported files use `parseFile` and do not prepend their own copies. After graph
merge, the root synthetic declarations are visible from every file.

## Builtins

This table is machine-checked against `src/builtins.zig`.

<!-- BEGIN BUILTINS SNAPSHOT -->
| Name | Signature | Effects | Note |
|---|---|---|---|
| `c_allocator` | `c_allocator() -> allocator` | none | returns the single v0 C/libc allocator handle |
| `null_ptr` | `null_ptr() -> ptr` | none | returns the opaque null pointer |
| `ptr_eq` | `ptr_eq(ptr, ptr) -> bool` | none | compares opaque pointer identity |
| `ptr_is_null` | `ptr_is_null(ptr) -> bool` | none | true when the pointer is null |
| `int_to_str` | `int_to_str(allocator, i64) -> str` | !alloc | allocates decimal bytes for an i64 |
| `print` | `print(str) -> unit` | !io | writes bytes and a trailing newline to stdout |
| `read_file` | `read_file(allocator, str) -> Result(str, FsError)` | !alloc !fs | reads a file into allocator-owned bytes or returns FsError |
| `now` | `now() -> i64` | !time | returns monotonic nanoseconds |
| `str_at` | `str_at(str, i64) -> i64` | none | returns byte at index and traps on out-of-bounds |
| `str_concat` | `str_concat(allocator, str, str) -> str` | !alloc | allocates concatenated bytes |
| `str_free` | `str_free(allocator, str) -> unit` | !alloc | frees allocator-owned strings |
| `str_len` | `str_len(str) -> i64` | none | returns byte length |
| `str_slice` | `str_slice(allocator, str, i64, i64) -> str` | !alloc | allocates a half-open byte slice and traps on invalid bounds |
| `vec_new` | `vec_new<T>(allocator) -> Vec(T)` | !alloc | creates an empty vector handle |
| `vec_push` | `vec_push<T>(Vec(T), T) -> unit` | !alloc | appends to a vector handle |
| `vec_get` | `vec_get<T>(Vec(T), i64) -> Option(T)` | none | returns Option.none when index is out of bounds |
| `vec_len` | `vec_len<T>(Vec(T)) -> i64` | none | returns current vector length |
| `vec_free` | `vec_free<T>(Vec(T)) -> unit` | !alloc | frees the vector handle |
| `hashmap_new` | `hashmap_new<K, V>(allocator) -> HashMap(K, V)` | !alloc | creates an empty hash map handle |
| `hashmap_insert` | `hashmap_insert<K, V>(HashMap(K, V), K, V) -> unit` | !alloc | inserts or overwrites a key/value pair |
| `hashmap_get` | `hashmap_get<K, V>(HashMap(K, V), K) -> Option(V)` | none | returns Option.none when a key is absent |
| `hashmap_len` | `hashmap_len<K, V>(HashMap(K, V)) -> i64` | none | returns current entry count |
| `hashmap_free` | `hashmap_free<K, V>(HashMap(K, V)) -> unit` | !alloc | frees the map handle |
| `str_ends_with` | `str_ends_with(str, str) -> bool` | none | byte suffix predicate |
| `str_index_of` | `str_index_of(str, str) -> Option(i64)` | none | returns first byte index for a needle |
| `str_split` | `str_split(allocator, str, str) -> Vec(str)` | !alloc | allocates a Vec of borrowed byte slices and traps on empty separator |
| `str_starts_with` | `str_starts_with(str, str) -> bool` | none | byte prefix predicate |
| `str_to_int` | `str_to_int(str) -> Result(i64, NumError)` | none | strict signed ASCII decimal parse |
| `spawn_process` | `spawn_process(allocator, Vec(str)) -> i64` | !alloc !proc | spawns argv with inherited stdio and returns shell-style exit code |
| `write_file` | `write_file(allocator, str, str) -> Result(unit, FsError)` | !alloc !fs | truncates or creates a file and returns FsError on failure |
| `closure_free` | `closure_free<F: fn_typed>(allocator, F) -> unit` | !alloc | frees a captured closure environment |
| `str_codepoint_at` | `str_codepoint_at(str, i64) -> Option(i64)` | none | decodes a UTF-8 scalar at a byte index |
| `str_codepoint_byte_count` | `str_codepoint_byte_count(str, i64) -> i64` | none | returns UTF-8 sequence width or zero |
| `str_is_valid_utf8` | `str_is_valid_utf8(str) -> bool` | none | validates the whole string as RFC 3629 UTF-8 |
| `str_codepoint_count` | `str_codepoint_count(str) -> i64` | none | counts UTF-8 scalars or returns zero for invalid input |
| `u64_to_i64` | `u64_to_i64(u64) -> i64` | none | bit-reinterprets u64 as i64 |
| `i64_to_u64` | `i64_to_u64(i64) -> u64` | none | bit-reinterprets i64 as u64 |
| `int_to_float` | `int_to_float(i64) -> f64` | none | casts i64 to f64 |
| `float_to_int` | `float_to_int(f64) -> Result(i64, NumError)` | none | truncates f64 to i64 or returns NumError |
| `str_to_float` | `str_to_float(str) -> Result(f64, NumError)` | none | strict decimal/exponent float parse |
| `f64_inf` | `f64_inf() -> f64` | none | returns positive infinity |
| `f64_neg_inf` | `f64_neg_inf() -> f64` | none | returns negative infinity |
| `f64_nan` | `f64_nan() -> f64` | none | returns quiet NaN |
<!-- END BUILTINS SNAPSHOT -->

`allocator` and `ptr` are primitive types, spelled lowercase like `i64`, `bool`,
`str`, and `unit`. `ptr` is opaque and direct `==`/`!=` is rejected; use
`ptr_eq` or `ptr_is_null`. `c_allocator` is a zero-argument function call, not a
bare value.

`Vec` and `HashMap` are opaque builtin type constructors. See
`docs/collections.md` for handle ownership, key constraints, runtime ABI, and
zero-sized-type behavior.

## Phase 17 Closure Helpers

Five synthetic generic helpers are injected after `NumError` at declaration
indices `[10..14]`:

| Index | Helper | Effects | Callback |
|---:|---|---|---|
| 10 | `option_map<T, U>(opt: Option(T), f: fn(T) -> U) -> Option(U)` | callback effects | any effect set |
| 11 | `vec_map<T, U>(a: allocator, v: Vec(T), f: fn(T) -> U) -> Vec(U)` | `!alloc` plus callback effects | any effect set |
| 12 | `vec_filter<T>(a: allocator, v: Vec(T), pred: fn(T) -> bool) -> Vec(T)` | `!alloc` plus callback effects | any effect set |
| 13 | `vec_fold<T, A>(v: Vec(T), init: A, f: fn(A, T) -> A) -> A` | callback effects | any effect set |
| 14 | `vec_each<T>(v: Vec(T), f: fn(T) -> unit) -> unit` | callback effects | any effect set |

The printed signatures stay ordinary source syntax. Internally, each callback
parameter is effect-polymorphic: the typechecker accepts any callback effect set
and charges the caller for the helper's declared effects union the callback's
actual effects. User-defined functions do not get this marker in v0.

`closure_free` is a builtin rather than a synthetic Squid helper because it
operates on the erased closure environment. Its generic parameter is constrained
to function types; `closure_free(a, 1)` is rejected with the existing type
mismatch diagnostic.

## Phase 18 UTF-8 Codepoint Ops

Phase 18 adds strict UTF-8 codepoint helpers alongside the Phase 12 byte-level
string operations. Squid strings remain arbitrary byte slices; these helpers
validate when asked, but they do not make `str` a UTF-8-only type.

`str_codepoint_at(s, byte_idx)` decodes the scalar value starting exactly at
`byte_idx` and returns `Option.some(cp)` for a valid sequence. It returns
`Option.none` when `byte_idx` is negative, out of bounds, points at a
continuation byte in the middle of a valid codepoint, or starts an invalid
sequence.

`str_codepoint_byte_count(s, byte_idx)` uses the same boundary and validation
rule, returning `1`, `2`, `3`, or `4` for a valid codepoint and `0` otherwise.
The usual manual iteration pattern is:

```squid
fn count_valid_prefix(s: str) -> i64 {
    let i = 0
    let n = 0
    while i < str_len(s) {
        let width = str_codepoint_byte_count(s, i)
        if width == 0 { return n }
        n = n + 1
        i = i + width
    }
    return n
}
```

`str_is_valid_utf8(s)` validates the full string. Empty strings are valid.
NUL bytes are valid codepoint U+0000. BOM bytes decode as ordinary U+FEFF;
they are not stripped.

`str_codepoint_count(s)` validates the full string before counting. It returns
`0` if any invalid byte sequence appears anywhere in `s`; this is whole-string
semantics, so `"abc\xFF"` counts as `0`, not `3`.

The decoder follows RFC 3629: overlong encodings, surrogate codepoints
U+D800..U+DFFF, lone continuation bytes, truncated sequences, and codepoints
above U+10FFFF are invalid. Grapheme clusters, normalization, and case mapping
remain out of scope.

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
runtime error: str_split_empty_sep at <start>..<end>
runtime error: spawn_process_empty_argv at <start>..<end>
runtime error: spawn_process_failed at <start>..<end>
```

All messages include a trailing newline and exit with status `1` in compiled
code. `read_file` no longer traps on filesystem errors; it returns
`Result.err(FsError.<variant>)`. Allocator OOM during `read_file` still traps as
`alloc_failed`, matching the other allocator-returning builtins.

## Phase 14 File And Process Ops

`write_file(a, path, contents)` opens `path`, truncates any existing file, writes
`contents`, and closes the file before returning. It does not append and does
not do an atomic temp-file-and-rename write in v0. Missing parent directories
return `Result.err(FsError.not_found)`. Short writes, stream errors, and close
failures return `Result.err(FsError.io)`.

`spawn_process(a, argv)` expects a `Vec(str)` whose first element is the program
name and whose remaining elements are arguments. `argv[0]` is resolved with
PATH search when it is not a path. The child inherits stdin, stdout, and stderr;
there is no output capture, cwd override, environment override, pipeline, or
background mode in v0. The call blocks until the child exits and returns `0..255`
for normal exits, or `128 + signal` if the child dies by signal.

`spawn_process` borrows from the caller's Vec. It does not take ownership of the
Vec handle or the element strings; callers still free the Vec and any owned
strings by their normal lifetime rules. The implementation uses `a` only to
materialize the temporary C argv array and NUL-terminated copies needed by the
runtime boundary.

An empty argv Vec traps:

```text
runtime error: spawn_process_empty_argv at <start>..<end>
```

Squid strings are length-bearing byte slices, so argv elements containing an
interior NUL byte are rejected and trap as `spawn_process_failed`; silent C-string
truncation is not allowed.

## Phase 12 String Ops

Phase 12 string operations are byte operations. Squid syntax is ASCII in v0:
keywords, identifiers, operators, delimiters, and whitespace are ASCII. String
literal contents are arbitrary bytes and are passed through as opaque byte
strings. These builtins do not validate UTF-8 and do not know about Unicode
scalar values or grapheme clusters.

`str_starts_with` and `str_ends_with` compare byte prefixes/suffixes. Empty
prefixes and suffixes are true, including on an empty input string.

`str_index_of(s, needle)` returns `Option.some(i)` with the first matching byte
offset, or `Option.none` when no match exists. The empty needle matches at byte
offset `0`, including in the empty string. The v0 implementation is a simple
byte loop, not a substring-search optimized algorithm.

`str_split(a, s, sep)` eagerly returns a `Vec(str)`. Consecutive separators,
leading separators, and trailing separators produce empty elements. Splitting
the empty string on a non-empty separator returns a one-element Vec containing
the empty string. A multi-byte separator is matched as a byte sequence with no
overlap rescan. Passing an empty separator traps with:

```text
runtime error: str_split_empty_sep at <start>..<end>
```

The returned Vec owns only its backbone. Each element is a slice descriptor that
borrows from the input `s`; element bytes are not copied. The locked lifetime
recipe is: free the Vec before freeing the source it borrows from.

```squid
fn main() !fs !alloc -> i64 {
    let a = c_allocator()
    let source = match read_file(a, "input.txt") {
        Result.ok(s) => s,
        Result.err(_) => "",
    }
    let parts = str_split(a, source, ",")
    let n = vec_len(parts)
    vec_free(parts)
    str_free(a, source)
    return n
}
```

Storing split elements in a `HashMap(str, _)` extends the required lifetime of
the source string through every map probe/get/insert that hashes those keys.
Free the map first, then the split Vec, then the source:

```squid
fn main() !fs !alloc -> i64 {
    let a = c_allocator()
    let source = match read_file(a, "input.txt") {
        Result.ok(s) => s,
        Result.err(_) => "",
    }
    let parts = str_split(a, source, ",")
    let map: HashMap(str, i64) = hashmap_new(a)
    hashmap_insert(map, match vec_get(parts, 0) {
        Option.some(s) => s,
        Option.none => "",
    }, 1)
    hashmap_free(map)
    vec_free(parts)
    str_free(a, source)
    return 0
}
```

This is documentation-only; the v0 type system does not track borrow
provenance.

`str_to_int(s)` accepts only `^[+-]?[0-9]+$` over ASCII bytes. Empty input,
bare signs, whitespace, radix prefixes, and trailing garbage return
`Result.err(NumError.invalid_format)`. Positive values greater than
`9223372036854775807` return `NumError.overflow`; negative values less than
`-9223372036854775808` return `NumError.underflow`. Leading zeros are accepted.

`str_to_float(s)` accepts strict decimal/exponent forms with at least one digit
before the decimal point and at least one exponent digit when `e`/`E` is used.
Examples: `1.5`, `1e3`, `-1.5e-3`, `+2E4`. Rejected forms include `.5`,
`5.`, `1e`, whitespace, radix prefixes, `nan`, and `inf`. Overflow returns
`NumError.overflow`; underflow to zero returns `NumError.underflow`.

`float_to_int(f)` truncates toward zero. NaN returns
`NumError.invalid_format`, positive infinity or values `>= 2^63` return
`NumError.overflow`, and values `< -2^63` return `NumError.underflow`.

## File Errors

`FsError` is a synthetic stdlib enum with these variants, in variant-index
order: `not_found`, `permission_denied`, `is_directory`, `not_directory`,
`name_too_long`, `out_of_memory`, `io`, `too_many_open_files`,
`too_many_open_files_system`, `symlink_loop`, `no_space`, `busy`,
`file_too_large`, `no_device`, `already_exists`, `other`.

`Result(T, E)` is a synthetic stdlib enum with:

```squid
enum Result(T, E) {
    ok(T),
    err(E),
}
```

`Option(T)` is a synthetic stdlib enum with:

```squid
enum Option(T) {
    some(T),
    none,
}
```

`NumError` is a synthetic stdlib enum with payload-less variants:

```squid
enum NumError {
    invalid_format,
    overflow,
    underflow,
}
```

`Result`, `FsError`, `Option`, `NumError`, `Vec`, and `HashMap` are reserved
stdlib type names. User declarations with those names produce
`TYP_DECL_REDECLARED` with `reserved_by_stdlib=true`.

## Generic Helpers

The prelude also injects six synthetic generic helper functions:

| Helper | Signature | Behavior |
|---|---|---|
| `option_unwrap_or` | `fn option_unwrap_or<T>(opt: Option(T), default: T) -> T` | returns `some` payload or `default` |
| `option_is_some` | `fn option_is_some<T>(opt: Option(T)) -> bool` | true for `Option.some` |
| `option_is_none` | `fn option_is_none<T>(opt: Option(T)) -> bool` | true for `Option.none` |
| `result_unwrap_or` | `fn result_unwrap_or<T, E>(r: Result(T, E), default: T) -> T` | returns `ok` payload or `default` |
| `result_is_ok` | `fn result_is_ok<T, E>(r: Result(T, E)) -> bool` | true for `Result.ok` |
| `result_is_err` | `fn result_is_err<T, E>(r: Result(T, E)) -> bool` | true for `Result.err` |

These are ordinary Squid functions after injection: the interpreter executes
their match bodies directly, and LLVM codegen monomorphizes them on demand. See
`docs/generics.md` for the generic inference and monomorphization rules.

## Byte Strings

String operations are byte-oriented, not Unicode-scalar or grapheme-aware.
Squid also has no character-literal syntax in v0. Programs that scan strings
compare `str_at` results to integer byte values, for example `32` for space,
`10` for newline, and `48..57` for ASCII digits.
