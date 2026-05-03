const std = @import("std");
const ast = @import("ast.zig");
const import_driver = @import("import_driver.zig");
const type_check = @import("type_check.zig");

pub const CodegenErrorKind = enum {
    backend_disabled,
    builtin_not_supported,
    recursive_enum,
    infinite_instantiation,
    eq_unsupported_at_instantiation,
    llvm_verify_failed,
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
};

var last_error: ?CodegenError = null;

pub fn lastError() ?CodegenError {
    return last_error;
}

pub fn compile(
    gpa: std.mem.Allocator,
    files: []const import_driver.ParsedFile,
    module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,
    output_path: []const u8,
) !void {
    _ = gpa;
    _ = files;
    _ = module;
    _ = check_result;
    _ = output_path;
    last_error = .backend_disabled;
    return error.LlvmBackendDisabled;
}
