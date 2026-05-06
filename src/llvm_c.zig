const std = @import("std");

const c = @cImport({
    @cInclude("llvm-c/Core.h");
    @cInclude("llvm-c/Analysis.h");
    @cInclude("llvm-c/BitWriter.h");
    @cInclude("llvm-c/Target.h");
    @cInclude("llvm-c/TargetMachine.h");
});

pub const LLVMContextRef = c.LLVMContextRef;
pub const LLVMModuleRef = c.LLVMModuleRef;
pub const LLVMTypeRef = c.LLVMTypeRef;
pub const LLVMValueRef = c.LLVMValueRef;
pub const LLVMBasicBlockRef = c.LLVMBasicBlockRef;
pub const LLVMBuilderRef = c.LLVMBuilderRef;
pub const LLVMTargetRef = c.LLVMTargetRef;
pub const LLVMTargetMachineRef = c.LLVMTargetMachineRef;
pub const LLVMTargetDataRef = c.LLVMTargetDataRef;
pub const LLVMIntPredicate = c.LLVMIntPredicate;
pub const LLVMRealPredicate = c.LLVMRealPredicate;

pub const int_eq = c.LLVMIntEQ;
pub const int_ne = c.LLVMIntNE;
pub const int_ult = c.LLVMIntULT;
pub const int_ule = c.LLVMIntULE;
pub const int_ugt = c.LLVMIntUGT;
pub const int_uge = c.LLVMIntUGE;
pub const int_slt = c.LLVMIntSLT;
pub const int_sle = c.LLVMIntSLE;
pub const int_sgt = c.LLVMIntSGT;
pub const int_sge = c.LLVMIntSGE;
pub const real_oeq = c.LLVMRealOEQ;
pub const real_olt = c.LLVMRealOLT;
pub const real_ole = c.LLVMRealOLE;
pub const real_ogt = c.LLVMRealOGT;
pub const real_oge = c.LLVMRealOGE;
pub const real_une = c.LLVMRealUNE;
pub const real_uno = c.LLVMRealUNO;

pub fn contextCreate() LLVMContextRef {
    return c.LLVMContextCreate();
}

pub fn contextDispose(ctx: LLVMContextRef) void {
    c.LLVMContextDispose(ctx);
}

pub fn moduleCreateWithNameInContext(name: [*:0]const u8, ctx: LLVMContextRef) LLVMModuleRef {
    return c.LLVMModuleCreateWithNameInContext(name, ctx);
}

pub fn disposeModule(module: LLVMModuleRef) void {
    c.LLVMDisposeModule(module);
}

pub fn createBuilderInContext(ctx: LLVMContextRef) LLVMBuilderRef {
    return c.LLVMCreateBuilderInContext(ctx);
}

pub fn disposeBuilder(builder: LLVMBuilderRef) void {
    c.LLVMDisposeBuilder(builder);
}

pub fn voidTypeInContext(ctx: LLVMContextRef) LLVMTypeRef {
    return c.LLVMVoidTypeInContext(ctx);
}

pub fn int1TypeInContext(ctx: LLVMContextRef) LLVMTypeRef {
    return c.LLVMInt1TypeInContext(ctx);
}

pub fn int8TypeInContext(ctx: LLVMContextRef) LLVMTypeRef {
    return c.LLVMInt8TypeInContext(ctx);
}

pub fn int32TypeInContext(ctx: LLVMContextRef) LLVMTypeRef {
    return c.LLVMInt32TypeInContext(ctx);
}

pub fn int64TypeInContext(ctx: LLVMContextRef) LLVMTypeRef {
    return c.LLVMInt64TypeInContext(ctx);
}

pub fn doubleTypeInContext(ctx: LLVMContextRef) LLVMTypeRef {
    return c.LLVMDoubleTypeInContext(ctx);
}

pub fn pointerTypeInContext(ctx: LLVMContextRef) LLVMTypeRef {
    return c.LLVMPointerTypeInContext(ctx, 0);
}

pub fn structTypeInContext(ctx: LLVMContextRef, fields: []const LLVMTypeRef, is_packed: bool) LLVMTypeRef {
    return c.LLVMStructTypeInContext(ctx, @constCast(fields.ptr), @intCast(fields.len), @intFromBool(is_packed));
}

pub fn structCreateNamed(ctx: LLVMContextRef, name: [*:0]const u8) LLVMTypeRef {
    return c.LLVMStructCreateNamed(ctx, name);
}

pub fn structSetBody(ty: LLVMTypeRef, fields: []const LLVMTypeRef, is_packed: bool) void {
    c.LLVMStructSetBody(ty, @constCast(fields.ptr), @intCast(fields.len), @intFromBool(is_packed));
}

pub fn arrayType(element: LLVMTypeRef, count: u32) LLVMTypeRef {
    return c.LLVMArrayType(element, @intCast(count));
}

pub fn functionType(return_type: LLVMTypeRef, params: []const LLVMTypeRef, variadic: bool) LLVMTypeRef {
    return c.LLVMFunctionType(return_type, @constCast(params.ptr), @intCast(params.len), @intFromBool(variadic));
}

pub fn addFunction(module: LLVMModuleRef, name: [*:0]const u8, fn_type: LLVMTypeRef) LLVMValueRef {
    return c.LLVMAddFunction(module, name, fn_type);
}

pub fn getNamedFunction(module: LLVMModuleRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMGetNamedFunction(module, name);
}

pub fn getParam(fn_value: LLVMValueRef, index: u32) LLVMValueRef {
    return c.LLVMGetParam(fn_value, @intCast(index));
}

pub fn setValueName(value: LLVMValueRef, name: []const u8) void {
    c.LLVMSetValueName2(value, name.ptr, name.len);
}

pub fn appendBasicBlockInContext(ctx: LLVMContextRef, fn_value: LLVMValueRef, name: [*:0]const u8) LLVMBasicBlockRef {
    return c.LLVMAppendBasicBlockInContext(ctx, fn_value, name);
}

pub fn positionBuilderAtEnd(builder: LLVMBuilderRef, block: LLVMBasicBlockRef) void {
    c.LLVMPositionBuilderAtEnd(builder, block);
}

pub fn positionBuilderBefore(builder: LLVMBuilderRef, inst: LLVMValueRef) void {
    c.LLVMPositionBuilderBefore(builder, inst);
}

pub fn getInsertBlock(builder: LLVMBuilderRef) LLVMBasicBlockRef {
    return c.LLVMGetInsertBlock(builder);
}

pub fn getBasicBlockTerminator(block: LLVMBasicBlockRef) LLVMValueRef {
    return c.LLVMGetBasicBlockTerminator(block);
}

pub fn instructionEraseFromParent(inst: LLVMValueRef) void {
    c.LLVMInstructionEraseFromParent(inst);
}

pub fn buildAlloca(builder: LLVMBuilderRef, ty: LLVMTypeRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildAlloca(builder, ty, name);
}

pub fn buildStore(builder: LLVMBuilderRef, value: LLVMValueRef, ptr: LLVMValueRef) LLVMValueRef {
    return c.LLVMBuildStore(builder, value, ptr);
}

pub fn buildLoad2(builder: LLVMBuilderRef, ty: LLVMTypeRef, ptr: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildLoad2(builder, ty, ptr, name);
}

pub fn buildCall2(builder: LLVMBuilderRef, fn_type: LLVMTypeRef, fn_value: LLVMValueRef, args: []const LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildCall2(builder, fn_type, fn_value, @constCast(args.ptr), @intCast(args.len), name);
}

pub fn buildStructGEP2(builder: LLVMBuilderRef, ty: LLVMTypeRef, ptr: LLVMValueRef, index: u32, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildStructGEP2(builder, ty, ptr, @intCast(index), name);
}

pub fn buildGEP2(builder: LLVMBuilderRef, ty: LLVMTypeRef, ptr: LLVMValueRef, indices: []const LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildGEP2(builder, ty, ptr, @constCast(indices.ptr), @intCast(indices.len), name);
}

pub fn buildInBoundsGEP2(builder: LLVMBuilderRef, ty: LLVMTypeRef, ptr: LLVMValueRef, indices: []const LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildInBoundsGEP2(builder, ty, ptr, @constCast(indices.ptr), @intCast(indices.len), name);
}

pub fn buildPointerCast(builder: LLVMBuilderRef, value: LLVMValueRef, ty: LLVMTypeRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildPointerCast(builder, value, ty, name);
}

pub fn buildPtrToInt(builder: LLVMBuilderRef, value: LLVMValueRef, ty: LLVMTypeRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildPtrToInt(builder, value, ty, name);
}

pub fn buildExtractValue(builder: LLVMBuilderRef, aggregate: LLVMValueRef, index: u32, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildExtractValue(builder, aggregate, @intCast(index), name);
}

pub fn buildInsertValue(builder: LLVMBuilderRef, aggregate: LLVMValueRef, value: LLVMValueRef, index: u32, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildInsertValue(builder, aggregate, value, @intCast(index), name);
}

pub fn buildICmp(builder: LLVMBuilderRef, pred: LLVMIntPredicate, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildICmp(builder, pred, lhs, rhs, name);
}

pub fn buildFCmp(builder: LLVMBuilderRef, pred: LLVMRealPredicate, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildFCmp(builder, pred, lhs, rhs, name);
}

pub fn buildAnd(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildAnd(builder, lhs, rhs, name);
}

pub fn buildOr(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildOr(builder, lhs, rhs, name);
}

pub fn buildXor(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildXor(builder, lhs, rhs, name);
}

pub fn buildShl(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildShl(builder, lhs, rhs, name);
}

pub fn buildAShr(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildAShr(builder, lhs, rhs, name);
}

pub fn buildLShr(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildLShr(builder, lhs, rhs, name);
}

pub fn buildSDiv(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildSDiv(builder, lhs, rhs, name);
}

pub fn buildUDiv(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildUDiv(builder, lhs, rhs, name);
}

pub fn buildFAdd(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildFAdd(builder, lhs, rhs, name);
}

pub fn buildFSub(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildFSub(builder, lhs, rhs, name);
}

pub fn buildFMul(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildFMul(builder, lhs, rhs, name);
}

pub fn buildFDiv(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildFDiv(builder, lhs, rhs, name);
}

pub fn buildSRem(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildSRem(builder, lhs, rhs, name);
}

pub fn buildURem(builder: LLVMBuilderRef, lhs: LLVMValueRef, rhs: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildURem(builder, lhs, rhs, name);
}

pub fn buildNot(builder: LLVMBuilderRef, value: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildNot(builder, value, name);
}

pub fn buildFNeg(builder: LLVMBuilderRef, value: LLVMValueRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildFNeg(builder, value, name);
}

pub fn buildSIToFP(builder: LLVMBuilderRef, value: LLVMValueRef, ty: LLVMTypeRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildSIToFP(builder, value, ty, name);
}

pub fn buildFPToSI(builder: LLVMBuilderRef, value: LLVMValueRef, ty: LLVMTypeRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildFPToSI(builder, value, ty, name);
}

pub fn buildZExt(builder: LLVMBuilderRef, value: LLVMValueRef, ty: LLVMTypeRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildZExt(builder, value, ty, name);
}

pub fn buildTrunc(builder: LLVMBuilderRef, value: LLVMValueRef, ty: LLVMTypeRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMBuildTrunc(builder, value, ty, name);
}

pub fn buildBr(builder: LLVMBuilderRef, dest: LLVMBasicBlockRef) LLVMValueRef {
    return c.LLVMBuildBr(builder, dest);
}

pub fn buildCondBr(builder: LLVMBuilderRef, cond: LLVMValueRef, then_block: LLVMBasicBlockRef, else_block: LLVMBasicBlockRef) LLVMValueRef {
    return c.LLVMBuildCondBr(builder, cond, then_block, else_block);
}

pub fn buildSwitch(builder: LLVMBuilderRef, value: LLVMValueRef, else_block: LLVMBasicBlockRef, cases: u32) LLVMValueRef {
    return c.LLVMBuildSwitch(builder, value, else_block, @intCast(cases));
}

pub fn addCase(switch_value: LLVMValueRef, on_value: LLVMValueRef, dest: LLVMBasicBlockRef) void {
    c.LLVMAddCase(switch_value, on_value, dest);
}

pub fn buildRet(builder: LLVMBuilderRef, value: LLVMValueRef) LLVMValueRef {
    return c.LLVMBuildRet(builder, value);
}

pub fn buildRetVoid(builder: LLVMBuilderRef) LLVMValueRef {
    return c.LLVMBuildRetVoid(builder);
}

pub fn buildUnreachable(builder: LLVMBuilderRef) LLVMValueRef {
    return c.LLVMBuildUnreachable(builder);
}

pub fn constInt(ty: LLVMTypeRef, value: u64, sign_extend: bool) LLVMValueRef {
    return c.LLVMConstInt(ty, value, @intFromBool(sign_extend));
}

pub fn constReal(ty: LLVMTypeRef, value: f64) LLVMValueRef {
    return c.LLVMConstReal(ty, value);
}

pub fn constNull(ty: LLVMTypeRef) LLVMValueRef {
    return c.LLVMConstNull(ty);
}

pub fn getUndef(ty: LLVMTypeRef) LLVMValueRef {
    return c.LLVMGetUndef(ty);
}

pub fn constStringInContext(ctx: LLVMContextRef, bytes: []const u8, dont_null_terminate: bool) LLVMValueRef {
    return c.LLVMConstStringInContext(ctx, bytes.ptr, @intCast(bytes.len), @intFromBool(dont_null_terminate));
}

pub fn addGlobal(module: LLVMModuleRef, ty: LLVMTypeRef, name: [*:0]const u8) LLVMValueRef {
    return c.LLVMAddGlobal(module, ty, name);
}

pub fn setInitializer(global: LLVMValueRef, value: LLVMValueRef) void {
    c.LLVMSetInitializer(global, value);
}

pub fn setGlobalConstant(global: LLVMValueRef, is_constant: bool) void {
    c.LLVMSetGlobalConstant(global, @intFromBool(is_constant));
}

pub fn setPrivateLinkage(value: LLVMValueRef) void {
    c.LLVMSetLinkage(value, c.LLVMPrivateLinkage);
}

pub fn initializeNativeTarget() bool {
    return c.LLVMInitializeNativeTarget() == 0;
}

pub fn initializeNativeAsmPrinter() bool {
    return c.LLVMInitializeNativeAsmPrinter() == 0;
}

pub fn getDefaultTargetTriple() [*c]u8 {
    return c.LLVMGetDefaultTargetTriple();
}

pub fn setTarget(module: LLVMModuleRef, triple: [*c]const u8) void {
    c.LLVMSetTarget(module, triple);
}

pub fn getTargetFromTriple(triple: [*c]const u8, target: *LLVMTargetRef, message: *[*c]u8) bool {
    return c.LLVMGetTargetFromTriple(triple, target, message) == 0;
}

pub fn createTargetMachine(target: LLVMTargetRef, triple: [*c]const u8) LLVMTargetMachineRef {
    return c.LLVMCreateTargetMachine(
        target,
        triple,
        "",
        "",
        c.LLVMCodeGenLevelDefault,
        c.LLVMRelocDefault,
        c.LLVMCodeModelDefault,
    );
}

pub fn disposeTargetMachine(machine: LLVMTargetMachineRef) void {
    c.LLVMDisposeTargetMachine(machine);
}

pub fn createTargetDataLayout(machine: LLVMTargetMachineRef) LLVMTargetDataRef {
    return c.LLVMCreateTargetDataLayout(machine);
}

pub fn disposeTargetData(data: LLVMTargetDataRef) void {
    c.LLVMDisposeTargetData(data);
}

pub fn copyStringRepOfTargetData(data: LLVMTargetDataRef) [*c]u8 {
    return c.LLVMCopyStringRepOfTargetData(data);
}

pub fn abiSizeOfType(data: LLVMTargetDataRef, ty: LLVMTypeRef) u64 {
    return c.LLVMABISizeOfType(data, ty);
}

pub fn setDataLayout(module: LLVMModuleRef, layout: [*c]const u8) void {
    c.LLVMSetDataLayout(module, layout);
}

pub fn verifyModule(allocator: std.mem.Allocator, module: LLVMModuleRef) !?[]const u8 {
    var message: [*c]u8 = null;
    if (c.LLVMVerifyModule(module, c.LLVMReturnStatusAction, &message) == 0) return null;
    defer if (message != null) c.LLVMDisposeMessage(message);
    if (message == null) return try allocator.dupe(u8, "LLVM verifier failed without a message");
    return try allocator.dupe(u8, std.mem.span(message));
}

pub fn printModuleToFile(module: LLVMModuleRef, path: [*:0]const u8, allocator: std.mem.Allocator) !?[]const u8 {
    var message: [*c]u8 = null;
    if (c.LLVMPrintModuleToFile(module, path, &message) == 0) return null;
    defer if (message != null) c.LLVMDisposeMessage(message);
    if (message == null) return try allocator.dupe(u8, "LLVMPrintModuleToFile failed without a message");
    return try allocator.dupe(u8, std.mem.span(message));
}

pub fn disposeMessage(message: [*c]u8) void {
    c.LLVMDisposeMessage(message);
}
