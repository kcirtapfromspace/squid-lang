# Squid Codegen Backends

This document is the Phase 16 v0 reference for `squidc compile` and
`squidc emit-c`.

`compile` lowers a typechecked Squid module to textual LLVM IR. It does not
invoke `clang`; callers link the emitted `.ll` with `runtime/squid_runtime.c`.

`emit-c` lowers the same checked module to C source. The emitted `.c` file plus
`runtime/squid_runtime.c` is sufficient for `clang` to produce an executable.

## Build

Default builds do not require LLVM:

```sh
zig build
zig build test
```

LLVM builds are opt-in:

```sh
zig build -Dllvm=true
zig build test -Dllvm=true
```

Discovery uses `llvm-config` at build configuration time. The lookup order is:

1. `-Dllvm-config=/path/to/llvm-config`
2. `LLVM_CONFIG=/path/to/llvm-config`
3. `llvm-config` on `PATH`

`-Dwith-llvm=true` remains accepted as a backward-compatible alias.

The build reads:

- `llvm-config --version`
- `llvm-config --includedir`
- `llvm-config --libdir`
- `llvm-config --libnames core analysis bitwriter`
- `llvm-config --bindir`
- `llvm-config --ldflags`

LLVM 18 is the minimum supported version. Newer LLVM releases may work if the
LLVM-C opaque-pointer APIs used by `src/llvm_c.zig` remain available.

When Squid is built without LLVM support, `squidc compile` reports
`CGN_BACKEND_DISABLED`.

## CLI

```sh
squidc compile [--format=json|text] <input.sq> [-o <output.ll>]
```

If `-o` is omitted, `.sq` is replaced with `.ll`. If the input path has no
`.sq` suffix, `.ll` is appended.

The command runs the same frontend pipeline as `squidc check`:

```text
lex -> parse/import -> typecheck -> effect-check -> codegen
```

Frontend diagnostics use the existing `lex`, `parse`, `type`, and `effect`
phases. Import-loader diagnostics use the `import` phase and `IMP_*` codes.
Backend diagnostics use the `codegen` phase and `CGN_*` codes.

## Output Contract

The backend emits textual LLVM IR via `LLVMPrintModuleToFile`.

It sets the module target to the host triple from `LLVMGetDefaultTargetTriple`
and sets the data layout from a host target machine. Cross compilation,
object-file emission, bitcode emission, and JIT execution are not part of v0.

Before writing IR, the backend runs `LLVMVerifyModule`. Verification failures
are compiler bugs and are reported as `CGN_LLVM_VERIFY_FAILED` with the verifier
message in `fields.detail`.

## Type Lowering

| Squid type | LLVM value type | Return type |
|---|---|---|
| `i64` | `i64` | `i64` |
| `bool` | `i1` | `i1` |
| `str` | `{ ptr, i64 }` | `{ ptr, i64 }` |
| `allocator` | `ptr` | `ptr` |
| `ptr` | `ptr` | `ptr` |
| `unit` | `{}` | `void` |
| enum | `{ i32, [N x i64] }` | same |
| `Vec(T)` | `ptr` | `ptr` |
| `HashMap(K, V)` | `ptr` | `ptr` |
| `fn(...) -> ...` | `{ ptr, ptr }` | `{ ptr, ptr }` |

Strings are pointer-plus-length. String literals are emitted as private global
byte arrays. The length field excludes any convenience padding byte.

`unit` values use an empty struct when a value slot is needed. Functions
returning `unit` return `void`.

## Enum Layout

Each concrete enum instantiation gets one LLVM struct:

```text
{ i32 tag, [N x i64] payload_words }
```

The tag is the zero-based variant index. `N` is the maximum payload word count
across all variants for that concrete enum instantiation.

Payload fields are packed into the `[N x i64]` bag at word granularity:

| Payload type | Word count |
|---|---:|
| `i64` | 1 |
| `bool` | 1 |
| `allocator` | 1 |
| `ptr` | 1 |
| `str` | 2 |
| `unit` | 0 |
| enum | `1 + payload_words` |
| `Vec(T)` | 1 |
| `HashMap(K, V)` | 1 |
| `fn(...) -> ...` | 2 |

The layout cache is keyed structurally by `(decl_index, type_args)`. Pointer
identity is not used because the typechecker can allocate fresh but equal
`Type` values while instantiating generics.

Recursive enum layouts are rejected. If layout computation sees the same
structural enum key already in the in-flight stack, codegen reports
`CGN_RECURSIVE_ENUM`.

## Function Lowering

Every user function is emitted with a length-prefixed `sq_` symbol:

```text
fn fib(...)                 -> @sq_3_fib(...)
fn unwrap_or_i64(...)       -> @sq_13_unwrap_or_i64(...)
fn unwrap_or<T>(i64)        -> @sq_9_unwrap_or_3_i64(...)
fn unwrap_or<T>(Option(i64))-> @sq_9_unwrap_or_14_6_Option_3_i64(...)
fn take<T>(Vec(i64))        -> @sq_4_take_11_3_Vec_3_i64(...)
fn main()                   -> @sq_main()
```

The general form is `sq_<L>_<base>[_<L>_<arg>]*`, where every base name and
type-argument payload is length-prefixed. This avoids delimiter collisions such
as a monomorphized `unwrap_or<i64>` colliding with a source function named
`unwrap_or_i64`.

The C runtime owns the real process entrypoint:

```c
int main(int argc, char** argv);
```

That wrapper calls `sq_main()`, prints the returned `i64`, and exits `0`.
`sq_main` is the only non-length-prefixed function symbol; generic `main<T>` is
rejected by typecheck before codegen.

Imports do not change symbol mangling. File names are not encoded into LLVM
symbols; the merged module still uses the length-prefixed source function name.

The lowered function shape is intentionally stack-slot-heavy:

```llvm
define <ret> @sq_name(<params>) {
entry:
  ; all alloca instructions
  ; parameter live slots and args.* snapshot slots
  ; requires checks
  ; body
  ; ensures checks at each return site
}
```

All allocas are placed in the function entry block. The backend uses a dedicated
entry builder so later `let`, match-scratch, enum-scratch, and `result` slots do
not get allocated in branch-local blocks.

Each parameter gets two slots:

- `%name`: live mutable binding used by the function body
- `%args.name`: immutable snapshot used by contracts

User function lookup wins over builtin lookup, matching the typechecker and
effect checker. This lets a source function named `print` shadow the builtin.

Extern functions are declared, not defined. LLVM codegen emits external
function declarations using the literal C symbol name, without `sq_` mangling.
The C emitter writes `extern <ret> <name>(<args>);` prototypes in the prelude.
Both backends flatten `str` parameters into `(ptr, i64 len)` at call sites,
marshal `bool` as an 8-bit value at the C boundary, and lower `ptr` as an
opaque pointer.

After `compile` or `emit-c`, reachable extern declarations are scanned for
their `from` libraries. The compiler writes `<output>.link.txt` with one
deduplicated sorted `-l<library>` line per library and suppresses `"c"`.

Generic functions are not emitted during the module iteration pass. Codegen
emits non-generic functions eagerly and lazily instantiates generic functions at
call sites, keyed by `(fn_decl_index, type_args)`. Instantiation declares the
LLVM function before lowering the body, then lowers under an active substitution
context so every type read from `StaticCheckResult` is rewritten from type
parameters to the concrete type arguments.

An in-flight instantiation stack rejects unbounded generic recursion at depth
64 with `CGN_INFINITE_INSTANTIATION`. This is separate from the interpreter's
runtime recursion-depth guard.

Generic builtin calls are checked by the frontend and recorded in
`StaticCheckResult.builtin_call_instantiations`. Collection builtin lowering
uses those records, substitutes any active caller type arguments, then passes
concrete byte sizes and key-kind tags to `runtime/squid_runtime.c`.

## Statement Lowering

| Squid statement | IR shape |
|---|---|
| `let` | entry-block `alloca`, evaluate value, `store`, bind name |
| assignment | lookup live slot, evaluate value, `store` |
| `return` | evaluate value, run ensures, `ret` |
| `if` | cond block branch to then/else, both join at merge |
| `while` | condition block, body block, exit block |
| expression statement | evaluate and discard |

Blocks push a binding mark before lowering and pop local bindings afterward.

## Expression Lowering

| Squid expression | IR shape |
|---|---|
| integer literal | `LLVMConstInt(i64)` |
| bool literal | `LLVMConstInt(i1)` |
| string literal | private global plus `{ ptr, len }` aggregate |
| identifier | `LLVMBuildLoad2` from local slot |
| `result` | `LLVMBuildLoad2` from current ensures result slot |
| call | user function first, then builtin runtime lowering |
| lambda | closure aggregate `{fn_ptr, env_ptr}` |
| variant constructor | scratch alloca, tag store, payload stores, aggregate load |
| match | scrutinee scratch alloca, tag switch, arm payload loads |

Collection calls lower to these runtime symbols:

- `squid_vec_new`
- `squid_vec_push`
- `squid_vec_get`
- `squid_vec_len`
- `squid_vec_free`
- `squid_hashmap_new`
- `squid_hashmap_insert`
- `squid_hashmap_get`
- `squid_hashmap_len`
- `squid_hashmap_free`

`vec_get` and `hashmap_get` allocate a temporary output slot, call the runtime
helper, and construct `Option.some` or `Option.none` from the returned hit flag.

Arithmetic uses LLVM overflow intrinsics:

- `llvm.sadd.with.overflow.i64`
- `llvm.ssub.with.overflow.i64`
- `llvm.smul.with.overflow.i64` (Phase 13: checked `*`)

On overflow, codegen branches to an `ovf.*.fail` block that calls:

```c
void squid_integer_overflow(uint32_t start, uint32_t end);
```

Phase 13 division and remainder use a trap-before-op pattern: `emitCheckedDivRem`
emits a zero-divisor check as `icmp eq rhs, 0` branching to a `div.zero.fail`
trap block, then in the non-zero block emits a paired `lhs == INT64_MIN AND
rhs == -1` check branching to a `div.overflow.fail` trap block, and finally
positions the builder at `div.ok` to emit `sdiv` or `srem`. The trap blocks
dominate any path to the `sdiv`/`srem` instruction, so LLVM cannot speculate
the dangerous op past the basic-block boundary. The trap blocks call:

```c
void squid_divide_by_zero(uint32_t start, uint32_t end);
void squid_division_overflow(uint32_t start, uint32_t end);
```

Phase 13 shifts use the same trap-before-op pattern: `emitCheckedShift` emits
an `[0, 64)` range check (`rhs >= 0 AND rhs < 64`) branching to a
`shift.fail` trap block, then in the ok block emits `shl` for `<<` or `ashr`
(arithmetic right shift, sign-extending) for `>>`. The trap block calls:

```c
void squid_shift_out_of_range(uint32_t start, uint32_t end);
```

Phase 13 bit operators lower to direct LLVM instructions: `&` → `and`,
`|` → `or`, `^` → `xor`. Bitwise NOT (`~`) lowers to the LLVM idiom
`xor i64 arg, -1`.

Comparison operators lower to signed integer `icmp`.

String equality calls `squid_str_eq` and converts its `i32` result to `i1` via
`icmp ne i32 %ret, 0`.

Phase 12 string helpers use the same C-runtime call pattern. `str_starts_with`
and `str_ends_with` call `squid_str_starts_with` / `squid_str_ends_with` and
convert the returned `i32` to `i1`. `str_index_of` calls
`squid_str_index_of`, where `-1` is the not-found sentinel, then constructs
`Option.some(i)` or `Option.none` in LLVM. `str_split` calls
`squid_str_split(a, src.ptr, src.len, sep.ptr, sep.len, span.start, span.end)`;
the C helper owns the empty-separator trap routing. `str_to_int` mirrors
`read_file`'s out-tag protocol: codegen allocates an `i32` tag slot, calls
`squid_str_to_int(s.ptr, s.len, &out_tag)`, branches on `out_tag >= 0`, and
constructs either `Result.ok(i64)` or `Result.err(NumError.<tag>)`.

Enum equality compares tags first. For equal tags it extracts variant payloads
by their concrete payload types and compares fields recursively.

Generic equality is checked again after substitution. If a generic body compares
values of `T`, typecheck accepts the template, but LLVM lowering rejects an
instantiation whose concrete type has no supported equality lowering with
`CGN_EQ_UNSUPPORTED_AT_INSTANTIATION`.

## Phase 16 Closure Lowering

Both backends represent a closure as two words:

```c
typedef struct { void (*fn_ptr)(); void* env_ptr; } SquidClosure;
```

Zero-capture lambdas lower to `{ sq_lambda_<id>, null }` and do not allocate.
Capturing lambdas allocate a per-lambda environment struct through the
transitively captured allocator and store captured values by value.

LLVM emits one internal lambda function per lambda expression:

```text
define internal R @sq_lambda_<id>(ptr %env, <typed user params>)
```

Closure calls extract the two aggregate fields, bitcast the function pointer to
the concrete `(ptr env, params...) -> return` function-pointer type, and call it
with `env_ptr` as the first argument.

The C emitter declares each environment type near the top of the output:

```c
typedef struct {
    <captured fields>
} SquidLambdaEnv_<id>;
```

Each lambda body is emitted as:

```c
static R sq_lambda_<id>(void* env_raw, <typed user params>) {
    SquidLambdaEnv_<id>* env = (SquidLambdaEnv_<id>*)env_raw;
    ...
}
```

Call sites cast `closure.fn_ptr` through a per-call concrete typedef before
invocation. `closure_free(a, c)` checks `c.env_ptr != NULL` and calls the
allocator's `free` function on non-null environments. There is no runtime
ownership tracker, so missing `closure_free` leaks silently.

## Contract Lowering

Contracts are always emitted. There is no release-mode elision in v0.

`requires` clauses lower after parameter live and snapshot slots are initialized.
They evaluate against `%args.<name>` snapshots.

Failure path:

```llvm
call void @squid_contract_violation(i32 0, i32 <start>, i32 <end>)
unreachable
```

`ensures` clauses lower at each return site. The return value is stored in a
fresh `result` slot, then each postcondition evaluates against argument
snapshots plus `result`.

Failure path:

```llvm
call void @squid_contract_violation(i32 1, i32 <start>, i32 <end>)
unreachable
```

Contract spans use the predicate expression span, not the whole clause span.
Runtime ABI span values are `uint32_t`.

## Variant Constructor Protocol

Constructors use pointer-based payload packing:

```text
scratch = alloca enum_ty
store zeroinitializer, scratch
tag_ptr = StructGEP2(enum_ty, scratch, 0)
store i32 tag, tag_ptr
payload_ptr = StructGEP2(enum_ty, scratch, 1)
word_ptr = InBoundsGEP2(payload_array_ty, payload_ptr, 0, payload_word_offset)
typed_ptr = pointer cast word_ptr
store payload_value, typed_ptr
value = Load2(enum_ty, scratch)
```

The initial zero store makes payload slack deterministic. That matters for
future optimizations and keeps unused payload words from carrying arbitrary
stack bytes.

Only opaque-pointer-era builder APIs are used:

- `LLVMBuildLoad2`
- `LLVMBuildCall2`
- `LLVMBuildStructGEP2`
- `LLVMBuildGEP2`
- `LLVMBuildInBoundsGEP2`

The older typed-pointer APIs are not used.

## Match Payload Extraction

Matches mirror constructor packing:

```text
scrut = alloca enum_ty
store scrutinee_value, scrut
tag_ptr = StructGEP2(enum_ty, scrut, 0)
tag = Load2(i32, tag_ptr)
switch tag
```

Per variant arm:

```text
payload_ptr = StructGEP2(enum_ty, scrut, 1)
word_ptr = InBoundsGEP2(payload_array_ty, payload_ptr, 0, payload_word_offset)
typed_ptr = pointer cast word_ptr
binding_value = Load2(binding_ty, typed_ptr)
binding_slot = alloca binding_ty
store binding_value, binding_slot
```

Each arm body writes into a match result slot and branches to the match merge
block. Typecheck guarantees exhaustiveness; a generated default block is
`unreachable` when no wildcard arm exists.

## Runtime ABI

`runtime/squid_runtime.c` exports:

| Symbol | Signature | Behavior |
|---|---|---|
| `squid_print` | `void(const char* ptr, int64_t len)` | writes bytes and `\n` to stdout |
| `squid_print_i64` | `void(int64_t n)` | writes decimal `n` and `\n` to stdout |
| `squid_now` | `int64_t(void)` | monotonic nanoseconds via `clock_gettime(CLOCK_MONOTONIC)` |
| `squid_contract_violation` | `void(int32_t kind, uint32_t start, uint32_t end)` | prints contract runtime error and exits 1 |
| `squid_integer_overflow` | `void(uint32_t start, uint32_t end)` | prints overflow runtime error and exits 1 |
| `squid_divide_by_zero` | `void(uint32_t start, uint32_t end)` | prints divide-by-zero runtime error and exits 1 (Phase 13) |
| `squid_division_overflow` | `void(uint32_t start, uint32_t end)` | prints division-overflow runtime error (`INT64_MIN / -1` or `INT64_MIN % -1`) and exits 1 (Phase 13) |
| `squid_shift_out_of_range` | `void(uint32_t start, uint32_t end)` | prints shift-out-of-range runtime error (count `< 0` or `>= 64`) and exits 1 (Phase 13) |
| `squid_spawn_process_empty_argv` | `void(uint32_t start, uint32_t end)` | prints empty-argv runtime error and exits 1 (Phase 14) |
| `squid_spawn_process_failed` | `void(uint32_t start, uint32_t end)` | prints spawn-failed runtime error and exits 1 (Phase 14) |
| `squid_str_eq` | `int32_t(const char* a, int64_t alen, const char* b, int64_t blen)` | returns 1 if byte-equal, else 0 |
| `squid_str_starts_with` | `int32_t(const char*, int64_t, const char*, int64_t)` | byte prefix predicate |
| `squid_str_ends_with` | `int32_t(const char*, int64_t, const char*, int64_t)` | byte suffix predicate |
| `squid_str_index_of` | `int64_t(const char*, int64_t, const char*, int64_t)` | first byte index or `-1` |
| `squid_str_to_int` | `int64_t(const char*, int64_t, int32_t*)` | writes `-1` for ok, `0..2` for `NumError` tag |
| `squid_str_split` | `SquidVecHeader*(SquidAllocator*, const char*, int64_t, const char*, int64_t, uint32_t, uint32_t)` | eager split into borrowed `SquidStr` descriptors |
| `squid_write_file` | `void(SquidAllocator*, const char*, int64_t, const char*, int64_t, int32_t*, uint32_t, uint32_t)` | writes `-1` for ok, `0..15` for `FsError` tag |
| `squid_spawn_process` | `int64_t(SquidAllocator*, SquidVecHeader*, uint32_t, uint32_t)` | materializes argv, calls `posix_spawnp`, waits, returns shell-style exit code |
| `main` | `int(int argc, char** argv)` | calls `sq_main`, prints result, returns 0 |

Contract kind values:

- `0`: `requires`
- `1`: `ensures`

## Builtins

Supported in both interpreter and LLVM backend:

| Builtin | Lowering |
|---|---|
| `c_allocator() -> allocator` | `squid_c_allocator()` |
| `print(s: str) !io -> unit` | `squid_print(s.ptr, s.len)` |
| `now() !time -> i64` | `squid_now()` |
| `null_ptr() -> ptr` | null pointer constant |
| `ptr_eq(a: ptr, b: ptr) -> bool` | pointer equality compare |
| `ptr_is_null(p: ptr) -> bool` | pointer compare against null |
| `str_len(s: str) -> i64` | `squid_str_len(s.ptr, s.len)` |
| `str_at(s: str, i: i64) -> i64` | `squid_str_at(s.ptr, s.len, i, span.start, span.end)` |
| `int_to_str(a: allocator, n: i64) !alloc -> str` | `squid_int_to_str(a, n, span.start, span.end)` |
| `str_concat(a: allocator, x: str, y: str) !alloc -> str` | `squid_str_concat(a, x.ptr, x.len, y.ptr, y.len, span.start, span.end)` |
| `str_slice(a: allocator, s: str, start: i64, end: i64) !alloc -> str` | `squid_str_slice(a, s.ptr, s.len, start, end, span.start, span.end)` |
| `str_free(a: allocator, s: str) !alloc -> unit` | `squid_str_free(a, s.ptr, s.len)` |
| `str_ends_with(s: str, suffix: str) -> bool` | `squid_str_ends_with(s.ptr, s.len, suffix.ptr, suffix.len)` then `icmp != 0` |
| `str_index_of(s: str, needle: str) -> Option(i64)` | `squid_str_index_of(s.ptr, s.len, needle.ptr, needle.len)` then construct `Option.some/none` |
| `str_split(a: allocator, s: str, sep: str) !alloc -> Vec(str)` | `squid_str_split(a, s.ptr, s.len, sep.ptr, sep.len, span.start, span.end)` |
| `str_starts_with(s: str, prefix: str) -> bool` | `squid_str_starts_with(s.ptr, s.len, prefix.ptr, prefix.len)` then `icmp != 0` |
| `str_to_int(s: str) -> Result(i64, NumError)` | `squid_str_to_int(s.ptr, s.len, &out_tag)` then construct `Result.ok/err` |
| `str_codepoint_at(s: str, byte_idx: i64) -> Option(i64)` | `squid_str_codepoint_at(s.ptr, s.len, byte_idx, &out_present)` then construct `Option.some/none` |
| `str_codepoint_byte_count(s: str, byte_idx: i64) -> i64` | `squid_str_codepoint_byte_count(s.ptr, s.len, byte_idx)` |
| `str_is_valid_utf8(s: str) -> bool` | `squid_str_is_valid_utf8(s.ptr, s.len)` then `icmp != 0` |
| `str_codepoint_count(s: str) -> i64` | `squid_str_codepoint_count(s.ptr, s.len)` |
| `read_file(a: allocator, path: str) !fs !alloc -> Result(str, FsError)` | `squid_read_file(a, path.ptr, path.len, &out_fs_tag, span.start, span.end)` then construct `Result.ok/err` |
| `write_file(a: allocator, path: str, contents: str) !fs !alloc -> Result(unit, FsError)` | `squid_write_file(a, path.ptr, path.len, contents.ptr, contents.len, &out_fs_tag, span.start, span.end)` then construct `Result.ok/err` |
| `spawn_process(a: allocator, argv: Vec(str)) !proc !alloc -> i64` | `squid_spawn_process(a, argv, span.start, span.end)` |

All v0 compiler-known builtins in `src/builtins.zig` have interpreter, LLVM,
and C-emitter support. `CGN_BUILTIN_NOT_SUPPORTED` is retained only as an
internal fallback for lowering invariant violations.

## Phase 6 Stdlib Runtime ABI

Phase 6 extends the runtime ABI with allocator-passed stdlib helpers. See
`docs/stdlib.md` for source-level signatures, ownership preconditions, and
runtime-error text.

| Symbol | Signature shape | Notes |
|---|---|---|
| `squid_c_allocator` | `SquidAllocator*(void)` | returns static libc-backed allocator singleton |
| `squid_str_len` | `int64_t(const char*, int64_t)` | byte length |
| `squid_str_at` | `int64_t(const char*, int64_t, int64_t, uint32_t, uint32_t)` | traps via `squid_str_oob_at` |
| `squid_int_to_str` | `SquidStr(SquidAllocator*, int64_t, uint32_t, uint32_t)` | traps via `squid_alloc_failed` |
| `squid_str_concat` | `SquidStr(SquidAllocator*, const char*, int64_t, const char*, int64_t, uint32_t, uint32_t)` | allocates joined bytes |
| `squid_str_slice` | `SquidStr(SquidAllocator*, const char*, int64_t, int64_t, int64_t, uint32_t, uint32_t)` | half-open byte slice; traps on bounds |
| `squid_str_free` | `void(SquidAllocator*, const char*, int64_t)` | no-op for null/zero-length, otherwise allocator free |
| `squid_str_starts_with` | `int32_t(const char*, int64_t, const char*, int64_t)` | returns 1 for byte-prefix match |
| `squid_str_ends_with` | `int32_t(const char*, int64_t, const char*, int64_t)` | returns 1 for byte-suffix match |
| `squid_str_index_of` | `int64_t(const char*, int64_t, const char*, int64_t)` | returns first byte index or `-1` |
| `squid_str_to_int` | `int64_t(const char*, int64_t, int32_t*)` | writes `-1` for ok, `0..2` for `NumError` tag |
| `squid_str_codepoint_at` | `int64_t(const char*, int64_t, int64_t, int32_t*)` | strict UTF-8 decode at byte index; writes `1` for some, `0` for none |
| `squid_str_codepoint_byte_count` | `int64_t(const char*, int64_t, int64_t)` | returns UTF-8 sequence width or `0` |
| `squid_str_is_valid_utf8` | `int32_t(const char*, int64_t)` | whole-string strict RFC 3629 validation |
| `squid_str_codepoint_count` | `int64_t(const char*, int64_t)` | whole-string validation, then codepoint count; returns `0` on invalid |
| `squid_str_split` | `SquidVecHeader*(SquidAllocator*, const char*, int64_t, const char*, int64_t, uint32_t, uint32_t)` | returns `Vec(str)` of borrowed slice descriptors; routes empty-separator trap |
| `squid_str_split_empty_sep` | `void(uint32_t, uint32_t)` | fixed stderr + `_exit(1)` |
| `squid_read_file` | `SquidStr(SquidAllocator*, const char*, int64_t, int32_t*, uint32_t, uint32_t)` | writes `-1` for ok, `0..15` for `FsError` tag |
| `squid_write_file` | `void(SquidAllocator*, const char*, int64_t, const char*, int64_t, int32_t*, uint32_t, uint32_t)` | truncates/overwrites; writes `-1` for ok, `0..15` for `FsError` tag |
| `squid_spawn_process` | `int64_t(SquidAllocator*, SquidVecHeader*, uint32_t, uint32_t)` | copies `Vec(str)` into NUL-terminated argv, calls `posix_spawnp`, waits |
| `squid_spawn_process_empty_argv` | `void(uint32_t, uint32_t)` | fixed stderr + `_exit(1)` |
| `squid_spawn_process_failed` | `void(uint32_t, uint32_t)` | fixed stderr + `_exit(1)` |
| `squid_str_oob_at` | `void(uint32_t, uint32_t, int64_t, int64_t)` | fixed stderr + exit 1 |
| `squid_str_oob_slice` | `void(uint32_t, uint32_t, int64_t, int64_t, int64_t)` | fixed stderr + exit 1 |
| `squid_alloc_failed` | `void(uint32_t, uint32_t)` | fixed stderr + exit 1 |

## Phase 8 Result Lowering

`read_file` now returns `Result(str, FsError)` at the Squid level. The C runtime
does not know Squid enum layout. Instead it returns a `SquidStr` plus an
out-pointer tag:

```c
SquidStr squid_read_file(
    SquidAllocator* a,
    const char* path,
    int64_t pathlen,
    int32_t* out_fs_tag,
    uint32_t span_start,
    uint32_t span_end
);
```

`*out_fs_tag == -1` means success and the returned `SquidStr` is valid.
`0..15` means filesystem error and the integer is the `FsError` variant index.
Allocator OOM still traps through `squid_alloc_failed`.

LLVM lowering allocates an `i32` tag slot, calls the runtime helper, branches on
`tag >= 0`, then constructs the Squid enum value itself:

- ok branch: `lowerVariantCtorRaw(Result(str, FsError), 0, 0, [str])`
- err branch: `lowerVariantCtorRaw(FsError, tag, null, [])`, then
  `lowerVariantCtorRaw(Result(str, FsError), 1, 1, [fs_error])`

`lowerVariantCtorRaw(enum_type, variant_index_value, static_variant_index,
payloads)` is the shared helper. `static_variant_index == null` is only valid
with no payloads and is used for runtime-tag `FsError` construction. Static AST
variant constructors still go through `lowerVariantCtor`, now a thin wrapper
that passes a constant tag and the known variant index.

## Phase 14 Write And Process Lowering

`write_file` reuses the Phase 8 filesystem out-tag protocol. LLVM lowering
allocates an `i32` tag slot initialized to `-1`, calls `squid_write_file`, then
branches on `out_fs_tag >= 0`. The ok branch constructs
`Result.ok(unit)`; the err branch constructs `FsError.<tag>` dynamically and
wraps it in `Result.err`.

`spawn_process` lowers to `squid_spawn_process(a, argv, span.start, span.end)`.
The C helper owns the runtime-only argv materialization: it copies borrowed
`Vec(str)` elements into allocator-owned NUL-terminated strings, rejects
interior NUL bytes, calls `posix_spawnp`, loops `waitpid` on `EINTR`, and returns
the shell-style exit code. Empty argv and spawn/materialization failures route
through the two Phase 14 trap helpers.

## Phase 7 Defer Lowering

`defer` is lowered entirely in Squid IR generation; it adds no C runtime helper.
The LLVM backend keeps a function-level stack of deferred AST expressions. A
`defer expr` statement pushes `expr` and emits no IR at registration time.

`lowerBlock` saves the stack length on entry. On non-terminated fall-through it
lowers that block's local defers in reverse order, then shrinks the stack back to
the saved mark. This gives each `while` iteration its own cleanup boundary.

`lowerReturn` evaluates the return expression, emits `ensures` checks, then
lowers the entire active defer stack in reverse order before emitting `ret`.
Trap helpers still bypass defers because their fail blocks call the runtime trap
and end in `unreachable`.

See `docs/defer.md` for the source-level ordering and trap contract.

## Diagnostics

Codegen errors carry `FileSpan` provenance where they have a source location.
`Codegen.current_decl_index` tracks the declaration currently being lowered.
The FileId rules are:

- `CGN_BUILTIN_NOT_SUPPORTED`: current declaration file
- `CGN_RECURSIVE_ENUM`: enum declaration file
- `CGN_INFINITE_INSTANTIATION`: callee function declaration file
- `CGN_EQ_UNSUPPORTED_AT_INSTANTIATION`: current declaration file
- `CGN_LLVM_VERIFY_FAILED`: spanless
- `CGN_C_EMIT_FAILED`: spanless

| Code | Fields |
|---|---|
| `CGN_BACKEND_DISABLED` | none |
| `CGN_BUILTIN_NOT_SUPPORTED` | `name` |
| `CGN_RECURSIVE_ENUM` | `enum_name` |
| `CGN_LLVM_VERIFY_FAILED` | `detail` |
| `CGN_C_EMIT_FAILED` | `detail` |
| `CGN_INFINITE_INSTANTIATION` | `fn_name`, `depth`, `chain` |
| `CGN_EQ_UNSUPPORTED_AT_INSTANTIATION` | `instantiated_type`, `fn_name`, `type_args` |

`CGN_BACKEND_DISABLED` and `CGN_LLVM_VERIFY_FAILED` have no primary source span.
Their JSON `primary` field is `null`.

## Locked v0 Limitations

- No JIT.
- No object-file emission.
- No bitcode emission.
- No LLVM optimization pipeline.
- No recursive enum layouts.
- Bare HTTP is not part of the v0 builtin surface.
- Host target triple only.
- No debug info.
- No multi-module codegen.
- No automatic invocation of `clang`.
- No native recursion-depth guard.
