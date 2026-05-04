const import_driver = @import("import_driver.zig");

pub const CodegenErrorKind = enum {
    backend_disabled,
    builtin_not_supported,
    recursive_enum,
    infinite_instantiation,
    eq_unsupported_at_instantiation,
    llvm_verify_failed,
    c_emit_failed,
};

pub const CodegenError = union(CodegenErrorKind) {
    backend_disabled,
    builtin_not_supported: struct { name: []const u8, span: import_driver.FileSpan },
    recursive_enum: struct { enum_name: []const u8, span: import_driver.FileSpan },
    infinite_instantiation: struct {
        fn_name: []const u8,
        span: import_driver.FileSpan,
        depth: u32,
        chain: []const []const u8,
    },
    eq_unsupported_at_instantiation: struct {
        instantiated_type: []const u8,
        span: import_driver.FileSpan,
        fn_name: []const u8,
        type_args: []const []const u8,
    },
    llvm_verify_failed: struct { detail: []const u8 },
    c_emit_failed: struct { detail: []const u8 },
};
