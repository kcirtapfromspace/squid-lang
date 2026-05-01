# Result and FsError

Phase 8 adds two synthetic stdlib enums to every parsed module:

```squid
enum Result(T, E) {
    ok(T),
    err(E),
}

enum FsError {
    not_found,
    permission_denied,
    is_directory,
    not_directory,
    name_too_long,
    out_of_memory,
    io,
    too_many_open_files,
    too_many_open_files_system,
    symlink_loop,
    no_space,
    busy,
    file_too_large,
    no_device,
    already_exists,
    other,
}
```

`Result` and `FsError` are compiler-injected, not imported from source files.
They behave like ordinary enums for type checking, matching, interpretation,
LLVM layout, hover, and exhaustiveness. Formatter output and `squidc parse`
hide synthetic declarations so user modules remain stable.

## read_file

`read_file(a, path)` now has this signature:

```squid
read_file(a: allocator, path: str) !fs !alloc -> Result(str, FsError)
```

The success payload is allocator-owned and must be freed with the same allocator:

```squid
fn main() !fs !alloc -> i64 {
    let a = c_allocator()
    return match read_file(a, "data.txt") {
        Result.ok(contents) => {
            defer str_free(a, contents)
            str_len(contents)
        },
        Result.err(_) => 0,
    }
}
```

Filesystem failures return `Result.err(FsError.<variant>)`; they no longer print
`runtime error: fs_error` or exit. Allocator OOM while building the path buffer
or file buffer still traps as `runtime error: alloc_failed`.

## FsError Mapping

The variant order is ABI-significant. Codegen receives the C runtime's
`out_fs_tag` value and stores it directly as the `FsError` variant tag:

| Index | Variant |
|---:|---|
| 0 | `not_found` |
| 1 | `permission_denied` |
| 2 | `is_directory` |
| 3 | `not_directory` |
| 4 | `name_too_long` |
| 5 | `out_of_memory` |
| 6 | `io` |
| 7 | `too_many_open_files` |
| 8 | `too_many_open_files_system` |
| 9 | `symlink_loop` |
| 10 | `no_space` |
| 11 | `busy` |
| 12 | `file_too_large` |
| 13 | `no_device` |
| 14 | `already_exists` |
| 15 | `other` |

`FsError.other` is payload-less in v0. Unmapped platform error text is dropped;
this is less descriptive than Phase 6's fail-fast `strerror(errno)` output, but
keeps enum values ownership-free.

## Reserved Names

User code cannot redeclare `Result` or `FsError`. The diagnostic remains
`TYP_DECL_REDECLARED`; JSON includes `fields.reserved_by_stdlib: true` and omits
the synthetic first-declaration secondary span.

## Phase 8 Breaking Change

For Zig users of the compiler library, `BuiltinTypeRef` changed from a closed
primitive enum to a tagged union:

```zig
pub const BuiltinTypeRef = union(enum) {
    i64_,
    bool_,
    str_,
    allocator_,
    unit_,
    stdlib_enum: StdlibEnumRef,
};

pub const StdlibEnumRef = struct {
    name: []const u8,
    args: []const BuiltinTypeRef,
};
```

This is how `read_file` declares `Result(str, FsError)` without source-level
imports.
