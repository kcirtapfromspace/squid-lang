const std = @import("std");
const ast = @import("ast.zig");
const codegen_error = @import("codegen_error.zig");
const import_driver = @import("import_driver.zig");
const type_check = @import("type_check.zig");

pub const CodegenErrorKind = codegen_error.CodegenErrorKind;
pub const CodegenError = codegen_error.CodegenError;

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
