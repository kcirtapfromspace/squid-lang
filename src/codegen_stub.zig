const std = @import("std");
const ast = @import("ast.zig");
const type_check = @import("type_check.zig");
const Span = @import("token.zig").Span;

pub const CodegenErrorKind = enum {
    backend_disabled,
    builtin_not_supported,
    recursive_enum,
    llvm_verify_failed,
};

pub const CodegenError = union(CodegenErrorKind) {
    backend_disabled,
    builtin_not_supported: struct { name: []const u8, span: Span },
    recursive_enum: struct { enum_name: []const u8, span: Span },
    llvm_verify_failed: struct { detail: []const u8 },
};

var last_error: ?CodegenError = null;

pub fn lastError() ?CodegenError {
    return last_error;
}

pub fn compile(
    gpa: std.mem.Allocator,
    source: []const u8,
    module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,
    output_path: []const u8,
) !void {
    _ = gpa;
    _ = source;
    _ = module;
    _ = check_result;
    _ = output_path;
    last_error = .backend_disabled;
    return error.LlvmBackendDisabled;
}
