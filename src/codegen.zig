const build_options = @import("build_options");

pub const supported = build_options.with_llvm;

const impl = if (supported)
    @import("codegen_llvm.zig")
else
    @import("codegen_stub.zig");

pub const CodegenErrorKind = impl.CodegenErrorKind;
pub const CodegenError = impl.CodegenError;

pub const compile = impl.compile;
pub const lastError = impl.lastError;
