const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const codegen_error = @import("codegen_error.zig");
const effect_check = @import("effect_check.zig");
const import_driver = @import("import_driver.zig");
const llvm = @import("llvm_c.zig");
const type_check = @import("type_check.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;
const Type = type_check.Type;

pub const CodegenErrorKind = codegen_error.CodegenErrorKind;
pub const CodegenError = codegen_error.CodegenError;

var last_error: ?CodegenError = null;

pub fn lastError() ?CodegenError {
    return last_error;
}

pub fn compile(
    gpa: Allocator,
    files: []const import_driver.ParsedFile,
    module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,
    output_path: []const u8,
) !void {
    last_error = null;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();

    var cg = try Codegen.init(gpa, arena_state.allocator(), files, module, check_result);
    defer cg.deinit();
    try cg.compileModule(output_path);
}

const TypeUse = enum {
    value,
    return_,
};

const TypeParamContext = struct {
    decl_index: u32,
    names: []const ast.Ident,
    args: []const *const Type,
    self_type: ?*const Type = null,
};

const Binding = struct {
    name: []const u8,
    ty: *const Type,
    ptr: llvm.LLVMValueRef,
};

/// One pending `defer EXPR`. `binding_mark` is the `bindings.items.len` recorded
/// at registration time so we can restore the binding stack to the defer's
/// lexical scope before lowering, isolating outer-scope defers from inner-scope
/// shadows.
const DeferEntry = struct {
    expr: *const ast.Expr,
    binding_mark: u32,
};

const FnInfo = struct {
    decl_index: u32,
    decl: *const ast.FnDecl,
    param_types: []const *const Type,
    llvm_param_types: []const llvm.LLVMTypeRef,
    return_type: *const Type,
    llvm_return_type: llvm.LLVMTypeRef,
    fn_type: llvm.LLVMTypeRef,
    value: llvm.LLVMValueRef,
};

const ExternInfo = struct {
    decl_index: u32,
    decl: *const ast.ExternFnDecl,
    param_types: []const *const Type,
    return_type: *const Type,
    llvm_param_types: []const llvm.LLVMTypeRef,
    llvm_return_type: llvm.LLVMTypeRef,
    fn_type: llvm.LLVMTypeRef,
    value: llvm.LLVMValueRef,
};

const RuntimeFns = struct {
    c_allocator_type: llvm.LLVMTypeRef,
    c_allocator_value: llvm.LLVMValueRef,
    print_type: llvm.LLVMTypeRef,
    print_value: llvm.LLVMValueRef,
    now_type: llvm.LLVMTypeRef,
    now_value: llvm.LLVMValueRef,
    contract_violation_type: llvm.LLVMTypeRef,
    contract_violation_value: llvm.LLVMValueRef,
    integer_overflow_type: llvm.LLVMTypeRef,
    integer_overflow_value: llvm.LLVMValueRef,
    divide_by_zero_type: llvm.LLVMTypeRef,
    divide_by_zero_value: llvm.LLVMValueRef,
    division_overflow_type: llvm.LLVMTypeRef,
    division_overflow_value: llvm.LLVMValueRef,
    shift_out_of_range_type: llvm.LLVMTypeRef,
    shift_out_of_range_value: llvm.LLVMValueRef,
    str_eq_type: llvm.LLVMTypeRef,
    str_eq_value: llvm.LLVMValueRef,
    str_len_type: llvm.LLVMTypeRef,
    str_len_value: llvm.LLVMValueRef,
    str_at_type: llvm.LLVMTypeRef,
    str_at_value: llvm.LLVMValueRef,
    int_to_str_type: llvm.LLVMTypeRef,
    int_to_str_value: llvm.LLVMValueRef,
    str_concat_type: llvm.LLVMTypeRef,
    str_concat_value: llvm.LLVMValueRef,
    str_slice_type: llvm.LLVMTypeRef,
    str_slice_value: llvm.LLVMValueRef,
    str_free_type: llvm.LLVMTypeRef,
    str_free_value: llvm.LLVMValueRef,
    str_starts_with_type: llvm.LLVMTypeRef,
    str_starts_with_value: llvm.LLVMValueRef,
    str_ends_with_type: llvm.LLVMTypeRef,
    str_ends_with_value: llvm.LLVMValueRef,
    str_index_of_type: llvm.LLVMTypeRef,
    str_index_of_value: llvm.LLVMValueRef,
    str_hash_type: llvm.LLVMTypeRef,
    str_hash_value: llvm.LLVMValueRef,
    str_split_type: llvm.LLVMTypeRef,
    str_split_value: llvm.LLVMValueRef,
    str_to_int_type: llvm.LLVMTypeRef,
    str_to_int_value: llvm.LLVMValueRef,
    str_to_float_type: llvm.LLVMTypeRef,
    str_to_float_value: llvm.LLVMValueRef,
    float_inf_type: llvm.LLVMTypeRef,
    float_inf_value: llvm.LLVMValueRef,
    float_neg_inf_type: llvm.LLVMTypeRef,
    float_neg_inf_value: llvm.LLVMValueRef,
    float_nan_type: llvm.LLVMTypeRef,
    float_nan_value: llvm.LLVMValueRef,
    str_codepoint_at_type: llvm.LLVMTypeRef,
    str_codepoint_at_value: llvm.LLVMValueRef,
    str_codepoint_byte_count_type: llvm.LLVMTypeRef,
    str_codepoint_byte_count_value: llvm.LLVMValueRef,
    str_is_valid_utf8_type: llvm.LLVMTypeRef,
    str_is_valid_utf8_value: llvm.LLVMValueRef,
    str_codepoint_count_type: llvm.LLVMTypeRef,
    str_codepoint_count_value: llvm.LLVMValueRef,
    read_file_type: llvm.LLVMTypeRef,
    read_file_value: llvm.LLVMValueRef,
    write_file_type: llvm.LLVMTypeRef,
    write_file_value: llvm.LLVMValueRef,
    spawn_process_type: llvm.LLVMTypeRef,
    spawn_process_value: llvm.LLVMValueRef,
    vec_new_type: llvm.LLVMTypeRef,
    vec_new_value: llvm.LLVMValueRef,
    vec_push_type: llvm.LLVMTypeRef,
    vec_push_value: llvm.LLVMValueRef,
    vec_get_type: llvm.LLVMTypeRef,
    vec_get_value: llvm.LLVMValueRef,
    vec_len_type: llvm.LLVMTypeRef,
    vec_len_value: llvm.LLVMValueRef,
    vec_free_type: llvm.LLVMTypeRef,
    vec_free_value: llvm.LLVMValueRef,
    hashmap_new_type: llvm.LLVMTypeRef,
    hashmap_new_value: llvm.LLVMValueRef,
    hashmap_insert_type: llvm.LLVMTypeRef,
    hashmap_insert_value: llvm.LLVMValueRef,
    hashmap_get_type: llvm.LLVMTypeRef,
    hashmap_get_value: llvm.LLVMValueRef,
    hashmap_len_type: llvm.LLVMTypeRef,
    hashmap_len_value: llvm.LLVMValueRef,
    hashmap_free_type: llvm.LLVMTypeRef,
    hashmap_free_value: llvm.LLVMValueRef,
};

const VariantLayout = struct {
    payload_types: []const *const Type,
    payload_offsets: []const u32,
};

const EnumLayout = struct {
    ty: *const Type,
    llvm_type: llvm.LLVMTypeRef,
    payload_array_type: llvm.LLVMTypeRef,
    payload_words: u32,
    variants: []const VariantLayout,
};

const TypeCacheEntry = struct {
    ty: *const Type,
    llvm_type: llvm.LLVMTypeRef,
    layout: ?EnumLayout,
};

const EnumKey = struct {
    decl_index: u32,
    type_args: []const *const Type,
};

const FnKey = struct {
    decl_index: u32,
    type_args: []const *const Type,
};

const FnInstantiation = struct {
    key: FnKey,
    info: FnInfo,
    mangled_name: []const u8,
};

const ImplKey = struct {
    impl_decl_index: u32,
    method_name: []const u8,
    type_args: []const *const Type,
};

const ImplInstantiation = struct {
    key: ImplKey,
    info: FnInfo,
    mangled_name: []const u8,
};

const max_instantiation_depth: usize = 64;

const Codegen = struct {
    gpa: Allocator,
    arena: Allocator,
    files: []const import_driver.ParsedFile,
    source: []const u8,
    ast_module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,

    context: llvm.LLVMContextRef,
    llvm_module: llvm.LLVMModuleRef,
    builder: llvm.LLVMBuilderRef,
    entry_builder: llvm.LLVMBuilderRef,
    entry_alloca_sentinel: ?llvm.LLVMValueRef = null,
    current_fn: ?llvm.LLVMValueRef = null,
    current_return_type: ?*const Type = null,
    pending_ensures: []const ast.ContractClause = &.{},
    result_slot: ?Binding = null,
    use_arg_snapshots: bool = false,

    i1_ty: llvm.LLVMTypeRef,
    i8_ty: llvm.LLVMTypeRef,
    i32_ty: llvm.LLVMTypeRef,
    i64_ty: llvm.LLVMTypeRef,
    f64_ty: llvm.LLVMTypeRef,
    ptr_ty: llvm.LLVMTypeRef,
    void_ty: llvm.LLVMTypeRef,
    unit_ty: llvm.LLVMTypeRef,
    str_ty: llvm.LLVMTypeRef,
    closure_ty: llvm.LLVMTypeRef,

    i64_type: *const Type,
    u64_type: *const Type,
    f64_type: *const Type,
    bool_type: *const Type,
    str_type: *const Type,
    ptr_type: *const Type,
    allocator_type: *const Type,
    unit_type: *const Type,
    err_type: *const Type,

    bindings: std.ArrayList(Binding) = .empty,
    arg_snapshots: std.ArrayList(Binding) = .empty,
    defer_stack: std.ArrayListUnmanaged(DeferEntry) = .empty,
    fn_table: std.StringHashMap(FnInfo),
    extern_table: std.StringHashMap(ExternInfo),
    fn_table_generic: std.ArrayList(FnInstantiation) = .empty,
    impl_table: std.ArrayList(ImplInstantiation) = .empty,
    type_cache: std.ArrayList(TypeCacheEntry) = .empty,
    in_flight_enums: std.ArrayList(EnumKey) = .empty,
    in_flight_fns: std.ArrayList(FnKey) = .empty,
    in_flight_impls: std.ArrayList(ImplKey) = .empty,
    active_fn_decl_index: ?u32 = null,
    active_type_args: []const *const Type = &.{},
    current_decl: ?*const ast.FnDecl = null,
    current_decl_index: ?u32 = null,
    runtime: RuntimeFns,
    lambda_counter: u32 = 0,
    temp_index: u32 = 0,

    fn init(
        gpa: Allocator,
        arena: Allocator,
        files: []const import_driver.ParsedFile,
        ast_module: *const ast.Module,
        check_result: *const type_check.StaticCheckResult,
    ) !Codegen {
        const context = llvm.contextCreate();
        errdefer llvm.contextDispose(context);
        const llvm_module = llvm.moduleCreateWithNameInContext("squid", context);
        errdefer llvm.disposeModule(llvm_module);
        const builder = llvm.createBuilderInContext(context);
        errdefer llvm.disposeBuilder(builder);
        const entry_builder = llvm.createBuilderInContext(context);
        errdefer llvm.disposeBuilder(entry_builder);

        const ptr_ty = llvm.pointerTypeInContext(context);
        const i64_ty = llvm.int64TypeInContext(context);
        const str_fields = [_]llvm.LLVMTypeRef{ ptr_ty, i64_ty };
        const closure_fields = [_]llvm.LLVMTypeRef{ ptr_ty, ptr_ty };
        const unit_fields = [_]llvm.LLVMTypeRef{};

        var cg = Codegen{
            .gpa = gpa,
            .arena = arena,
            .files = files,
            .source = if (files.len > 0) files[0].source else "",
            .ast_module = ast_module,
            .check_result = check_result,
            .context = context,
            .llvm_module = llvm_module,
            .builder = builder,
            .entry_builder = entry_builder,
            .i1_ty = llvm.int1TypeInContext(context),
            .i8_ty = llvm.int8TypeInContext(context),
            .i32_ty = llvm.int32TypeInContext(context),
            .i64_ty = i64_ty,
            .f64_ty = llvm.doubleTypeInContext(context),
            .ptr_ty = ptr_ty,
            .void_ty = llvm.voidTypeInContext(context),
            .unit_ty = llvm.structTypeInContext(context, &unit_fields, false),
            .str_ty = llvm.structTypeInContext(context, &str_fields, false),
            .closure_ty = llvm.structTypeInContext(context, &closure_fields, false),
            .i64_type = undefined,
            .u64_type = undefined,
            .f64_type = undefined,
            .bool_type = undefined,
            .str_type = undefined,
            .ptr_type = undefined,
            .allocator_type = undefined,
            .unit_type = undefined,
            .err_type = undefined,
            .fn_table = std.StringHashMap(FnInfo).init(arena),
            .extern_table = std.StringHashMap(ExternInfo).init(arena),
            .runtime = undefined,
        };
        cg.i64_type = try cg.allocType(.i64_);
        cg.u64_type = try cg.allocType(.u64_);
        cg.f64_type = try cg.allocType(.f64_);
        cg.bool_type = try cg.allocType(.bool_);
        cg.str_type = try cg.allocType(.str_);
        cg.ptr_type = try cg.allocType(.ptr_);
        cg.allocator_type = try cg.allocType(.allocator_);
        cg.unit_type = try cg.allocType(.unit_);
        cg.err_type = try cg.allocType(.err_);
        cg.runtime = try cg.declareRuntimeFns();
        return cg;
    }

    fn deinit(self: *Codegen) void {
        llvm.disposeBuilder(self.entry_builder);
        llvm.disposeBuilder(self.builder);
        llvm.disposeModule(self.llvm_module);
        llvm.contextDispose(self.context);
    }

    fn fileSpanForDecl(self: *const Codegen, decl_index: u32, span: Span) import_driver.FileSpan {
        const file = if (decl_index < self.check_result.decl_files.len) self.check_result.decl_files[decl_index] else 0;
        return .{ .span = span, .file = file };
    }

    fn fileSpanForCurrentDecl(self: *const Codegen, span: Span) import_driver.FileSpan {
        if (self.current_decl_index) |decl_index| return self.fileSpanForDecl(decl_index, span);
        if (self.active_fn_decl_index) |decl_index| return self.fileSpanForDecl(decl_index, span);
        return .{ .span = span, .file = 0 };
    }

    fn compileModule(self: *Codegen, output_path: []const u8) !void {
        try self.declareUserFns();
        for (self.ast_module.decls) |*decl| {
            switch (decl.*) {
                .fn_ => |*fn_decl| {
                    if (fn_decl.type_params.len != 0) continue;
                    try self.lowerFn(fn_decl);
                },
                .impl => |*impl_decl| {
                    for (impl_decl.methods) |*method| {
                        if (method.type_params.len != 0) continue;
                        const impl_index = self.findImplDeclIndex(impl_decl) orelse unreachable;
                        _ = try self.instantiateImplMethod(@intCast(impl_index), method.name, &.{});
                    }
                },
                .extern_fn, .enum_, .trait_, .import => {},
            }
        }
        try self.setHostTargetAndLayout();
        if (try llvm.verifyModule(self.gpa, self.llvm_module)) |detail| {
            return self.fail(.{ .llvm_verify_failed = .{ .detail = detail } });
        }
        const output_z = try self.arena.dupeZ(u8, output_path);
        if (try llvm.printModuleToFile(self.llvm_module, output_z, self.gpa)) |detail| {
            return self.fail(.{ .llvm_verify_failed = .{ .detail = detail } });
        }
        try self.emitLinkSidecar(output_path);
    }

    fn declareRuntimeFns(self: *Codegen) !RuntimeFns {
        const void_params = [_]llvm.LLVMTypeRef{};
        const c_allocator_params = [_]llvm.LLVMTypeRef{};
        const print_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty };
        const now_params = [_]llvm.LLVMTypeRef{};
        const contract_params = [_]llvm.LLVMTypeRef{ self.i32_ty, self.i32_ty, self.i32_ty };
        const overflow_params = [_]llvm.LLVMTypeRef{ self.i32_ty, self.i32_ty };
        const str_eq_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.ptr_ty, self.i64_ty };
        const str_len_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty };
        const str_at_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.i64_ty, self.i32_ty, self.i32_ty };
        const int_to_str_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.i32_ty, self.i32_ty };
        const str_concat_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.i64_ty, self.ptr_ty, self.i64_ty, self.i32_ty, self.i32_ty };
        const str_slice_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.i64_ty, self.i64_ty, self.i64_ty, self.i32_ty, self.i32_ty };
        const str_free_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.i64_ty };
        const str_predicate_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.ptr_ty, self.i64_ty };
        const str_index_of_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.ptr_ty, self.i64_ty };
        const str_hash_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty };
        const str_split_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.i64_ty, self.ptr_ty, self.i64_ty, self.i32_ty, self.i32_ty };
        const str_to_int_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.ptr_ty };
        const str_to_float_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.ptr_ty };
        const float_const_params = [_]llvm.LLVMTypeRef{};
        const str_codepoint_at_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.i64_ty, self.ptr_ty };
        const str_codepoint_byte_count_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.i64_ty };
        const str_utf8_whole_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty };
        const read_file_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.i64_ty, self.ptr_ty, self.i32_ty, self.i32_ty };
        const write_file_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.i64_ty, self.ptr_ty, self.i64_ty, self.ptr_ty, self.i32_ty, self.i32_ty };
        const spawn_process_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.i32_ty, self.i32_ty };
        const vec_new_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.i32_ty, self.i32_ty };
        const vec_push_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.i32_ty, self.i32_ty };
        const vec_get_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.ptr_ty };
        const vec_len_params = [_]llvm.LLVMTypeRef{self.ptr_ty};
        const vec_free_params = [_]llvm.LLVMTypeRef{self.ptr_ty};
        const hashmap_new_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.i64_ty, self.i64_ty, self.i32_ty, self.i32_ty, self.i32_ty };
        const hashmap_insert_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.ptr_ty, self.i32_ty, self.i32_ty };
        const hashmap_get_params = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.ptr_ty };
        const hashmap_len_params = [_]llvm.LLVMTypeRef{self.ptr_ty};
        const hashmap_free_params = [_]llvm.LLVMTypeRef{self.ptr_ty};

        const c_allocator_type = llvm.functionType(self.ptr_ty, &c_allocator_params, false);
        const print_type = llvm.functionType(self.void_ty, &print_params, false);
        const now_type = llvm.functionType(self.i64_ty, &now_params, false);
        const contract_type = llvm.functionType(self.void_ty, &contract_params, false);
        const overflow_type = llvm.functionType(self.void_ty, &overflow_params, false);
        const str_eq_type = llvm.functionType(self.i32_ty, &str_eq_params, false);
        const str_len_type = llvm.functionType(self.i64_ty, &str_len_params, false);
        const str_at_type = llvm.functionType(self.i64_ty, &str_at_params, false);
        const int_to_str_type = llvm.functionType(self.str_ty, &int_to_str_params, false);
        const str_concat_type = llvm.functionType(self.str_ty, &str_concat_params, false);
        const str_slice_type = llvm.functionType(self.str_ty, &str_slice_params, false);
        const str_free_type = llvm.functionType(self.void_ty, &str_free_params, false);
        const str_predicate_type = llvm.functionType(self.i32_ty, &str_predicate_params, false);
        const str_index_of_type = llvm.functionType(self.i64_ty, &str_index_of_params, false);
        const str_hash_type = llvm.functionType(self.i64_ty, &str_hash_params, false);
        const str_split_type = llvm.functionType(self.ptr_ty, &str_split_params, false);
        const str_to_int_type = llvm.functionType(self.i64_ty, &str_to_int_params, false);
        const str_to_float_type = llvm.functionType(self.f64_ty, &str_to_float_params, false);
        const float_const_type = llvm.functionType(self.f64_ty, &float_const_params, false);
        const str_codepoint_at_type = llvm.functionType(self.i64_ty, &str_codepoint_at_params, false);
        const str_codepoint_byte_count_type = llvm.functionType(self.i64_ty, &str_codepoint_byte_count_params, false);
        const str_is_valid_utf8_type = llvm.functionType(self.i32_ty, &str_utf8_whole_params, false);
        const str_codepoint_count_type = llvm.functionType(self.i64_ty, &str_utf8_whole_params, false);
        const read_file_type = llvm.functionType(self.str_ty, &read_file_params, false);
        const write_file_type = llvm.functionType(self.void_ty, &write_file_params, false);
        const spawn_process_type = llvm.functionType(self.i64_ty, &spawn_process_params, false);
        const vec_new_type = llvm.functionType(self.ptr_ty, &vec_new_params, false);
        const vec_push_type = llvm.functionType(self.void_ty, &vec_push_params, false);
        const vec_get_type = llvm.functionType(self.i32_ty, &vec_get_params, false);
        const vec_len_type = llvm.functionType(self.i64_ty, &vec_len_params, false);
        const vec_free_type = llvm.functionType(self.void_ty, &vec_free_params, false);
        const hashmap_new_type = llvm.functionType(self.ptr_ty, &hashmap_new_params, false);
        const hashmap_insert_type = llvm.functionType(self.void_ty, &hashmap_insert_params, false);
        const hashmap_get_type = llvm.functionType(self.i32_ty, &hashmap_get_params, false);
        const hashmap_len_type = llvm.functionType(self.i64_ty, &hashmap_len_params, false);
        const hashmap_free_type = llvm.functionType(self.void_ty, &hashmap_free_params, false);
        _ = void_params;

        return .{
            .c_allocator_type = c_allocator_type,
            .c_allocator_value = llvm.addFunction(self.llvm_module, "squid_c_allocator", c_allocator_type),
            .print_type = print_type,
            .print_value = llvm.addFunction(self.llvm_module, "squid_print", print_type),
            .now_type = now_type,
            .now_value = llvm.addFunction(self.llvm_module, "squid_now", now_type),
            .contract_violation_type = contract_type,
            .contract_violation_value = llvm.addFunction(self.llvm_module, "squid_contract_violation", contract_type),
            .integer_overflow_type = overflow_type,
            .integer_overflow_value = llvm.addFunction(self.llvm_module, "squid_integer_overflow", overflow_type),
            .divide_by_zero_type = overflow_type,
            .divide_by_zero_value = llvm.addFunction(self.llvm_module, "squid_divide_by_zero", overflow_type),
            .division_overflow_type = overflow_type,
            .division_overflow_value = llvm.addFunction(self.llvm_module, "squid_division_overflow", overflow_type),
            .shift_out_of_range_type = overflow_type,
            .shift_out_of_range_value = llvm.addFunction(self.llvm_module, "squid_shift_out_of_range", overflow_type),
            .str_eq_type = str_eq_type,
            .str_eq_value = llvm.addFunction(self.llvm_module, "squid_str_eq", str_eq_type),
            .str_len_type = str_len_type,
            .str_len_value = llvm.addFunction(self.llvm_module, "squid_str_len", str_len_type),
            .str_at_type = str_at_type,
            .str_at_value = llvm.addFunction(self.llvm_module, "squid_str_at", str_at_type),
            .int_to_str_type = int_to_str_type,
            .int_to_str_value = llvm.addFunction(self.llvm_module, "squid_int_to_str", int_to_str_type),
            .str_concat_type = str_concat_type,
            .str_concat_value = llvm.addFunction(self.llvm_module, "squid_str_concat", str_concat_type),
            .str_slice_type = str_slice_type,
            .str_slice_value = llvm.addFunction(self.llvm_module, "squid_str_slice", str_slice_type),
            .str_free_type = str_free_type,
            .str_free_value = llvm.addFunction(self.llvm_module, "squid_str_free", str_free_type),
            .str_starts_with_type = str_predicate_type,
            .str_starts_with_value = llvm.addFunction(self.llvm_module, "squid_str_starts_with", str_predicate_type),
            .str_ends_with_type = str_predicate_type,
            .str_ends_with_value = llvm.addFunction(self.llvm_module, "squid_str_ends_with", str_predicate_type),
            .str_index_of_type = str_index_of_type,
            .str_index_of_value = llvm.addFunction(self.llvm_module, "squid_str_index_of", str_index_of_type),
            .str_hash_type = str_hash_type,
            .str_hash_value = llvm.addFunction(self.llvm_module, "squid_str_hash", str_hash_type),
            .str_split_type = str_split_type,
            .str_split_value = llvm.addFunction(self.llvm_module, "squid_str_split", str_split_type),
            .str_to_int_type = str_to_int_type,
            .str_to_int_value = llvm.addFunction(self.llvm_module, "squid_str_to_int", str_to_int_type),
            .str_to_float_type = str_to_float_type,
            .str_to_float_value = llvm.addFunction(self.llvm_module, "squid_str_to_float", str_to_float_type),
            .float_inf_type = float_const_type,
            .float_inf_value = llvm.addFunction(self.llvm_module, "squid_float_inf", float_const_type),
            .float_neg_inf_type = float_const_type,
            .float_neg_inf_value = llvm.addFunction(self.llvm_module, "squid_float_neg_inf", float_const_type),
            .float_nan_type = float_const_type,
            .float_nan_value = llvm.addFunction(self.llvm_module, "squid_float_nan", float_const_type),
            .str_codepoint_at_type = str_codepoint_at_type,
            .str_codepoint_at_value = llvm.addFunction(self.llvm_module, "squid_str_codepoint_at", str_codepoint_at_type),
            .str_codepoint_byte_count_type = str_codepoint_byte_count_type,
            .str_codepoint_byte_count_value = llvm.addFunction(self.llvm_module, "squid_str_codepoint_byte_count", str_codepoint_byte_count_type),
            .str_is_valid_utf8_type = str_is_valid_utf8_type,
            .str_is_valid_utf8_value = llvm.addFunction(self.llvm_module, "squid_str_is_valid_utf8", str_is_valid_utf8_type),
            .str_codepoint_count_type = str_codepoint_count_type,
            .str_codepoint_count_value = llvm.addFunction(self.llvm_module, "squid_str_codepoint_count", str_codepoint_count_type),
            .read_file_type = read_file_type,
            .read_file_value = llvm.addFunction(self.llvm_module, "squid_read_file", read_file_type),
            .write_file_type = write_file_type,
            .write_file_value = llvm.addFunction(self.llvm_module, "squid_write_file", write_file_type),
            .spawn_process_type = spawn_process_type,
            .spawn_process_value = llvm.addFunction(self.llvm_module, "squid_spawn_process", spawn_process_type),
            .vec_new_type = vec_new_type,
            .vec_new_value = llvm.addFunction(self.llvm_module, "squid_vec_new", vec_new_type),
            .vec_push_type = vec_push_type,
            .vec_push_value = llvm.addFunction(self.llvm_module, "squid_vec_push", vec_push_type),
            .vec_get_type = vec_get_type,
            .vec_get_value = llvm.addFunction(self.llvm_module, "squid_vec_get", vec_get_type),
            .vec_len_type = vec_len_type,
            .vec_len_value = llvm.addFunction(self.llvm_module, "squid_vec_len", vec_len_type),
            .vec_free_type = vec_free_type,
            .vec_free_value = llvm.addFunction(self.llvm_module, "squid_vec_free", vec_free_type),
            .hashmap_new_type = hashmap_new_type,
            .hashmap_new_value = llvm.addFunction(self.llvm_module, "squid_hashmap_new", hashmap_new_type),
            .hashmap_insert_type = hashmap_insert_type,
            .hashmap_insert_value = llvm.addFunction(self.llvm_module, "squid_hashmap_insert", hashmap_insert_type),
            .hashmap_get_type = hashmap_get_type,
            .hashmap_get_value = llvm.addFunction(self.llvm_module, "squid_hashmap_get", hashmap_get_type),
            .hashmap_len_type = hashmap_len_type,
            .hashmap_len_value = llvm.addFunction(self.llvm_module, "squid_hashmap_len", hashmap_len_type),
            .hashmap_free_type = hashmap_free_type,
            .hashmap_free_value = llvm.addFunction(self.llvm_module, "squid_hashmap_free", hashmap_free_type),
        };
    }

    fn declareUserFns(self: *Codegen) !void {
        for (self.ast_module.decls) |*decl| {
            switch (decl.*) {
                .extern_fn => |*extern_decl| {
                    var param_types = try self.arena.alloc(*const Type, extern_decl.params.len);
                    for (extern_decl.params, 0..) |param, i| {
                        param_types[i] = try self.resolveTypeExpr(param.type_ann, null);
                    }
                    const return_type = try self.resolveTypeExpr(extern_decl.return_type, null);
                    const llvm_param_types = try self.externLlvmParamTypes(param_types);
                    const llvm_return_type = try self.externLlvmReturnType(return_type);
                    const fn_type = llvm.functionType(llvm_return_type, llvm_param_types, false);
                    const symbol = try self.arena.dupeZ(u8, extern_decl.name);
                    const value = llvm.addFunction(self.llvm_module, symbol, fn_type);
                    try self.extern_table.put(extern_decl.name, .{
                        .decl_index = @intCast(self.findExternDeclIndex(extern_decl) orelse unreachable),
                        .decl = extern_decl,
                        .param_types = param_types,
                        .return_type = return_type,
                        .llvm_param_types = llvm_param_types,
                        .llvm_return_type = llvm_return_type,
                        .fn_type = fn_type,
                        .value = value,
                    });
                    continue;
                },
                else => {},
            }
            const fn_decl = switch (decl.*) {
                .fn_ => |*f| f,
                .extern_fn, .enum_, .trait_, .impl, .import => continue,
            };
            if (fn_decl.type_params.len != 0) continue;

            var param_types = try self.arena.alloc(*const Type, fn_decl.params.len);
            var llvm_param_types = try self.arena.alloc(llvm.LLVMTypeRef, fn_decl.params.len);
            for (fn_decl.params, 0..) |param, i| {
                param_types[i] = try self.resolveTypeExpr(param.type_ann, null);
                llvm_param_types[i] = try self.lowerType(param_types[i], .value);
            }
            const return_type = try self.resolveTypeExpr(fn_decl.return_type, null);
            const llvm_return_type = try self.lowerType(return_type, .return_);
            const fn_type = llvm.functionType(llvm_return_type, llvm_param_types, false);
            const symbol = try self.mangleFnName(fn_decl.name, &.{});
            const value = llvm.addFunction(self.llvm_module, symbol, fn_type);
            try self.fn_table.put(fn_decl.name, .{
                .decl_index = @intCast(self.findFnDeclIndex(fn_decl) orelse unreachable),
                .decl = fn_decl,
                .param_types = param_types,
                .llvm_param_types = llvm_param_types,
                .return_type = return_type,
                .llvm_return_type = llvm_return_type,
                .fn_type = fn_type,
                .value = value,
            });
        }
    }

    fn externLlvmParamTypes(self: *Codegen, param_types: []const *const Type) ![]const llvm.LLVMTypeRef {
        var lowered: std.ArrayList(llvm.LLVMTypeRef) = .empty;
        for (param_types) |param_ty| {
            const concrete = try self.substitute(param_ty);
            switch (concrete.*) {
                .str_ => {
                    try lowered.append(self.arena, self.ptr_ty);
                    try lowered.append(self.arena, self.i64_ty);
                },
                .bool_ => try lowered.append(self.arena, self.i8_ty),
                .ptr_ => try lowered.append(self.arena, self.ptr_ty),
                else => try lowered.append(self.arena, try self.lowerType(concrete, .value)),
            }
        }
        return lowered.toOwnedSlice(self.arena);
    }

    fn externLlvmReturnType(self: *Codegen, return_type: *const Type) !llvm.LLVMTypeRef {
        const concrete = try self.substitute(return_type);
        return switch (concrete.*) {
            .bool_ => self.i8_ty,
            .ptr_ => self.ptr_ty,
            else => try self.lowerType(concrete, .return_),
        };
    }

    fn lowerFn(self: *Codegen, decl: *const ast.FnDecl) !void {
        const fn_info = self.fn_table.get(decl.name) orelse unreachable;
        try self.lowerFnWithInfo(decl, fn_info);
    }

    fn lowerFnWithInfo(self: *Codegen, decl: *const ast.FnDecl, fn_info: FnInfo) !void {
        self.current_fn = fn_info.value;
        self.current_decl = decl;
        self.current_decl_index = fn_info.decl_index;
        self.current_return_type = fn_info.return_type;
        self.pending_ensures = decl.contracts;
        self.result_slot = null;
        self.bindings.clearRetainingCapacity();
        self.arg_snapshots.clearRetainingCapacity();
        self.defer_stack.clearRetainingCapacity();

        const entry = llvm.appendBasicBlockInContext(self.context, fn_info.value, "entry");
        llvm.positionBuilderAtEnd(self.builder, entry);
        llvm.positionBuilderAtEnd(self.entry_builder, entry);
        self.entry_alloca_sentinel = llvm.buildAlloca(self.entry_builder, self.i8_ty, "__alloca.sentinel");

        for (decl.params, fn_info.param_types, 0..) |param, param_ty, i| {
            const llvm_param = llvm.getParam(fn_info.value, @intCast(i));
            llvm.setValueName(llvm_param, param.name);
            const live_slot = try self.createAlloca(param_ty, param.name);
            const snapshot_name = try self.arena.dupeZ(u8, try std.fmt.allocPrint(self.arena, "args.{s}", .{param.name}));
            const snapshot_slot = try self.createAllocaNamed(param_ty, snapshot_name);
            _ = llvm.buildStore(self.builder, llvm_param, live_slot.ptr);
            _ = llvm.buildStore(self.builder, llvm_param, snapshot_slot.ptr);
            try self.bindings.append(self.arena, live_slot);
            try self.arg_snapshots.append(self.arena, snapshot_slot);
        }

        for (decl.contracts, 0..) |clause, i| {
            if (clause.kind != .requires_) continue;
            const previous = self.use_arg_snapshots;
            self.use_arg_snapshots = true;
            const cond = try self.lowerExpr(clause.expr);
            self.use_arg_snapshots = previous;
            try self.emitContractCheck(cond, 0, exprSpan(clause.expr), "req", @intCast(i));
        }

        try self.lowerBlock(decl.body);
        if (!self.currentBlockTerminated()) {
            if (isUnit(fn_info.return_type)) {
                _ = llvm.buildRetVoid(self.builder);
            } else {
                _ = llvm.buildUnreachable(self.builder);
            }
        }

        if (self.entry_alloca_sentinel) |sentinel| {
            llvm.instructionEraseFromParent(sentinel);
            self.entry_alloca_sentinel = null;
        }

        self.current_fn = null;
        self.current_decl = null;
        self.current_decl_index = null;
        self.current_return_type = null;
        self.pending_ensures = &.{};
        self.defer_stack.clearRetainingCapacity();
    }

    fn lowerBlock(self: *Codegen, block: ast.Block) anyerror!void {
        const mark = self.bindings.items.len;
        defer self.bindings.shrinkRetainingCapacity(mark);
        const defer_mark = self.defer_stack.items.len;
        defer self.defer_stack.shrinkRetainingCapacity(defer_mark);

        for (block.stmts) |stmt| {
            if (self.currentBlockTerminated()) break;
            try self.lowerStmt(stmt);
        }

        if (!self.currentBlockTerminated()) {
            try self.lowerDefersFrom(defer_mark);
        }
    }

    fn lowerStmt(self: *Codegen, stmt: ast.Stmt) !void {
        switch (stmt) {
            .let_ => |node| {
                const value = try self.lowerExpr(node.value);
                const ty = try self.substitute(self.check_result.typeOf(node.value) orelse self.err_type);
                const slot = try self.createAlloca(ty, node.name);
                _ = llvm.buildStore(self.builder, value, slot.ptr);
                try self.bindings.append(self.arena, slot);
            },
            .assign => |node| {
                const slot = self.lookupLive(node.target) orelse unreachable;
                const value = try self.lowerExpr(node.value);
                _ = llvm.buildStore(self.builder, value, slot.ptr);
            },
            .return_ => |node| try self.lowerReturn(node),
            .defer_ => |node| try self.defer_stack.append(self.arena, .{
                .expr = node.expr,
                .binding_mark = @intCast(self.bindings.items.len),
            }),
            .if_ => |node| try self.lowerIf(node),
            .while_ => |node| try self.lowerWhile(node),
            .expr => |node| {
                _ = try self.lowerExpr(node.expr);
            },
        }
    }

    fn lowerReturn(self: *Codegen, node: ast.ReturnStmt) !void {
        const return_type = self.current_return_type orelse unreachable;
        const value = try self.lowerExpr(node.value);
        var ret_value = value;
        var result_slot_for_return: ?Binding = null;

        if (self.pending_ensures.len != 0) {
            const result_slot = try self.createAllocaNamed(return_type, "result");
            result_slot_for_return = result_slot;
            _ = llvm.buildStore(self.builder, value, result_slot.ptr);
            const previous_result = self.result_slot;
            const previous_snapshots = self.use_arg_snapshots;
            self.result_slot = result_slot;
            self.use_arg_snapshots = true;
            defer {
                self.result_slot = previous_result;
                self.use_arg_snapshots = previous_snapshots;
            }

            for (self.pending_ensures, 0..) |clause, i| {
                if (clause.kind != .ensures_) continue;
                const cond = try self.lowerExpr(clause.expr);
                try self.emitContractCheck(cond, 1, exprSpan(clause.expr), "ens", @intCast(i));
            }
        }

        try self.lowerDefersFrom(0);

        if (result_slot_for_return) |slot| {
            if (!isUnit(return_type)) {
                ret_value = llvm.buildLoad2(self.builder, try self.lowerType(return_type, .value), slot.ptr, "result.ret");
            }
        }

        if (isUnit(return_type)) {
            _ = llvm.buildRetVoid(self.builder);
        } else {
            _ = llvm.buildRet(self.builder, ret_value);
        }
    }

    fn lowerDefersFrom(self: *Codegen, start: usize) !void {
        var i = self.defer_stack.items.len;
        while (i > start) {
            i -= 1;
            const entry = self.defer_stack.items[i];
            // Restore the binding stack to the defer's registration scope so
            // outer-scope defers don't see inner-scope `let` shadows that are
            // still in `self.bindings` (lowerReturn is called from inside the
            // inner-most lowerBlock, so its bindings haven't been popped yet).
            const saved_len = self.bindings.items.len;
            self.bindings.items.len = entry.binding_mark;
            _ = try self.lowerExpr(entry.expr);
            self.bindings.items.len = saved_len;
        }
    }

    fn lowerIf(self: *Codegen, node: ast.IfStmt) !void {
        const fn_value = self.current_fn orelse unreachable;
        const then_block = llvm.appendBasicBlockInContext(self.context, fn_value, "if.then");
        const else_block = llvm.appendBasicBlockInContext(self.context, fn_value, "if.else");
        const merge_block = llvm.appendBasicBlockInContext(self.context, fn_value, "if.end");
        const cond = try self.lowerExpr(node.cond);
        _ = llvm.buildCondBr(self.builder, cond, then_block, else_block);

        llvm.positionBuilderAtEnd(self.builder, then_block);
        try self.lowerBlock(node.then_block);
        if (!self.currentBlockTerminated()) _ = llvm.buildBr(self.builder, merge_block);

        llvm.positionBuilderAtEnd(self.builder, else_block);
        if (node.else_branch) |branch| {
            switch (branch) {
                .block => |block| try self.lowerBlock(block),
                .if_ => |nested| try self.lowerIf(nested.*),
            }
        }
        if (!self.currentBlockTerminated()) _ = llvm.buildBr(self.builder, merge_block);

        llvm.positionBuilderAtEnd(self.builder, merge_block);
    }

    fn lowerWhile(self: *Codegen, node: ast.WhileStmt) !void {
        const fn_value = self.current_fn orelse unreachable;
        const header = llvm.appendBasicBlockInContext(self.context, fn_value, "while.cond");
        const body = llvm.appendBasicBlockInContext(self.context, fn_value, "while.body");
        const exit = llvm.appendBasicBlockInContext(self.context, fn_value, "while.end");
        _ = llvm.buildBr(self.builder, header);

        llvm.positionBuilderAtEnd(self.builder, header);
        const cond = try self.lowerExpr(node.cond);
        _ = llvm.buildCondBr(self.builder, cond, body, exit);

        llvm.positionBuilderAtEnd(self.builder, body);
        try self.lowerBlock(node.body);
        if (!self.currentBlockTerminated()) _ = llvm.buildBr(self.builder, header);

        llvm.positionBuilderAtEnd(self.builder, exit);
    }

    fn lowerExpr(self: *Codegen, expr: *const ast.Expr) anyerror!llvm.LLVMValueRef {
        return switch (expr.*) {
            .int_lit => |node| llvm.constInt(self.i64_ty, node.value, !node.is_unsigned),
            .float_lit => |node| llvm.constReal(self.f64_ty, node.value),
            .bool_lit => |node| llvm.constInt(self.i1_ty, if (node.value) 1 else 0, false),
            .str_lit => |node| try self.lowerStrLiteral(node.value),
            .ident => |node| try self.lowerIdent(node.name),
            .result_ref => try self.lowerResultRef(),
            .lambda => |node| try self.lowerLambda(expr, node),
            .binary => |node| try self.lowerBinary(node),
            .unary => |node| try self.lowerUnary(node),
            .call => |node| try self.lowerCall(expr, node),
            .qualified_call => |node| try self.lowerQualifiedCall(expr, node),
            .variant_ctor => |node| try self.lowerVariantCtor(expr, node),
            .match_ => |node| try self.lowerMatch(expr, node),
        };
    }

    fn lowerLambda(self: *Codegen, expr: *const ast.Expr, node: ast.LambdaExpr) !llvm.LLVMValueRef {
        const info = self.check_result.lambda_construction.get(expr) orelse unreachable;
        const fn_ty = switch (info.fn_type.*) {
            .fn_ => |fn_ty| fn_ty,
            else => unreachable,
        };
        const id = self.lambda_counter;
        self.lambda_counter += 1;
        const symbol = try self.arena.dupeZ(u8, try std.fmt.allocPrint(self.arena, "sq_lambda_{d}", .{id}));

        const env_ty = try self.lambdaEnvType(symbol, info.captures);
        const thunk = try self.emitLambdaThunk(symbol, env_ty, node, fn_ty, info.captures);

        var env_ptr = llvm.constNull(self.ptr_ty);
        if (info.captures.len != 0) {
            const allocator_binding = self.findAllocatorForLambda(info.captures) orelse unreachable;
            const allocator_value = llvm.buildLoad2(self.builder, self.ptr_ty, allocator_binding.ptr, "lambda.alloc");
            const allocator_fields = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.ptr_ty };
            const allocator_ty = llvm.structTypeInContext(self.context, &allocator_fields, false);
            const alloc_field = llvm.buildStructGEP2(self.builder, allocator_ty, allocator_value, 0, "alloc.fn.ptr");
            const alloc_fn = llvm.buildLoad2(self.builder, self.ptr_ty, alloc_field, "alloc.fn");
            const alloc_params = [_]llvm.LLVMTypeRef{self.i64_ty};
            const alloc_fn_ty = llvm.functionType(self.ptr_ty, &alloc_params, false);
            // Use the LLVM-IR sizeof idiom: getelementptr T, null, 1 yields a
            // pointer at offset = stride(T) (i.e. sizeof(T) including alignment
            // padding). ptrtoint converts the offset to an i64. Avoids the
            // sum-of-field-sizes underallocation when env fields have mixed
            // alignment (e.g. bool then i64 = 9 bytes raw vs 16 bytes padded).
            const size_indices = [_]llvm.LLVMValueRef{self.constI64(1)};
            const size_ptr = llvm.buildInBoundsGEP2(self.builder, env_ty, llvm.constNull(self.ptr_ty), &size_indices, "lambda.env.size_ptr");
            const size = llvm.buildPtrToInt(self.builder, size_ptr, self.i64_ty, "lambda.env.size");
            env_ptr = llvm.buildCall2(self.builder, alloc_fn_ty, alloc_fn, &.{size}, "lambda.env");
            for (info.captures, 0..) |capture, i| {
                const captured = self.lookupLive(capture.name) orelse unreachable;
                const value = llvm.buildLoad2(self.builder, try self.lowerType(capture.ty, .value), captured.ptr, "capture.value");
                const field_ptr = llvm.buildStructGEP2(self.builder, env_ty, env_ptr, @intCast(i), "capture.ptr");
                _ = llvm.buildStore(self.builder, value, field_ptr);
            }
        }

        var closure = llvm.constNull(self.closure_ty);
        closure = llvm.buildInsertValue(self.builder, closure, thunk, 0, "closure.fn");
        closure = llvm.buildInsertValue(self.builder, closure, env_ptr, 1, "closure.env");
        return closure;
    }

    fn lambdaEnvType(self: *Codegen, symbol: [*:0]const u8, captures: []const type_check.LambdaCapture) !llvm.LLVMTypeRef {
        const name = try self.arena.dupeZ(u8, try std.fmt.allocPrint(self.arena, "{s}.env", .{std.mem.span(symbol)}));
        const env_ty = llvm.structCreateNamed(self.context, name);
        if (captures.len == 0) {
            const fields = [_]llvm.LLVMTypeRef{self.i8_ty};
            llvm.structSetBody(env_ty, &fields, false);
            return env_ty;
        }
        var fields = try self.arena.alloc(llvm.LLVMTypeRef, captures.len);
        for (captures, 0..) |capture, i| fields[i] = try self.lowerType(capture.ty, .value);
        llvm.structSetBody(env_ty, fields, false);
        return env_ty;
    }

    fn emitLambdaThunk(
        self: *Codegen,
        symbol: [*:0]const u8,
        env_ty: llvm.LLVMTypeRef,
        node: ast.LambdaExpr,
        fn_ty: type_check.FnType,
        captures: []const type_check.LambdaCapture,
    ) !llvm.LLVMValueRef {
        var param_types = try self.arena.alloc(llvm.LLVMTypeRef, 1 + fn_ty.params.len);
        param_types[0] = self.ptr_ty;
        for (fn_ty.params, 0..) |param_ty, i| param_types[i + 1] = try self.lowerType(param_ty, .value);
        const thunk_type = llvm.functionType(try self.lowerType(fn_ty.return_type, .return_), param_types, false);
        const thunk = llvm.addFunction(self.llvm_module, symbol, thunk_type);
        llvm.setPrivateLinkage(thunk);

        const saved_current_fn = self.current_fn;
        const saved_current_return_type = self.current_return_type;
        const saved_pending_ensures = self.pending_ensures;
        const saved_result_slot = self.result_slot;
        const saved_bindings = self.bindings;
        const saved_arg_snapshots = self.arg_snapshots;
        const saved_defer_stack = self.defer_stack;
        const saved_entry_alloca_sentinel = self.entry_alloca_sentinel;
        const saved_builder_block = if (saved_current_fn != null) llvm.getInsertBlock(self.builder) else null;
        const saved_entry_builder_block = if (saved_entry_alloca_sentinel != null) llvm.getInsertBlock(self.entry_builder) else null;
        self.current_fn = thunk;
        self.current_return_type = fn_ty.return_type;
        self.pending_ensures = &.{};
        self.result_slot = null;
        self.bindings = .empty;
        self.arg_snapshots = .empty;
        self.defer_stack = .empty;
        defer {
            self.current_fn = saved_current_fn;
            self.current_return_type = saved_current_return_type;
            self.pending_ensures = saved_pending_ensures;
            self.result_slot = saved_result_slot;
            self.bindings = saved_bindings;
            self.arg_snapshots = saved_arg_snapshots;
            self.defer_stack = saved_defer_stack;
            self.entry_alloca_sentinel = saved_entry_alloca_sentinel;
            if (saved_builder_block) |block| llvm.positionBuilderAtEnd(self.builder, block);
            if (saved_entry_builder_block) |block| llvm.positionBuilderAtEnd(self.entry_builder, block);
        }

        const entry = llvm.appendBasicBlockInContext(self.context, thunk, "entry");
        llvm.positionBuilderAtEnd(self.builder, entry);
        llvm.positionBuilderAtEnd(self.entry_builder, entry);
        self.entry_alloca_sentinel = llvm.buildAlloca(self.entry_builder, self.i8_ty, "__alloca.sentinel");

        const env_raw = llvm.getParam(thunk, 0);
        for (captures, 0..) |capture, i| {
            const slot = try self.createAlloca(capture.ty, capture.name);
            const field_ptr = llvm.buildStructGEP2(self.builder, env_ty, env_raw, @intCast(i), "env.capture.ptr");
            const value = llvm.buildLoad2(self.builder, try self.lowerType(capture.ty, .value), field_ptr, "env.capture");
            _ = llvm.buildStore(self.builder, value, slot.ptr);
            try self.bindings.append(self.arena, slot);
        }
        for (node.params, fn_ty.params, 0..) |param, param_ty, i| {
            const slot = try self.createAlloca(param_ty, param.name);
            const value = llvm.getParam(thunk, @intCast(i + 1));
            _ = llvm.buildStore(self.builder, value, slot.ptr);
            try self.bindings.append(self.arena, slot);
        }

        switch (node.body) {
            .expr => |body_expr| {
                if (isUnit(fn_ty.return_type)) {
                    _ = try self.lowerExpr(body_expr);
                    _ = llvm.buildRetVoid(self.builder);
                } else {
                    const value = try self.lowerExpr(body_expr);
                    _ = llvm.buildRet(self.builder, value);
                }
            },
            .block => |block| try self.lowerLambdaBlockBody(block, fn_ty.return_type),
        }
        if (!self.currentBlockTerminated()) {
            if (isUnit(fn_ty.return_type)) _ = llvm.buildRetVoid(self.builder) else _ = llvm.buildUnreachable(self.builder);
        }
        if (self.entry_alloca_sentinel) |sentinel| {
            llvm.instructionEraseFromParent(sentinel);
            self.entry_alloca_sentinel = null;
        }
        return thunk;
    }

    fn lowerLambdaBlockBody(self: *Codegen, block: ast.BlockArmBody, return_type: *const Type) !void {
        const mark = self.bindings.items.len;
        defer self.bindings.shrinkRetainingCapacity(mark);
        const defer_mark = self.defer_stack.items.len;
        defer self.defer_stack.shrinkRetainingCapacity(defer_mark);
        for (block.stmts) |stmt| {
            if (self.currentBlockTerminated()) break;
            try self.lowerStmt(stmt);
        }
        if (self.currentBlockTerminated()) return;
        if (isUnit(return_type)) {
            _ = try self.lowerExpr(block.value);
            try self.lowerDefersFrom(defer_mark);
            _ = llvm.buildRetVoid(self.builder);
        } else {
            const value = try self.lowerExpr(block.value);
            const slot = try self.createScratchAlloca(return_type, "lambda.ret");
            _ = llvm.buildStore(self.builder, value, slot.ptr);
            try self.lowerDefersFrom(defer_mark);
            const ret = llvm.buildLoad2(self.builder, try self.lowerType(return_type, .value), slot.ptr, "lambda.ret");
            _ = llvm.buildRet(self.builder, ret);
        }
    }

    fn lambdaEnvSizeBytes(self: *Codegen, captures: []const type_check.LambdaCapture) !u32 {
        var size: u32 = 0;
        for (captures) |capture| size += try self.abiSizeBytes(capture.ty);
        return @max(size, 1);
    }

    fn findAllocatorForLambda(self: *Codegen, captures: []const type_check.LambdaCapture) ?Binding {
        // Typecheck adds a synthetic capture pointing at the OUTERMOST fn's
        // first allocator parameter when the lambda needs allocation. The
        // reverse-scan fallback exists for the construction site of a nested
        // lambda where the synthetic capture's binding may not be live in the
        // enclosing thunk's local-binding table by the same name.
        // Codex Round 3 Important 1 noted this could pick the wrong allocator
        // when multiple allocator-typed bindings are in scope; in practice
        // typecheck's synthetic-capture-by-OUTERMOST-name path takes the first
        // loop, and the reverse-scan only fires for nested-thunk env-alloc
        // sites where binding-name lookup fails.
        for (captures) |capture| {
            if (!capture.synthetic) continue;
            if (self.lookupLive(capture.name)) |binding| return binding;
        }
        var i = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            if (type_check.equal(self.bindings.items[i].ty, self.allocator_type)) return self.bindings.items[i];
        }
        return null;
    }

    fn lowerIdent(self: *Codegen, name: []const u8) !llvm.LLVMValueRef {
        const binding = self.lookup(name) orelse unreachable;
        return llvm.buildLoad2(self.builder, try self.lowerType(binding.ty, .value), binding.ptr, "load");
    }

    fn lowerResultRef(self: *Codegen) !llvm.LLVMValueRef {
        const binding = self.result_slot orelse unreachable;
        return llvm.buildLoad2(self.builder, try self.lowerType(binding.ty, .value), binding.ptr, "result");
    }

    fn lowerBinary(self: *Codegen, node: ast.BinaryExpr) !llvm.LLVMValueRef {
        const lhs = try self.lowerExpr(node.lhs);
        const rhs = try self.lowerExpr(node.rhs);
        const lhs_ty = try self.substitute(self.check_result.typeOf(node.lhs) orelse self.err_type);
        const is_unsigned = lhs_ty.* == .u64_;
        if (lhs_ty.* == .f64_) {
            return switch (node.op) {
                .add => llvm.buildFAdd(self.builder, lhs, rhs, "fadd"),
                .sub => llvm.buildFSub(self.builder, lhs, rhs, "fsub"),
                .mul_ => llvm.buildFMul(self.builder, lhs, rhs, "fmul"),
                .div_ => llvm.buildFDiv(self.builder, lhs, rhs, "fdiv"),
                .lt => llvm.buildFCmp(self.builder, llvm.real_olt, lhs, rhs, "flt"),
                .lte => llvm.buildFCmp(self.builder, llvm.real_ole, lhs, rhs, "fle"),
                .gt => llvm.buildFCmp(self.builder, llvm.real_ogt, lhs, rhs, "fgt"),
                .gte => llvm.buildFCmp(self.builder, llvm.real_oge, lhs, rhs, "fge"),
                .eq => llvm.buildFCmp(self.builder, llvm.real_oeq, lhs, rhs, "feq"),
                .neq => llvm.buildFCmp(self.builder, llvm.real_une, lhs, rhs, "fneq"),
                .rem_, .bit_and_, .bit_or_, .bit_xor_, .shl_, .shr_, .lshr_ => unreachable,
            };
        }
        switch (node.op) {
            .add => return try self.emitOverflowIntrinsic(if (is_unsigned) "llvm.uadd.with.overflow.i64" else "llvm.sadd.with.overflow.i64", lhs, rhs, node.span),
            .sub => return try self.emitOverflowIntrinsic(if (is_unsigned) "llvm.usub.with.overflow.i64" else "llvm.ssub.with.overflow.i64", lhs, rhs, node.span),
            .mul_ => return try self.emitOverflowIntrinsic(if (is_unsigned) "llvm.umul.with.overflow.i64" else "llvm.smul.with.overflow.i64", lhs, rhs, node.span),
            .div_ => return self.emitCheckedDivRem(lhs, rhs, node.span, .div_, is_unsigned),
            .rem_ => return self.emitCheckedDivRem(lhs, rhs, node.span, .rem_, is_unsigned),
            .bit_and_ => return llvm.buildAnd(self.builder, lhs, rhs, "and"),
            .bit_or_ => return llvm.buildOr(self.builder, lhs, rhs, "or"),
            .bit_xor_ => return llvm.buildXor(self.builder, lhs, rhs, "xor"),
            .shl_ => return self.emitCheckedShift(lhs, rhs, node.span, .shl_, is_unsigned),
            .shr_ => return self.emitCheckedShift(lhs, rhs, node.span, .shr_, is_unsigned),
            .lshr_ => return self.emitCheckedShift(lhs, rhs, node.span, .lshr_, is_unsigned),
            .lt => return llvm.buildICmp(self.builder, if (is_unsigned) llvm.int_ult else llvm.int_slt, lhs, rhs, "lt"),
            .lte => return llvm.buildICmp(self.builder, if (is_unsigned) llvm.int_ule else llvm.int_sle, lhs, rhs, "lte"),
            .gt => return llvm.buildICmp(self.builder, if (is_unsigned) llvm.int_ugt else llvm.int_sgt, lhs, rhs, "gt"),
            .gte => return llvm.buildICmp(self.builder, if (is_unsigned) llvm.int_uge else llvm.int_sge, lhs, rhs, "gte"),
            .eq, .neq => {
                const ty = try self.substitute(self.check_result.typeOf(node.lhs) orelse self.err_type);
                if (!(try self.equalitySupported(ty))) {
                    return self.failEqualityUnsupported(ty, node.span);
                }
                const eq = try self.emitEquality(ty, lhs, rhs);
                if (node.op == .eq) return eq;
                return llvm.buildNot(self.builder, eq, "neq");
            },
        }
    }

    fn lowerUnary(self: *Codegen, node: ast.UnaryExpr) !llvm.LLVMValueRef {
        const value = try self.lowerExpr(node.operand);
        const value_ty = try self.substitute(self.check_result.typeOf(node.operand) orelse self.err_type);
        return switch (node.op) {
            .neg => blk: {
                if (value_ty.* == .f64_) break :blk llvm.buildFNeg(self.builder, value, "fneg");
                const zero = llvm.constInt(self.i64_ty, 0, false);
                break :blk try self.emitOverflowIntrinsic("llvm.ssub.with.overflow.i64", zero, value, node.span);
            },
            .bitnot => llvm.buildXor(self.builder, value, self.constI64(-1), "bitnot"),
        };
    }

    fn lowerCall(self: *Codegen, expr: *const ast.Expr, node: ast.CallExpr) !llvm.LLVMValueRef {
        var args = try self.arena.alloc(llvm.LLVMValueRef, node.args.len);
        for (node.args, 0..) |arg, i| args[i] = try self.lowerExpr(arg);

        if (self.check_result.closure_call_effects.get(expr) != null) {
            if (self.lookup(node.callee.name) != null) {
                return try self.emitClosureCall(node.callee.name, args);
            }
        }

        if (self.check_result.fn_call_instantiations.get(expr)) |instantiation| {
            var type_args = try self.arena.alloc(*const Type, instantiation.type_args.len);
            for (instantiation.type_args, 0..) |arg, i| {
                type_args[i] = try self.substitute(arg);
            }
            const fn_info = try self.instantiateFn(instantiation.callee_decl_index, type_args);
            const call = llvm.buildCall2(self.builder, fn_info.fn_type, fn_info.value, args, if (isUnit(fn_info.return_type)) "" else "call");
            if (isUnit(fn_info.return_type)) return llvm.getUndef(self.unit_ty);
            return call;
        }

        if (self.check_result.impl_call_instantiations.get(expr) != null) {
            return self.lowerImplCall(expr, args);
        }

        if (self.fn_table.get(node.callee.name)) |fn_info| {
            const call = llvm.buildCall2(self.builder, fn_info.fn_type, fn_info.value, args, if (isUnit(fn_info.return_type)) "" else "call");
            if (isUnit(fn_info.return_type)) return llvm.getUndef(self.unit_ty);
            return call;
        }

        if (self.extern_table.get(node.callee.name)) |extern_info| {
            return try self.emitExternCall(extern_info, args);
        }

        if (builtins.lookup(node.callee.name)) |_| {
            if (std.mem.eql(u8, node.callee.name, "c_allocator")) {
                const no_args = [_]llvm.LLVMValueRef{};
                return llvm.buildCall2(self.builder, self.runtime.c_allocator_type, self.runtime.c_allocator_value, &no_args, "c.allocator");
            }
            if (std.mem.eql(u8, node.callee.name, "null_ptr")) {
                return llvm.constNull(self.ptr_ty);
            }
            if (std.mem.eql(u8, node.callee.name, "ptr_eq")) {
                return llvm.buildICmp(self.builder, llvm.int_eq, args[0], args[1], "ptr.eq");
            }
            if (std.mem.eql(u8, node.callee.name, "ptr_is_null")) {
                return llvm.buildICmp(self.builder, llvm.int_eq, args[0], llvm.constNull(self.ptr_ty), "ptr.is.null");
            }
            if (std.mem.eql(u8, node.callee.name, "closure_free")) {
                const env_ptr = llvm.buildExtractValue(self.builder, args[1], 1, "closure.env");
                const has_env = llvm.buildICmp(self.builder, llvm.int_ne, env_ptr, llvm.constNull(self.ptr_ty), "closure.has.env");
                const fn_value = self.current_fn orelse unreachable;
                const free_block = llvm.appendBasicBlockInContext(self.context, fn_value, "closure.free");
                const done_block = llvm.appendBasicBlockInContext(self.context, fn_value, "closure.free.end");
                _ = llvm.buildCondBr(self.builder, has_env, free_block, done_block);

                llvm.positionBuilderAtEnd(self.builder, free_block);
                const allocator_fields = [_]llvm.LLVMTypeRef{ self.ptr_ty, self.ptr_ty, self.ptr_ty };
                const allocator_ty = llvm.structTypeInContext(self.context, &allocator_fields, false);
                const free_field = llvm.buildStructGEP2(self.builder, allocator_ty, args[0], 1, "free.fn.ptr");
                const free_fn = llvm.buildLoad2(self.builder, self.ptr_ty, free_field, "free.fn");
                const free_params = [_]llvm.LLVMTypeRef{self.ptr_ty};
                const free_fn_ty = llvm.functionType(self.void_ty, &free_params, false);
                _ = llvm.buildCall2(self.builder, free_fn_ty, free_fn, &.{env_ptr}, "");
                _ = llvm.buildBr(self.builder, done_block);

                llvm.positionBuilderAtEnd(self.builder, done_block);
                return llvm.getUndef(self.unit_ty);
            }
            if (std.mem.eql(u8, node.callee.name, "print")) {
                const ptr = llvm.buildExtractValue(self.builder, args[0], 0, "str.ptr");
                const len = llvm.buildExtractValue(self.builder, args[0], 1, "str.len");
                const runtime_args = [_]llvm.LLVMValueRef{ ptr, len };
                _ = llvm.buildCall2(self.builder, self.runtime.print_type, self.runtime.print_value, &runtime_args, "");
                return llvm.getUndef(self.unit_ty);
            }
            if (std.mem.eql(u8, node.callee.name, "now")) {
                const no_args = [_]llvm.LLVMValueRef{};
                return llvm.buildCall2(self.builder, self.runtime.now_type, self.runtime.now_value, &no_args, "now");
            }
            if (std.mem.eql(u8, node.callee.name, "u64_to_i64") or std.mem.eql(u8, node.callee.name, "i64_to_u64")) {
                return args[0];
            }
            if (std.mem.eql(u8, node.callee.name, "int_to_float")) {
                return llvm.buildSIToFP(self.builder, args[0], self.f64_ty, "int.to.float");
            }
            if (std.mem.eql(u8, node.callee.name, "float_to_int")) {
                return try self.lowerFloatToInt(expr, args[0]);
            }
            if (std.mem.eql(u8, node.callee.name, "f64_inf")) {
                const no_args = [_]llvm.LLVMValueRef{};
                return llvm.buildCall2(self.builder, self.runtime.float_inf_type, self.runtime.float_inf_value, &no_args, "f64.inf");
            }
            if (std.mem.eql(u8, node.callee.name, "f64_neg_inf")) {
                const no_args = [_]llvm.LLVMValueRef{};
                return llvm.buildCall2(self.builder, self.runtime.float_neg_inf_type, self.runtime.float_neg_inf_value, &no_args, "f64.neg.inf");
            }
            if (std.mem.eql(u8, node.callee.name, "f64_nan")) {
                const no_args = [_]llvm.LLVMValueRef{};
                return llvm.buildCall2(self.builder, self.runtime.float_nan_type, self.runtime.float_nan_value, &no_args, "f64.nan");
            }
            if (std.mem.eql(u8, node.callee.name, "str_len")) {
                const s = self.strParts(args[0]);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len };
                return llvm.buildCall2(self.builder, self.runtime.str_len_type, self.runtime.str_len_value, &runtime_args, "str.len");
            }
            if (std.mem.eql(u8, node.callee.name, "str_at")) {
                const s = self.strParts(args[0]);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len, args[1], self.constI32(node.span.start), self.constI32(node.span.end) };
                return llvm.buildCall2(self.builder, self.runtime.str_at_type, self.runtime.str_at_value, &runtime_args, "str.at");
            }
            if (std.mem.eql(u8, node.callee.name, "str_codepoint_at")) {
                const s = self.strParts(args[0]);
                const out_present = try self.createRawAlloca(self.i32_ty, "str.codepoint.present");
                _ = llvm.buildStore(self.builder, self.constI32(0), out_present);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len, args[1], out_present };
                const codepoint = llvm.buildCall2(self.builder, self.runtime.str_codepoint_at_type, self.runtime.str_codepoint_at_value, &runtime_args, "str.codepoint");
                const present = llvm.buildLoad2(self.builder, self.i32_ty, out_present, "str.codepoint.present.load");
                return try self.lowerStrCodepointAt(expr, codepoint, present);
            }
            if (std.mem.eql(u8, node.callee.name, "str_codepoint_byte_count")) {
                const s = self.strParts(args[0]);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len, args[1] };
                return llvm.buildCall2(self.builder, self.runtime.str_codepoint_byte_count_type, self.runtime.str_codepoint_byte_count_value, &runtime_args, "str.codepoint.width");
            }
            if (std.mem.eql(u8, node.callee.name, "str_is_valid_utf8")) {
                const s = self.strParts(args[0]);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len };
                const ret = llvm.buildCall2(self.builder, self.runtime.str_is_valid_utf8_type, self.runtime.str_is_valid_utf8_value, &runtime_args, "str.utf8.valid");
                return llvm.buildICmp(self.builder, llvm.int_ne, ret, self.constI32(0), "str.utf8.valid.bool");
            }
            if (std.mem.eql(u8, node.callee.name, "str_codepoint_count")) {
                const s = self.strParts(args[0]);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len };
                return llvm.buildCall2(self.builder, self.runtime.str_codepoint_count_type, self.runtime.str_codepoint_count_value, &runtime_args, "str.codepoint.count");
            }
            if (std.mem.eql(u8, node.callee.name, "int_to_str")) {
                const runtime_args = [_]llvm.LLVMValueRef{ args[0], args[1], self.constI32(node.span.start), self.constI32(node.span.end) };
                return llvm.buildCall2(self.builder, self.runtime.int_to_str_type, self.runtime.int_to_str_value, &runtime_args, "int.to.str");
            }
            if (std.mem.eql(u8, node.callee.name, "str_concat")) {
                const x = self.strParts(args[1]);
                const y = self.strParts(args[2]);
                const runtime_args = [_]llvm.LLVMValueRef{ args[0], x.ptr, x.len, y.ptr, y.len, self.constI32(node.span.start), self.constI32(node.span.end) };
                return llvm.buildCall2(self.builder, self.runtime.str_concat_type, self.runtime.str_concat_value, &runtime_args, "str.concat");
            }
            if (std.mem.eql(u8, node.callee.name, "str_slice")) {
                const s = self.strParts(args[1]);
                const runtime_args = [_]llvm.LLVMValueRef{ args[0], s.ptr, s.len, args[2], args[3], self.constI32(node.span.start), self.constI32(node.span.end) };
                return llvm.buildCall2(self.builder, self.runtime.str_slice_type, self.runtime.str_slice_value, &runtime_args, "str.slice");
            }
            if (std.mem.eql(u8, node.callee.name, "str_free")) {
                const s = self.strParts(args[1]);
                const runtime_args = [_]llvm.LLVMValueRef{ args[0], s.ptr, s.len };
                _ = llvm.buildCall2(self.builder, self.runtime.str_free_type, self.runtime.str_free_value, &runtime_args, "");
                return llvm.getUndef(self.unit_ty);
            }
            if (std.mem.eql(u8, node.callee.name, "str_starts_with")) {
                const s = self.strParts(args[0]);
                const prefix = self.strParts(args[1]);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len, prefix.ptr, prefix.len };
                const ret = llvm.buildCall2(self.builder, self.runtime.str_starts_with_type, self.runtime.str_starts_with_value, &runtime_args, "str.starts");
                return llvm.buildICmp(self.builder, llvm.int_ne, ret, self.constI32(0), "str.starts.bool");
            }
            if (std.mem.eql(u8, node.callee.name, "str_ends_with")) {
                const s = self.strParts(args[0]);
                const suffix = self.strParts(args[1]);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len, suffix.ptr, suffix.len };
                const ret = llvm.buildCall2(self.builder, self.runtime.str_ends_with_type, self.runtime.str_ends_with_value, &runtime_args, "str.ends");
                return llvm.buildICmp(self.builder, llvm.int_ne, ret, self.constI32(0), "str.ends.bool");
            }
            if (std.mem.eql(u8, node.callee.name, "str_index_of")) {
                const s = self.strParts(args[0]);
                const needle = self.strParts(args[1]);
                const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len, needle.ptr, needle.len };
                const index = llvm.buildCall2(self.builder, self.runtime.str_index_of_type, self.runtime.str_index_of_value, &runtime_args, "str.index");
                return try self.lowerStrIndexOf(expr, index);
            }
            if (std.mem.eql(u8, node.callee.name, "str_split")) {
                const src = self.strParts(args[1]);
                const sep = self.strParts(args[2]);
                const runtime_args = [_]llvm.LLVMValueRef{
                    args[0],
                    src.ptr,
                    src.len,
                    sep.ptr,
                    sep.len,
                    self.constI32(node.span.start),
                    self.constI32(node.span.end),
                };
                return llvm.buildCall2(self.builder, self.runtime.str_split_type, self.runtime.str_split_value, &runtime_args, "str.split");
            }
            if (std.mem.eql(u8, node.callee.name, "str_to_int")) {
                const s = self.strParts(args[0]);
                return try self.lowerStrToInt(expr, s);
            }
            if (std.mem.eql(u8, node.callee.name, "str_to_float")) {
                const s = self.strParts(args[0]);
                return try self.lowerStrToFloat(expr, s);
            }
            if (std.mem.eql(u8, node.callee.name, "read_file")) {
                const path = self.strParts(args[1]);
                return try self.lowerReadFile(expr, args[0], path, node.span);
            }
            if (std.mem.eql(u8, node.callee.name, "write_file")) {
                const path = self.strParts(args[1]);
                const contents = self.strParts(args[2]);
                return try self.lowerWriteFile(expr, args[0], path, contents, node.span);
            }
            if (std.mem.eql(u8, node.callee.name, "spawn_process")) {
                const runtime_args = [_]llvm.LLVMValueRef{
                    args[0],
                    args[1],
                    self.constI32(node.span.start),
                    self.constI32(node.span.end),
                };
                return llvm.buildCall2(self.builder, self.runtime.spawn_process_type, self.runtime.spawn_process_value, &runtime_args, "spawn.process");
            }
            if (std.mem.eql(u8, node.callee.name, "vec_new")) {
                const type_args = try self.collectionBuiltinTypeArgs(expr);
                const runtime_args = [_]llvm.LLVMValueRef{
                    args[0],
                    self.constI64(try self.abiSizeBytes(type_args[0])),
                    self.constI32(node.span.start),
                    self.constI32(node.span.end),
                };
                return llvm.buildCall2(self.builder, self.runtime.vec_new_type, self.runtime.vec_new_value, &runtime_args, "vec.new");
            }
            if (std.mem.eql(u8, node.callee.name, "vec_push")) {
                _ = try self.collectionBuiltinTypeArgs(expr);
                const elem_ptr = try self.valuePointer(self.check_result.typeOf(node.args[1]) orelse self.err_type, args[1], "vec.elem");
                const runtime_args = [_]llvm.LLVMValueRef{ args[0], elem_ptr, self.constI32(node.span.start), self.constI32(node.span.end) };
                _ = llvm.buildCall2(self.builder, self.runtime.vec_push_type, self.runtime.vec_push_value, &runtime_args, "");
                return llvm.getUndef(self.unit_ty);
            }
            if (std.mem.eql(u8, node.callee.name, "vec_get")) {
                const type_args = try self.collectionBuiltinTypeArgs(expr);
                return try self.lowerCollectionGet(
                    expr,
                    type_args[0],
                    self.runtime.vec_get_type,
                    self.runtime.vec_get_value,
                    &.{ args[0], args[1] },
                    "vec.get",
                );
            }
            if (std.mem.eql(u8, node.callee.name, "vec_len")) {
                _ = try self.collectionBuiltinTypeArgs(expr);
                const runtime_args = [_]llvm.LLVMValueRef{args[0]};
                return llvm.buildCall2(self.builder, self.runtime.vec_len_type, self.runtime.vec_len_value, &runtime_args, "vec.len");
            }
            if (std.mem.eql(u8, node.callee.name, "vec_free")) {
                _ = try self.collectionBuiltinTypeArgs(expr);
                const runtime_args = [_]llvm.LLVMValueRef{args[0]};
                _ = llvm.buildCall2(self.builder, self.runtime.vec_free_type, self.runtime.vec_free_value, &runtime_args, "");
                return llvm.getUndef(self.unit_ty);
            }
            if (std.mem.eql(u8, node.callee.name, "hashmap_new")) {
                const type_args = try self.collectionBuiltinTypeArgs(expr);
                const runtime_args = [_]llvm.LLVMValueRef{
                    args[0],
                    self.constI64(try self.abiSizeBytes(type_args[0])),
                    self.constI64(try self.abiSizeBytes(type_args[1])),
                    self.constI32(@intCast(hashMapKeyKind(type_args[0]))),
                    self.constI32(node.span.start),
                    self.constI32(node.span.end),
                };
                return llvm.buildCall2(self.builder, self.runtime.hashmap_new_type, self.runtime.hashmap_new_value, &runtime_args, "hashmap.new");
            }
            if (std.mem.eql(u8, node.callee.name, "hashmap_insert")) {
                _ = try self.collectionBuiltinTypeArgs(expr);
                const key_ptr = try self.valuePointer(self.check_result.typeOf(node.args[1]) orelse self.err_type, args[1], "hashmap.key");
                const value_ptr = try self.valuePointer(self.check_result.typeOf(node.args[2]) orelse self.err_type, args[2], "hashmap.value");
                const runtime_args = [_]llvm.LLVMValueRef{ args[0], key_ptr, value_ptr, self.constI32(node.span.start), self.constI32(node.span.end) };
                _ = llvm.buildCall2(self.builder, self.runtime.hashmap_insert_type, self.runtime.hashmap_insert_value, &runtime_args, "");
                return llvm.getUndef(self.unit_ty);
            }
            if (std.mem.eql(u8, node.callee.name, "hashmap_get")) {
                const type_args = try self.collectionBuiltinTypeArgs(expr);
                const key_ptr = try self.valuePointer(type_args[0], args[1], "hashmap.key");
                return try self.lowerCollectionGet(
                    expr,
                    type_args[1],
                    self.runtime.hashmap_get_type,
                    self.runtime.hashmap_get_value,
                    &.{ args[0], key_ptr },
                    "hashmap.get",
                );
            }
            if (std.mem.eql(u8, node.callee.name, "hashmap_len")) {
                _ = try self.collectionBuiltinTypeArgs(expr);
                const runtime_args = [_]llvm.LLVMValueRef{args[0]};
                return llvm.buildCall2(self.builder, self.runtime.hashmap_len_type, self.runtime.hashmap_len_value, &runtime_args, "hashmap.len");
            }
            if (std.mem.eql(u8, node.callee.name, "hashmap_free")) {
                _ = try self.collectionBuiltinTypeArgs(expr);
                const runtime_args = [_]llvm.LLVMValueRef{args[0]};
                _ = llvm.buildCall2(self.builder, self.runtime.hashmap_free_type, self.runtime.hashmap_free_value, &runtime_args, "");
                return llvm.getUndef(self.unit_ty);
            }
            if (std.mem.eql(u8, node.callee.name, "get")) {
                return self.fail(.{ .builtin_not_supported = .{ .name = node.callee.name, .span = self.fileSpanForCurrentDecl(node.span) } });
            }
        }

        unreachable;
    }

    fn emitExternCall(self: *Codegen, extern_info: ExternInfo, args: []const llvm.LLVMValueRef) !llvm.LLVMValueRef {
        var lowered_args: std.ArrayList(llvm.LLVMValueRef) = .empty;
        for (args, extern_info.param_types) |arg, param_ty| {
            const concrete = try self.substitute(param_ty);
            switch (concrete.*) {
                .str_ => {
                    try lowered_args.append(self.arena, llvm.buildExtractValue(self.builder, arg, 0, "ffi.str.ptr"));
                    try lowered_args.append(self.arena, llvm.buildExtractValue(self.builder, arg, 1, "ffi.str.len"));
                },
                .bool_ => try lowered_args.append(self.arena, llvm.buildZExt(self.builder, arg, self.i8_ty, "ffi.bool.arg")),
                else => try lowered_args.append(self.arena, arg),
            }
        }

        const call = llvm.buildCall2(
            self.builder,
            extern_info.fn_type,
            extern_info.value,
            lowered_args.items,
            if (isUnit(extern_info.return_type)) "" else "ffi.call",
        );
        if (isUnit(extern_info.return_type)) return llvm.getUndef(self.unit_ty);
        if (type_check.equal(extern_info.return_type, self.bool_type)) {
            return llvm.buildICmp(self.builder, llvm.int_ne, call, llvm.constInt(self.i8_ty, 0, false), "ffi.bool.ret");
        }
        return call;
    }

    fn lowerQualifiedCall(self: *Codegen, expr: *const ast.Expr, node: ast.QualifiedCallExpr) !llvm.LLVMValueRef {
        var args = try self.arena.alloc(llvm.LLVMValueRef, node.args.len);
        for (node.args, 0..) |arg, i| args[i] = try self.lowerExpr(arg);
        return self.lowerImplCall(expr, args);
    }

    fn lowerImplCall(self: *Codegen, expr: *const ast.Expr, args: []const llvm.LLVMValueRef) !llvm.LLVMValueRef {
        const inst = self.check_result.impl_call_instantiations.get(expr) orelse unreachable;
        const impl_decl_index = if (inst.key) |key|
            key.impl_decl_index
        else blk: {
            const receiver_type = try self.substitute(inst.receiver_type);
            break :blk (try self.findImplDeclIndexForTraitAndType(inst.trait_decl_index, receiver_type)) orelse unreachable;
        };
        const fn_info = try self.instantiateImplMethod(impl_decl_index, inst.method_name, &.{});
        const call = llvm.buildCall2(self.builder, fn_info.fn_type, fn_info.value, args, if (isUnit(fn_info.return_type)) "" else "impl.call");
        if (isUnit(fn_info.return_type)) return llvm.getUndef(self.unit_ty);
        return call;
    }

    fn emitClosureCall(self: *Codegen, callee_name: []const u8, args: []const llvm.LLVMValueRef) !llvm.LLVMValueRef {
        const binding = self.lookup(callee_name) orelse unreachable;
        const callee = llvm.buildLoad2(self.builder, self.closure_ty, binding.ptr, "closure.load");
        const fn_ty = switch ((try self.substitute(binding.ty)).*) {
            .fn_ => |fn_ty| fn_ty,
            else => unreachable,
        };
        const fn_ptr = llvm.buildExtractValue(self.builder, callee, 0, "closure.fn");
        const env_ptr = llvm.buildExtractValue(self.builder, callee, 1, "closure.env");

        var param_types = try self.arena.alloc(llvm.LLVMTypeRef, 1 + fn_ty.params.len);
        param_types[0] = self.ptr_ty;
        for (fn_ty.params, 0..) |param_ty, i| param_types[i + 1] = try self.lowerType(param_ty, .value);
        const call_ty = llvm.functionType(try self.lowerType(fn_ty.return_type, .return_), param_types, false);
        var call_args = try self.arena.alloc(llvm.LLVMValueRef, 1 + args.len);
        call_args[0] = env_ptr;
        for (args, 0..) |arg, i| call_args[i + 1] = arg;
        const call = llvm.buildCall2(self.builder, call_ty, fn_ptr, call_args, if (isUnit(fn_ty.return_type)) "" else "closure.call");
        if (isUnit(fn_ty.return_type)) return llvm.getUndef(self.unit_ty);
        return call;
    }

    const StrParts = struct {
        ptr: llvm.LLVMValueRef,
        len: llvm.LLVMValueRef,
    };

    fn strParts(self: *Codegen, value: llvm.LLVMValueRef) StrParts {
        return .{
            .ptr = llvm.buildExtractValue(self.builder, value, 0, "str.ptr"),
            .len = llvm.buildExtractValue(self.builder, value, 1, "str.len"),
        };
    }

    fn collectionBuiltinTypeArgs(self: *Codegen, expr: *const ast.Expr) ![]const *const Type {
        const inst = self.check_result.builtin_call_instantiations.get(expr) orelse unreachable;
        return self.substituteTypeArgs(inst.type_args);
    }

    fn substituteTypeArgs(self: *Codegen, type_args: []const *const Type) ![]const *const Type {
        var out = try self.arena.alloc(*const Type, type_args.len);
        for (type_args, 0..) |arg, i| {
            out[i] = try self.substitute(arg);
        }
        return out;
    }

    fn valuePointer(
        self: *Codegen,
        ty: *const Type,
        value: llvm.LLVMValueRef,
        name: []const u8,
    ) !llvm.LLVMValueRef {
        const concrete = try self.substitute(ty);
        if ((try self.abiSizeBytes(concrete)) == 0) return llvm.constNull(self.ptr_ty);
        const name_z = try self.arena.dupeZ(u8, name);
        const slot = try self.createScratchAlloca(concrete, name_z);
        _ = llvm.buildStore(self.builder, value, slot.ptr);
        return slot.ptr;
    }

    fn lowerCollectionGet(
        self: *Codegen,
        expr: *const ast.Expr,
        payload_ty: *const Type,
        fn_type: llvm.LLVMTypeRef,
        fn_value: llvm.LLVMValueRef,
        prefix_args: []const llvm.LLVMValueRef,
        name: [*:0]const u8,
    ) !llvm.LLVMValueRef {
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const result_slot = try self.createScratchAlloca(result_type, "collection.get.result");
        const out_ptr = if ((try self.abiSizeBytes(payload_ty)) == 0)
            llvm.constNull(self.ptr_ty)
        else
            (try self.createScratchAlloca(payload_ty, "collection.get.out")).ptr;

        var runtime_args = try self.arena.alloc(llvm.LLVMValueRef, prefix_args.len + 1);
        for (prefix_args, 0..) |arg, i| runtime_args[i] = arg;
        runtime_args[prefix_args.len] = out_ptr;
        const found_i32 = llvm.buildCall2(self.builder, fn_type, fn_value, runtime_args, name);
        const found = llvm.buildICmp(self.builder, llvm.int_ne, found_i32, self.constI32(0), "collection.found");

        const fn_current = self.current_fn orelse unreachable;
        const some_block = llvm.appendBasicBlockInContext(self.context, fn_current, "collection.some");
        const none_block = llvm.appendBasicBlockInContext(self.context, fn_current, "collection.none");
        const done_block = llvm.appendBasicBlockInContext(self.context, fn_current, "collection.end");
        _ = llvm.buildCondBr(self.builder, found, some_block, none_block);

        llvm.positionBuilderAtEnd(self.builder, some_block);
        const payload = if ((try self.abiSizeBytes(payload_ty)) == 0)
            llvm.getUndef(try self.lowerType(payload_ty, .value))
        else
            llvm.buildLoad2(self.builder, try self.lowerType(payload_ty, .value), out_ptr, "collection.payload");
        const some_payloads = [_]llvm.LLVMValueRef{payload};
        const some_value = try self.lowerVariantCtorRaw(result_type, self.constI32(0), 0, &some_payloads);
        _ = llvm.buildStore(self.builder, some_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, done_block);

        llvm.positionBuilderAtEnd(self.builder, none_block);
        const none_value = try self.lowerVariantCtorRaw(result_type, self.constI32(1), 1, &.{});
        _ = llvm.buildStore(self.builder, none_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, done_block);

        llvm.positionBuilderAtEnd(self.builder, done_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "collection.result");
    }

    fn lowerStrIndexOf(self: *Codegen, expr: *const ast.Expr, index: llvm.LLVMValueRef) !llvm.LLVMValueRef {
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const result_slot = try self.createScratchAlloca(result_type, "str.index.result");
        const found = llvm.buildICmp(self.builder, llvm.int_sge, index, self.constI64(0), "str.index.found");

        const fn_value = self.current_fn orelse unreachable;
        const some_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.index.some");
        const none_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.index.none");
        const done_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.index.end");
        _ = llvm.buildCondBr(self.builder, found, some_block, none_block);

        llvm.positionBuilderAtEnd(self.builder, some_block);
        const some_payloads = [_]llvm.LLVMValueRef{index};
        const some_value = try self.lowerVariantCtorRaw(result_type, self.constI32(0), 0, &some_payloads);
        _ = llvm.buildStore(self.builder, some_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, done_block);

        llvm.positionBuilderAtEnd(self.builder, none_block);
        const none_value = try self.lowerVariantCtorRaw(result_type, self.constI32(1), 1, &.{});
        _ = llvm.buildStore(self.builder, none_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, done_block);

        llvm.positionBuilderAtEnd(self.builder, done_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "str.index.result");
    }

    fn lowerStrCodepointAt(self: *Codegen, expr: *const ast.Expr, codepoint: llvm.LLVMValueRef, present: llvm.LLVMValueRef) !llvm.LLVMValueRef {
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const result_slot = try self.createScratchAlloca(result_type, "str.codepoint.result");
        const found = llvm.buildICmp(self.builder, llvm.int_ne, present, self.constI32(0), "str.codepoint.found");

        const fn_value = self.current_fn orelse unreachable;
        const some_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.codepoint.some");
        const none_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.codepoint.none");
        const done_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.codepoint.end");
        _ = llvm.buildCondBr(self.builder, found, some_block, none_block);

        llvm.positionBuilderAtEnd(self.builder, some_block);
        const some_payloads = [_]llvm.LLVMValueRef{codepoint};
        const some_value = try self.lowerVariantCtorRaw(result_type, self.constI32(0), 0, &some_payloads);
        _ = llvm.buildStore(self.builder, some_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, done_block);

        llvm.positionBuilderAtEnd(self.builder, none_block);
        const none_value = try self.lowerVariantCtorRaw(result_type, self.constI32(1), 1, &.{});
        _ = llvm.buildStore(self.builder, none_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, done_block);

        llvm.positionBuilderAtEnd(self.builder, done_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "str.codepoint.result");
    }

    fn lowerFloatToInt(self: *Codegen, expr: *const ast.Expr, value: llvm.LLVMValueRef) !llvm.LLVMValueRef {
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const num_error_type = switch (result_type.*) {
            .enum_ => |enum_ty| enum_ty.type_args[1],
            else => unreachable,
        };
        const result_slot = try self.createScratchAlloca(result_type, "float.to.int.result");
        const fn_value = self.current_fn orelse unreachable;

        const nan_block = llvm.appendBasicBlockInContext(self.context, fn_value, "float.to.int.nan");
        const overflow_check_block = llvm.appendBasicBlockInContext(self.context, fn_value, "float.to.int.overflow.check");
        const overflow_block = llvm.appendBasicBlockInContext(self.context, fn_value, "float.to.int.overflow");
        const underflow_check_block = llvm.appendBasicBlockInContext(self.context, fn_value, "float.to.int.underflow.check");
        const underflow_block = llvm.appendBasicBlockInContext(self.context, fn_value, "float.to.int.underflow");
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_value, "float.to.int.ok");
        const after_block = llvm.appendBasicBlockInContext(self.context, fn_value, "float.to.int.end");

        const is_nan = llvm.buildFCmp(self.builder, llvm.real_uno, value, value, "float.is.nan");
        _ = llvm.buildCondBr(self.builder, is_nan, nan_block, overflow_check_block);

        llvm.positionBuilderAtEnd(self.builder, nan_block);
        try self.storeNumErrorResult(result_slot.ptr, result_type, num_error_type, 0);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, overflow_check_block);
        const overflow_limit = llvm.constReal(self.f64_ty, 9223372036854775808.0);
        const is_overflow = llvm.buildFCmp(self.builder, llvm.real_oge, value, overflow_limit, "float.is.overflow");
        _ = llvm.buildCondBr(self.builder, is_overflow, overflow_block, underflow_check_block);

        llvm.positionBuilderAtEnd(self.builder, overflow_block);
        try self.storeNumErrorResult(result_slot.ptr, result_type, num_error_type, 1);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, underflow_check_block);
        const underflow_limit = llvm.constReal(self.f64_ty, -9223372036854775808.0);
        const is_underflow = llvm.buildFCmp(self.builder, llvm.real_olt, value, underflow_limit, "float.is.underflow");
        _ = llvm.buildCondBr(self.builder, is_underflow, underflow_block, ok_block);

        llvm.positionBuilderAtEnd(self.builder, underflow_block);
        try self.storeNumErrorResult(result_slot.ptr, result_type, num_error_type, 2);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
        const parsed = llvm.buildFPToSI(self.builder, value, self.i64_ty, "float.to.int");
        const ok_payloads = [_]llvm.LLVMValueRef{parsed};
        const ok_value = try self.lowerVariantCtorRaw(result_type, self.constI32(0), 0, &ok_payloads);
        _ = llvm.buildStore(self.builder, ok_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, after_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "float.to.int.result");
    }

    fn storeNumErrorResult(
        self: *Codegen,
        result_ptr: llvm.LLVMValueRef,
        result_type: *const Type,
        num_error_type: *const Type,
        variant_index: u32,
    ) !void {
        const num_value = try self.lowerVariantCtorRaw(num_error_type, self.constI32(@intCast(variant_index)), variant_index, &.{});
        const err_payloads = [_]llvm.LLVMValueRef{num_value};
        const err_value = try self.lowerVariantCtorRaw(result_type, self.constI32(1), 1, &err_payloads);
        _ = llvm.buildStore(self.builder, err_value, result_ptr);
    }

    fn lowerStrToInt(self: *Codegen, expr: *const ast.Expr, s: StrParts) !llvm.LLVMValueRef {
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const num_error_type = switch (result_type.*) {
            .enum_ => |enum_ty| enum_ty.type_args[1],
            else => unreachable,
        };
        const result_slot = try self.createScratchAlloca(result_type, "str.to.int.result");
        const out_tag = try self.createRawAlloca(self.i32_ty, "str.to.int.tag");
        _ = llvm.buildStore(self.builder, self.constI32Signed(-1), out_tag);

        const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len, out_tag };
        const parsed = llvm.buildCall2(self.builder, self.runtime.str_to_int_type, self.runtime.str_to_int_value, &runtime_args, "str.to.int");
        const tag = llvm.buildLoad2(self.builder, self.i32_ty, out_tag, "num.tag");
        const is_err = llvm.buildICmp(self.builder, llvm.int_sge, tag, self.constI32(0), "num.is.err");

        const fn_value = self.current_fn orelse unreachable;
        const err_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.to.int.err");
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.to.int.ok");
        const after_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.to.int.end");
        _ = llvm.buildCondBr(self.builder, is_err, err_block, ok_block);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
        const ok_payloads = [_]llvm.LLVMValueRef{parsed};
        const ok_value = try self.lowerVariantCtorRaw(result_type, self.constI32(0), 0, &ok_payloads);
        _ = llvm.buildStore(self.builder, ok_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, err_block);
        const num_value = try self.lowerVariantCtorRaw(num_error_type, tag, null, &.{});
        const err_payloads = [_]llvm.LLVMValueRef{num_value};
        const err_value = try self.lowerVariantCtorRaw(result_type, self.constI32(1), 1, &err_payloads);
        _ = llvm.buildStore(self.builder, err_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, after_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "str.to.int.result");
    }

    fn lowerStrToFloat(self: *Codegen, expr: *const ast.Expr, s: StrParts) !llvm.LLVMValueRef {
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const num_error_type = switch (result_type.*) {
            .enum_ => |enum_ty| enum_ty.type_args[1],
            else => unreachable,
        };
        const result_slot = try self.createScratchAlloca(result_type, "str.to.float.result");
        const out_tag = try self.createRawAlloca(self.i32_ty, "str.to.float.tag");
        _ = llvm.buildStore(self.builder, self.constI32Signed(-1), out_tag);

        const runtime_args = [_]llvm.LLVMValueRef{ s.ptr, s.len, out_tag };
        const parsed = llvm.buildCall2(self.builder, self.runtime.str_to_float_type, self.runtime.str_to_float_value, &runtime_args, "str.to.float");
        const tag = llvm.buildLoad2(self.builder, self.i32_ty, out_tag, "num.tag");
        const is_err = llvm.buildICmp(self.builder, llvm.int_sge, tag, self.constI32(0), "num.is.err");

        const fn_value = self.current_fn orelse unreachable;
        const err_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.to.float.err");
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.to.float.ok");
        const after_block = llvm.appendBasicBlockInContext(self.context, fn_value, "str.to.float.end");
        _ = llvm.buildCondBr(self.builder, is_err, err_block, ok_block);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
        const ok_payloads = [_]llvm.LLVMValueRef{parsed};
        const ok_value = try self.lowerVariantCtorRaw(result_type, self.constI32(0), 0, &ok_payloads);
        _ = llvm.buildStore(self.builder, ok_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, err_block);
        const num_value = try self.lowerVariantCtorRaw(num_error_type, tag, null, &.{});
        const err_payloads = [_]llvm.LLVMValueRef{num_value};
        const err_value = try self.lowerVariantCtorRaw(result_type, self.constI32(1), 1, &err_payloads);
        _ = llvm.buildStore(self.builder, err_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, after_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "str.to.float.result");
    }

    fn lowerReadFile(
        self: *Codegen,
        expr: *const ast.Expr,
        allocator_value: llvm.LLVMValueRef,
        path: StrParts,
        span: Span,
    ) !llvm.LLVMValueRef {
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const fs_error_type = switch (result_type.*) {
            .enum_ => |enum_ty| enum_ty.type_args[1],
            else => unreachable,
        };
        const result_slot = try self.createScratchAlloca(result_type, "read.result");
        const out_tag = try self.createRawAlloca(self.i32_ty, "read.fs.tag");
        _ = llvm.buildStore(self.builder, self.constI32Signed(-1), out_tag);

        const runtime_args = [_]llvm.LLVMValueRef{
            allocator_value,
            path.ptr,
            path.len,
            out_tag,
            self.constI32(span.start),
            self.constI32(span.end),
        };
        const contents = llvm.buildCall2(self.builder, self.runtime.read_file_type, self.runtime.read_file_value, &runtime_args, "read.file");
        const fs_tag = llvm.buildLoad2(self.builder, self.i32_ty, out_tag, "fs.tag");
        const is_err = llvm.buildICmp(self.builder, llvm.int_sge, fs_tag, self.constI32(0), "fs.is.err");

        const fn_value = self.current_fn orelse unreachable;
        const err_block = llvm.appendBasicBlockInContext(self.context, fn_value, "read.err");
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_value, "read.ok");
        const after_block = llvm.appendBasicBlockInContext(self.context, fn_value, "read.end");
        _ = llvm.buildCondBr(self.builder, is_err, err_block, ok_block);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
        const ok_payloads = [_]llvm.LLVMValueRef{contents};
        const ok_value = try self.lowerVariantCtorRaw(result_type, self.constI32(0), 0, &ok_payloads);
        _ = llvm.buildStore(self.builder, ok_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, err_block);
        const fs_value = try self.lowerVariantCtorRaw(fs_error_type, fs_tag, null, &.{});
        const err_payloads = [_]llvm.LLVMValueRef{fs_value};
        const err_value = try self.lowerVariantCtorRaw(result_type, self.constI32(1), 1, &err_payloads);
        _ = llvm.buildStore(self.builder, err_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, after_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "read.result");
    }

    fn lowerWriteFile(
        self: *Codegen,
        expr: *const ast.Expr,
        allocator_value: llvm.LLVMValueRef,
        path: StrParts,
        contents: StrParts,
        span: Span,
    ) !llvm.LLVMValueRef {
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const fs_error_type = switch (result_type.*) {
            .enum_ => |enum_ty| enum_ty.type_args[1],
            else => unreachable,
        };
        const result_slot = try self.createScratchAlloca(result_type, "write.result");
        const out_tag = try self.createRawAlloca(self.i32_ty, "write.fs.tag");
        _ = llvm.buildStore(self.builder, self.constI32Signed(-1), out_tag);

        const runtime_args = [_]llvm.LLVMValueRef{
            allocator_value,
            path.ptr,
            path.len,
            contents.ptr,
            contents.len,
            out_tag,
            self.constI32(span.start),
            self.constI32(span.end),
        };
        _ = llvm.buildCall2(self.builder, self.runtime.write_file_type, self.runtime.write_file_value, &runtime_args, "");
        const fs_tag = llvm.buildLoad2(self.builder, self.i32_ty, out_tag, "fs.tag");
        const is_err = llvm.buildICmp(self.builder, llvm.int_sge, fs_tag, self.constI32(0), "fs.is.err");

        const fn_value = self.current_fn orelse unreachable;
        const err_block = llvm.appendBasicBlockInContext(self.context, fn_value, "write.err");
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_value, "write.ok");
        const after_block = llvm.appendBasicBlockInContext(self.context, fn_value, "write.end");
        _ = llvm.buildCondBr(self.builder, is_err, err_block, ok_block);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
        const ok_payloads = [_]llvm.LLVMValueRef{llvm.getUndef(self.unit_ty)};
        const ok_value = try self.lowerVariantCtorRaw(result_type, self.constI32(0), 0, &ok_payloads);
        _ = llvm.buildStore(self.builder, ok_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, err_block);
        const fs_value = try self.lowerVariantCtorRaw(fs_error_type, fs_tag, null, &.{});
        const err_payloads = [_]llvm.LLVMValueRef{fs_value};
        const err_value = try self.lowerVariantCtorRaw(result_type, self.constI32(1), 1, &err_payloads);
        _ = llvm.buildStore(self.builder, err_value, result_slot.ptr);
        _ = llvm.buildBr(self.builder, after_block);

        llvm.positionBuilderAtEnd(self.builder, after_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "write.result");
    }

    fn lowerVariantCtor(self: *Codegen, expr: *const ast.Expr, node: ast.VariantCtorExpr) !llvm.LLVMValueRef {
        const ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const variant_index = self.lookupVariantIndex(ty.enum_.decl_index, node.variant_name) orelse unreachable;
        var payloads = try self.arena.alloc(llvm.LLVMValueRef, node.args.len);
        for (node.args, 0..) |arg, i| {
            payloads[i] = try self.lowerExpr(arg);
        }
        return self.lowerVariantCtorRaw(ty, self.constI32(@intCast(variant_index)), @intCast(variant_index), payloads);
    }

    fn lowerVariantCtorRaw(
        self: *Codegen,
        enum_type: *const Type,
        variant_index_value: llvm.LLVMValueRef,
        static_variant_index: ?u32,
        payloads: []const llvm.LLVMValueRef,
    ) !llvm.LLVMValueRef {
        const layout = try self.layoutEnum(enum_type);
        if (static_variant_index == null) std.debug.assert(payloads.len == 0);

        const slot = try self.createScratchAlloca(enum_type, "variant");
        _ = llvm.buildStore(self.builder, llvm.constNull(layout.llvm_type), slot.ptr);
        const tag_ptr = llvm.buildStructGEP2(self.builder, layout.llvm_type, slot.ptr, 0, "tag.ptr");
        _ = llvm.buildStore(self.builder, variant_index_value, tag_ptr);

        if (static_variant_index) |variant_index| {
            const variant = layout.variants[variant_index];
            std.debug.assert(payloads.len == variant.payload_offsets.len);
            for (payloads, 0..) |value, i| {
                if ((try self.typeWordSize(variant.payload_types[i])) == 0) continue;
                const word_ptr = self.payloadWordPtr(layout, slot.ptr, variant.payload_offsets[i], "payload.word");
                const cast_ptr = llvm.buildPointerCast(self.builder, word_ptr, self.ptr_ty, "payload.cast");
                _ = llvm.buildStore(self.builder, value, cast_ptr);
            }
        }

        return llvm.buildLoad2(self.builder, layout.llvm_type, slot.ptr, "variant.value");
    }

    fn lowerMatch(self: *Codegen, expr: *const ast.Expr, node: ast.MatchExpr) !llvm.LLVMValueRef {
        const scrutinee_type = try self.substitute(self.check_result.typeOf(node.scrutinee) orelse unreachable);
        const layout = try self.layoutEnum(scrutinee_type);
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse self.unit_type);
        const result_slot = try self.createScratchAlloca(result_type, "match.result");
        const scrutinee_value = try self.lowerExpr(node.scrutinee);
        const scrutinee_slot = try self.createScratchAlloca(scrutinee_type, "scrut");
        _ = llvm.buildStore(self.builder, scrutinee_value, scrutinee_slot.ptr);

        const tag_ptr = llvm.buildStructGEP2(self.builder, layout.llvm_type, scrutinee_slot.ptr, 0, "tag.ptr");
        const tag = llvm.buildLoad2(self.builder, self.i32_ty, tag_ptr, "tag");

        const fn_value = self.current_fn orelse unreachable;
        var arm_blocks = try self.arena.alloc(llvm.LLVMBasicBlockRef, node.arms.len);
        var wildcard_index: ?usize = null;
        for (node.arms, 0..) |arm, i| {
            arm_blocks[i] = llvm.appendBasicBlockInContext(self.context, fn_value, "match.arm");
            if (arm.pattern == .wildcard) wildcard_index = i;
        }
        const default_block = if (wildcard_index) |i|
            arm_blocks[i]
        else
            llvm.appendBasicBlockInContext(self.context, fn_value, "match.default");
        const after_block = llvm.appendBasicBlockInContext(self.context, fn_value, "match.end");
        const switch_inst = llvm.buildSwitch(self.builder, tag, default_block, @intCast(node.arms.len));

        for (node.arms, 0..) |arm, i| {
            if (arm.pattern == .variant) {
                const pat = arm.pattern.variant;
                const variant_index = self.lookupVariantIndex(scrutinee_type.enum_.decl_index, pat.variant_name) orelse unreachable;
                llvm.addCase(switch_inst, self.constI32(@intCast(variant_index)), arm_blocks[i]);
            }
        }

        if (wildcard_index == null) {
            llvm.positionBuilderAtEnd(self.builder, default_block);
            _ = llvm.buildUnreachable(self.builder);
        }

        for (node.arms, 0..) |arm, i| {
            llvm.positionBuilderAtEnd(self.builder, arm_blocks[i]);
            const mark = self.bindings.items.len;
            defer self.bindings.shrinkRetainingCapacity(mark);

            if (arm.pattern == .variant) {
                const pat = arm.pattern.variant;
                const variant_index = self.lookupVariantIndex(scrutinee_type.enum_.decl_index, pat.variant_name) orelse unreachable;
                const variant = layout.variants[variant_index];
                for (pat.bindings, 0..) |binding, binding_index| {
                    if (binding != .ident) continue;
                    const binding_ty = variant.payload_types[binding_index];
                    const word_ptr = self.payloadWordPtr(layout, scrutinee_slot.ptr, variant.payload_offsets[binding_index], "binding.word");
                    const cast_ptr = llvm.buildPointerCast(self.builder, word_ptr, self.ptr_ty, "binding.cast");
                    const value = llvm.buildLoad2(self.builder, try self.lowerType(binding_ty, .value), cast_ptr, "binding.value");
                    const slot = try self.createAlloca(binding_ty, binding.ident.name);
                    _ = llvm.buildStore(self.builder, value, slot.ptr);
                    try self.bindings.append(self.arena, slot);
                }
            }

            const arm_value = try self.lowerArmBody(arm.body, result_type);
            if (!self.currentBlockTerminated()) {
                _ = llvm.buildStore(self.builder, arm_value, result_slot.ptr);
                _ = llvm.buildBr(self.builder, after_block);
            }
        }

        llvm.positionBuilderAtEnd(self.builder, after_block);
        return llvm.buildLoad2(self.builder, try self.lowerType(result_type, .value), result_slot.ptr, "match.value");
    }

    fn lowerArmBody(self: *Codegen, body: ast.ArmBody, result_type: *const Type) !llvm.LLVMValueRef {
        return switch (body) {
            .expr => |expr| try self.lowerExpr(expr),
            .block => |block| try self.lowerBlockArmBody(block, result_type),
        };
    }

    fn lowerBlockArmBody(self: *Codegen, block: ast.BlockArmBody, result_type: *const Type) !llvm.LLVMValueRef {
        const mark = self.bindings.items.len;
        defer self.bindings.shrinkRetainingCapacity(mark);
        const defer_mark = self.defer_stack.items.len;
        defer self.defer_stack.shrinkRetainingCapacity(defer_mark);

        for (block.stmts) |stmt| {
            if (self.currentBlockTerminated()) break;
            try self.lowerStmt(stmt);
        }
        if (self.currentBlockTerminated()) return llvm.getUndef(try self.lowerType(result_type, .value));

        const value = try self.lowerExpr(block.value);
        if (!self.currentBlockTerminated()) {
            try self.lowerDefersFrom(defer_mark);
        }
        return value;
    }

    fn lowerStrLiteral(self: *Codegen, bytes: []const u8) !llvm.LLVMValueRef {
        const name = try self.arena.dupeZ(u8, try std.fmt.allocPrint(self.arena, ".str.{d}", .{self.temp_index}));
        self.temp_index += 1;

        const global_len: u32 = @intCast(@max(bytes.len, 1));
        const array_ty = llvm.arrayType(self.i8_ty, global_len);
        const initializer = if (bytes.len == 0)
            llvm.constNull(array_ty)
        else
            llvm.constStringInContext(self.context, bytes, true);
        const global = llvm.addGlobal(self.llvm_module, array_ty, name);
        llvm.setPrivateLinkage(global);
        llvm.setGlobalConstant(global, true);
        llvm.setInitializer(global, initializer);

        const indices = [_]llvm.LLVMValueRef{ self.constI32(0), self.constI32(0) };
        const ptr = llvm.buildInBoundsGEP2(self.builder, array_ty, global, &indices, "str.ptr");
        var aggregate = llvm.getUndef(self.str_ty);
        aggregate = llvm.buildInsertValue(self.builder, aggregate, ptr, 0, "str.ins.ptr");
        aggregate = llvm.buildInsertValue(self.builder, aggregate, self.constI64(@intCast(bytes.len)), 1, "str.ins.len");
        return aggregate;
    }

    fn emitOverflowIntrinsic(
        self: *Codegen,
        name: []const u8,
        lhs: llvm.LLVMValueRef,
        rhs: llvm.LLVMValueRef,
        span: Span,
    ) !llvm.LLVMValueRef {
        const result_fields = [_]llvm.LLVMTypeRef{ self.i64_ty, self.i1_ty };
        const result_ty = llvm.structTypeInContext(self.context, &result_fields, false);
        const params = [_]llvm.LLVMTypeRef{ self.i64_ty, self.i64_ty };
        const fn_ty = llvm.functionType(result_ty, &params, false);
        const name_z = try self.arena.dupeZ(u8, name);
        const fn_value = llvm.getNamedFunction(self.llvm_module, name_z) orelse
            llvm.addFunction(self.llvm_module, name_z, fn_ty);
        const args = [_]llvm.LLVMValueRef{ lhs, rhs };
        const call = llvm.buildCall2(self.builder, fn_ty, fn_value, &args, "ovf.call");
        const value = llvm.buildExtractValue(self.builder, call, 0, "ovf.value");
        const overflow = llvm.buildExtractValue(self.builder, call, 1, "ovf.bit");

        const fn_current = self.current_fn orelse unreachable;
        const fail_block = llvm.appendBasicBlockInContext(self.context, fn_current, "ovf.fail");
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_current, "ovf.ok");
        _ = llvm.buildCondBr(self.builder, overflow, fail_block, ok_block);

        llvm.positionBuilderAtEnd(self.builder, fail_block);
        self.emitRuntimeTrap(self.runtime.integer_overflow_type, self.runtime.integer_overflow_value, span);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
        return value;
    }

    fn emitCheckedDivRem(
        self: *Codegen,
        lhs: llvm.LLVMValueRef,
        rhs: llvm.LLVMValueRef,
        span: Span,
        op: ast.BinaryOp,
        is_unsigned: bool,
    ) llvm.LLVMValueRef {
        const fn_current = self.current_fn orelse unreachable;
        const zero_fail = llvm.appendBasicBlockInContext(self.context, fn_current, "div.zero.fail");
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_current, "div.ok");

        const is_zero = llvm.buildICmp(self.builder, llvm.int_eq, rhs, self.constI64(0), "div.is_zero");
        if (is_unsigned) {
            _ = llvm.buildCondBr(self.builder, is_zero, zero_fail, ok_block);
        } else {
            const nonzero = llvm.appendBasicBlockInContext(self.context, fn_current, "div.nonzero");
            _ = llvm.buildCondBr(self.builder, is_zero, zero_fail, nonzero);

            llvm.positionBuilderAtEnd(self.builder, nonzero);
            const overflow_fail = llvm.appendBasicBlockInContext(self.context, fn_current, "div.overflow.fail");
            const lhs_min = llvm.buildICmp(self.builder, llvm.int_eq, lhs, self.constI64(std.math.minInt(i64)), "div.lhs_min");
            const rhs_neg_one = llvm.buildICmp(self.builder, llvm.int_eq, rhs, self.constI64(-1), "div.rhs_neg_one");
            const overflows = llvm.buildAnd(self.builder, lhs_min, rhs_neg_one, "div.overflows");
            _ = llvm.buildCondBr(self.builder, overflows, overflow_fail, ok_block);

            llvm.positionBuilderAtEnd(self.builder, overflow_fail);
            self.emitRuntimeTrap(self.runtime.division_overflow_type, self.runtime.division_overflow_value, span);
        }

        llvm.positionBuilderAtEnd(self.builder, zero_fail);
        self.emitRuntimeTrap(self.runtime.divide_by_zero_type, self.runtime.divide_by_zero_value, span);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
        if (is_unsigned) {
            return switch (op) {
                .div_ => llvm.buildUDiv(self.builder, lhs, rhs, "udiv"),
                .rem_ => llvm.buildURem(self.builder, lhs, rhs, "urem"),
                else => unreachable,
            };
        }
        return switch (op) {
            .div_ => llvm.buildSDiv(self.builder, lhs, rhs, "sdiv"),
            .rem_ => llvm.buildSRem(self.builder, lhs, rhs, "srem"),
            else => unreachable,
        };
    }

    fn emitCheckedShift(
        self: *Codegen,
        lhs: llvm.LLVMValueRef,
        rhs: llvm.LLVMValueRef,
        span: Span,
        op: ast.BinaryOp,
        is_unsigned: bool,
    ) llvm.LLVMValueRef {
        const fn_current = self.current_fn orelse unreachable;
        const fail_block = llvm.appendBasicBlockInContext(self.context, fn_current, "shift.fail");
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_current, "shift.ok");

        const in_range = if (is_unsigned)
            llvm.buildICmp(self.builder, llvm.int_ult, rhs, self.constI64(64), "shift.in_range")
        else blk: {
            const ge_zero = llvm.buildICmp(self.builder, llvm.int_sge, rhs, self.constI64(0), "shift.ge_zero");
            const lt_bits = llvm.buildICmp(self.builder, llvm.int_slt, rhs, self.constI64(64), "shift.lt_bits");
            break :blk llvm.buildAnd(self.builder, ge_zero, lt_bits, "shift.in_range");
        };
        _ = llvm.buildCondBr(self.builder, in_range, ok_block, fail_block);

        llvm.positionBuilderAtEnd(self.builder, fail_block);
        self.emitRuntimeTrap(self.runtime.shift_out_of_range_type, self.runtime.shift_out_of_range_value, span);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
        return switch (op) {
            .shl_ => llvm.buildShl(self.builder, lhs, rhs, "shl"),
            .shr_ => if (is_unsigned) llvm.buildLShr(self.builder, lhs, rhs, "lshr") else llvm.buildAShr(self.builder, lhs, rhs, "ashr"),
            .lshr_ => llvm.buildLShr(self.builder, lhs, rhs, "lshr"),
            else => unreachable,
        };
    }

    fn emitRuntimeTrap(self: *Codegen, fn_type: llvm.LLVMTypeRef, fn_value: llvm.LLVMValueRef, span: Span) void {
        const runtime_args = [_]llvm.LLVMValueRef{ self.constI32(span.start), self.constI32(span.end) };
        _ = llvm.buildCall2(self.builder, fn_type, fn_value, &runtime_args, "");
        _ = llvm.buildUnreachable(self.builder);
    }

    fn emitEquality(self: *Codegen, ty: *const Type, lhs: llvm.LLVMValueRef, rhs: llvm.LLVMValueRef) anyerror!llvm.LLVMValueRef {
        return switch (ty.*) {
            .i64_, .u64_, .bool_ => llvm.buildICmp(self.builder, llvm.int_eq, lhs, rhs, "eq"),
            .f64_ => llvm.buildFCmp(self.builder, llvm.real_oeq, lhs, rhs, "feq"),
            .allocator_ => llvm.buildICmp(self.builder, llvm.int_eq, lhs, rhs, "eq"),
            .str_ => blk: {
                const lhs_ptr = llvm.buildExtractValue(self.builder, lhs, 0, "lhs.ptr");
                const lhs_len = llvm.buildExtractValue(self.builder, lhs, 1, "lhs.len");
                const rhs_ptr = llvm.buildExtractValue(self.builder, rhs, 0, "rhs.ptr");
                const rhs_len = llvm.buildExtractValue(self.builder, rhs, 1, "rhs.len");
                const args = [_]llvm.LLVMValueRef{ lhs_ptr, lhs_len, rhs_ptr, rhs_len };
                const ret = llvm.buildCall2(self.builder, self.runtime.str_eq_type, self.runtime.str_eq_value, &args, "str.eq");
                break :blk llvm.buildICmp(self.builder, llvm.int_ne, ret, self.constI32(0), "str.eq.bool");
            },
            .enum_ => try self.emitEnumEquality(ty, lhs, rhs),
            .ptr_, .unit_, .builtin_vec, .builtin_hashmap, .fn_, .type_param, .self_marker, .err_ => unreachable,
        };
    }

    fn emitEnumEquality(self: *Codegen, ty: *const Type, lhs: llvm.LLVMValueRef, rhs: llvm.LLVMValueRef) !llvm.LLVMValueRef {
        const layout = try self.layoutEnum(ty);
        const lhs_slot = try self.createScratchAlloca(ty, "eq.lhs");
        const rhs_slot = try self.createScratchAlloca(ty, "eq.rhs");
        const result_slot = try self.createScratchAlloca(self.bool_type, "eq.result");
        _ = llvm.buildStore(self.builder, lhs, lhs_slot.ptr);
        _ = llvm.buildStore(self.builder, rhs, rhs_slot.ptr);
        _ = llvm.buildStore(self.builder, llvm.constInt(self.i1_ty, 0, false), result_slot.ptr);

        const lhs_tag_ptr = llvm.buildStructGEP2(self.builder, layout.llvm_type, lhs_slot.ptr, 0, "lhs.tag.ptr");
        const rhs_tag_ptr = llvm.buildStructGEP2(self.builder, layout.llvm_type, rhs_slot.ptr, 0, "rhs.tag.ptr");
        const lhs_tag = llvm.buildLoad2(self.builder, self.i32_ty, lhs_tag_ptr, "lhs.tag");
        const rhs_tag = llvm.buildLoad2(self.builder, self.i32_ty, rhs_tag_ptr, "rhs.tag");
        const tags_eq = llvm.buildICmp(self.builder, llvm.int_eq, lhs_tag, rhs_tag, "tags.eq");

        const fn_value = self.current_fn orelse unreachable;
        const tags_ok = llvm.appendBasicBlockInContext(self.context, fn_value, "eq.tags.ok");
        const done = llvm.appendBasicBlockInContext(self.context, fn_value, "eq.done");
        _ = llvm.buildCondBr(self.builder, tags_eq, tags_ok, done);

        llvm.positionBuilderAtEnd(self.builder, tags_ok);
        const default = llvm.appendBasicBlockInContext(self.context, fn_value, "eq.default");
        const switch_inst = llvm.buildSwitch(self.builder, lhs_tag, default, @intCast(layout.variants.len));
        var variant_blocks = try self.arena.alloc(llvm.LLVMBasicBlockRef, layout.variants.len);
        for (layout.variants, 0..) |_, i| {
            variant_blocks[i] = llvm.appendBasicBlockInContext(self.context, fn_value, "eq.variant");
            llvm.addCase(switch_inst, self.constI32(@as(u32, @intCast(i))), variant_blocks[i]);
        }
        llvm.positionBuilderAtEnd(self.builder, default);
        _ = llvm.buildBr(self.builder, done);

        for (layout.variants, 0..) |variant, i| {
            llvm.positionBuilderAtEnd(self.builder, variant_blocks[i]);
            var all_eq = llvm.constInt(self.i1_ty, 1, false);
            for (variant.payload_types, 0..) |payload_ty, payload_i| {
                const lhs_word = self.payloadWordPtr(layout, lhs_slot.ptr, variant.payload_offsets[payload_i], "lhs.payload");
                const rhs_word = self.payloadWordPtr(layout, rhs_slot.ptr, variant.payload_offsets[payload_i], "rhs.payload");
                const lhs_cast = llvm.buildPointerCast(self.builder, lhs_word, self.ptr_ty, "lhs.cast");
                const rhs_cast = llvm.buildPointerCast(self.builder, rhs_word, self.ptr_ty, "rhs.cast");
                const lhs_payload = llvm.buildLoad2(self.builder, try self.lowerType(payload_ty, .value), lhs_cast, "lhs.payload.value");
                const rhs_payload = llvm.buildLoad2(self.builder, try self.lowerType(payload_ty, .value), rhs_cast, "rhs.payload.value");
                const payload_eq = try self.emitEquality(payload_ty, lhs_payload, rhs_payload);
                all_eq = llvm.buildAnd(self.builder, all_eq, payload_eq, "payloads.eq");
            }
            _ = llvm.buildStore(self.builder, all_eq, result_slot.ptr);
            _ = llvm.buildBr(self.builder, done);
        }

        llvm.positionBuilderAtEnd(self.builder, done);
        return llvm.buildLoad2(self.builder, self.i1_ty, result_slot.ptr, "eq.result");
    }

    fn emitContractCheck(self: *Codegen, cond: llvm.LLVMValueRef, kind: u32, span: Span, prefix: []const u8, index: u32) !void {
        const fn_value = self.current_fn orelse unreachable;
        const fail_name = try self.arena.dupeZ(u8, try std.fmt.allocPrint(self.arena, "{s}.{d}.fail", .{ prefix, index }));
        const ok_name = try self.arena.dupeZ(u8, try std.fmt.allocPrint(self.arena, "{s}.{d}.ok", .{ prefix, index }));
        const fail_block = llvm.appendBasicBlockInContext(self.context, fn_value, fail_name);
        const ok_block = llvm.appendBasicBlockInContext(self.context, fn_value, ok_name);
        _ = llvm.buildCondBr(self.builder, cond, ok_block, fail_block);

        llvm.positionBuilderAtEnd(self.builder, fail_block);
        const args = [_]llvm.LLVMValueRef{ self.constI32(kind), self.constI32(span.start), self.constI32(span.end) };
        _ = llvm.buildCall2(self.builder, self.runtime.contract_violation_type, self.runtime.contract_violation_value, &args, "");
        _ = llvm.buildUnreachable(self.builder);

        llvm.positionBuilderAtEnd(self.builder, ok_block);
    }

    fn substitute(self: *Codegen, ty: *const Type) !*const Type {
        const active_decl = self.active_fn_decl_index orelse return ty;
        return type_check.instantiate(self.arena, .fn_, active_decl, self.active_type_args, ty);
    }

    fn instantiateFn(self: *Codegen, decl_index: u32, type_args: []const *const Type) !FnInfo {
        const key: FnKey = .{ .decl_index = decl_index, .type_args = type_args };
        if (self.findFnInstantiation(key)) |entry| return entry.info;

        if (self.in_flight_fns.items.len >= max_instantiation_depth) {
            const decl = self.fnDecl(decl_index);
            return self.fail(.{
                .infinite_instantiation = .{
                    .fn_name = decl.name,
                    .span = self.fileSpanForDecl(decl_index, decl.name_span),
                    .depth = @intCast(max_instantiation_depth),
                    .chain = try self.instantiationChainNames(),
                },
            });
        }

        const decl = self.fnDecl(decl_index);
        const ctx: TypeParamContext = .{
            .decl_index = decl_index,
            .names = decl.type_params,
            .args = type_args,
        };

        var param_types = try self.arena.alloc(*const Type, decl.params.len);
        var llvm_param_types = try self.arena.alloc(llvm.LLVMTypeRef, decl.params.len);
        for (decl.params, 0..) |param, i| {
            param_types[i] = try self.resolveTypeExpr(param.type_ann, ctx);
            llvm_param_types[i] = try self.lowerType(param_types[i], .value);
        }
        const return_type = try self.resolveTypeExpr(decl.return_type, ctx);
        const llvm_return_type = try self.lowerType(return_type, .return_);
        const fn_type = llvm.functionType(llvm_return_type, llvm_param_types, false);
        const symbol = try self.mangleFnName(decl.name, type_args);
        const value = llvm.addFunction(self.llvm_module, symbol, fn_type);
        const info: FnInfo = .{
            .decl_index = decl_index,
            .decl = decl,
            .param_types = param_types,
            .llvm_param_types = llvm_param_types,
            .return_type = return_type,
            .llvm_return_type = llvm_return_type,
            .fn_type = fn_type,
            .value = value,
        };
        try self.fn_table_generic.append(self.arena, .{
            .key = .{
                .decl_index = decl_index,
                .type_args = try self.arena.dupe(*const Type, type_args),
            },
            .info = info,
            .mangled_name = symbol[0..symbol.len],
        });

        try self.in_flight_fns.append(self.arena, key);
        defer _ = self.in_flight_fns.pop();

        const saved_active_decl = self.active_fn_decl_index;
        const saved_active_args = self.active_type_args;
        const saved_current_fn = self.current_fn;
        const saved_current_decl = self.current_decl;
        const saved_current_decl_index = self.current_decl_index;
        const saved_current_return_type = self.current_return_type;
        const saved_pending_ensures = self.pending_ensures;
        const saved_result_slot = self.result_slot;
        const saved_use_arg_snapshots = self.use_arg_snapshots;
        const saved_entry_alloca_sentinel = self.entry_alloca_sentinel;
        const saved_bindings = self.bindings;
        const saved_arg_snapshots = self.arg_snapshots;
        const saved_defer_stack = self.defer_stack;
        const saved_builder_block = if (saved_current_fn != null) llvm.getInsertBlock(self.builder) else null;
        const saved_entry_builder_block = if (saved_entry_alloca_sentinel != null) llvm.getInsertBlock(self.entry_builder) else null;

        self.active_fn_decl_index = decl_index;
        self.active_type_args = type_args;
        self.bindings = .empty;
        self.arg_snapshots = .empty;
        self.defer_stack = .empty;
        defer {
            self.active_fn_decl_index = saved_active_decl;
            self.active_type_args = saved_active_args;
            self.current_fn = saved_current_fn;
            self.current_decl = saved_current_decl;
            self.current_decl_index = saved_current_decl_index;
            self.current_return_type = saved_current_return_type;
            self.pending_ensures = saved_pending_ensures;
            self.result_slot = saved_result_slot;
            self.use_arg_snapshots = saved_use_arg_snapshots;
            self.entry_alloca_sentinel = saved_entry_alloca_sentinel;
            self.bindings = saved_bindings;
            self.arg_snapshots = saved_arg_snapshots;
            self.defer_stack = saved_defer_stack;
            if (saved_builder_block) |block| llvm.positionBuilderAtEnd(self.builder, block);
            if (saved_entry_builder_block) |block| llvm.positionBuilderAtEnd(self.entry_builder, block);
        }

        try self.lowerFnWithInfo(decl, info);
        return info;
    }

    fn instantiateImplMethod(
        self: *Codegen,
        impl_decl_index: u32,
        method_name: []const u8,
        type_args: []const *const Type,
    ) !FnInfo {
        const key: ImplKey = .{ .impl_decl_index = impl_decl_index, .method_name = method_name, .type_args = type_args };
        if (self.findImplInstantiation(key)) |entry| return entry.info;

        const impl_decl = self.implDecl(impl_decl_index);
        const method = self.implMethod(impl_decl, method_name) orelse unreachable;
        const impl_type = try self.resolveTypeExpr(impl_decl.type_expr, null);
        const ctx: TypeParamContext = .{
            .decl_index = impl_decl_index,
            .names = method.type_params,
            .args = type_args,
            .self_type = impl_type,
        };

        var param_types = try self.arena.alloc(*const Type, method.params.len);
        var llvm_param_types = try self.arena.alloc(llvm.LLVMTypeRef, method.params.len);
        for (method.params, 0..) |param, i| {
            param_types[i] = try self.resolveTypeExpr(param.type_ann, ctx);
            llvm_param_types[i] = try self.lowerType(param_types[i], .value);
        }
        const return_type = try self.resolveTypeExpr(method.return_type, ctx);
        const llvm_return_type = try self.lowerType(return_type, .return_);
        const fn_type = llvm.functionType(llvm_return_type, llvm_param_types, false);
        const symbol = try self.mangleImplName(impl_decl, impl_type, method.name, type_args);
        const value = llvm.addFunction(self.llvm_module, symbol, fn_type);
        const info: FnInfo = .{
            .decl_index = impl_decl_index,
            .decl = method,
            .param_types = param_types,
            .llvm_param_types = llvm_param_types,
            .return_type = return_type,
            .llvm_return_type = llvm_return_type,
            .fn_type = fn_type,
            .value = value,
        };
        try self.impl_table.append(self.arena, .{
            .key = .{
                .impl_decl_index = impl_decl_index,
                .method_name = method_name,
                .type_args = try self.arena.dupe(*const Type, type_args),
            },
            .info = info,
            .mangled_name = symbol[0..symbol.len],
        });

        if (self.in_flight_impls.items.len >= max_instantiation_depth) {
            return self.fail(.{
                .infinite_instantiation = .{
                    .fn_name = method.name,
                    .span = self.fileSpanForDecl(impl_decl_index, method.name_span),
                    .depth = @intCast(max_instantiation_depth),
                    .chain = try self.instantiationChainNames(),
                },
            });
        }

        try self.in_flight_impls.append(self.arena, key);
        defer _ = self.in_flight_impls.pop();

        const saved_active_decl = self.active_fn_decl_index;
        const saved_active_args = self.active_type_args;
        const saved_current_fn = self.current_fn;
        const saved_current_decl = self.current_decl;
        const saved_current_decl_index = self.current_decl_index;
        const saved_current_return_type = self.current_return_type;
        const saved_pending_ensures = self.pending_ensures;
        const saved_result_slot = self.result_slot;
        const saved_use_arg_snapshots = self.use_arg_snapshots;
        const saved_entry_alloca_sentinel = self.entry_alloca_sentinel;
        const saved_bindings = self.bindings;
        const saved_arg_snapshots = self.arg_snapshots;
        const saved_defer_stack = self.defer_stack;
        const saved_builder_block = if (saved_current_fn != null) llvm.getInsertBlock(self.builder) else null;
        const saved_entry_builder_block = if (saved_entry_alloca_sentinel != null) llvm.getInsertBlock(self.entry_builder) else null;

        self.active_fn_decl_index = null;
        self.active_type_args = &.{};
        self.bindings = .empty;
        self.arg_snapshots = .empty;
        self.defer_stack = .empty;
        defer {
            self.active_fn_decl_index = saved_active_decl;
            self.active_type_args = saved_active_args;
            self.current_fn = saved_current_fn;
            self.current_decl = saved_current_decl;
            self.current_decl_index = saved_current_decl_index;
            self.current_return_type = saved_current_return_type;
            self.pending_ensures = saved_pending_ensures;
            self.result_slot = saved_result_slot;
            self.use_arg_snapshots = saved_use_arg_snapshots;
            self.entry_alloca_sentinel = saved_entry_alloca_sentinel;
            self.bindings = saved_bindings;
            self.arg_snapshots = saved_arg_snapshots;
            self.defer_stack = saved_defer_stack;
            if (saved_builder_block) |block| llvm.positionBuilderAtEnd(self.builder, block);
            if (saved_entry_builder_block) |block| llvm.positionBuilderAtEnd(self.entry_builder, block);
        }

        if (self.isSyntheticStrHashImpl(impl_decl, method)) {
            try self.lowerSyntheticStrHashImpl(info);
        } else {
            try self.lowerFnWithInfo(method, info);
        }
        return info;
    }

    fn lowerSyntheticStrHashImpl(self: *Codegen, fn_info: FnInfo) !void {
        self.current_fn = fn_info.value;
        self.current_decl = fn_info.decl;
        self.current_decl_index = fn_info.decl_index;
        self.current_return_type = fn_info.return_type;

        const entry = llvm.appendBasicBlockInContext(self.context, fn_info.value, "entry");
        llvm.positionBuilderAtEnd(self.builder, entry);
        const self_arg = llvm.getParam(fn_info.value, 0);
        llvm.setValueName(self_arg, "self");
        const parts = self.strParts(self_arg);
        const runtime_args = [_]llvm.LLVMValueRef{ parts.ptr, parts.len };
        const hash = llvm.buildCall2(self.builder, self.runtime.str_hash_type, self.runtime.str_hash_value, &runtime_args, "str.hash");
        _ = llvm.buildRet(self.builder, hash);

        self.current_fn = null;
        self.current_decl = null;
        self.current_decl_index = null;
        self.current_return_type = null;
    }

    fn isSyntheticStrHashImpl(self: *Codegen, impl_decl: *const ast.ImplDecl, method: *const ast.FnDecl) bool {
        _ = self;
        return impl_decl.synthetic and
            method.synthetic and
            std.mem.eql(u8, impl_decl.trait_name, "Hash") and
            std.mem.eql(u8, method.name, "hash") and
            typeExprIsName(impl_decl.type_expr, "str");
    }

    fn lowerType(self: *Codegen, ty: *const Type, use: TypeUse) anyerror!llvm.LLVMTypeRef {
        return switch (ty.*) {
            .i64_, .u64_ => self.i64_ty,
            .f64_ => self.f64_ty,
            .bool_ => self.i1_ty,
            .str_ => self.str_ty,
            .ptr_ => self.ptr_ty,
            .allocator_ => self.ptr_ty,
            .fn_ => self.closure_ty,
            .unit_ => if (use == .return_) self.void_ty else self.unit_ty,
            .builtin_vec, .builtin_hashmap => self.ptr_ty,
            .enum_ => (try self.layoutEnum(ty)).llvm_type,
            .type_param => |type_param| {
                if (type_param.owner == .fn_ and self.active_fn_decl_index != null and type_param.decl_index == self.active_fn_decl_index.?) {
                    return self.lowerType(self.active_type_args[type_param.param_index], use);
                }
                unreachable;
            },
            .self_marker, .err_ => unreachable,
        };
    }

    fn layoutEnum(self: *Codegen, ty: *const Type) !EnumLayout {
        for (self.type_cache.items) |entry| {
            if (entry.layout) |layout| {
                if (type_check.equal(entry.ty, ty)) return layout;
            }
        }

        const enum_ty = ty.enum_;
        const key: EnumKey = .{ .decl_index = enum_ty.decl_index, .type_args = enum_ty.type_args };
        for (self.in_flight_enums.items) |in_flight| {
            if (self.enumKeyEqual(in_flight, key)) {
                const enum_decl = self.enumDecl(enum_ty.decl_index);
                return self.fail(.{ .recursive_enum = .{ .enum_name = enum_decl.name, .span = self.fileSpanForDecl(enum_ty.decl_index, enum_decl.name_span) } });
            }
        }

        try self.in_flight_enums.append(self.arena, key);
        defer _ = self.in_flight_enums.pop();

        const enum_decl = self.enumDecl(enum_ty.decl_index);
        const name = try self.mangleTypeName(ty);
        const llvm_type = llvm.structCreateNamed(self.context, name);
        const ctx: TypeParamContext = .{
            .decl_index = enum_ty.decl_index,
            .names = enum_decl.type_params,
            .args = enum_ty.type_args,
        };

        var variants = try self.arena.alloc(VariantLayout, enum_decl.variants.len);
        var max_words: u32 = 0;
        for (enum_decl.variants, 0..) |variant, variant_i| {
            var payload_types = try self.arena.alloc(*const Type, variant.payload_types.len);
            var offsets = try self.arena.alloc(u32, variant.payload_types.len);
            var words: u32 = 0;
            for (variant.payload_types, 0..) |payload_expr, payload_i| {
                const payload_ty = try self.resolveTypeExpr(payload_expr, ctx);
                payload_types[payload_i] = payload_ty;
                offsets[payload_i] = words;
                _ = try self.lowerType(payload_ty, .value);
                words += try self.typeWordSize(payload_ty);
            }
            max_words = @max(max_words, words);
            variants[variant_i] = .{
                .payload_types = payload_types,
                .payload_offsets = offsets,
            };
        }

        const payload_array_type = llvm.arrayType(self.i64_ty, max_words);
        const fields = [_]llvm.LLVMTypeRef{ self.i32_ty, payload_array_type };
        llvm.structSetBody(llvm_type, &fields, false);

        const layout: EnumLayout = .{
            .ty = ty,
            .llvm_type = llvm_type,
            .payload_array_type = payload_array_type,
            .payload_words = max_words,
            .variants = variants,
        };
        try self.type_cache.append(self.arena, .{ .ty = ty, .llvm_type = llvm_type, .layout = layout });
        return layout;
    }

    fn typeWordSize(self: *Codegen, ty: *const Type) anyerror!u32 {
        return switch (ty.*) {
            .i64_, .u64_, .f64_, .bool_, .ptr_, .allocator_ => 1,
            .str_, .fn_ => 2,
            .builtin_vec, .builtin_hashmap => 1,
            .unit_ => 0,
            .enum_ => blk: {
                const layout = try self.layoutEnum(ty);
                break :blk 1 + layout.payload_words;
            },
            .type_param, .self_marker, .err_ => unreachable,
        };
    }

    fn abiSizeBytes(self: *Codegen, ty: *const Type) anyerror!u32 {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_, .u64_, .f64_, .ptr_, .allocator_, .builtin_vec, .builtin_hashmap => 8,
            .bool_ => 1,
            .str_, .fn_ => 16,
            .unit_ => 0,
            .enum_ => 8 * try self.typeWordSize(concrete),
            .type_param, .self_marker, .err_ => unreachable,
        };
    }

    fn resolveTypeExpr(self: *Codegen, type_expr: ast.TypeExpr, context: ?TypeParamContext) anyerror!*const Type {
        switch (type_expr) {
            .fn_ => |fn_expr| {
                var params = try self.arena.alloc(*const Type, fn_expr.params.len);
                for (fn_expr.params, 0..) |param_expr, i| {
                    params[i] = try self.resolveTypeExpr(param_expr, context);
                }
                var effects: effect_check.EffectSet = .empty;
                for (fn_expr.effects) |effect_ref| {
                    if (std.meta.stringToEnum(effect_check.Effect, effect_ref.name)) |effect| effects.insert(effect);
                }
                return self.allocType(.{ .fn_ = .{
                    .params = params,
                    .return_type = try self.resolveTypeExpr(fn_expr.return_type.*, context),
                    .effects = effects,
                } });
            },
            .ident => |ident_expr| return self.resolveIdentTypeExpr(ident_expr, context),
        }
    }

    fn resolveIdentTypeExpr(self: *Codegen, type_expr: ast.IdentTypeExpr, context: ?TypeParamContext) anyerror!*const Type {
        if (std.mem.eql(u8, type_expr.name, "Self")) {
            if (context) |ctx| {
                if (ctx.self_type) |self_type| return self_type;
            }
            unreachable;
        }
        if (context) |ctx| {
            for (ctx.names, 0..) |param, i| {
                if (std.mem.eql(u8, param.name, type_expr.name)) {
                    return ctx.args[i];
                }
            }
        }

        if (std.mem.eql(u8, type_expr.name, "i64")) return self.i64_type;
        if (std.mem.eql(u8, type_expr.name, "u64")) return self.u64_type;
        if (std.mem.eql(u8, type_expr.name, "f64")) return self.f64_type;
        if (std.mem.eql(u8, type_expr.name, "bool")) return self.bool_type;
        if (std.mem.eql(u8, type_expr.name, "str")) return self.str_type;
        if (std.mem.eql(u8, type_expr.name, "ptr")) return self.ptr_type;
        if (std.mem.eql(u8, type_expr.name, "allocator")) return self.allocator_type;
        if (std.mem.eql(u8, type_expr.name, "unit")) return self.unit_type;
        if (std.mem.eql(u8, type_expr.name, "Vec")) {
            return self.allocType(.{
                .builtin_vec = .{
                    .elem = try self.resolveTypeExpr(type_expr.args[0], context),
                },
            });
        }
        if (std.mem.eql(u8, type_expr.name, "HashMap")) {
            return self.allocType(.{
                .builtin_hashmap = .{
                    .key = try self.resolveTypeExpr(type_expr.args[0], context),
                    .value = try self.resolveTypeExpr(type_expr.args[1], context),
                },
            });
        }

        const decl_index = self.findEnumDeclIndex(type_expr.name) orelse unreachable;
        var type_args = try self.arena.alloc(*const Type, type_expr.args.len);
        for (type_expr.args, 0..) |arg_expr, i| {
            type_args[i] = try self.resolveTypeExpr(arg_expr, context);
        }
        return self.allocEnumType(decl_index, type_args);
    }

    fn createAlloca(self: *Codegen, ty: *const Type, name: []const u8) !Binding {
        const name_z = try self.arena.dupeZ(u8, name);
        return self.createAllocaNamed(ty, name_z);
    }

    fn createAllocaNamed(self: *Codegen, ty: *const Type, name: [*:0]const u8) !Binding {
        const sentinel = self.entry_alloca_sentinel orelse unreachable;
        llvm.positionBuilderBefore(self.entry_builder, sentinel);
        const ptr = llvm.buildAlloca(self.entry_builder, try self.lowerType(ty, .value), name);
        return .{ .name = std.mem.span(name), .ty = ty, .ptr = ptr };
    }

    fn createScratchAlloca(self: *Codegen, ty: *const Type, prefix: []const u8) !Binding {
        const name = try self.arena.dupeZ(u8, try std.fmt.allocPrint(self.arena, "{s}.{d}", .{ prefix, self.temp_index }));
        self.temp_index += 1;
        return self.createAllocaNamed(ty, name);
    }

    fn createRawAlloca(self: *Codegen, ty: llvm.LLVMTypeRef, name: [*:0]const u8) !llvm.LLVMValueRef {
        const sentinel = self.entry_alloca_sentinel orelse unreachable;
        llvm.positionBuilderBefore(self.entry_builder, sentinel);
        return llvm.buildAlloca(self.entry_builder, ty, name);
    }

    fn payloadWordPtr(
        self: *Codegen,
        layout: EnumLayout,
        enum_ptr: llvm.LLVMValueRef,
        word_offset: u32,
        name: [*:0]const u8,
    ) llvm.LLVMValueRef {
        const payload_ptr = llvm.buildStructGEP2(self.builder, layout.llvm_type, enum_ptr, 1, "payload.ptr");
        const indices = [_]llvm.LLVMValueRef{ self.constI32(0), self.constI32(word_offset) };
        return llvm.buildInBoundsGEP2(self.builder, layout.payload_array_type, payload_ptr, &indices, name);
    }

    fn lookup(self: *Codegen, name: []const u8) ?Binding {
        if (self.use_arg_snapshots) {
            var i = self.arg_snapshots.items.len;
            while (i > 0) {
                i -= 1;
                if (std.mem.eql(u8, self.arg_snapshots.items[i].name, name)) return self.arg_snapshots.items[i];
            }
        }
        return self.lookupLive(name);
    }

    fn lookupLive(self: *Codegen, name: []const u8) ?Binding {
        var i = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, self.bindings.items[i].name, name)) return self.bindings.items[i];
        }
        return null;
    }

    fn currentBlockTerminated(self: *Codegen) bool {
        const block = llvm.getInsertBlock(self.builder);
        return llvm.getBasicBlockTerminator(block) != null;
    }

    fn setHostTargetAndLayout(self: *Codegen) !void {
        if (!llvm.initializeNativeTarget()) {
            return self.fail(.{ .llvm_verify_failed = .{ .detail = "LLVMInitializeNativeTarget failed" } });
        }
        _ = llvm.initializeNativeAsmPrinter();

        const triple = llvm.getDefaultTargetTriple();
        defer llvm.disposeMessage(triple);
        llvm.setTarget(self.llvm_module, triple);

        var target: llvm.LLVMTargetRef = null;
        var message: [*c]u8 = null;
        if (!llvm.getTargetFromTriple(triple, &target, &message)) {
            const detail = if (message == null)
                try self.gpa.dupe(u8, "LLVMGetTargetFromTriple failed")
            else blk: {
                defer llvm.disposeMessage(message);
                break :blk try self.gpa.dupe(u8, std.mem.span(message));
            };
            return self.fail(.{ .llvm_verify_failed = .{ .detail = detail } });
        }

        const machine = llvm.createTargetMachine(target, triple);
        if (machine == null) {
            return self.fail(.{ .llvm_verify_failed = .{ .detail = "LLVMCreateTargetMachine failed" } });
        }
        defer llvm.disposeTargetMachine(machine);
        const data = llvm.createTargetDataLayout(machine);
        defer llvm.disposeTargetData(data);
        const layout = llvm.copyStringRepOfTargetData(data);
        defer llvm.disposeMessage(layout);
        llvm.setDataLayout(self.llvm_module, layout);
    }

    fn mangleFnName(self: *Codegen, name: []const u8, type_args: []const *const Type) ![:0]const u8 {
        if (std.mem.eql(u8, name, "main") and type_args.len == 0) {
            return self.arena.dupeZ(u8, "sq_main");
        }

        var out: std.Io.Writer.Allocating = .init(self.arena);
        errdefer out.deinit();
        try out.writer.writeAll("sq");
        try self.writeMangleSegment(&out.writer, name);
        for (type_args) |arg| {
            const payload = try self.typeManglePayload(arg);
            try self.writeMangleSegment(&out.writer, payload);
        }
        const slice = try out.toOwnedSlice();
        return self.arena.dupeZ(u8, slice);
    }

    fn mangleImplName(
        self: *Codegen,
        impl_decl: *const ast.ImplDecl,
        impl_type: *const Type,
        method_name: []const u8,
        type_args: []const *const Type,
    ) ![:0]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        errdefer out.deinit();
        try out.writer.writeAll("sq_impl");
        try self.writeMangleSegment(&out.writer, impl_decl.trait_name);
        try self.writeMangleSegment(&out.writer, try self.typeManglePayload(impl_type));
        try self.writeMangleSegment(&out.writer, method_name);
        for (type_args) |arg| {
            try self.writeMangleSegment(&out.writer, try self.typeManglePayload(arg));
        }
        const slice = try out.toOwnedSlice();
        return self.arena.dupeZ(u8, slice);
    }

    fn mangleTypeName(self: *Codegen, ty: *const Type) ![:0]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        errdefer out.deinit();
        try out.writer.writeAll("sq_");
        try out.writer.writeAll(try self.typeManglePayload(ty));
        const slice = try out.toOwnedSlice();
        return self.arena.dupeZ(u8, slice);
    }

    fn typeManglePayload(self: *Codegen, ty: *const Type) anyerror![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        errdefer out.deinit();
        try self.writeTypeManglePayload(&out.writer, ty);
        return out.toOwnedSlice();
    }

    fn writeTypeManglePayload(self: *Codegen, w: *std.Io.Writer, ty: *const Type) anyerror!void {
        switch (ty.*) {
            .i64_ => try w.writeAll("i64"),
            .u64_ => try w.writeAll("u64"),
            .f64_ => try w.writeAll("f64"),
            .bool_ => try w.writeAll("bool"),
            .str_ => try w.writeAll("str"),
            .ptr_ => try w.writeAll("ptr"),
            .allocator_ => try w.writeAll("allocator"),
            .unit_ => try w.writeAll("unit"),
            .enum_ => |enum_ty| {
                const enum_name = self.enumDecl(enum_ty.decl_index).name;
                try w.print("{d}_{s}", .{ enum_name.len, enum_name });
                for (enum_ty.type_args) |arg| {
                    const payload = try self.typeManglePayload(arg);
                    try self.writeMangleSegment(w, payload);
                }
            },
            .builtin_vec => |vec_ty| {
                try w.writeAll("3_Vec");
                const payload = try self.typeManglePayload(vec_ty.elem);
                try self.writeMangleSegment(w, payload);
            },
            .builtin_hashmap => |map_ty| {
                try w.writeAll("7_HashMap");
                const key = try self.typeManglePayload(map_ty.key);
                const value = try self.typeManglePayload(map_ty.value);
                try self.writeMangleSegment(w, key);
                try self.writeMangleSegment(w, value);
            },
            .fn_ => |fn_ty| {
                try w.writeAll("2_fn");
                for (fn_ty.params) |param| {
                    const payload = try self.typeManglePayload(param);
                    try self.writeMangleSegment(w, payload);
                }
                const ret = try self.typeManglePayload(fn_ty.return_type);
                try self.writeMangleSegment(w, ret);
                var effects = fn_ty.effects.iterator();
                while (effects.next()) |effect| {
                    try self.writeMangleSegment(w, @tagName(effect));
                }
            },
            .type_param, .self_marker, .err_ => unreachable,
        }
    }

    fn writeMangleSegment(_: *Codegen, w: *std.Io.Writer, text: []const u8) !void {
        try w.print("_{d}_{s}", .{ text.len, text });
    }

    fn equalitySupported(self: *Codegen, ty: *const Type) !bool {
        var stack: std.ArrayList(EnumKey) = .empty;
        return self.equalitySupportedInner(ty, &stack);
    }

    fn equalitySupportedInner(self: *Codegen, ty: *const Type, stack: *std.ArrayList(EnumKey)) !bool {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_, .u64_, .f64_, .bool_, .str_, .allocator_ => true,
            .ptr_, .unit_, .builtin_vec, .builtin_hashmap, .fn_, .self_marker, .err_ => false,
            .type_param => false,
            .enum_ => |enum_ty| blk: {
                const key: EnumKey = .{ .decl_index = enum_ty.decl_index, .type_args = enum_ty.type_args };
                for (stack.items) |entry| {
                    if (self.enumKeyEqual(entry, key)) break :blk false;
                }
                try stack.append(self.arena, key);
                defer _ = stack.pop();

                const enum_decl = self.enumDecl(enum_ty.decl_index);
                const ctx: TypeParamContext = .{
                    .decl_index = enum_ty.decl_index,
                    .names = enum_decl.type_params,
                    .args = enum_ty.type_args,
                };
                for (enum_decl.variants) |variant| {
                    for (variant.payload_types) |payload_expr| {
                        const payload_ty = try self.resolveTypeExpr(payload_expr, ctx);
                        if (!(try self.equalitySupportedInner(payload_ty, stack))) break :blk false;
                    }
                }
                break :blk true;
            },
        };
    }

    fn failEqualityUnsupported(self: *Codegen, ty: *const Type, span: Span) anyerror {
        const decl = self.current_decl orelse if (self.active_fn_decl_index) |idx| self.fnDecl(idx) else unreachable;
        return self.fail(.{
            .eq_unsupported_at_instantiation = .{
                .instantiated_type = try self.typeStringGpa(ty),
                .span = self.fileSpanForCurrentDecl(span),
                .fn_name = decl.name,
                .type_args = try self.typeArgsStringsGpa(self.active_type_args),
            },
        });
    }

    fn typeStringGpa(self: *Codegen, ty: *const Type) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.gpa);
        errdefer out.deinit();
        try type_check.formatType(ty, self.ast_module, &out.writer);
        return out.toOwnedSlice();
    }

    fn typeArgsStringsGpa(self: *Codegen, type_args: []const *const Type) ![]const []const u8 {
        const items = try self.gpa.alloc([]const u8, type_args.len);
        for (type_args, 0..) |arg, i| {
            items[i] = try self.typeStringGpa(arg);
        }
        return items;
    }

    fn instantiationChainNames(self: *Codegen) ![]const []const u8 {
        const names = try self.gpa.alloc([]const u8, self.in_flight_fns.items.len);
        for (self.in_flight_fns.items, 0..) |key, i| {
            names[i] = self.fnDecl(key.decl_index).name;
        }
        return names;
    }

    fn findFnInstantiation(self: *Codegen, key: FnKey) ?FnInstantiation {
        for (self.fn_table_generic.items) |entry| {
            if (self.fnKeyEqual(entry.key, key)) return entry;
        }
        return null;
    }

    fn fnKeyEqual(self: *Codegen, a: FnKey, b: FnKey) bool {
        _ = self;
        if (a.decl_index != b.decl_index) return false;
        if (a.type_args.len != b.type_args.len) return false;
        for (a.type_args, b.type_args) |lhs, rhs| {
            if (!type_check.equal(lhs, rhs)) return false;
        }
        return true;
    }

    fn findImplInstantiation(self: *Codegen, key: ImplKey) ?ImplInstantiation {
        for (self.impl_table.items) |entry| {
            if (self.implKeyEqual(entry.key, key)) return entry;
        }
        return null;
    }

    fn implKeyEqual(self: *Codegen, a: ImplKey, b: ImplKey) bool {
        _ = self;
        if (a.impl_decl_index != b.impl_decl_index) return false;
        if (!std.mem.eql(u8, a.method_name, b.method_name)) return false;
        if (a.type_args.len != b.type_args.len) return false;
        for (a.type_args, b.type_args) |lhs, rhs| {
            if (!type_check.equal(lhs, rhs)) return false;
        }
        return true;
    }

    fn enumKeyEqual(self: *Codegen, a: EnumKey, b: EnumKey) bool {
        _ = self;
        if (a.decl_index != b.decl_index) return false;
        if (a.type_args.len != b.type_args.len) return false;
        for (a.type_args, b.type_args) |lhs, rhs| {
            if (!type_check.equal(lhs, rhs)) return false;
        }
        return true;
    }

    fn fnDecl(self: *Codegen, decl_index: u32) *const ast.FnDecl {
        return switch (self.ast_module.decls[decl_index]) {
            .fn_ => |*decl| decl,
            else => unreachable,
        };
    }

    fn implDecl(self: *Codegen, decl_index: u32) *const ast.ImplDecl {
        return switch (self.ast_module.decls[decl_index]) {
            .impl => |*decl| decl,
            else => unreachable,
        };
    }

    fn implMethod(self: *Codegen, impl_decl: *const ast.ImplDecl, method_name: []const u8) ?*const ast.FnDecl {
        _ = self;
        for (impl_decl.methods) |*method| {
            if (std.mem.eql(u8, method.name, method_name)) return method;
        }
        return null;
    }

    fn enumDecl(self: *Codegen, decl_index: u32) *const ast.EnumDecl {
        return switch (self.ast_module.decls[decl_index]) {
            .enum_ => |*decl| decl,
            else => unreachable,
        };
    }

    fn findEnumDeclIndex(self: *Codegen, name: []const u8) ?u32 {
        for (self.ast_module.decls, 0..) |decl, i| {
            switch (decl) {
                .enum_ => |enum_decl| if (std.mem.eql(u8, enum_decl.name, name)) return @intCast(i),
                .fn_, .extern_fn, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn findImplDeclIndex(self: *Codegen, target: *const ast.ImplDecl) ?u32 {
        for (self.ast_module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .impl => |*impl_decl| if (impl_decl == target) return @intCast(i),
                .fn_, .extern_fn, .enum_, .trait_, .import => {},
            }
        }
        return null;
    }

    fn findImplDeclIndexForTraitAndType(self: *Codegen, trait_decl_index: u32, receiver_type: *const Type) !?u32 {
        const trait_name = switch (self.ast_module.decls[trait_decl_index]) {
            .trait_ => |decl| decl.name,
            else => return null,
        };
        for (self.ast_module.decls, 0..) |decl, i| {
            const impl_decl = switch (decl) {
                .impl => |node| node,
                else => continue,
            };
            if (!std.mem.eql(u8, impl_decl.trait_name, trait_name)) continue;
            const impl_type = try self.resolveTypeExpr(impl_decl.type_expr, null);
            if (type_check.equal(impl_type, receiver_type)) return @intCast(i);
        }
        return null;
    }

    fn findFnDeclIndex(self: *Codegen, target: *const ast.FnDecl) ?u32 {
        for (self.ast_module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .fn_ => |*fn_decl| if (fn_decl == target) return @intCast(i),
                .extern_fn, .enum_, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn findExternDeclIndex(self: *Codegen, target: *const ast.ExternFnDecl) ?u32 {
        for (self.ast_module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .extern_fn => |*extern_decl| if (extern_decl == target) return @intCast(i),
                .fn_, .enum_, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn emitLinkSidecar(self: *Codegen, output_path: []const u8) !void {
        const sidecar_path = try std.fmt.allocPrint(self.arena, "{s}.link.txt", .{output_path});
        var seen = std.StringHashMap(void).init(self.arena);
        var libs = std.ArrayList([]const u8).empty;
        for (self.ast_module.decls) |decl| {
            switch (decl) {
                .extern_fn => |extern_decl| {
                    if (std.mem.eql(u8, extern_decl.library, "c")) continue;
                    const gop = try seen.getOrPut(extern_decl.library);
                    if (!gop.found_existing) try libs.append(self.arena, extern_decl.library);
                },
                .fn_, .enum_, .trait_, .impl, .import => {},
            }
        }
        std.mem.sort([]const u8, libs.items, {}, struct {
            fn lessThan(_: void, lhs: []const u8, rhs: []const u8) bool {
                return std.mem.lessThan(u8, lhs, rhs);
            }
        }.lessThan);

        var out = std.Io.Writer.Allocating.init(self.arena);
        for (libs.items) |lib| {
            try out.writer.print("-l{s}\n", .{lib});
        }
        const bytes = try out.toOwnedSlice();
        try self.writeOutputFile(sidecar_path, bytes);
    }

    fn writeOutputFile(self: *Codegen, output_path: []const u8, bytes: []const u8) !void {
        const path_z = try self.arena.dupeZ(u8, output_path);
        const file = std.c.fopen(path_z, "wb") orelse return error.CEmitOpenFailed;
        defer _ = std.c.fclose(file);
        if (bytes.len == 0) return;
        const written = std.c.fwrite(bytes.ptr, 1, bytes.len, file);
        if (written != bytes.len) return error.CEmitWriteFailed;
    }

    fn lookupVariantIndex(self: *Codegen, decl_index: u32, name: []const u8) ?usize {
        const decl = self.enumDecl(decl_index);
        for (decl.variants, 0..) |variant, i| {
            if (std.mem.eql(u8, variant.name, name)) return i;
        }
        return null;
    }

    fn allocType(self: *Codegen, ty: Type) !*const Type {
        const ptr = try self.arena.create(Type);
        ptr.* = ty;
        return ptr;
    }

    fn allocEnumType(self: *Codegen, decl_index: u32, type_args: []const *const Type) !*const Type {
        const stored_args = try self.arena.dupe(*const Type, type_args);
        return self.allocType(.{ .enum_ = .{ .decl_index = decl_index, .type_args = stored_args } });
    }

    fn constI32(self: *Codegen, value: u32) llvm.LLVMValueRef {
        return llvm.constInt(self.i32_ty, value, false);
    }

    fn constI32Signed(self: *Codegen, value: i32) llvm.LLVMValueRef {
        return llvm.constInt(self.i32_ty, @as(u32, @bitCast(value)), true);
    }

    fn constI64(self: *Codegen, value: i64) llvm.LLVMValueRef {
        return llvm.constInt(self.i64_ty, @as(u64, @bitCast(value)), true);
    }

    fn fail(self: *Codegen, err: CodegenError) anyerror {
        _ = self;
        last_error = err;
        return switch (err) {
            .backend_disabled => error.LlvmBackendDisabled,
            .builtin_not_supported => error.BuiltinNotSupported,
            .recursive_enum => error.RecursiveEnum,
            .infinite_instantiation => error.InfiniteInstantiation,
            .eq_unsupported_at_instantiation => error.EqUnsupportedAtInstantiation,
            .llvm_verify_failed => error.LlvmVerifyFailed,
            .c_emit_failed => error.CEmitFailed,
        };
    }
};

fn isUnit(ty: *const Type) bool {
    return switch (ty.*) {
        .unit_ => true,
        else => false,
    };
}

fn hashMapKeyKind(ty: *const Type) u32 {
    return switch (ty.*) {
        .i64_ => 0,
        .str_ => 1,
        .u64_ => 2,
        else => unreachable,
    };
}

fn typeExprIsName(type_expr: ast.TypeExpr, name: []const u8) bool {
    return switch (type_expr) {
        .ident => |ident| std.mem.eql(u8, ident.name, name) and ident.args.len == 0,
        .fn_ => false,
    };
}

fn exprSpan(expr: *const ast.Expr) Span {
    return switch (expr.*) {
        .int_lit => |node| node.span,
        .float_lit => |node| node.span,
        .bool_lit => |node| node.span,
        .str_lit => |node| node.span,
        .ident => |node| node.span,
        .result_ref => |node| node.span,
        .lambda => |node| node.span,
        .binary => |node| node.span,
        .unary => |node| node.span,
        .call => |node| node.span,
        .qualified_call => |node| node.span,
        .variant_ctor => |node| node.span,
        .match_ => |node| node.span,
    };
}
