const build_options = @import("build_options");
const std = @import("std");
const ast = @import("ast.zig");
const codegen_c = @import("codegen_c.zig");
const codegen_error = @import("codegen_error.zig");
const import_driver = @import("import_driver.zig");
const type_check = @import("type_check.zig");

pub const supported = build_options.with_llvm;

const llvm_impl = if (supported)
    @import("codegen_llvm.zig")
else
    @import("codegen_stub.zig");

pub const CodegenErrorKind = codegen_error.CodegenErrorKind;
pub const CodegenError = codegen_error.CodegenError;

var last_error: ?CodegenError = null;

pub fn lastError() ?CodegenError {
    return last_error;
}

pub fn compile_llvm(
    gpa: std.mem.Allocator,
    files: []const import_driver.ParsedFile,
    module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,
    output_path: []const u8,
) !void {
    last_error = null;
    llvm_impl.compile(gpa, files, module, check_result, output_path) catch |err| {
        last_error = llvm_impl.lastError();
        return err;
    };
}

pub fn compile_c(
    gpa: std.mem.Allocator,
    files: []const import_driver.ParsedFile,
    module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,
    output_path: []const u8,
) !void {
    last_error = null;
    codegen_c.compile(gpa, files, module, check_result, output_path) catch |err| {
        last_error = codegen_c.lastError();
        return err;
    };
}

pub const compile = compile_llvm;
