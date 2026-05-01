# Squid LLVM Backend

This document is the Phase 5 v0 reference for `squidc compile`.

The backend lowers a typechecked single-file Squid module to textual LLVM IR.
It does not invoke `clang`; callers link the emitted `.ll` with
`runtime/squid_runtime.c`.

## Build

Default builds do not require LLVM:

```sh
zig build
zig build test
```

LLVM builds are opt-in:

```sh
zig build -Dwith-llvm=true
zig build test -Dwith-llvm=true
```

Discovery uses `llvm-config` at build configuration time. The lookup order is:

1. `-Dllvm-config=/path/to/llvm-config`
2. `LLVM_CONFIG=/path/to/llvm-config`
3. `llvm-config` on `PATH`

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
lex -> parse -> typecheck -> effect-check -> codegen
```

Frontend diagnostics use the existing `lex`, `parse`, `type`, and `effect`
phases. Backend diagnostics use the `codegen` phase and `CGN_*` codes.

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
| `unit` | `{}` | `void` |
| enum | `{ i32, [N x i64] }` | same |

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
| `str` | 2 |
| `unit` | 0 |
| enum | `1 + payload_words` |

The layout cache is keyed structurally by `(decl_index, type_args)`. Pointer
identity is not used because the typechecker can allocate fresh but equal
`Type` values while instantiating generics.

Recursive enum layouts are rejected. If layout computation sees the same
structural enum key already in the in-flight stack, codegen reports
`CGN_RECURSIVE_ENUM`.

## Function Lowering

Every user function is emitted with an `sq_` prefix:

```text
fn fib(...)  -> @sq_fib(...)
fn main()    -> @sq_main()
```

The C runtime owns the real process entrypoint:

```c
int main(int argc, char** argv);
```

That wrapper calls `sq_main()`, prints the returned `i64`, and exits `0`.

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
| variant constructor | scratch alloca, tag store, payload stores, aggregate load |
| match | scrutinee scratch alloca, tag switch, arm payload loads |

Arithmetic uses LLVM overflow intrinsics:

- `llvm.sadd.with.overflow.i64`
- `llvm.ssub.with.overflow.i64`

On overflow, codegen branches to an `ovf.*.fail` block that calls:

```c
void squid_integer_overflow(uint32_t start, uint32_t end);
```

Comparison operators lower to signed integer `icmp`.

String equality calls `squid_str_eq` and converts its `i32` result to `i1` via
`icmp ne i32 %ret, 0`.

Enum equality compares tags first. For equal tags it extracts variant payloads
by their concrete payload types and compares fields recursively.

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
| `squid_str_eq` | `int32_t(const char* a, int64_t alen, const char* b, int64_t blen)` | returns 1 if byte-equal, else 0 |
| `main` | `int(int argc, char** argv)` | calls `sq_main`, prints result, returns 0 |

Contract kind values:

- `0`: `requires`
- `1`: `ensures`

## Builtins

Supported in both interpreter and LLVM backend:

| Builtin | Lowering |
|---|---|
| `print(s: str) !io -> unit` | `squid_print(s.ptr, s.len)` |
| `now() !time -> i64` | `squid_now()` |

Rejected by the LLVM backend:

| Builtin | Diagnostic |
|---|---|
| `get(s: str) !net -> str` | `CGN_BUILTIN_NOT_SUPPORTED` |
| `read_file(s: str) !fs!alloc -> str` | `CGN_BUILTIN_NOT_SUPPORTED` |

The interpreter reports `builtin_not_supported` at runtime for `get` and
`read_file`.

## Diagnostics

| Code | Fields |
|---|---|
| `CGN_BACKEND_DISABLED` | none |
| `CGN_BUILTIN_NOT_SUPPORTED` | `name` |
| `CGN_RECURSIVE_ENUM` | `enum_name` |
| `CGN_LLVM_VERIFY_FAILED` | `detail` |

`CGN_BACKEND_DISABLED` and `CGN_LLVM_VERIFY_FAILED` have no primary source span.
Their JSON `primary` field is `null`.

## Locked v0 Limitations

- No JIT.
- No object-file emission.
- No bitcode emission.
- No LLVM optimization pipeline.
- No recursive enum layouts.
- Only `print` and `now` builtins lower to runtime calls.
- Host target triple only.
- No debug info.
- No multi-module codegen.
- No automatic invocation of `clang`.
- No native recursion-depth guard.
