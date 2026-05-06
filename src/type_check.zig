const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const effect_check = @import("effect_check.zig");
const import_driver = @import("import_driver.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;
pub const FileId = import_driver.FileId;
pub const FileSpan = import_driver.FileSpan;
pub const GraphContext = import_driver.GraphContext;

pub const TypeKind = enum {
    i64_,
    u64_,
    f64_,
    bool_,
    str_,
    ptr_,
    allocator_,
    unit_,
    enum_,
    builtin_vec,
    builtin_hashmap,
    fn_,
    type_param,
    self_marker,
    err_,
};

pub const TypeParamOwner = enum {
    fn_,
    enum_,
    builtin_,
    trait_,
    impl_,
};

pub const Type = union(TypeKind) {
    i64_,
    u64_,
    f64_,
    bool_,
    str_,
    ptr_,
    allocator_,
    unit_,
    enum_: struct {
        decl_index: u32,
        type_args: []const *const Type,
    },
    builtin_vec: struct {
        elem: *const Type,
    },
    builtin_hashmap: struct {
        key: *const Type,
        value: *const Type,
    },
    fn_: FnType,
    type_param: struct {
        owner: TypeParamOwner,
        decl_index: u32,
        param_index: u32,
    },
    self_marker,
    err_,
};

pub const FnType = struct {
    params: []const *const Type,
    return_type: *const Type,
    effects: effect_check.EffectSet,
    effect_polymorphic: bool = false,
};

pub const LambdaCapture = struct {
    name: []const u8,
    ty: *const Type,
    synthetic: bool = false,
};

pub const LambdaConstructionInfo = struct {
    fn_type: *const Type,
    captures: []const LambdaCapture,
    construction_effects: effect_check.EffectSet,
};

pub const FnCallInstantiation = struct {
    callee_decl_index: u32,
    type_args: []const *const Type,
    caller_owner: DeferredHashMapKeyOwner,
    call_span: FileSpan,
};

pub const BuiltinCallInstantiation = struct {
    builtin_index: u32,
    type_args: []const *const Type,
    caller_owner: DeferredHashMapKeyOwner,
};

pub const ImplMethodKey = struct {
    impl_decl_index: u32,
    method_name: []const u8,
    type_args: []const *const Type,
};

pub const ImplCallInstantiation = struct {
    key: ?ImplMethodKey,
    trait_decl_index: u32,
    method_name: []const u8,
    receiver_type: *const Type,
    type_args: []const *const Type,
};

pub const DeferredHashMapKeyOwner = union(enum) {
    fn_: u32,
    enum_: u32,
    none,
};

pub const DeferredHashMapKeyCheck = struct {
    key_type: *const Type,
    owner: DeferredHashMapKeyOwner,
    lift_span: FileSpan,
};

pub const EnumInstantiationSite = struct {
    enum_decl_index: u32,
    type_args: []const *const Type,
    caller_owner: DeferredHashMapKeyOwner,
    site_span: FileSpan,
};

pub const MainSignatureInvalidReason = enum {
    has_value_params,
    wrong_return_type,
    has_type_params,
};

pub const TypeErrorKind = enum {
    type_mismatch,
    return_type_mismatch,
    cond_must_be_bool,
    arith_requires_i64,
    arith_type_mismatch,
    bit_op_requires_integer,
    cmp_requires_i64,
    eq_requires_same_type,
    eq_unsupported_type,
    neg_requires_i64,
    undefined_identifier,
    undefined_function,
    arity_mismatch,
    main_missing,
    main_signature_invalid,
    main_in_non_root_file,
    unknown_type,
    type_arg_arity_mismatch,
    decl_redeclared,
    enum_variant_redeclared,
    duplicate_param,
    not_an_enum,
    unknown_variant,
    variant_arity_mismatch,
    pattern_arity_mismatch,
    match_scrutinee_must_be_enum,
    non_exhaustive_match,
    unreachable_arm,
    match_arm_type_mismatch,
    cannot_infer_variant_type,
    assign_to_undefined,
    assign_type_mismatch,
    contract_not_bool,
    contract_has_effects,
    result_outside_ensures,
    cannot_infer_fn_type_args,
    lambda_needs_allocator,
    hashmap_unsupported_key,
    ffi_type_not_marshalable,
    eq_unsupported_collection,
    trait_constraint_not_satisfied,
    trait_method_ambiguous,
    shadowed_binding,
    unused_binding,
};

pub const TypeError = union(TypeErrorKind) {
    type_mismatch: struct {
        expected: *const Type,
        actual: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    return_type_mismatch: struct {
        expected: *const Type,
        actual: *const Type,
        return_span: FileSpan,
        fn_name_span: FileSpan,
    },
    cond_must_be_bool: struct {
        actual: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    arith_requires_i64: struct {
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    arith_type_mismatch: struct {
        lhs: *const Type,
        rhs: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    bit_op_requires_integer: struct {
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    cmp_requires_i64: struct {
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    eq_requires_same_type: struct {
        lhs: *const Type,
        rhs: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    eq_unsupported_type: struct {
        actual: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
        note: ?[]const u8 = null,
        call_span: ?FileSpan = null,
    },
    neg_requires_i64: struct {
        actual: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    undefined_identifier: struct {
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    undefined_function: struct {
        call_span: FileSpan,
        callee_name_span: FileSpan,
        fn_name_span: FileSpan,
    },
    arity_mismatch: struct {
        callee_name_span: FileSpan,
        call_span: FileSpan,
        expected: u32,
        actual: u32,
        fn_name_span: FileSpan,
    },
    main_missing: struct {
        span: FileSpan,
    },
    main_signature_invalid: struct {
        decl_span: FileSpan,
        fn_name_span: FileSpan,
        reason: MainSignatureInvalidReason,
    },
    main_in_non_root_file: struct {
        decl_span: FileSpan,
        fn_name_span: FileSpan,
    },
    unknown_type: struct {
        type_span: FileSpan,
        name_span: FileSpan,
        decl_name_span: FileSpan,
    },
    type_arg_arity_mismatch: struct {
        type_span: FileSpan,
        name_span: FileSpan,
        decl_name_span: FileSpan,
        expected: u32,
        actual: u32,
    },
    decl_redeclared: struct {
        first_name_span: FileSpan,
        second_name_span: FileSpan,
        reserved_by_stdlib: bool = false,
    },
    enum_variant_redeclared: struct {
        enum_name_span: FileSpan,
        first_name_span: FileSpan,
        second_name_span: FileSpan,
    },
    duplicate_param: struct {
        fn_name_span: FileSpan,
        first_name_span: FileSpan,
        second_name_span: FileSpan,
    },
    not_an_enum: struct {
        enum_name_span: FileSpan,
        use_span: FileSpan,
        fn_name_span: FileSpan,
    },
    unknown_variant: struct {
        enum_name_span: FileSpan,
        variant_name_span: FileSpan,
        use_span: FileSpan,
        fn_name_span: FileSpan,
    },
    variant_arity_mismatch: struct {
        enum_name_span: FileSpan,
        variant_name_span: FileSpan,
        use_span: FileSpan,
        expected: u32,
        actual: u32,
        fn_name_span: FileSpan,
    },
    pattern_arity_mismatch: struct {
        enum_name: []const u8,
        variant_name: []const u8,
        variant_name_span: FileSpan,
        pattern_span: FileSpan,
        expected: u32,
        actual: u32,
        fn_name_span: FileSpan,
    },
    match_scrutinee_must_be_enum: struct {
        span: FileSpan,
        actual: *const Type,
        fn_name_span: FileSpan,
    },
    non_exhaustive_match: struct {
        match_span: FileSpan,
        fn_name_span: FileSpan,
        enum_name: []const u8,
        missing_variant_name: []const u8,
    },
    unreachable_arm: struct {
        arm_span: FileSpan,
        fn_name_span: FileSpan,
    },
    match_arm_type_mismatch: struct {
        expected: *const Type,
        actual: *const Type,
        arm_span: FileSpan,
        fn_name_span: FileSpan,
    },
    cannot_infer_variant_type: struct {
        ctor_span: FileSpan,
        enum_name_span: FileSpan,
        variant_name_span: FileSpan,
        fn_name_span: FileSpan,
    },
    assign_to_undefined: struct {
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    assign_type_mismatch: struct {
        expected: *const Type,
        actual: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    contract_not_bool: struct {
        actual: *const Type,
        clause_kind: ast.ContractKind,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    contract_has_effects: struct {
        effects: effect_check.EffectSet,
        clause_kind: ast.ContractKind,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    result_outside_ensures: struct {
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    cannot_infer_fn_type_args: struct {
        callee_name_span: FileSpan,
        fn_name_span: FileSpan,
        unconstrained: []const []const u8,
    },
    lambda_needs_allocator: struct {
        lambda_span: FileSpan,
        fn_name_span: FileSpan,
    },
    hashmap_unsupported_key: struct {
        key_type: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
        site_span: ?FileSpan = null,
    },
    ffi_type_not_marshalable: struct {
        actual: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    eq_unsupported_collection: struct {
        actual: *const Type,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    trait_constraint_not_satisfied: struct {
        type_arg: *const Type,
        trait_name: []const u8,
        trait_name_span: FileSpan,
        span: FileSpan,
        fn_name_span: FileSpan,
    },
    trait_method_ambiguous: struct {
        method_name: []const u8,
        method_name_span: FileSpan,
        call_span: FileSpan,
        fn_name_span: FileSpan,
    },
    shadowed_binding: struct {
        first_name_span: FileSpan,
        second_name_span: FileSpan,
        fn_name_span: FileSpan,
    },
    unused_binding: struct {
        name_span: FileSpan,
        fn_name_span: FileSpan,
    },
};

pub const StaticCheckResult = struct {
    type_errors: []const TypeError,
    import_errors: []const import_driver.ImportError,
    effect_errors: []const effect_check.EffectError,
    arena: *std.heap.ArenaAllocator,
    gpa: Allocator,
    files: []const import_driver.ParsedFile,
    decl_files: []const FileId,
    file_imports: []const []const FileId,
    file_import_decls: []const []const import_driver.ImportDeclRef,
    expr_types: std.AutoArrayHashMapUnmanaged(*const ast.Expr, *const Type),
    lambda_construction: std.AutoArrayHashMapUnmanaged(*const ast.Expr, LambdaConstructionInfo),
    lambda_construction_effects: std.AutoArrayHashMapUnmanaged(*const ast.Expr, effect_check.EffectSet),
    closure_call_effects: std.AutoArrayHashMapUnmanaged(*const ast.Expr, effect_check.EffectSet),
    fn_call_instantiations: std.AutoArrayHashMapUnmanaged(*const ast.Expr, FnCallInstantiation),
    builtin_call_instantiations: std.AutoArrayHashMapUnmanaged(*const ast.Expr, BuiltinCallInstantiation),
    impl_call_instantiations: std.AutoArrayHashMapUnmanaged(*const ast.Expr, ImplCallInstantiation),
    deferred_hashmap_key_checks: std.ArrayListUnmanaged(DeferredHashMapKeyCheck),
    enum_instantiation_sites: std.ArrayListUnmanaged(EnumInstantiationSite),

    pub fn ok(self: *const StaticCheckResult) bool {
        return self.type_errors.len == 0 and self.import_errors.len == 0 and self.effect_errors.len == 0;
    }

    /// Expr keys are non-owning pointers into the parse arena, so the parse
    /// result must outlive this static-check result. Map storage and Type
    /// values are arena-backed by `arena`.
    pub fn typeOf(self: *const StaticCheckResult, expr: *const ast.Expr) ?*const Type {
        return self.expr_types.get(expr);
    }

    pub fn deinit(self: *StaticCheckResult) void {
        self.arena.deinit();
        self.gpa.destroy(self.arena);
        self.* = undefined;
    }
};

const DeclKind = enum {
    fn_,
    extern_fn,
    enum_,
    trait_,
};

const DeclLookup = struct {
    kind: DeclKind,
    decl_index: u32,
};

const FnSig = struct {
    decl: ?*const ast.FnDecl = null,
    extern_decl: ?*const ast.ExternFnDecl = null,
    decl_index: u32,
    param_types: []const *const Type,
    return_type: *const Type,
    type_param_map: *const std.StringHashMap(u32),

    fn nameSpan(self: FnSig) Span {
        if (self.decl) |decl| return decl.name_span;
        return self.extern_decl.?.name_span;
    }

    fn effects(self: FnSig) []const ast.EffectRef {
        if (self.decl) |decl| return decl.effects;
        return self.extern_decl.?.effects;
    }
};

const EnumVariantInfo = struct {
    name: []const u8,
    name_span: Span,
    payload_types: []const *const Type,
};

const EnumInfo = struct {
    decl: *const ast.EnumDecl,
    variants: []const EnumVariantInfo,
};

const TraitMethodInfo = struct {
    sig: *const ast.TraitMethodSig,
    param_types: []const *const Type,
    return_type: *const Type,
    effects: effect_check.EffectSet,
};

const TraitInfo = struct {
    decl: *const ast.TraitDecl,
    decl_index: u32,
    methods: []const TraitMethodInfo,
};

const ImplMethodInfo = struct {
    decl: *const ast.FnDecl,
    trait_method_index: u32,
    param_types: []const *const Type,
    return_type: *const Type,
    effects: effect_check.EffectSet,
};

const ImplInfo = struct {
    decl: *const ast.ImplDecl,
    decl_index: u32,
    trait_decl_index: u32,
    impl_type: *const Type,
    methods: []const ImplMethodInfo,
};

const LocalBinding = struct {
    name: []const u8,
    name_span: Span,
    ty: *const Type,
    scope_depth: u32,
    is_lambda_param: bool,
    is_let_binding: bool,
    read_count: u32 = 0,
};

const LocalEnv = struct {
    alloc: Allocator,
    fn_name_span: Span,
    return_type: *const Type,
    type_param_scope: ?TypeParamScope = null,
    result_ref_allowed: bool = false,
    scope_depth: u32 = 0,
    bindings: std.ArrayList(LocalBinding) = .empty,

    fn lookupBindingIndex(self: *const LocalEnv, name: []const u8) ?usize {
        var i: usize = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, self.bindings.items[i].name, name)) return i;
        }
        return null;
    }

    fn lookupBinding(self: *const LocalEnv, name: []const u8) ?LocalBinding {
        const index = self.lookupBindingIndex(name) orelse return null;
        return self.bindings.items[index];
    }

    fn lookup(self: *const LocalEnv, name: []const u8) ?*const Type {
        return if (self.lookupBinding(name)) |binding| binding.ty else null;
    }

    fn bindParam(self: *LocalEnv, name: []const u8, name_span: Span, ty: *const Type) Allocator.Error!void {
        try self.bindings.append(self.alloc, .{
            .name = name,
            .name_span = name_span,
            .ty = ty,
            .scope_depth = self.scope_depth,
            .is_lambda_param = false,
            .is_let_binding = false,
        });
    }

    fn bindLet(self: *LocalEnv, name: []const u8, name_span: Span, ty: *const Type) Allocator.Error!void {
        try self.bindings.append(self.alloc, .{
            .name = name,
            .name_span = name_span,
            .ty = ty,
            .scope_depth = self.scope_depth,
            .is_lambda_param = false,
            .is_let_binding = true,
        });
    }

    fn bindPattern(self: *LocalEnv, name: []const u8, name_span: Span, ty: *const Type) Allocator.Error!void {
        try self.bindings.append(self.alloc, .{
            .name = name,
            .name_span = name_span,
            .ty = ty,
            .scope_depth = self.scope_depth,
            .is_lambda_param = false,
            .is_let_binding = false,
        });
    }

    fn bindLambdaParam(self: *LocalEnv, name: []const u8, name_span: Span, ty: *const Type) Allocator.Error!void {
        try self.bindings.append(self.alloc, .{
            .name = name,
            .name_span = name_span,
            .ty = ty,
            .scope_depth = self.scope_depth,
            .is_lambda_param = true,
            .is_let_binding = false,
        });
    }

    fn assign(self: *LocalEnv, name: []const u8, ty: *const Type) ?*const Type {
        var i: usize = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, self.bindings.items[i].name, name)) {
                const previous = self.bindings.items[i].ty;
                self.bindings.items[i].ty = ty;
                return previous;
            }
        }
        return null;
    }
};

const TypeParamScope = struct {
    owner: TypeParamOwner,
    decl_index: u32,
    map: *const std.StringHashMap(u32),
    self_type: ?*const Type = null,
    self_allowed: bool = false,
};

const LambdaFrame = struct {
    depth: u32,
    captures: std.ArrayListUnmanaged(LambdaCapture) = .empty,
    needs_allocator_capture: bool = false,
};

const Checker = struct {
    alloc: Allocator,
    module: *const ast.Module,
    graph: *const GraphContext,
    namespace: std.StringHashMap(DeclLookup),
    fn_sigs: []?FnSig,
    enum_infos: []?EnumInfo,
    trait_infos: []?TraitInfo,
    impl_infos: []?ImplInfo,
    fn_sig_resolved: []bool,
    enum_resolved: []bool,
    trait_resolved: []bool,
    impl_resolved: []bool,
    file_errors: std.ArrayList(TypeError),
    import_errors: std.ArrayList(import_driver.ImportError),
    signature_buffers: []std.ArrayList(TypeError),
    body_buffers: []std.ArrayList(TypeError),
    i64_type: *const Type,
    u64_type: *const Type,
    f64_type: *const Type,
    bool_type: *const Type,
    str_type: *const Type,
    ptr_type: *const Type,
    allocator_type: *const Type,
    unit_type: *const Type,
    err_type: *const Type,
    expr_types: std.AutoArrayHashMapUnmanaged(*const ast.Expr, *const Type),
    fn_call_instantiations: std.AutoArrayHashMapUnmanaged(*const ast.Expr, FnCallInstantiation),
    builtin_call_instantiations: std.AutoArrayHashMapUnmanaged(*const ast.Expr, BuiltinCallInstantiation),
    impl_call_instantiations: std.AutoArrayHashMapUnmanaged(*const ast.Expr, ImplCallInstantiation),
    deferred_hashmap_key_checks: std.ArrayListUnmanaged(DeferredHashMapKeyCheck),
    enum_instantiation_sites: std.ArrayListUnmanaged(EnumInstantiationSite),
    lambda_construction: std.AutoArrayHashMapUnmanaged(*const ast.Expr, LambdaConstructionInfo),
    lambda_construction_effects: std.AutoArrayHashMapUnmanaged(*const ast.Expr, effect_check.EffectSet),
    closure_call_effects: std.AutoArrayHashMapUnmanaged(*const ast.Expr, effect_check.EffectSet),
    lambda_frames: std.ArrayListUnmanaged(LambdaFrame),
    current_lambda_depth: u32 = 0,
    current_allocator_binding: ?LocalBinding = null,
    used_import_decls: []bool,
    import_first_use_spans: []?FileSpan,
    // Per-(importing_file_id, target_file_id) usage tracking. used_import_edges[i*N+j]
    // is true iff importing file i ever referenced a decl owned by file j.
    // Avoids the cross-file masking bug where file A's used import of B suppresses
    // file C's UNUSED import of B (Codex Round 3 Important #3).
    used_import_edges: []bool,
    file_count: u32,

    fn init(alloc: Allocator, module: *const ast.Module, graph: *const GraphContext) Allocator.Error!Checker {
        var checker = Checker{
            .alloc = alloc,
            .module = module,
            .graph = graph,
            .namespace = std.StringHashMap(DeclLookup).init(alloc),
            .fn_sigs = try alloc.alloc(?FnSig, module.decls.len),
            .enum_infos = try alloc.alloc(?EnumInfo, module.decls.len),
            .trait_infos = try alloc.alloc(?TraitInfo, module.decls.len),
            .impl_infos = try alloc.alloc(?ImplInfo, module.decls.len),
            .fn_sig_resolved = try alloc.alloc(bool, module.decls.len),
            .enum_resolved = try alloc.alloc(bool, module.decls.len),
            .trait_resolved = try alloc.alloc(bool, module.decls.len),
            .impl_resolved = try alloc.alloc(bool, module.decls.len),
            .file_errors = .empty,
            .import_errors = .empty,
            .signature_buffers = try alloc.alloc(std.ArrayList(TypeError), module.decls.len),
            .body_buffers = try alloc.alloc(std.ArrayList(TypeError), module.decls.len),
            .i64_type = undefined,
            .u64_type = undefined,
            .f64_type = undefined,
            .bool_type = undefined,
            .str_type = undefined,
            .ptr_type = undefined,
            .allocator_type = undefined,
            .unit_type = undefined,
            .err_type = undefined,
            .expr_types = .empty,
            .lambda_construction = .empty,
            .lambda_construction_effects = .empty,
            .closure_call_effects = .empty,
            .fn_call_instantiations = .empty,
            .builtin_call_instantiations = .empty,
            .impl_call_instantiations = .empty,
            .deferred_hashmap_key_checks = .empty,
            .enum_instantiation_sites = .empty,
            .lambda_frames = .empty,
            .used_import_decls = try alloc.alloc(bool, module.decls.len),
            .import_first_use_spans = try alloc.alloc(?FileSpan, module.decls.len),
            .file_count = @intCast(graph.files.len),
            .used_import_edges = blk: {
                const n: usize = @intCast(graph.files.len);
                const edges = try alloc.alloc(bool, n * n);
                @memset(edges, false);
                break :blk edges;
            },
        };

        for (checker.fn_sigs) |*slot| slot.* = null;
        for (checker.enum_infos) |*slot| slot.* = null;
        for (checker.trait_infos) |*slot| slot.* = null;
        for (checker.impl_infos) |*slot| slot.* = null;
        @memset(checker.fn_sig_resolved, false);
        @memset(checker.enum_resolved, false);
        @memset(checker.trait_resolved, false);
        @memset(checker.impl_resolved, false);
        for (checker.signature_buffers) |*buf| buf.* = .empty;
        for (checker.body_buffers) |*buf| buf.* = .empty;
        @memset(checker.used_import_decls, false);
        @memset(checker.import_first_use_spans, null);

        checker.i64_type = try checker.allocType(.i64_);
        checker.u64_type = try checker.allocType(.u64_);
        checker.f64_type = try checker.allocType(.f64_);
        checker.bool_type = try checker.allocType(.bool_);
        checker.str_type = try checker.allocType(.str_);
        checker.ptr_type = try checker.allocType(.ptr_);
        checker.allocator_type = try checker.allocType(.allocator_);
        checker.unit_type = try checker.allocType(.unit_);
        checker.err_type = try checker.allocType(.err_);

        return checker;
    }

    fn analyze(self: *Checker) Allocator.Error![]const TypeError {
        try self.registerDecls();
        try self.checkNonRootMainDecls();
        try self.resolveAllSignatures();
        try self.checkAllBodies();
        try self.validateDeferredHashMapKeys();
        try self.validatePtrEqualityInstantiations();
        try self.checkMain();
        try self.checkUnusedImports();
        return self.collectTypeErrors();
    }

    fn registerDecls(self: *Checker) Allocator.Error!void {
        for (self.module.decls, 0..) |*decl, decl_index_usize| {
            const decl_index: u32 = @intCast(decl_index_usize);
            const name, const name_span, const kind = switch (decl.*) {
                .fn_ => |*fn_decl| .{ fn_decl.name, fn_decl.name_span, DeclKind.fn_ },
                .extern_fn => |*extern_decl| .{ extern_decl.name, extern_decl.name_span, DeclKind.extern_fn },
                .enum_ => |*enum_decl| .{ enum_decl.name, enum_decl.name_span, DeclKind.enum_ },
                .trait_ => |*trait_decl| .{ trait_decl.name, trait_decl.name_span, DeclKind.trait_ },
                .impl => continue,
                .import => continue,
            };

            if (!ast.isSyntheticDecl(decl.*) and isReservedBuiltinTypeName(name)) {
                try self.pushSigError(decl_index_usize, .{
                    .decl_redeclared = .{
                        .first_name_span = self.fileSpanForFile(.{ .start = 0, .end = 0 }, 0),
                        .second_name_span = self.fileSpanForDecl(decl_index_usize, name_span),
                        .reserved_by_stdlib = true,
                    },
                });
                continue;
            }

            const gop = try self.namespace.getOrPut(name);
            if (!gop.found_existing) {
                gop.value_ptr.* = .{ .kind = kind, .decl_index = decl_index };
                continue;
            }

            try self.pushSigError(decl_index_usize, .{
                .decl_redeclared = .{
                    .first_name_span = self.declNameSpan(gop.value_ptr.decl_index),
                    .second_name_span = self.fileSpanForDecl(decl_index_usize, name_span),
                    .reserved_by_stdlib = ast.isSyntheticDecl(self.module.decls[gop.value_ptr.decl_index]),
                },
            });
        }
    }

    fn checkNonRootMainDecls(self: *Checker) Allocator.Error!void {
        for (self.module.decls, 0..) |decl, decl_index| {
            const fn_decl = switch (decl) {
                .fn_ => |node| node,
                else => continue,
            };
            if (!std.mem.eql(u8, fn_decl.name, "main")) continue;
            if (self.fileOfDecl(decl_index) == 0) continue;
            try self.pushBodyError(decl_index, .{
                .main_in_non_root_file = .{
                    .decl_span = self.fileSpanForDecl(decl_index, fn_decl.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, fn_decl.name_span),
                },
            });
        }
    }

    fn resolveAllSignatures(self: *Checker) Allocator.Error!void {
        for (self.module.decls, 0..) |_, decl_index| {
            try self.ensureEnumInfo(decl_index);
            try self.ensureFnSig(decl_index);
            try self.ensureTraitInfo(decl_index);
        }
        for (self.module.decls, 0..) |_, decl_index| {
            try self.ensureImplInfo(decl_index);
        }
    }

    fn ensureEnumInfo(self: *Checker, decl_index: usize) Allocator.Error!void {
        if (decl_index >= self.module.decls.len or self.enum_resolved[decl_index]) return;

        const decl = switch (self.module.decls[decl_index]) {
            .enum_ => |*enum_decl| enum_decl,
            else => return,
        };

        self.enum_resolved[decl_index] = true;

        var type_param_map = std.StringHashMap(u32).init(self.alloc);
        for (decl.type_params, 0..) |type_param, i| {
            if (!type_param_map.contains(type_param.name)) {
                try type_param_map.put(type_param.name, @intCast(i));
            }
        }
        const type_param_scope = TypeParamScope{
            .owner = .enum_,
            .decl_index = @intCast(decl_index),
            .map = &type_param_map,
        };

        var seen_variants = std.StringHashMap(Span).init(self.alloc);
        var variants: std.ArrayList(EnumVariantInfo) = .empty;

        for (decl.variants) |variant| {
            if (seen_variants.get(variant.name)) |first_name_span| {
                try self.pushSigError(decl_index, .{
                    .enum_variant_redeclared = .{
                        .enum_name_span = self.fileSpanForDecl(decl_index, decl.name_span),
                        .first_name_span = self.fileSpanForDecl(decl_index, first_name_span),
                        .second_name_span = self.fileSpanForDecl(decl_index, variant.name_span),
                    },
                });
            } else {
                try seen_variants.put(variant.name, variant.name_span);
            }

            var payload_types: std.ArrayList(*const Type) = .empty;
            for (variant.payload_types) |payload_type| {
                try payload_types.append(
                    self.alloc,
                    try self.resolveTypeExpr(
                        decl_index,
                        decl.name_span,
                        payload_type,
                        type_param_scope,
                    ),
                );
            }

            try variants.append(self.alloc, .{
                .name = variant.name,
                .name_span = variant.name_span,
                .payload_types = try payload_types.toOwnedSlice(self.alloc),
            });
        }

        self.enum_infos[decl_index] = .{
            .decl = decl,
            .variants = try variants.toOwnedSlice(self.alloc),
        };
    }

    fn ensureFnSig(self: *Checker, decl_index: usize) Allocator.Error!void {
        if (decl_index >= self.module.decls.len or self.fn_sig_resolved[decl_index]) return;

        const fn_decl, const extern_decl = switch (self.module.decls[decl_index]) {
            .fn_ => |*decl| .{ decl, null },
            .extern_fn => |*decl| .{ null, decl },
            else => return,
        };
        const name_span = if (fn_decl) |decl| decl.name_span else extern_decl.?.name_span;
        const type_params = if (fn_decl) |decl| decl.type_params else &.{};
        const params = if (fn_decl) |decl| decl.params else extern_decl.?.params;
        const return_type_expr = if (fn_decl) |decl| decl.return_type else extern_decl.?.return_type;

        self.fn_sig_resolved[decl_index] = true;

        const type_param_map = try self.alloc.create(std.StringHashMap(u32));
        type_param_map.* = std.StringHashMap(u32).init(self.alloc);
        for (type_params, 0..) |type_param, i| {
            if (!type_param_map.contains(type_param.name)) {
                try type_param_map.put(type_param.name, @intCast(i));
            }
        }
        const type_param_scope = TypeParamScope{
            .owner = .fn_,
            .decl_index = @intCast(decl_index),
            .map = type_param_map,
        };

        var seen_params = std.StringHashMap(Span).init(self.alloc);
        var param_types: std.ArrayList(*const Type) = .empty;
        for (params) |param| {
            if (seen_params.get(param.name)) |first_name_span| {
                try self.pushSigError(decl_index, .{
                    .duplicate_param = .{
                        .fn_name_span = self.fileSpanForDecl(decl_index, name_span),
                        .first_name_span = self.fileSpanForDecl(decl_index, first_name_span),
                        .second_name_span = self.fileSpanForDecl(decl_index, param.name_span),
                    },
                });
            } else {
                try seen_params.put(param.name, param.name_span);
            }

            try param_types.append(
                self.alloc,
                try self.resolveTypeExpr(decl_index, name_span, param.type_ann, type_param_scope),
            );
        }

        const return_type = try self.resolveTypeExpr(decl_index, name_span, return_type_expr, type_param_scope);
        self.fn_sigs[decl_index] = .{
            .decl = fn_decl,
            .extern_decl = extern_decl,
            .decl_index = @intCast(decl_index),
            .param_types = try param_types.toOwnedSlice(self.alloc),
            .return_type = return_type,
            .type_param_map = type_param_map,
        };
        if (extern_decl) |decl| {
            try self.checkExternMarshalability(decl_index, decl, self.fn_sigs[decl_index].?);
        }
    }

    fn checkExternMarshalability(
        self: *Checker,
        decl_index: usize,
        decl: *const ast.ExternFnDecl,
        sig: FnSig,
    ) Allocator.Error!void {
        for (decl.params, sig.param_types) |param, param_ty| {
            if (ffiParamMarshalable(param_ty)) continue;
            try self.pushSigError(decl_index, .{
                .ffi_type_not_marshalable = .{
                    .actual = param_ty,
                    .span = self.fileSpanForDecl(decl_index, typeExprSpan(param.type_ann)),
                    .fn_name_span = self.fileSpanForDecl(decl_index, decl.name_span),
                },
            });
        }
        if (!ffiReturnMarshalable(sig.return_type)) {
            try self.pushSigError(decl_index, .{
                .ffi_type_not_marshalable = .{
                    .actual = sig.return_type,
                    .span = self.fileSpanForDecl(decl_index, typeExprSpan(decl.return_type)),
                    .fn_name_span = self.fileSpanForDecl(decl_index, decl.name_span),
                },
            });
        }
    }

    fn ensureTraitInfo(self: *Checker, decl_index: usize) Allocator.Error!void {
        if (decl_index >= self.module.decls.len or self.trait_resolved[decl_index]) return;

        const decl = switch (self.module.decls[decl_index]) {
            .trait_ => |*trait_decl| trait_decl,
            else => return,
        };

        self.trait_resolved[decl_index] = true;

        var seen_methods = std.StringHashMap(Span).init(self.alloc);
        var methods: std.ArrayList(TraitMethodInfo) = .empty;
        for (decl.methods) |*method| {
            if (seen_methods.get(method.name)) |first_name_span| {
                try self.pushSigError(decl_index, .{
                    .decl_redeclared = .{
                        .first_name_span = self.fileSpanForDecl(decl_index, first_name_span),
                        .second_name_span = self.fileSpanForDecl(decl_index, method.name_span),
                    },
                });
            } else {
                try seen_methods.put(method.name, method.name_span);
            }

            const type_param_map = try self.alloc.create(std.StringHashMap(u32));
            type_param_map.* = std.StringHashMap(u32).init(self.alloc);
            for (method.type_params, 0..) |type_param, i| {
                if (!type_param_map.contains(type_param.name)) {
                    try type_param_map.put(type_param.name, @intCast(i));
                }
            }
            const type_param_scope = TypeParamScope{
                .owner = .trait_,
                .decl_index = @intCast(decl_index),
                .map = type_param_map,
                .self_allowed = true,
            };

            var param_types: std.ArrayList(*const Type) = .empty;
            for (method.params) |param| {
                try param_types.append(
                    self.alloc,
                    try self.resolveTypeExpr(decl_index, method.name_span, param.type_ann, type_param_scope),
                );
            }
            const return_ty = try self.resolveTypeExpr(decl_index, method.name_span, method.return_type, type_param_scope);

            // Codex Round 3 Important 1: reject trait methods without a Self
            // input. Such methods would typecheck via err_type fallback and hit
            // backend `unreachable` at dispatch time. v0 requires every trait
            // method to have at least one Self-typed parameter so receiver
            // inference can succeed.
            var has_self = false;
            for (param_types.items) |pt| {
                if (typeContainsSelf(pt)) {
                    has_self = true;
                    break;
                }
            }
            if (!has_self) {
                try self.pushSigError(decl_index, .{
                    .undefined_function = .{
                        .call_span = self.fileSpanForDecl(decl_index, method.name_span),
                        .callee_name_span = self.fileSpanForDecl(decl_index, method.name_span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, method.name_span),
                    },
                });
            }

            try methods.append(self.alloc, .{
                .sig = method,
                .param_types = try param_types.toOwnedSlice(self.alloc),
                .return_type = return_ty,
                .effects = effectSetFromRefs(method.effects),
            });
        }

        self.trait_infos[decl_index] = .{
            .decl = decl,
            .decl_index = @intCast(decl_index),
            .methods = try methods.toOwnedSlice(self.alloc),
        };
    }

    fn ensureImplInfo(self: *Checker, decl_index: usize) Allocator.Error!void {
        if (decl_index >= self.module.decls.len or self.impl_resolved[decl_index]) return;

        const decl = switch (self.module.decls[decl_index]) {
            .impl => |*impl_decl| impl_decl,
            else => return,
        };

        self.impl_resolved[decl_index] = true;

        const trait_lookup = self.lookupDecl(decl.trait_name, self.fileOfDecl(decl_index), decl.trait_name_span) orelse {
            try self.pushSigError(decl_index, .{
                .unknown_type = .{
                    .type_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                    .name_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                    .decl_name_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                },
            });
            return;
        };
        if (trait_lookup.kind != .trait_) {
            try self.pushSigError(decl_index, .{
                .unknown_type = .{
                    .type_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                    .name_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                    .decl_name_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                },
            });
            return;
        }

        try self.ensureTraitInfo(trait_lookup.decl_index);
        const trait_info = self.trait_infos[trait_lookup.decl_index] orelse return;
        const empty_map = try self.alloc.create(std.StringHashMap(u32));
        empty_map.* = std.StringHashMap(u32).init(self.alloc);
        const impl_type = try self.resolveTypeExpr(decl_index, decl.trait_name_span, decl.type_expr, .{
            .owner = .impl_,
            .decl_index = @intCast(decl_index),
            .map = empty_map,
        });

        // Codex Round 3 Critical 2: reject duplicate impls of (trait, type)
        // BEFORE registering this one. The first impl seen wins; subsequent
        // impls are flagged as redeclarations. Without this, "first match
        // wins" silently shadows synthetic stdlib impls.
        for (self.impl_infos, 0..) |maybe_existing, existing_idx| {
            if (existing_idx == decl_index) continue;
            const existing = maybe_existing orelse continue;
            if (existing.trait_decl_index != trait_lookup.decl_index) continue;
            if (!equal(existing.impl_type, impl_type)) continue;
            try self.pushSigError(decl_index, .{
                .decl_redeclared = .{
                    .first_name_span = self.fileSpanForDecl(@intCast(existing_idx), existing.decl.trait_name_span),
                    .second_name_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                },
            });
            return;
        }

        var seen_methods = std.StringHashMap(Span).init(self.alloc);
        var methods: std.ArrayList(ImplMethodInfo) = .empty;
        for (decl.methods) |*method| {
            if (seen_methods.get(method.name)) |first_name_span| {
                try self.pushSigError(decl_index, .{
                    .decl_redeclared = .{
                        .first_name_span = self.fileSpanForDecl(decl_index, first_name_span),
                        .second_name_span = self.fileSpanForDecl(decl_index, method.name_span),
                    },
                });
            } else {
                try seen_methods.put(method.name, method.name_span);
            }

            const trait_method_index = self.lookupTraitMethodIndex(trait_info, method.name) orelse {
                try self.pushSigError(decl_index, .{
                    .undefined_function = .{
                        .call_span = self.fileSpanForDecl(decl_index, method.span),
                        .callee_name_span = self.fileSpanForDecl(decl_index, method.name_span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, method.name_span),
                    },
                });
                continue;
            };
            const trait_method = trait_info.methods[trait_method_index];

            const type_param_map = try self.alloc.create(std.StringHashMap(u32));
            type_param_map.* = std.StringHashMap(u32).init(self.alloc);
            for (method.type_params, 0..) |type_param, i| {
                if (!type_param_map.contains(type_param.name)) {
                    try type_param_map.put(type_param.name, @intCast(i));
                }
            }
            const type_param_scope = TypeParamScope{
                .owner = .impl_,
                .decl_index = @intCast(decl_index),
                .map = type_param_map,
                .self_type = impl_type,
            };

            var param_types: std.ArrayList(*const Type) = .empty;
            for (method.params) |param| {
                try param_types.append(
                    self.alloc,
                    try self.resolveTypeExpr(decl_index, method.name_span, param.type_ann, type_param_scope),
                );
            }

            const method_info = ImplMethodInfo{
                .decl = method,
                .trait_method_index = @intCast(trait_method_index),
                .param_types = try param_types.toOwnedSlice(self.alloc),
                .return_type = try self.resolveTypeExpr(decl_index, method.name_span, method.return_type, type_param_scope),
                .effects = effectSetFromRefs(method.effects),
            };

            try self.checkImplMethodMatchesTrait(decl_index, impl_type, trait_method, method_info);
            try methods.append(self.alloc, method_info);
        }

        // Verify the impl provides every trait method (Codex Round 3 Critical 1:
        // incomplete impls were silently satisfying the trait, leading to
        // backend `orelse unreachable` at dispatch).
        for (trait_info.methods) |trait_method| {
            var found = false;
            var iter = seen_methods.iterator();
            while (iter.next()) |entry| {
                if (std.mem.eql(u8, entry.key_ptr.*, trait_method.sig.name)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                try self.pushSigError(decl_index, .{
                    .undefined_function = .{
                        .call_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                        .callee_name_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, decl.trait_name_span),
                    },
                });
            }
        }

        self.impl_infos[decl_index] = .{
            .decl = decl,
            .decl_index = @intCast(decl_index),
            .trait_decl_index = trait_lookup.decl_index,
            .impl_type = impl_type,
            .methods = try methods.toOwnedSlice(self.alloc),
        };
    }

    fn lookupTraitMethodIndex(self: *Checker, trait_info: TraitInfo, method_name: []const u8) ?usize {
        _ = self;
        for (trait_info.methods, 0..) |method, i| {
            if (std.mem.eql(u8, method.sig.name, method_name)) return i;
        }
        return null;
    }

    fn lookupImplMethodIndex(self: *Checker, impl_info: ImplInfo, method_name: []const u8) ?usize {
        _ = self;
        for (impl_info.methods, 0..) |method, i| {
            if (std.mem.eql(u8, method.decl.name, method_name)) return i;
        }
        return null;
    }

    fn checkImplMethodMatchesTrait(
        self: *Checker,
        decl_index: usize,
        impl_type: *const Type,
        trait_method: TraitMethodInfo,
        method_info: ImplMethodInfo,
    ) Allocator.Error!void {
        var ok = true;
        if (trait_method.param_types.len != method_info.param_types.len) {
            ok = false;
        } else {
            for (trait_method.param_types, method_info.param_types) |trait_param, impl_param| {
                const expected = try self.replaceSelf(trait_param, impl_type);
                if (!equal(expected, impl_param)) {
                    ok = false;
                    break;
                }
            }
        }
        const expected_return = try self.replaceSelf(trait_method.return_type, impl_type);
        if (!equal(expected_return, method_info.return_type)) ok = false;
        if (!trait_method.effects.eql(method_info.effects)) ok = false;

        if (!ok) {
            const expected_fn = try self.allocType(.{ .fn_ = .{
                .params = try self.replaceSelfList(trait_method.param_types, impl_type),
                .return_type = expected_return,
                .effects = trait_method.effects,
            } });
            const actual_fn = try self.allocType(.{ .fn_ = .{
                .params = method_info.param_types,
                .return_type = method_info.return_type,
                .effects = method_info.effects,
            } });
            try self.pushSigError(decl_index, .{
                .type_mismatch = .{
                    .expected = expected_fn,
                    .actual = actual_fn,
                    .span = self.fileSpanForDecl(decl_index, method_info.decl.name_span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, method_info.decl.name_span),
                },
            });
        }
    }

    fn resolveTypeExpr(
        self: *Checker,
        decl_index: usize,
        decl_name_span: Span,
        type_expr: ast.TypeExpr,
        maybe_type_params: ?TypeParamScope,
    ) Allocator.Error!*const Type {
        return self.resolveTypeExprIn(decl_index, decl_name_span, type_expr, maybe_type_params, false);
    }

    fn resolveTypeExprIn(
        self: *Checker,
        decl_index: usize,
        decl_name_span: Span,
        type_expr: ast.TypeExpr,
        maybe_type_params: ?TypeParamScope,
        is_body_context: bool,
    ) Allocator.Error!*const Type {
        switch (type_expr) {
            .fn_ => |fn_expr| {
                var params = try self.alloc.alloc(*const Type, fn_expr.params.len);
                for (fn_expr.params, 0..) |param_expr, i| {
                    params[i] = try self.resolveTypeExprIn(decl_index, decl_name_span, param_expr, maybe_type_params, is_body_context);
                }
                var effects: effect_check.EffectSet = .empty;
                for (fn_expr.effects) |effect_ref| {
                    if (std.meta.stringToEnum(effect_check.Effect, effect_ref.name)) |effect| {
                        effects.insert(effect);
                    }
                }
                return self.allocType(.{ .fn_ = .{
                    .params = params,
                    .return_type = try self.resolveTypeExprIn(decl_index, decl_name_span, fn_expr.return_type.*, maybe_type_params, is_body_context),
                    .effects = effects,
                    .effect_polymorphic = fn_expr.effect_polymorphic,
                } });
            },
            .ident => |type_expr_ident| return self.resolveIdentTypeExprIn(
                decl_index,
                decl_name_span,
                type_expr_ident,
                maybe_type_params,
                is_body_context,
            ),
        }
    }

    fn resolveIdentTypeExprIn(
        self: *Checker,
        decl_index: usize,
        decl_name_span: Span,
        type_expr: ast.IdentTypeExpr,
        maybe_type_params: ?TypeParamScope,
        is_body_context: bool,
    ) Allocator.Error!*const Type {
        if (std.mem.eql(u8, type_expr.name, "Self")) {
            if (type_expr.args.len != 0) {
                try self.pushSigError(decl_index, .{
                    .type_arg_arity_mismatch = .{
                        .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                        .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                        .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                        .expected = 0,
                        .actual = @intCast(type_expr.args.len),
                    },
                });
                return self.err_type;
            }
            if (maybe_type_params) |type_params| {
                if (type_params.self_type) |self_type| return self_type;
                if (type_params.self_allowed) return self.allocType(.self_marker);
            }
            try self.pushSigError(decl_index, .{
                .unknown_type = .{
                    .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                    .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                    .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                },
            });
            return self.err_type;
        }

        if (maybe_type_params) |type_params| {
            if (type_params.map.get(type_expr.name)) |param_index| {
                if (type_expr.args.len != 0) {
                    try self.pushSigError(decl_index, .{
                        .type_arg_arity_mismatch = .{
                            .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                            .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                            .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                            .expected = 0,
                            .actual = @intCast(type_expr.args.len),
                        },
                    });
                    return self.err_type;
                }

                return self.allocType(.{
                    .type_param = .{
                        .owner = type_params.owner,
                        .decl_index = type_params.decl_index,
                        .param_index = param_index,
                    },
                });
            }
        }

        if (std.mem.eql(u8, type_expr.name, "i64")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.i64_type;
        }
        if (std.mem.eql(u8, type_expr.name, "u64")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.u64_type;
        }
        if (std.mem.eql(u8, type_expr.name, "f64")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.f64_type;
        }
        if (std.mem.eql(u8, type_expr.name, "bool")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.bool_type;
        }
        if (std.mem.eql(u8, type_expr.name, "str")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.str_type;
        }
        if (std.mem.eql(u8, type_expr.name, "ptr")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.ptr_type;
        }
        if (std.mem.eql(u8, type_expr.name, "allocator")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.allocator_type;
        }
        if (std.mem.eql(u8, type_expr.name, "unit")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.unit_type;
        }
        if (std.mem.eql(u8, type_expr.name, "Vec")) {
            if (type_expr.args.len != 1) {
                try self.pushSigError(decl_index, .{
                    .type_arg_arity_mismatch = .{
                        .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                        .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                        .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                        .expected = 1,
                        .actual = @intCast(type_expr.args.len),
                    },
                });
                return self.err_type;
            }
            return self.allocType(.{
                .builtin_vec = .{
                    .elem = try self.resolveTypeExprIn(decl_index, decl_name_span, type_expr.args[0], maybe_type_params, is_body_context),
                },
            });
        }
        if (std.mem.eql(u8, type_expr.name, "HashMap")) {
            if (type_expr.args.len != 2) {
                try self.pushSigError(decl_index, .{
                    .type_arg_arity_mismatch = .{
                        .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                        .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                        .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                        .expected = 2,
                        .actual = @intCast(type_expr.args.len),
                    },
                });
                return self.err_type;
            }
            const key_type = try self.resolveTypeExprIn(decl_index, decl_name_span, type_expr.args[0], maybe_type_params, is_body_context);
            const value_type = try self.resolveTypeExprIn(decl_index, decl_name_span, type_expr.args[1], maybe_type_params, is_body_context);
            try self.recordHashMapKeyCheck(decl_index, decl_name_span, key_type, type_expr.span, maybe_type_params, is_body_context);
            return self.allocType(.{
                .builtin_hashmap = .{
                    .key = key_type,
                    .value = value_type,
                },
            });
        }

        const lookup = self.lookupDecl(type_expr.name, self.fileOfDecl(decl_index), type_expr.name_span) orelse {
            try self.pushSigError(decl_index, .{
                .unknown_type = .{
                    .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                    .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                    .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                },
            });
            return self.err_type;
        };
        if (lookup.kind != .enum_) {
            try self.pushSigError(decl_index, .{
                .unknown_type = .{
                    .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                    .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                    .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                },
            });
            return self.err_type;
        }

        const enum_decl = switch (self.module.decls[lookup.decl_index]) {
            .enum_ => |enum_decl| enum_decl,
            else => unreachable,
        };
        const expected_arity: u32 = @intCast(enum_decl.type_params.len);
        const actual_arity: u32 = @intCast(type_expr.args.len);
        if (expected_arity != actual_arity) {
            try self.pushSigError(decl_index, .{
                .type_arg_arity_mismatch = .{
                    .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                    .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                    .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                    .expected = expected_arity,
                    .actual = actual_arity,
                },
            });
            return self.err_type;
        }

        var type_args = try self.alloc.alloc(*const Type, type_expr.args.len);
        for (type_expr.args, 0..) |arg_expr, i| {
            type_args[i] = try self.resolveTypeExprIn(
                decl_index,
                decl_name_span,
                arg_expr,
                maybe_type_params,
                is_body_context,
            );
        }

        if (type_args.len != 0) {
            try self.recordEnumInstantiationSite(
                lookup.decl_index,
                type_args,
                ownerFromScope(maybe_type_params),
                self.fileSpanForDecl(decl_index, type_expr.span),
            );
        }
        return self.allocEnumType(lookup.decl_index, type_args);
    }

    fn expectTypeArgArity(
        self: *Checker,
        decl_index: usize,
        decl_name_span: Span,
        type_expr: ast.IdentTypeExpr,
        expected_arity: u32,
    ) Allocator.Error!void {
        const actual_arity: u32 = @intCast(type_expr.args.len);
        if (actual_arity == expected_arity) return;
        try self.pushSigError(decl_index, .{
            .type_arg_arity_mismatch = .{
                .type_span = self.fileSpanForDecl(decl_index, type_expr.span),
                .name_span = self.fileSpanForDecl(decl_index, type_expr.name_span),
                .decl_name_span = self.fileSpanForDecl(decl_index, decl_name_span),
                .expected = expected_arity,
                .actual = actual_arity,
            },
        });
    }

    fn checkAllBodies(self: *Checker) Allocator.Error!void {
        for (self.module.decls, 0..) |decl, decl_index| {
            switch (decl) {
                .fn_ => try self.checkFnBody(decl_index),
                .impl => try self.checkImplBody(decl_index),
                .extern_fn, .enum_, .trait_, .import => {},
            }
        }
    }

    fn checkFnBody(self: *Checker, decl_index: usize) Allocator.Error!void {
        const sig = self.fn_sigs[decl_index] orelse return;
        const decl = sig.decl orelse return;

        var env = LocalEnv{
            .alloc = self.alloc,
            .fn_name_span = decl.name_span,
            .return_type = sig.return_type,
            .type_param_scope = .{
                .owner = .fn_,
                .decl_index = sig.decl_index,
                .map = sig.type_param_map,
            },
        };
        const saved_allocator_binding = self.current_allocator_binding;
        self.current_allocator_binding = null;
        defer self.current_allocator_binding = saved_allocator_binding;

        for (decl.params, sig.param_types) |param, param_type| {
            try env.bindParam(param.name, param.name_span, param_type);
            if (self.current_allocator_binding == null and equal(param_type, self.allocator_type)) {
                self.current_allocator_binding = .{
                    .name = param.name,
                    .name_span = param.name_span,
                    .ty = param_type,
                    .scope_depth = env.scope_depth,
                    .is_lambda_param = false,
                    .is_let_binding = false,
                };
            }
        }

        try self.checkContracts(decl_index, &env, decl.contracts);
        try self.walkBlock(decl_index, &env, decl.body);
    }

    fn checkImplBody(self: *Checker, decl_index: usize) Allocator.Error!void {
        const impl_info = self.impl_infos[decl_index] orelse return;
        for (impl_info.methods) |method_info| {
            var env = LocalEnv{
                .alloc = self.alloc,
                .fn_name_span = method_info.decl.name_span,
                .return_type = method_info.return_type,
                .type_param_scope = .{
                    .owner = .impl_,
                    .decl_index = @intCast(decl_index),
                    .map = try self.emptyTypeParamMap(),
                    .self_type = impl_info.impl_type,
                },
            };

            const saved_allocator_binding = self.current_allocator_binding;
            self.current_allocator_binding = null;

            for (method_info.decl.params, method_info.param_types) |param, param_type| {
                try env.bindParam(param.name, param.name_span, param_type);
                if (self.current_allocator_binding == null and equal(param_type, self.allocator_type)) {
                    self.current_allocator_binding = .{
                        .name = param.name,
                        .name_span = param.name_span,
                        .ty = param_type,
                        .scope_depth = env.scope_depth,
                        .is_lambda_param = false,
                        .is_let_binding = false,
                    };
                }
            }

            try self.checkContracts(decl_index, &env, method_info.decl.contracts);
            try self.walkBlock(decl_index, &env, method_info.decl.body);
            self.current_allocator_binding = saved_allocator_binding;
        }
    }

    fn emptyTypeParamMap(self: *Checker) Allocator.Error!*const std.StringHashMap(u32) {
        const map = try self.alloc.create(std.StringHashMap(u32));
        map.* = std.StringHashMap(u32).init(self.alloc);
        return map;
    }

    fn checkContracts(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        contracts: []const ast.ContractClause,
    ) Allocator.Error!void {
        for (contracts) |clause| {
            try self.checkContractClause(decl_index, env, clause);
        }
    }

    fn checkContractClause(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        clause: ast.ContractClause,
    ) Allocator.Error!void {
        const scope_mark = env.bindings.items.len;
        defer env.bindings.shrinkRetainingCapacity(scope_mark);

        const previous_result_ref_allowed = env.result_ref_allowed;
        env.result_ref_allowed = clause.kind == .ensures_;
        defer env.result_ref_allowed = previous_result_ref_allowed;

        const actual = try self.checkExpr(decl_index, env, clause.expr, self.bool_type, false);
        if (!equal(actual, self.bool_type) and !isErr(actual)) {
            try self.pushBodyError(decl_index, .{
                .contract_not_bool = .{
                    .actual = actual,
                    .clause_kind = clause.kind,
                    .span = self.fileSpanForDecl(decl_index, exprSpan(clause.expr)),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }

        // Contract predicates can call closures whose effects must be propagated
        // via the typed-context sidecar; the legacy name-based collector falls
        // back to fn-table lookups and silently drops closure-call effects
        // (caught by Codex Round 3 Critical 2).
        const typed_ctx = self.effectTypedContext();
        const effects = try effect_check.collectEffectsInExprWithContext(self.alloc, self.module, self.graph, self.fileOfDecl(decl_index), clause.expr, &typed_ctx);
        if (!effects.eql(.empty)) {
            try self.pushBodyError(decl_index, .{
                .contract_has_effects = .{
                    .effects = effects,
                    .clause_kind = clause.kind,
                    .span = self.fileSpanForDecl(decl_index, exprSpan(clause.expr)),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }
    }

    fn walkBlock(self: *Checker, decl_index: usize, env: *LocalEnv, block: ast.Block) Allocator.Error!void {
        const scope_mark = env.bindings.items.len;
        defer env.bindings.shrinkRetainingCapacity(scope_mark);

        for (block.stmts) |stmt| {
            try self.walkStmt(decl_index, env, stmt, scope_mark);
        }
        try self.checkUnusedBindings(decl_index, env, scope_mark);
    }

    fn bindLetInBlock(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        binding_mark: usize,
        name: []const u8,
        name_span: Span,
        ty: *const Type,
    ) Allocator.Error!void {
        try self.checkSameBlockShadowing(decl_index, env, binding_mark, name, name_span);
        try env.bindLet(name, name_span, ty);
    }

    fn bindPatternInArm(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        binding_mark: usize,
        name: []const u8,
        name_span: Span,
        ty: *const Type,
    ) Allocator.Error!void {
        try self.checkSameBlockShadowing(decl_index, env, binding_mark, name, name_span);
        try env.bindPattern(name, name_span, ty);
    }

    fn checkSameBlockShadowing(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        binding_mark: usize,
        name: []const u8,
        name_span: Span,
    ) Allocator.Error!void {
        if (std.mem.eql(u8, name, "_")) return;
        for (env.bindings.items[binding_mark..]) |binding| {
            if (!std.mem.eql(u8, binding.name, name)) continue;
            try self.pushBodyError(decl_index, .{
                .shadowed_binding = .{
                    .first_name_span = self.fileSpanForDecl(decl_index, binding.name_span),
                    .second_name_span = self.fileSpanForDecl(decl_index, name_span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            return;
        }
    }

    fn checkUnusedBindings(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        binding_mark: usize,
    ) Allocator.Error!void {
        if (decl_index < self.body_buffers.len and self.body_buffers[decl_index].items.len != 0) return;
        for (env.bindings.items[binding_mark..]) |binding| {
            if (!binding.is_let_binding) continue;
            if (binding.read_count != 0) continue;
            // Exempt `_` and any `_`-prefixed binding name. Convention from
            // Rust/Zig: leading underscore signals intentional discard.
            if (binding.name.len >= 1 and binding.name[0] == '_') continue;
            try self.pushBodyError(decl_index, .{
                .unused_binding = .{
                    .name_span = self.fileSpanForDecl(decl_index, binding.name_span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }
    }

    fn walkStmt(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        stmt: ast.Stmt,
        binding_mark: usize,
    ) Allocator.Error!void {
        switch (stmt) {
            .let_ => |node| {
                const annotated_type = if (node.type_ann) |type_ann|
                    try self.resolveTypeExprIn(
                        decl_index,
                        env.fn_name_span,
                        type_ann,
                        env.type_param_scope,
                        true, // body context — route HashMap-K errors to pushBodyError
                    )
                else
                    null;

                const value_type = try self.checkExpr(decl_index, env, node.value, annotated_type, false);
                if (annotated_type) |expected| {
                    if (!equal(expected, value_type) and !isErr(expected) and !isErr(value_type)) {
                        try self.pushBodyError(decl_index, .{
                            .type_mismatch = .{
                                .expected = expected,
                                .actual = value_type,
                                .span = self.fileSpanForDecl(decl_index, exprSpan(node.value)),
                                .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                            },
                        });
                    }
                    try self.bindLetInBlock(decl_index, env, binding_mark, node.name, node.name_span, expected);
                } else {
                    try self.bindLetInBlock(decl_index, env, binding_mark, node.name, node.name_span, value_type);
                }
            },
            .return_ => |node| {
                const actual = try self.checkExpr(decl_index, env, node.value, env.return_type, false);
                if (!equal(env.return_type, actual) and !isErr(env.return_type) and !isErr(actual)) {
                    try self.pushBodyError(decl_index, .{
                        .return_type_mismatch = .{
                            .expected = env.return_type,
                            .actual = actual,
                            .return_span = self.fileSpanForDecl(decl_index, exprSpan(node.value)),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }
            },
            .defer_ => |node| {
                _ = try self.checkExpr(decl_index, env, node.expr, null, false);
            },
            .if_ => |node| {
                const cond_type = try self.checkExpr(decl_index, env, node.cond, self.bool_type, false);
                if (!equal(cond_type, self.bool_type) and !isErr(cond_type)) {
                    try self.pushBodyError(decl_index, .{
                        .cond_must_be_bool = .{
                            .actual = cond_type,
                            .span = self.fileSpanForDecl(decl_index, exprSpan(node.cond)),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }

                try self.walkBlock(decl_index, env, node.then_block);
                if (node.else_branch) |branch| switch (branch) {
                    .block => |else_block| try self.walkBlock(decl_index, env, else_block),
                    .if_ => |nested_if| try self.walkStmt(decl_index, env, .{ .if_ = nested_if.* }, binding_mark),
                };
            },
            .while_ => |node| {
                const cond_type = try self.checkExpr(decl_index, env, node.cond, self.bool_type, false);
                if (!equal(cond_type, self.bool_type) and !isErr(cond_type)) {
                    try self.pushBodyError(decl_index, .{
                        .cond_must_be_bool = .{
                            .actual = cond_type,
                            .span = self.fileSpanForDecl(decl_index, exprSpan(node.cond)),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }

                try self.walkBlock(decl_index, env, node.body);
            },
            .assign => |node| {
                const target_type = env.lookup(node.target) orelse {
                    try self.pushBodyError(decl_index, .{
                        .assign_to_undefined = .{
                            .span = self.fileSpanForDecl(decl_index, node.target_span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    _ = try self.checkExpr(decl_index, env, node.value, null, false);
                    return;
                };

                const actual = try self.checkExpr(decl_index, env, node.value, target_type, false);
                if (!equal(target_type, actual) and !isErr(target_type) and !isErr(actual)) {
                    try self.pushBodyError(decl_index, .{
                        .assign_type_mismatch = .{
                            .expected = target_type,
                            .actual = actual,
                            .span = self.fileSpanForDecl(decl_index, exprSpan(node.value)),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }
                _ = env.assign(node.target, target_type);
            },
            .expr => |node| {
                _ = try self.checkExpr(decl_index, env, node.expr, null, false);
            },
        }
    }

    fn checkExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        expr: *const ast.Expr,
        expected_hint: ?*const Type,
        suppress_infer_error: bool,
    ) Allocator.Error!*const Type {
        const ty = switch (expr.*) {
            .int_lit => |node| if (node.is_unsigned) self.u64_type else self.i64_type,
            .float_lit => self.f64_type,
            .bool_lit => self.bool_type,
            .str_lit => self.str_type,
            .ident => |node| blk: {
                const binding_index = env.lookupBindingIndex(node.name) orelse {
                    try self.pushBodyError(decl_index, .{
                        .undefined_identifier = .{
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                };
                env.bindings.items[binding_index].read_count += 1;
                const binding = env.bindings.items[binding_index];
                try self.recordCaptureForBinding(binding);
                break :blk binding.ty;
            },
            .result_ref => |node| blk: {
                if (env.result_ref_allowed) break :blk env.return_type;
                try self.pushBodyError(decl_index, .{
                    .result_outside_ensures = .{
                        .span = self.fileSpanForDecl(decl_index, node.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
                break :blk self.err_type;
            },
            .lambda => |node| try self.checkLambdaExpr(decl_index, env, expr, node, expected_hint),
            .binary => |node| try self.checkBinaryExpr(decl_index, env, node),
            .unary => |node| try self.checkUnaryExpr(decl_index, env, node),
            .call => |node| try self.checkCallExpr(decl_index, env, expr, node, expected_hint, suppress_infer_error),
            .qualified_call => |node| try self.checkQualifiedCallExpr(decl_index, env, expr, node),
            .variant_ctor => |node| try self.checkVariantCtorExpr(decl_index, env, node, expected_hint, suppress_infer_error),
            .match_ => |node| try self.checkMatchExpr(decl_index, env, node, expected_hint),
        };
        try self.recordExprType(expr, ty);
        return ty;
    }

    fn recordExprType(self: *Checker, expr: *const ast.Expr, ty: *const Type) Allocator.Error!void {
        try self.expr_types.put(self.alloc, expr, ty);
    }

    fn checkLambdaExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        expr_ptr: *const ast.Expr,
        node: ast.LambdaExpr,
        expected_hint: ?*const Type,
    ) Allocator.Error!*const Type {
        const hint_fn = if (expected_hint) |hint| switch (hint.*) {
            .fn_ => |fn_ty| fn_ty,
            else => null,
        } else null;

        var param_types = try self.alloc.alloc(*const Type, node.params.len);
        for (node.params, 0..) |param, i| {
            param_types[i] = try self.resolveTypeExprIn(decl_index, env.fn_name_span, param.type_ann, env.type_param_scope, true);
        }

        const frame_depth = self.current_lambda_depth + 1;
        const frame_index = self.lambda_frames.items.len;
        try self.lambda_frames.append(self.alloc, .{ .depth = frame_depth });
        errdefer self.lambda_frames.items = self.lambda_frames.items[0..frame_index];

        const saved_lambda_depth = self.current_lambda_depth;
        const saved_env_depth = env.scope_depth;
        const scope_mark = env.bindings.items.len;
        self.current_lambda_depth = frame_depth;
        env.scope_depth = frame_depth;

        for (node.params, param_types) |param, param_ty| {
            try env.bindLambdaParam(param.name, param.name_span, param_ty);
        }

        const body_hint = if (hint_fn) |fn_ty| blk: {
            if (fn_ty.params.len != param_types.len) break :blk null;
            for (fn_ty.params, param_types) |expected_param, actual_param| {
                if (!equal(expected_param, actual_param)) break :blk null;
            }
            break :blk fn_ty.return_type;
        } else null;
        const body_type = try self.checkLambdaBody(decl_index, env, node.body, body_hint);

        env.bindings.shrinkRetainingCapacity(scope_mark);
        env.scope_depth = saved_env_depth;
        self.current_lambda_depth = saved_lambda_depth;

        var frame = self.lambda_frames.items[frame_index];
        self.lambda_frames.items = self.lambda_frames.items[0..frame_index];

        var allocator_missing_reported = false;
        if (frame.needs_allocator_capture) {
            if (self.current_allocator_binding) |allocator_binding| {
                try self.addCapture(&frame, allocator_binding.name, allocator_binding.ty, true);
            } else {
                try self.pushBodyError(decl_index, .{
                    .lambda_needs_allocator = .{
                        .lambda_span = self.fileSpanForDecl(decl_index, node.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
                allocator_missing_reported = true;
            }
        }

        const captures = try self.copyCaptures(frame.captures.items);
        var construction_effects: effect_check.EffectSet = .empty;
        if (captures.len != 0) {
            construction_effects.insert(.alloc);
            if (self.current_allocator_binding == null and !allocator_missing_reported) {
                try self.pushBodyError(decl_index, .{
                    .lambda_needs_allocator = .{
                        .lambda_span = self.fileSpanForDecl(decl_index, node.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
            if (self.lambda_frames.items.len != 0) {
                self.lambda_frames.items[self.lambda_frames.items.len - 1].needs_allocator_capture = true;
            }
        }

        const typed_ctx = self.effectTypedContext();
        const body_effects = try effect_check.collectEffectsInLambdaBody(
            self.alloc,
            self.module,
            self.graph,
            self.fileOfDecl(decl_index),
            node.body,
            &typed_ctx,
        );

        const fn_type = try self.allocType(.{ .fn_ = .{
            .params = param_types,
            .return_type = body_type,
            .effects = body_effects,
        } });
        try self.lambda_construction.put(self.alloc, expr_ptr, .{
            .fn_type = fn_type,
            .captures = captures,
            .construction_effects = construction_effects,
        });
        try self.lambda_construction_effects.put(self.alloc, expr_ptr, construction_effects);
        return fn_type;
    }

    fn checkLambdaBody(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        body: ast.LambdaBody,
        expected_hint: ?*const Type,
    ) Allocator.Error!*const Type {
        return switch (body) {
            .expr => |body_expr| try self.checkExpr(decl_index, env, body_expr, expected_hint, false),
            .block => |block| blk: {
                const scope_mark = env.bindings.items.len;
                defer env.bindings.shrinkRetainingCapacity(scope_mark);
                for (block.stmts) |stmt| {
                    try self.walkStmt(decl_index, env, stmt, scope_mark);
                }
                const block_type = try self.checkExpr(decl_index, env, block.value, expected_hint, false);
                try self.checkUnusedBindings(decl_index, env, scope_mark);
                break :blk block_type;
            },
        };
    }

    fn recordCaptureForBinding(self: *Checker, binding: LocalBinding) Allocator.Error!void {
        for (self.lambda_frames.items) |*frame| {
            if (binding.scope_depth < frame.depth) {
                try self.addCapture(frame, binding.name, binding.ty, false);
            }
        }
    }

    fn addCapture(
        self: *Checker,
        frame: *LambdaFrame,
        name: []const u8,
        ty: *const Type,
        synthetic: bool,
    ) Allocator.Error!void {
        for (frame.captures.items) |capture| {
            if (std.mem.eql(u8, capture.name, name)) return;
        }
        try frame.captures.append(self.alloc, .{ .name = name, .ty = ty, .synthetic = synthetic });
    }

    fn copyCaptures(self: *Checker, captures: []const LambdaCapture) Allocator.Error![]const LambdaCapture {
        if (captures.len == 0) return &.{};
        return self.alloc.dupe(LambdaCapture, captures);
    }

    fn effectTypedContext(self: *Checker) effect_check.TypedContext {
        return .{
            .lambda_construction = &self.lambda_construction_effects,
            .closure_call_effects = &self.closure_call_effects,
            .expr_types = &self.expr_types,
        };
    }

    fn checkBinaryExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        node: ast.BinaryExpr,
    ) Allocator.Error!*const Type {
        const lhs = try self.checkExpr(decl_index, env, node.lhs, null, false);
        const rhs = try self.checkExpr(decl_index, env, node.rhs, null, false);

        return switch (node.op) {
            .add, .sub, .mul_, .div_, .rem_ => blk: {
                if (isErr(lhs) or isErr(rhs)) break :blk self.err_type;
                if (isNumericType(lhs) and isNumericType(rhs) and !equal(lhs, rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .arith_type_mismatch = .{
                            .lhs = lhs,
                            .rhs = rhs,
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (node.op == .rem_ and (!isIntegerType(lhs) or !isIntegerType(rhs))) {
                    try self.pushBodyError(decl_index, .{
                        .arith_requires_i64 = .{
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (!isNumericType(lhs) or !isNumericType(rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .arith_requires_i64 = .{
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (equal(lhs, self.f64_type) and (node.op == .rem_)) {
                    try self.pushBodyError(decl_index, .{
                        .arith_requires_i64 = .{
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                break :blk lhs;
            },
            .bit_and_, .bit_or_, .bit_xor_, .shl_, .shr_, .lshr_ => blk: {
                if (isErr(lhs) or isErr(rhs)) break :blk self.err_type;
                if (isIntegerType(lhs) and isIntegerType(rhs) and !equal(lhs, rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .arith_type_mismatch = .{
                            .lhs = lhs,
                            .rhs = rhs,
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (!isIntegerType(lhs) or !isIntegerType(rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .bit_op_requires_integer = .{
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                break :blk lhs;
            },
            .lt, .lte, .gt, .gte => blk: {
                if (isErr(lhs) or isErr(rhs)) break :blk self.err_type;
                if (isNumericType(lhs) and isNumericType(rhs) and !equal(lhs, rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .arith_type_mismatch = .{
                            .lhs = lhs,
                            .rhs = rhs,
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (!isNumericType(lhs) or !isNumericType(rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .cmp_requires_i64 = .{
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                break :blk self.bool_type;
            },
            .eq, .neq => blk: {
                if (isErr(lhs) or isErr(rhs)) break :blk self.err_type;
                if (isNumericType(lhs) and isNumericType(rhs) and !equal(lhs, rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .arith_type_mismatch = .{
                            .lhs = lhs,
                            .rhs = rhs,
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (!equal(lhs, rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .eq_requires_same_type = .{
                            .lhs = lhs,
                            .rhs = rhs,
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (try self.containsPtrCycleSafe(lhs)) {
                    try self.pushBodyError(decl_index, .{
                        .eq_unsupported_type = .{
                            .actual = lhs,
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (isUnit(lhs)) {
                    try self.pushBodyError(decl_index, .{
                        .eq_unsupported_type = .{
                            .actual = lhs,
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                if (try self.containsCollectionCycleSafe(lhs)) {
                    try self.pushBodyError(decl_index, .{
                        .eq_unsupported_collection = .{
                            .actual = lhs,
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    break :blk self.err_type;
                }
                break :blk self.bool_type;
            },
        };
    }

    fn checkUnaryExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        node: ast.UnaryExpr,
    ) Allocator.Error!*const Type {
        const operand = try self.checkExpr(decl_index, env, node.operand, null, false);
        switch (node.op) {
            .neg => {
                if (equal(operand, self.i64_type)) return self.i64_type;
                if (equal(operand, self.f64_type)) return self.f64_type;
            },
            .bitnot => {
                if (isIntegerType(operand)) return operand;
                if (!isErr(operand)) {
                    try self.pushBodyError(decl_index, .{
                        .bit_op_requires_integer = .{
                            .span = self.fileSpanForDecl(decl_index, node.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }
                return self.err_type;
            },
        }
        if (!isErr(operand)) {
            try self.pushBodyError(decl_index, .{
                .neg_requires_i64 = .{
                    .actual = operand,
                    .span = self.fileSpanForDecl(decl_index, node.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }
        return self.err_type;
    }

    fn checkCallExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        call_expr_ptr: *const ast.Expr,
        node: ast.CallExpr,
        expected_hint: ?*const Type,
        suppress_infer_error: bool,
    ) Allocator.Error!*const Type {
        var expected_params: []const *const Type = &.{};
        var return_type: *const Type = self.err_type;
        var callee_decl_index: ?u32 = null;
        var callee_found = false;

        if (env.lookupBindingIndex(node.callee.name)) |binding_index| {
            env.bindings.items[binding_index].read_count += 1;
            const binding = env.bindings.items[binding_index];
            if (binding.ty.* == .fn_) {
                return self.checkClosureCallExpr(decl_index, env, call_expr_ptr, node, binding.ty);
            }
            // Local non-fn binding shadows the call-site lookup. Don't fall
            // through to top-level fn / builtin (Codex Round 3 Important 2:
            // `let print = 1; print("x")` must NOT silently resolve to the
            // builtin `print`). Emit not-callable diagnostic.
            if (!isErr(binding.ty)) {
                try self.pushBodyError(decl_index, .{
                    .undefined_function = .{
                        .call_span = self.fileSpanForDecl(decl_index, node.span),
                        .callee_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
                return self.err_type;
            }
        }

        if (self.lookupFn(node.callee.name, self.fileOfDecl(decl_index), node.callee.span)) |fn_sig| {
            expected_params = fn_sig.param_types;
            return_type = fn_sig.return_type;
            callee_decl_index = fn_sig.decl_index;
            callee_found = true;
        } else if (builtins.lookupIndex(node.callee.name)) |builtin_index| {
            const builtin = builtins.all[builtin_index];
            if (builtin.type_params.len != 0) {
                return self.checkGenericBuiltinCallExpr(
                    decl_index,
                    env,
                    call_expr_ptr,
                    node,
                    builtin_index,
                    builtin,
                    expected_hint,
                    suppress_infer_error,
                );
            }
            expected_params = try self.liftBuiltinParams(null, builtin.params);
            return_type = try self.liftBuiltinType(null, builtin.return_type);
            callee_found = true;
        }

        if (!callee_found) {
            if (try self.checkUnqualifiedTraitMethodCallExpr(decl_index, env, call_expr_ptr, node)) |ty| {
                return ty;
            }
            try self.pushBodyError(decl_index, .{
                .undefined_function = .{
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .callee_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            for (node.args) |arg| {
                _ = try self.checkExpr(decl_index, env, arg, null, false);
            }
            return self.err_type;
        }

        if (callee_decl_index) |fn_decl_index| {
            const fn_sig = self.fn_sigs[fn_decl_index] orelse unreachable;
            if (fn_sig.decl != null and fn_sig.decl.?.type_params.len != 0) {
                return self.checkGenericCallExpr(
                    decl_index,
                    env,
                    call_expr_ptr,
                    node,
                    fn_sig,
                    expected_hint,
                    suppress_infer_error,
                );
            }
        }

        if (expected_params.len != node.args.len) {
            try self.pushBodyError(decl_index, .{
                .arity_mismatch = .{
                    .callee_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .expected = @intCast(expected_params.len),
                    .actual = @intCast(node.args.len),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }

        const shared_len = @min(expected_params.len, node.args.len);
        for (node.args[0..shared_len], expected_params[0..shared_len]) |arg, expected_param| {
            const actual = try self.checkExpr(decl_index, env, arg, expected_param, false);
            if (!acceptsExpectedType(expected_param, actual) and !isErr(expected_param) and !isErr(actual)) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = expected_param,
                        .actual = actual,
                        .span = self.fileSpanForDecl(decl_index, exprSpan(arg)),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
        }
        for (node.args[shared_len..]) |arg| {
            _ = try self.checkExpr(decl_index, env, arg, null, false);
        }

        if (expected_params.len != node.args.len) return self.err_type;
        return return_type;
    }

    fn checkUnqualifiedTraitMethodCallExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        call_expr_ptr: *const ast.Expr,
        node: ast.CallExpr,
    ) Allocator.Error!?*const Type {
        var found_trait: ?TraitInfo = null;
        var found_method_index: usize = 0;
        var matches: usize = 0;

        for (self.trait_infos) |maybe_trait| {
            const trait_info = maybe_trait orelse continue;
            if (self.lookupTraitMethodIndex(trait_info, node.callee.name)) |method_index| {
                matches += 1;
                found_trait = trait_info;
                found_method_index = method_index;
            }
        }

        if (matches == 0) return null;
        if (matches > 1) {
            try self.pushBodyError(decl_index, .{
                .trait_method_ambiguous = .{
                    .method_name = try self.alloc.dupe(u8, node.callee.name),
                    .method_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        }

        return try self.checkTraitMethodCallExpr(
            decl_index,
            env,
            call_expr_ptr,
            found_trait.?,
            found_method_index,
            node.callee.span,
            node.args,
            node.span,
        );
    }

    fn checkQualifiedCallExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        call_expr_ptr: *const ast.Expr,
        node: ast.QualifiedCallExpr,
    ) Allocator.Error!*const Type {
        const trait_lookup = self.lookupDecl(node.trait_name.name, self.fileOfDecl(decl_index), node.trait_name.span) orelse {
            try self.pushBodyError(decl_index, .{
                .undefined_function = .{
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .callee_name_span = self.fileSpanForDecl(decl_index, node.trait_name.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        };
        if (trait_lookup.kind != .trait_) {
            try self.pushBodyError(decl_index, .{
                .undefined_function = .{
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .callee_name_span = self.fileSpanForDecl(decl_index, node.trait_name.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        }

        const trait_info = self.trait_infos[trait_lookup.decl_index] orelse unreachable;
        const method_index = self.lookupTraitMethodIndex(trait_info, node.method_name.name) orelse {
            try self.pushBodyError(decl_index, .{
                .undefined_function = .{
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .callee_name_span = self.fileSpanForDecl(decl_index, node.method_name.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        };

        return self.checkTraitMethodCallExpr(
            decl_index,
            env,
            call_expr_ptr,
            trait_info,
            method_index,
            node.method_name.span,
            node.args,
            node.span,
        );
    }

    fn checkTraitMethodCallExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        call_expr_ptr: *const ast.Expr,
        trait_info: TraitInfo,
        method_index: usize,
        method_name_span: Span,
        args: []const *const ast.Expr,
        call_span: Span,
    ) Allocator.Error!*const Type {
        const method = trait_info.methods[method_index];
        if (method.param_types.len != args.len) {
            try self.pushBodyError(decl_index, .{
                .arity_mismatch = .{
                    .callee_name_span = self.fileSpanForDecl(decl_index, method_name_span),
                    .call_span = self.fileSpanForDecl(decl_index, call_span),
                    .expected = @intCast(method.param_types.len),
                    .actual = @intCast(args.len),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }

        var actual_types = try self.alloc.alloc(*const Type, args.len);
        const shared_len = @min(method.param_types.len, args.len);
        var receiver_type: ?*const Type = null;
        for (0..shared_len) |i| {
            actual_types[i] = try self.checkExpr(decl_index, env, args[i], null, false);
            if (receiver_type == null and typeContainsSelf(method.param_types[i])) {
                receiver_type = actual_types[i];
            }
        }
        for (shared_len..args.len) |i| {
            actual_types[i] = try self.checkExpr(decl_index, env, args[i], null, false);
        }

        const self_type = receiver_type orelse blk: {
            if (actual_types.len != 0) break :blk actual_types[0];
            break :blk self.err_type;
        };

        for (0..shared_len) |i| {
            const expected = try self.replaceSelf(method.param_types[i], self_type);
            if (!acceptsExpectedType(expected, actual_types[i]) and !isErr(expected) and !isErr(actual_types[i])) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = expected,
                        .actual = actual_types[i],
                        .span = self.fileSpanForDecl(decl_index, exprSpan(args[i])),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
        }

        var impl_info: ?ImplInfo = null;
        if (!(try self.checkTraitSatisfiedForType(
            decl_index,
            env,
            trait_info,
            self_type,
            self.fileSpanForDecl(decl_index, method.sig.name_span),
            self.fileSpanForDecl(decl_index, call_span),
        ))) {
            return self.err_type;
        }
        impl_info = self.lookupImplForTraitAndType(trait_info.decl_index, self_type);

        const key: ?ImplMethodKey = if (impl_info) |info| .{
            .impl_decl_index = info.decl_index,
            .method_name = method.sig.name,
            .type_args = &.{},
        } else null;
        try self.impl_call_instantiations.put(self.alloc, call_expr_ptr, .{
            .key = key,
            .trait_decl_index = trait_info.decl_index,
            .method_name = method.sig.name,
            .receiver_type = self_type,
            .type_args = &.{},
        });
        try self.closure_call_effects.put(self.alloc, call_expr_ptr, method.effects);

        if (method.param_types.len != args.len) return self.err_type;
        return self.replaceSelf(method.return_type, self_type);
    }

    fn checkTraitSatisfiedForType(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        trait_info: TraitInfo,
        ty: *const Type,
        trait_name_span: FileSpan,
        use_span: FileSpan,
    ) Allocator.Error!bool {
        if (isErr(ty)) return true;
        if (typeParamHasTraitConstraint(self.module, ty, trait_info.decl.name)) return true;
        if (self.lookupImplForTraitAndType(trait_info.decl_index, ty) != null) return true;

        try self.pushBodyError(decl_index, .{
            .trait_constraint_not_satisfied = .{
                .type_arg = ty,
                .trait_name = try self.alloc.dupe(u8, trait_info.decl.name),
                .trait_name_span = trait_name_span,
                .span = use_span,
                .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
            },
        });
        return false;
    }

    fn lookupImplForTraitAndType(
        self: *Checker,
        trait_decl_index: u32,
        ty: *const Type,
    ) ?ImplInfo {
        if (ty.* == .type_param or ty.* == .err_) return null;
        for (self.impl_infos) |maybe_impl| {
            const impl_info = maybe_impl orelse continue;
            if (impl_info.trait_decl_index != trait_decl_index) continue;
            if (equal(impl_info.impl_type, ty)) return impl_info;
        }
        return null;
    }

    fn checkClosureCallExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        call_expr_ptr: *const ast.Expr,
        node: ast.CallExpr,
        callee_type: *const Type,
    ) Allocator.Error!*const Type {
        const fn_ty = switch (callee_type.*) {
            .fn_ => |fn_ty| fn_ty,
            else => unreachable,
        };

        if (fn_ty.params.len != node.args.len) {
            try self.pushBodyError(decl_index, .{
                .arity_mismatch = .{
                    .callee_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .expected = @intCast(fn_ty.params.len),
                    .actual = @intCast(node.args.len),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }

        const shared_len = @min(fn_ty.params.len, node.args.len);
        for (node.args[0..shared_len], fn_ty.params[0..shared_len]) |arg, expected_param| {
            const actual = try self.checkExpr(decl_index, env, arg, expected_param, false);
            if (!acceptsExpectedType(expected_param, actual) and !isErr(expected_param) and !isErr(actual)) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = expected_param,
                        .actual = actual,
                        .span = self.fileSpanForDecl(decl_index, exprSpan(arg)),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
        }
        for (node.args[shared_len..]) |arg| {
            _ = try self.checkExpr(decl_index, env, arg, null, false);
        }

        try self.closure_call_effects.put(self.alloc, call_expr_ptr, fn_ty.effects);
        if (fn_ty.params.len != node.args.len) return self.err_type;
        return fn_ty.return_type;
    }

    fn checkGenericBuiltinCallExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        call_expr_ptr: *const ast.Expr,
        node: ast.CallExpr,
        builtin_index: u32,
        builtin: builtins.Builtin,
        expected_hint: ?*const Type,
        suppress_infer_error: bool,
    ) Allocator.Error!*const Type {
        const type_param_count = builtin.type_params.len;
        const inferred_slots = try self.alloc.alloc(?*const Type, type_param_count);
        for (inferred_slots) |*slot| slot.* = null;

        const return_template = try self.liftBuiltinType(builtin_index, builtin.return_type);
        if (expected_hint) |hint| {
            _ = self.inferTypeArgs(.builtin_, builtin_index, return_template, hint, inferred_slots);
        }

        const param_templates = try self.liftBuiltinParams(builtin_index, builtin.params);
        if (param_templates.len != node.args.len) {
            try self.pushBodyError(decl_index, .{
                .arity_mismatch = .{
                    .callee_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .expected = @intCast(param_templates.len),
                    .actual = @intCast(node.args.len),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }

        var actual_types = try self.alloc.alloc(*const Type, node.args.len);
        var deferred = try self.alloc.alloc(bool, node.args.len);
        @memset(deferred, false);

        const shared_len = @min(node.args.len, param_templates.len);
        for (0..shared_len) |i| {
            const template = param_templates[i];
            if (self.templateSlotsComplete(.builtin_, builtin_index, template, inferred_slots)) {
                const concrete_arg_type = try self.instantiateFromSlots(.builtin_, builtin_index, inferred_slots, template);
                actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], concrete_arg_type, false);
                if (!acceptsExpectedType(concrete_arg_type, actual_types[i]) and !isErr(concrete_arg_type) and !isErr(actual_types[i])) {
                    try self.pushBodyError(decl_index, .{
                        .type_mismatch = .{
                            .expected = concrete_arg_type,
                            .actual = actual_types[i],
                            .span = self.fileSpanForDecl(decl_index, exprSpan(node.args[i])),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }
            } else {
                deferred[i] = true;
                actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], null, true);
                _ = self.inferTypeArgs(.builtin_, builtin_index, template, actual_types[i], inferred_slots);
            }
        }
        for (shared_len..node.args.len) |i| {
            actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], null, false);
        }

        if (!self.allSlotsKnown(inferred_slots)) {
            if (!suppress_infer_error) {
                try self.pushBodyError(decl_index, .{
                    .cannot_infer_fn_type_args = .{
                        .callee_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        .unconstrained = try self.unconstrainedSlotNames(builtin.type_params, inferred_slots),
                    },
                });
            }
            return self.err_type;
        }

        const type_args = try self.materializeKnownSlots(inferred_slots);
        if (!(try self.checkBuiltinTypeParamConstraints(decl_index, env, node, builtin, type_args))) {
            return self.err_type;
        }
        for (0..shared_len) |i| {
            if (!deferred[i]) continue;
            const concrete_arg_type = try self.instantiateType(.builtin_, builtin_index, type_args, param_templates[i]);
            actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], concrete_arg_type, false);
            if (!acceptsExpectedType(concrete_arg_type, actual_types[i]) and !isErr(concrete_arg_type) and !isErr(actual_types[i])) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = concrete_arg_type,
                        .actual = actual_types[i],
                        .span = self.fileSpanForDecl(decl_index, exprSpan(node.args[i])),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
        }

        if (param_templates.len != node.args.len) return self.err_type;

        const caller_owner = ownerFromScope(env.type_param_scope);
        try self.builtin_call_instantiations.put(self.alloc, call_expr_ptr, .{
            .builtin_index = builtin_index,
            .type_args = try self.alloc.dupe(*const Type, type_args),
            .caller_owner = caller_owner,
        });
        try self.recordBuiltinHashMapChecks(builtin_index, type_args, caller_owner, self.fileSpanForDecl(decl_index, node.span));
        return self.instantiateType(.builtin_, builtin_index, type_args, return_template);
    }

    fn checkBuiltinTypeParamConstraints(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        node: ast.CallExpr,
        builtin: builtins.Builtin,
        type_args: []const *const Type,
    ) Allocator.Error!bool {
        var ok = true;
        for (builtin.type_param_constraints, 0..) |constraint, i| {
            if (i >= type_args.len) break;
            switch (constraint) {
                .unconstrained => {},
                .fn_typed => {
                    if (type_args[i].* != .fn_ and !isErr(type_args[i])) {
                        try self.pushBodyError(decl_index, .{
                            .type_mismatch = .{
                                .expected = try self.emptyFnType(),
                                .actual = type_args[i],
                                .span = self.fileSpanForDecl(decl_index, node.callee.span),
                                .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                            },
                        });
                        ok = false;
                    }
                },
            }
        }
        return ok;
    }

    fn emptyFnType(self: *Checker) Allocator.Error!*const Type {
        return self.allocType(.{ .fn_ = .{
            .params = &.{},
            .return_type = self.unit_type,
            .effects = .empty,
        } });
    }

    fn checkGenericCallExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        call_expr_ptr: *const ast.Expr,
        node: ast.CallExpr,
        fn_sig: FnSig,
        expected_hint: ?*const Type,
        suppress_infer_error: bool,
    ) Allocator.Error!*const Type {
        const decl = fn_sig.decl orelse unreachable;
        const type_param_count = decl.type_params.len;
        const inferred_slots = try self.alloc.alloc(?*const Type, type_param_count);
        for (inferred_slots) |*slot| slot.* = null;

        if (expected_hint) |hint| {
            _ = self.inferTypeArgs(.fn_, fn_sig.decl_index, fn_sig.return_type, hint, inferred_slots);
        }

        if (fn_sig.param_types.len != node.args.len) {
            try self.pushBodyError(decl_index, .{
                .arity_mismatch = .{
                    .callee_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                    .call_span = self.fileSpanForDecl(decl_index, node.span),
                    .expected = @intCast(fn_sig.param_types.len),
                    .actual = @intCast(node.args.len),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }

        var actual_types = try self.alloc.alloc(*const Type, node.args.len);
        var deferred = try self.alloc.alloc(bool, node.args.len);
        @memset(deferred, false);

        const shared_len = @min(node.args.len, fn_sig.param_types.len);
        for (0..shared_len) |i| {
            const template = fn_sig.param_types[i];
            if (self.templateSlotsComplete(.fn_, fn_sig.decl_index, template, inferred_slots)) {
                const concrete_arg_type = try self.instantiateFromSlots(.fn_, fn_sig.decl_index, inferred_slots, template);
                actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], concrete_arg_type, false);
                if (!acceptsExpectedType(concrete_arg_type, actual_types[i]) and !isErr(concrete_arg_type) and !isErr(actual_types[i])) {
                    try self.pushBodyError(decl_index, .{
                        .type_mismatch = .{
                            .expected = concrete_arg_type,
                            .actual = actual_types[i],
                            .span = self.fileSpanForDecl(decl_index, exprSpan(node.args[i])),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }
            } else {
                deferred[i] = true;
                actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], null, true);
                _ = self.inferTypeArgs(.fn_, fn_sig.decl_index, template, actual_types[i], inferred_slots);
            }
        }
        for (shared_len..node.args.len) |i| {
            actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], null, false);
        }

        if (!self.allSlotsKnown(inferred_slots)) {
            if (!suppress_infer_error) {
                try self.pushBodyError(decl_index, .{
                    .cannot_infer_fn_type_args = .{
                        .callee_name_span = self.fileSpanForDecl(decl_index, node.callee.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        .unconstrained = try self.unconstrainedTypeParamNames(decl, inferred_slots),
                    },
                });
            }
            return self.err_type;
        }

        const type_args = try self.materializeKnownSlots(inferred_slots);
        if (!(try self.checkFnTypeParamConstraints(decl_index, env, fn_sig, type_args, self.fileSpanForDecl(decl_index, node.span)))) {
            return self.err_type;
        }
        for (0..shared_len) |i| {
            if (!deferred[i]) continue;
            const concrete_arg_type = try self.instantiateType(.fn_, fn_sig.decl_index, type_args, fn_sig.param_types[i]);
            actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], concrete_arg_type, false);
            if (!acceptsExpectedType(concrete_arg_type, actual_types[i]) and !isErr(concrete_arg_type) and !isErr(actual_types[i])) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = concrete_arg_type,
                        .actual = actual_types[i],
                        .span = self.fileSpanForDecl(decl_index, exprSpan(node.args[i])),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
        }

        if (fn_sig.param_types.len != node.args.len) return self.err_type;

        try self.recordEffectPolymorphicHelperCallEffects(call_expr_ptr, fn_sig, type_args, actual_types);
        try self.fn_call_instantiations.put(self.alloc, call_expr_ptr, .{
            .callee_decl_index = fn_sig.decl_index,
            .type_args = try self.alloc.dupe(*const Type, type_args),
            .caller_owner = ownerFromScope(env.type_param_scope),
            .call_span = self.fileSpanForDecl(decl_index, node.span),
        });
        return self.instantiateType(.fn_, fn_sig.decl_index, type_args, fn_sig.return_type);
    }

    fn recordEffectPolymorphicHelperCallEffects(
        self: *Checker,
        call_expr_ptr: *const ast.Expr,
        fn_sig: FnSig,
        type_args: []const *const Type,
        actual_types: []const *const Type,
    ) Allocator.Error!void {
        var total = effectSetFromRefs(fn_sig.effects());
        var found_effect_polymorphic_slot = false;

        for (fn_sig.param_types, actual_types) |param_template, actual_type| {
            const concrete_param = try self.instantiateType(.fn_, fn_sig.decl_index, type_args, param_template);
            const param_fn = switch (concrete_param.*) {
                .fn_ => |fn_ty| fn_ty,
                else => continue,
            };
            if (!param_fn.effect_polymorphic) continue;

            found_effect_polymorphic_slot = true;
            switch (actual_type.*) {
                .fn_ => |actual_fn| total.setUnion(actual_fn.effects),
                .err_ => {},
                else => {},
            }
        }

        if (found_effect_polymorphic_slot) {
            try self.closure_call_effects.put(self.alloc, call_expr_ptr, total);
        }
    }

    fn checkFnTypeParamConstraints(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        fn_sig: FnSig,
        type_args: []const *const Type,
        call_span: FileSpan,
    ) Allocator.Error!bool {
        var ok = true;
        const decl = fn_sig.decl orelse unreachable;
        for (decl.type_params, 0..) |type_param, i| {
            if (i >= type_args.len) break;
            for (type_param.constraints) |constraint| {
                const trait_lookup = self.lookupDecl(constraint.name, self.fileOfDecl(fn_sig.decl_index), constraint.span) orelse {
                    try self.pushBodyError(decl_index, .{
                        .unknown_type = .{
                            .type_span = self.fileSpanForDecl(fn_sig.decl_index, constraint.span),
                            .name_span = self.fileSpanForDecl(fn_sig.decl_index, constraint.span),
                            .decl_name_span = self.fileSpanForDecl(fn_sig.decl_index, decl.name_span),
                        },
                    });
                    ok = false;
                    continue;
                };
                if (trait_lookup.kind != .trait_) {
                    try self.pushBodyError(decl_index, .{
                        .unknown_type = .{
                            .type_span = self.fileSpanForDecl(fn_sig.decl_index, constraint.span),
                            .name_span = self.fileSpanForDecl(fn_sig.decl_index, constraint.span),
                            .decl_name_span = self.fileSpanForDecl(fn_sig.decl_index, decl.name_span),
                        },
                    });
                    ok = false;
                    continue;
                }
                const trait_info = self.trait_infos[trait_lookup.decl_index] orelse continue;
                if (!(try self.checkTraitSatisfiedForType(
                    decl_index,
                    env,
                    trait_info,
                    type_args[i],
                    self.fileSpanForDecl(fn_sig.decl_index, constraint.span),
                    call_span,
                ))) {
                    ok = false;
                }
            }
        }
        return ok;
    }

    fn checkVariantCtorExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        node: ast.VariantCtorExpr,
        expected_hint: ?*const Type,
        suppress_infer_error: bool,
    ) Allocator.Error!*const Type {
        const enum_lookup = self.lookupDecl(node.enum_name, self.fileOfDecl(decl_index), node.enum_name_span) orelse {
            try self.pushBodyError(decl_index, .{
                .not_an_enum = .{
                    .enum_name_span = self.fileSpanForDecl(decl_index, node.enum_name_span),
                    .use_span = self.fileSpanForDecl(decl_index, node.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        };
        if (enum_lookup.kind != .enum_) {
            try self.pushBodyError(decl_index, .{
                .not_an_enum = .{
                    .enum_name_span = self.fileSpanForDecl(decl_index, node.enum_name_span),
                    .use_span = self.fileSpanForDecl(decl_index, node.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        }

        const enum_info = self.enum_infos[enum_lookup.decl_index] orelse unreachable;
        const variant_index = self.lookupVariantIndex(enum_info, node.variant_name) orelse {
            try self.pushBodyError(decl_index, .{
                .unknown_variant = .{
                    .enum_name_span = self.fileSpanForDecl(decl_index, node.enum_name_span),
                    .variant_name_span = self.fileSpanForDecl(decl_index, node.variant_name_span),
                    .use_span = self.fileSpanForDecl(decl_index, node.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        };
        const variant = enum_info.variants[variant_index];

        if (variant.payload_types.len != node.args.len) {
            try self.pushBodyError(decl_index, .{
                .variant_arity_mismatch = .{
                    .enum_name_span = self.fileSpanForDecl(decl_index, node.enum_name_span),
                    .variant_name_span = self.fileSpanForDecl(decl_index, node.variant_name_span),
                    .use_span = self.fileSpanForDecl(decl_index, node.span),
                    .expected = @intCast(variant.payload_types.len),
                    .actual = @intCast(node.args.len),
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }

        const type_param_count = enum_info.decl.type_params.len;
        var type_args: []const *const Type = &.{};
        const expected_enum = if (expected_hint) |hint| switch (hint.*) {
            .enum_ => |enum_ty| if (enum_ty.decl_index == enum_lookup.decl_index) enum_ty else null,
            else => null,
        } else null;

        if (expected_enum) |enum_ty| {
            type_args = enum_ty.type_args;
            try self.recordEnumInstantiationSite(
                enum_lookup.decl_index,
                type_args,
                ownerFromScope(env.type_param_scope),
                self.fileSpanForDecl(decl_index, node.span),
            );
            try self.checkVariantArgsWithConcreteType(
                decl_index,
                env,
                enum_lookup.decl_index,
                variant,
                node.args,
                type_args,
            );
            return self.allocEnumType(enum_lookup.decl_index, type_args);
        }

        if (type_param_count == 0) {
            try self.checkVariantArgsWithConcreteType(
                decl_index,
                env,
                enum_lookup.decl_index,
                variant,
                node.args,
                &.{},
            );
            return self.allocEnumType(enum_lookup.decl_index, &.{});
        }

        const inferred_slots = try self.alloc.alloc(?*const Type, type_param_count);
        for (inferred_slots) |*slot| slot.* = null;
        var actual_types = try self.alloc.alloc(*const Type, node.args.len);
        var deferred = try self.alloc.alloc(bool, node.args.len);
        @memset(deferred, false);

        const shared_len = @min(node.args.len, variant.payload_types.len);
        for (0..shared_len) |i| {
            const template = variant.payload_types[i];
            if (self.templateSlotsComplete(.enum_, enum_lookup.decl_index, template, inferred_slots)) {
                const concrete_arg_type = try self.instantiateFromSlots(.enum_, enum_lookup.decl_index, inferred_slots, template);
                actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], concrete_arg_type, false);
                if (!equal(concrete_arg_type, actual_types[i]) and !isErr(concrete_arg_type) and !isErr(actual_types[i])) {
                    try self.pushBodyError(decl_index, .{
                        .type_mismatch = .{
                            .expected = concrete_arg_type,
                            .actual = actual_types[i],
                            .span = self.fileSpanForDecl(decl_index, exprSpan(node.args[i])),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }
            } else {
                deferred[i] = true;
                actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], null, true);
                _ = self.inferTypeArgs(.enum_, enum_lookup.decl_index, template, actual_types[i], inferred_slots);
            }
        }
        for (shared_len..node.args.len) |i| {
            actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], null, false);
        }

        if (!self.allSlotsKnown(inferred_slots)) {
            if (!suppress_infer_error) {
                try self.pushBodyError(decl_index, .{
                    .cannot_infer_variant_type = .{
                        .ctor_span = self.fileSpanForDecl(decl_index, node.span),
                        .enum_name_span = self.fileSpanForDecl(decl_index, node.enum_name_span),
                        .variant_name_span = self.fileSpanForDecl(decl_index, node.variant_name_span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
            return self.err_type;
        }

        type_args = try self.materializeKnownSlots(inferred_slots);
        try self.recordEnumInstantiationSite(
            enum_lookup.decl_index,
            type_args,
            ownerFromScope(env.type_param_scope),
            self.fileSpanForDecl(decl_index, node.span),
        );
        for (0..shared_len) |i| {
            if (!deferred[i]) continue;
            const concrete_arg_type = try self.instantiateType(.enum_, enum_lookup.decl_index, type_args, variant.payload_types[i]);
            if (exprNeedsExpectedHint(node.args[i])) {
                actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], concrete_arg_type, false);
            }
            if (!equal(concrete_arg_type, actual_types[i]) and !isErr(concrete_arg_type) and !isErr(actual_types[i])) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = concrete_arg_type,
                        .actual = actual_types[i],
                        .span = self.fileSpanForDecl(decl_index, exprSpan(node.args[i])),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
        }

        return self.allocEnumType(enum_lookup.decl_index, type_args);
    }

    fn checkVariantArgsWithConcreteType(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        enum_decl_index: u32,
        variant: EnumVariantInfo,
        args: []const *const ast.Expr,
        type_args: []const *const Type,
    ) Allocator.Error!void {
        const shared_len = @min(args.len, variant.payload_types.len);
        for (args[0..shared_len], variant.payload_types[0..shared_len]) |arg, payload_template| {
            const expected = try self.instantiateType(.enum_, enum_decl_index, type_args, payload_template);
            const actual = try self.checkExpr(decl_index, env, arg, expected, false);
            if (!equal(expected, actual) and !isErr(expected) and !isErr(actual)) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = expected,
                        .actual = actual,
                        .span = self.fileSpanForDecl(decl_index, exprSpan(arg)),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                    },
                });
            }
        }
        for (args[shared_len..]) |arg| {
            _ = try self.checkExpr(decl_index, env, arg, null, false);
        }
    }

    fn checkMatchExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        node: ast.MatchExpr,
        expected_hint: ?*const Type,
    ) Allocator.Error!*const Type {
        const scrutinee_type = try self.checkExpr(decl_index, env, node.scrutinee, null, false);
        const scrutinee_enum = switch (scrutinee_type.*) {
            .enum_ => |enum_ty| enum_ty,
            else => null,
        };

        if (scrutinee_enum == null and !isErr(scrutinee_type)) {
            try self.pushBodyError(decl_index, .{
                .match_scrutinee_must_be_enum = .{
                    .span = self.fileSpanForDecl(decl_index, exprSpan(node.scrutinee)),
                    .actual = scrutinee_type,
                    .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                },
            });
        }

        const variant_count: usize = if (scrutinee_enum) |enum_ty|
            switch (self.module.decls[enum_ty.decl_index]) {
                .enum_ => |enum_decl| enum_decl.variants.len,
                else => 0,
            }
        else
            0;
        var covered = try self.alloc.alloc(bool, variant_count);
        @memset(covered, false);
        var wildcard_seen = false;
        var match_type = expected_hint;

        for (node.arms) |arm| {
            const scope_mark = env.bindings.items.len;
            defer env.bindings.shrinkRetainingCapacity(scope_mark);

            var arm_variant_index: ?usize = null;
            if (scrutinee_enum) |enum_ty| {
                arm_variant_index = try self.checkPattern(
                    decl_index,
                    env,
                    enum_ty.decl_index,
                    enum_ty.type_args,
                    arm.pattern,
                );

                const newly_covered = switch (arm.pattern) {
                    .wildcard => null,
                    .variant => arm_variant_index,
                };
                const arm_is_unreachable = if (wildcard_seen)
                    true
                else if (newly_covered) |variant_index|
                    covered[variant_index]
                else
                    self.allCovered(covered);
                if (arm_is_unreachable) {
                    try self.pushBodyError(decl_index, .{
                        .unreachable_arm = .{
                            .arm_span = self.fileSpanForDecl(decl_index, arm.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                } else {
                    switch (arm.pattern) {
                        .wildcard => wildcard_seen = true,
                        .variant => {
                            if (newly_covered) |variant_index| {
                                covered[variant_index] = true;
                            }
                        },
                    }
                }
            }

            const actual = try self.checkArmBody(decl_index, env, arm.body, match_type);
            if (match_type) |expected| {
                if (!equal(expected, actual) and !isErr(expected) and !isErr(actual)) {
                    try self.pushBodyError(decl_index, .{
                        .match_arm_type_mismatch = .{
                            .expected = expected,
                            .actual = actual,
                            .arm_span = self.fileSpanForDecl(decl_index, arm.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }
            } else if (!isErr(actual)) {
                match_type = actual;
            }
        }

        if (scrutinee_enum) |enum_ty| {
            if (!wildcard_seen and !self.allCovered(covered)) {
                const missing_variant_index = self.firstUncovered(covered).?;
                const enum_decl = switch (self.module.decls[enum_ty.decl_index]) {
                    .enum_ => |decl| decl,
                    else => unreachable,
                };
                const missing_variant = enum_decl.variants[missing_variant_index];
                try self.pushBodyError(decl_index, .{
                    .non_exhaustive_match = .{
                        .match_span = self.fileSpanForDecl(decl_index, node.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        .enum_name = try self.alloc.dupe(u8, enum_decl.name),
                        .missing_variant_name = try self.alloc.dupe(u8, missing_variant.name),
                    },
                });
            }
        }

        return match_type orelse expected_hint orelse self.err_type;
    }

    fn checkArmBody(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        body: ast.ArmBody,
        expected_hint: ?*const Type,
    ) Allocator.Error!*const Type {
        return switch (body) {
            .expr => |expr| try self.checkExpr(decl_index, env, expr, expected_hint, false),
            .block => |block| blk: {
                const scope_mark = env.bindings.items.len;
                defer env.bindings.shrinkRetainingCapacity(scope_mark);

                for (block.stmts) |stmt| {
                    try self.walkStmt(decl_index, env, stmt, scope_mark);
                }
                const block_type = try self.checkExpr(decl_index, env, block.value, expected_hint, false);
                try self.checkUnusedBindings(decl_index, env, scope_mark);
                break :blk block_type;
            },
        };
    }

    fn checkPattern(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        scrutinee_decl_index: u32,
        scrutinee_type_args: []const *const Type,
        pattern: ast.Pattern,
    ) Allocator.Error!?usize {
        switch (pattern) {
            .wildcard => return null,
            .variant => |variant_pattern| {
                const lookup = self.lookupDecl(variant_pattern.enum_name, self.fileOfDecl(decl_index), variant_pattern.enum_name_span) orelse {
                    try self.pushBodyError(decl_index, .{
                        .not_an_enum = .{
                            .enum_name_span = self.fileSpanForDecl(decl_index, variant_pattern.enum_name_span),
                            .use_span = self.fileSpanForDecl(decl_index, variant_pattern.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    return null;
                };
                if (lookup.kind != .enum_) {
                    try self.pushBodyError(decl_index, .{
                        .not_an_enum = .{
                            .enum_name_span = self.fileSpanForDecl(decl_index, variant_pattern.enum_name_span),
                            .use_span = self.fileSpanForDecl(decl_index, variant_pattern.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    return null;
                }

                const enum_info = self.enum_infos[scrutinee_decl_index] orelse unreachable;
                if (lookup.decl_index != scrutinee_decl_index) {
                    try self.pushBodyError(decl_index, .{
                        .unknown_variant = .{
                            .enum_name_span = self.fileSpanForDecl(decl_index, variant_pattern.enum_name_span),
                            .variant_name_span = self.fileSpanForDecl(decl_index, variant_pattern.variant_name_span),
                            .use_span = self.fileSpanForDecl(decl_index, variant_pattern.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    return null;
                }

                const variant_index = self.lookupVariantIndex(enum_info, variant_pattern.variant_name) orelse {
                    try self.pushBodyError(decl_index, .{
                        .unknown_variant = .{
                            .enum_name_span = self.fileSpanForDecl(decl_index, variant_pattern.enum_name_span),
                            .variant_name_span = self.fileSpanForDecl(decl_index, variant_pattern.variant_name_span),
                            .use_span = self.fileSpanForDecl(decl_index, variant_pattern.span),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                    return null;
                };
                const variant = enum_info.variants[variant_index];
                if (variant.payload_types.len != variant_pattern.bindings.len) {
                    try self.pushBodyError(decl_index, .{
                        .pattern_arity_mismatch = .{
                            .enum_name = try self.alloc.dupe(u8, variant_pattern.enum_name),
                            .variant_name = try self.alloc.dupe(u8, variant_pattern.variant_name),
                            .variant_name_span = self.fileSpanForDecl(decl_index, variant_pattern.variant_name_span),
                            .pattern_span = self.fileSpanForDecl(decl_index, variant_pattern.span),
                            .expected = @intCast(variant.payload_types.len),
                            .actual = @intCast(variant_pattern.bindings.len),
                            .fn_name_span = self.fileSpanForDecl(decl_index, env.fn_name_span),
                        },
                    });
                }

                const shared_len = @min(variant.payload_types.len, variant_pattern.bindings.len);
                const pattern_binding_mark = env.bindings.items.len;
                for (variant_pattern.bindings[0..shared_len], variant.payload_types[0..shared_len]) |binding, payload_template| {
                    const binding_type = try self.instantiateType(.enum_, scrutinee_decl_index, scrutinee_type_args, payload_template);
                    switch (binding) {
                        .ident => |ident| try self.bindPatternInArm(decl_index, env, pattern_binding_mark, ident.name, ident.span, binding_type),
                        .wildcard => {},
                    }
                }
                return variant_index;
            },
        }
    }

    fn checkMain(self: *Checker) Allocator.Error!void {
        var main_sig: ?FnSig = null;
        var has_non_root_main = false;
        for (self.module.decls, 0..) |decl, decl_index| {
            switch (decl) {
                .fn_ => |fn_decl| {
                    if (!std.mem.eql(u8, fn_decl.name, "main")) continue;
                    if (self.fileOfDecl(decl_index) != 0) {
                        has_non_root_main = true;
                        continue;
                    }
                    const sig = self.fn_sigs[decl_index] orelse continue;
                    main_sig = sig;
                    break;
                },
                .extern_fn, .enum_, .trait_, .impl, .import => {},
            }
        }

        if (main_sig == null) {
            if (!has_non_root_main) {
                try self.pushBodyError(0, .{ .main_missing = .{ .span = self.fileSpanForFile(.{ .start = 0, .end = 0 }, 0) } });
            }
            return;
        }

        const sig = main_sig.?;
        const decl = sig.decl orelse unreachable;
        const reason: ?MainSignatureInvalidReason = if (decl.type_params.len != 0)
            .has_type_params
        else if (sig.param_types.len != 0)
            .has_value_params
        else if (!equal(sig.return_type, self.i64_type))
            .wrong_return_type
        else
            null;
        if (reason) |invalid_reason| {
            const decl_index = self.findFnDeclIndex(decl).?;
            try self.pushBodyError(decl_index, .{
                .main_signature_invalid = .{
                    .decl_span = self.fileSpanForDecl(decl_index, decl.span),
                    .fn_name_span = self.fileSpanForDecl(decl_index, decl.name_span),
                    .reason = invalid_reason,
                },
            });
        }
    }

    fn checkUnusedImports(self: *Checker) Allocator.Error!void {
        if (self.hasTypeErrorsSoFar()) return;
        if (self.graph.files.len == 0) return;

        for (self.graph.file_import_decls, 0..) |imports, file_index| {
            if (file_index >= self.graph.files.len) continue;
            for (imports) |import_ref| {
                // Per-edge check (Codex Round 3 Important #3): only this
                // importing file's referenced-set matters; cross-file masking
                // cannot hide an unused import.
                const edge_idx: usize = file_index * @as(usize, self.file_count) + @as(usize, @intCast(import_ref.to));
                if (edge_idx < self.used_import_edges.len and self.used_import_edges[edge_idx]) continue;
                try self.import_errors.append(self.alloc, .{
                    .unused_import = .{
                        .import_span = import_ref.import_span,
                        .importing_file = self.graph.files[file_index].path,
                        .requested_path = import_ref.requested_path,
                    },
                });
            }
        }
    }

    fn importHasUsedDecl(self: *const Checker, file_id: FileId) bool {
        for (self.module.decls, 0..) |decl, decl_index| {
            if (ast.isSyntheticDecl(decl)) continue;
            if (self.fileOfDecl(decl_index) != file_id) continue;
            if (decl_index < self.used_import_decls.len and self.used_import_decls[decl_index]) return true;
        }
        return false;
    }

    fn hasTypeErrorsSoFar(self: *const Checker) bool {
        if (self.file_errors.items.len != 0) return true;
        for (self.signature_buffers) |buf| {
            if (buf.items.len != 0) return true;
        }
        for (self.body_buffers) |buf| {
            if (buf.items.len != 0) return true;
        }
        return false;
    }

    fn findFnDeclIndex(self: *const Checker, decl_ptr: *const ast.FnDecl) ?usize {
        for (self.module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .fn_ => |*fn_decl| if (fn_decl == decl_ptr) return i,
                .extern_fn, .enum_, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn collectTypeErrors(self: *Checker) Allocator.Error![]const TypeError {
        var errors: std.ArrayList(TypeError) = .empty;
        try errors.appendSlice(self.alloc, self.file_errors.items);
        for (self.module.decls, 0..) |_, decl_index| {
            try errors.appendSlice(self.alloc, self.signature_buffers[decl_index].items);
            try errors.appendSlice(self.alloc, self.body_buffers[decl_index].items);
        }
        return errors.toOwnedSlice(self.alloc);
    }

    fn pushSigError(self: *Checker, decl_index: usize, err: TypeError) Allocator.Error!void {
        if (decl_index >= self.signature_buffers.len) return;
        try self.signature_buffers[decl_index].append(self.alloc, err);
    }

    fn pushBodyError(self: *Checker, decl_index: usize, err: TypeError) Allocator.Error!void {
        if (self.body_buffers.len == 0) {
            try self.file_errors.append(self.alloc, err);
            return;
        }
        const idx = if (decl_index < self.body_buffers.len) decl_index else 0;
        try self.body_buffers[idx].append(self.alloc, err);
    }

    fn declNameSpan(self: *const Checker, decl_index: u32) FileSpan {
        return switch (self.module.decls[decl_index]) {
            .fn_ => |decl| self.fileSpanForDecl(decl_index, decl.name_span),
            .extern_fn => |decl| self.fileSpanForDecl(decl_index, decl.name_span),
            .enum_ => |decl| self.fileSpanForDecl(decl_index, decl.name_span),
            .trait_ => |decl| self.fileSpanForDecl(decl_index, decl.name_span),
            .impl => |decl| self.fileSpanForDecl(decl_index, decl.trait_name_span),
            .import => unreachable,
        };
    }

    fn lookupFn(self: *Checker, name: []const u8, visible_from_file: FileId, use_span: Span) ?FnSig {
        const lookup = self.lookupDecl(name, visible_from_file, use_span) orelse return null;
        if (lookup.kind != .fn_ and lookup.kind != .extern_fn) return null;
        return self.fn_sigs[lookup.decl_index];
    }

    fn lookupDecl(self: *Checker, name: []const u8, visible_from_file: FileId, use_span: Span) ?DeclLookup {
        const lookup = self.namespace.get(name) orelse return null;
        if (!self.declVisibleFrom(lookup.decl_index, visible_from_file)) return null;
        self.markImportedDeclUse(lookup.decl_index, visible_from_file, use_span);
        return lookup;
    }

    fn markImportedDeclUse(self: *Checker, decl_index: u32, visible_from_file: FileId, use_span: Span) void {
        if (decl_index >= self.used_import_decls.len) return;
        if (ast.isSyntheticDecl(self.module.decls[decl_index])) return;
        const decl_file = self.fileOfDecl(decl_index);
        if (decl_file == visible_from_file) return;
        if (visible_from_file >= self.graph.file_imports.len) return;
        for (self.graph.file_imports[visible_from_file]) |imported_file| {
            if (decl_file == imported_file) {
                self.used_import_decls[decl_index] = true;
                // Record the per-edge use so cross-file masking doesn't hide
                // an unused import (Codex Round 3 Important #3).
                const idx: usize = @as(usize, @intCast(visible_from_file)) * @as(usize, self.file_count) + @as(usize, @intCast(imported_file));
                if (idx < self.used_import_edges.len) {
                    self.used_import_edges[idx] = true;
                }
                if (self.import_first_use_spans[decl_index] == null) {
                    self.import_first_use_spans[decl_index] = self.fileSpanForFile(use_span, visible_from_file);
                }
                return;
            }
        }
    }

    fn declVisibleFrom(self: *const Checker, decl_index: u32, visible_from_file: FileId) bool {
        const decl = self.module.decls[decl_index];
        if (ast.isSyntheticDecl(decl)) return true;
        const decl_file = self.fileOfDecl(decl_index);
        if (decl_file == visible_from_file) return true;
        if (visible_from_file >= self.graph.file_imports.len) return false;
        for (self.graph.file_imports[visible_from_file]) |imported_file| {
            if (decl_file == imported_file) return true;
        }
        return false;
    }

    fn fileOfDecl(self: *const Checker, decl_index: usize) FileId {
        if (decl_index >= self.graph.decl_files.len) return 0;
        return self.graph.decl_files[decl_index];
    }

    fn fileSpanForDecl(self: *const Checker, decl_index: usize, span: Span) FileSpan {
        return self.fileSpanForFile(span, self.fileOfDecl(decl_index));
    }

    fn fileSpanForFile(_: *const Checker, span: Span, file: FileId) FileSpan {
        return .{ .span = span, .file = file };
    }

    fn lookupVariantIndex(_: *const Checker, enum_info: EnumInfo, name: []const u8) ?usize {
        for (enum_info.variants, 0..) |variant, i| {
            if (std.mem.eql(u8, variant.name, name)) return i;
        }
        return null;
    }

    fn liftBuiltinType(self: *Checker, builtin_index: ?u32, builtin_type: builtins.BuiltinTypeRef) Allocator.Error!*const Type {
        return switch (builtin_type) {
            .i64_ => self.i64_type,
            .u64_ => self.u64_type,
            .f64_ => self.f64_type,
            .bool_ => self.bool_type,
            .str_ => self.str_type,
            .ptr_ => self.ptr_type,
            .allocator_ => self.allocator_type,
            .unit_ => self.unit_type,
            .type_param => |param_index| self.allocType(.{
                .type_param = .{
                    .owner = .builtin_,
                    .decl_index = builtin_index orelse unreachable,
                    .param_index = param_index,
                },
            }),
            .vec_t => |vec_ref| self.allocType(.{
                .builtin_vec = .{
                    .elem = try self.liftBuiltinType(builtin_index, vec_ref.elem.*),
                },
            }),
            .hashmap_kv => |map_ref| self.allocType(.{
                .builtin_hashmap = .{
                    .key = try self.liftBuiltinType(builtin_index, map_ref.key.*),
                    .value = try self.liftBuiltinType(builtin_index, map_ref.value.*),
                },
            }),
            .fn_ => |fn_ref| blk: {
                var params = try self.alloc.alloc(*const Type, fn_ref.params.len);
                for (fn_ref.params, 0..) |param_ref, i| {
                    params[i] = try self.liftBuiltinType(builtin_index, param_ref);
                }
                break :blk try self.allocType(.{ .fn_ = .{
                    .params = params,
                    .return_type = try self.liftBuiltinType(builtin_index, fn_ref.return_type.*),
                    .effects = fn_ref.effects,
                    .effect_polymorphic = fn_ref.effect_polymorphic,
                } });
            },
            .stdlib_enum => |enum_ref| blk: {
                const lookup = self.namespace.get(enum_ref.name) orelse unreachable;
                if (lookup.kind != .enum_) unreachable;
                const decl = switch (self.module.decls[lookup.decl_index]) {
                    .enum_ => |enum_decl| enum_decl,
                    else => unreachable,
                };
                if (!decl.synthetic) unreachable;
                var type_args = try self.alloc.alloc(*const Type, enum_ref.args.len);
                for (enum_ref.args, 0..) |arg, i| {
                    type_args[i] = try self.liftBuiltinType(builtin_index, arg);
                }
                break :blk try self.allocEnumType(lookup.decl_index, type_args);
            },
        };
    }

    fn liftBuiltinParams(self: *Checker, builtin_index: ?u32, params: []const builtins.BuiltinTypeRef) Allocator.Error![]const *const Type {
        var lifted = try self.alloc.alloc(*const Type, params.len);
        for (params, 0..) |param, i| lifted[i] = try self.liftBuiltinType(builtin_index, param);
        return lifted;
    }

    fn allocType(self: *Checker, ty: Type) Allocator.Error!*const Type {
        const ptr = try self.alloc.create(Type);
        ptr.* = ty;
        return ptr;
    }

    fn allocEnumType(self: *Checker, decl_index: u32, type_args: []const *const Type) Allocator.Error!*const Type {
        const stored_args = try self.alloc.dupe(*const Type, type_args);
        return self.allocType(.{
            .enum_ = .{
                .decl_index = decl_index,
                .type_args = stored_args,
            },
        });
    }

    fn instantiateType(
        self: *Checker,
        owner: TypeParamOwner,
        decl_index: u32,
        type_args: []const *const Type,
        template: *const Type,
    ) Allocator.Error!*const Type {
        return instantiate(self.alloc, owner, decl_index, type_args, template);
    }

    fn inferTypeArgs(
        self: *Checker,
        owner: TypeParamOwner,
        decl_index: u32,
        template: *const Type,
        actual: *const Type,
        slots: []?*const Type,
    ) bool {
        if (isErr(actual) or isErr(template)) return true;
        return switch (template.*) {
            .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .self_marker, .err_ => equal(template, actual),
            .type_param => |type_param| blk: {
                if (type_param.owner != owner or type_param.decl_index != decl_index) break :blk equal(template, actual);
                const slot = &slots[type_param.param_index];
                if (slot.*) |existing| {
                    break :blk equal(existing, actual);
                }
                slot.* = actual;
                break :blk true;
            },
            .enum_ => |template_enum| switch (actual.*) {
                .enum_ => |actual_enum| blk: {
                    if (template_enum.decl_index != actual_enum.decl_index) break :blk false;
                    if (template_enum.type_args.len != actual_enum.type_args.len) break :blk false;
                    for (template_enum.type_args, actual_enum.type_args) |template_arg, actual_arg| {
                        if (!self.inferTypeArgs(owner, decl_index, template_arg, actual_arg, slots)) break :blk false;
                    }
                    break :blk true;
                },
                else => false,
            },
            .builtin_vec => |template_vec| switch (actual.*) {
                .builtin_vec => |actual_vec| self.inferTypeArgs(owner, decl_index, template_vec.elem, actual_vec.elem, slots),
                else => false,
            },
            .builtin_hashmap => |template_map| switch (actual.*) {
                .builtin_hashmap => |actual_map| blk: {
                    if (!self.inferTypeArgs(owner, decl_index, template_map.key, actual_map.key, slots)) break :blk false;
                    if (!self.inferTypeArgs(owner, decl_index, template_map.value, actual_map.value, slots)) break :blk false;
                    break :blk true;
                },
                else => false,
            },
            .fn_ => |template_fn| switch (actual.*) {
                .fn_ => |actual_fn| blk: {
                    if (template_fn.params.len != actual_fn.params.len) break :blk false;
                    if (!template_fn.effect_polymorphic and !template_fn.effects.eql(actual_fn.effects)) break :blk false;
                    for (template_fn.params, actual_fn.params) |template_param, actual_param| {
                        if (!self.inferTypeArgs(owner, decl_index, template_param, actual_param, slots)) break :blk false;
                    }
                    if (!self.inferTypeArgs(owner, decl_index, template_fn.return_type, actual_fn.return_type, slots)) break :blk false;
                    break :blk true;
                },
                else => false,
            },
        };
    }

    fn templateSlotsComplete(
        self: *Checker,
        owner: TypeParamOwner,
        decl_index: u32,
        template: *const Type,
        slots: []?*const Type,
    ) bool {
        return switch (template.*) {
            .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .self_marker, .err_ => true,
            .type_param => |type_param| {
                if (type_param.owner != owner or type_param.decl_index != decl_index) return true;
                return slots[type_param.param_index] != null;
            },
            .enum_ => |enum_ty| blk: {
                for (enum_ty.type_args) |arg| {
                    if (!self.templateSlotsComplete(owner, decl_index, arg, slots)) break :blk false;
                }
                break :blk true;
            },
            .builtin_vec => |vec_ty| self.templateSlotsComplete(owner, decl_index, vec_ty.elem, slots),
            .builtin_hashmap => |map_ty| self.templateSlotsComplete(owner, decl_index, map_ty.key, slots) and
                self.templateSlotsComplete(owner, decl_index, map_ty.value, slots),
            .fn_ => |fn_ty| blk: {
                for (fn_ty.params) |param| {
                    if (!self.templateSlotsComplete(owner, decl_index, param, slots)) break :blk false;
                }
                break :blk self.templateSlotsComplete(owner, decl_index, fn_ty.return_type, slots);
            },
        };
    }

    fn allSlotsKnown(self: *Checker, slots: []?*const Type) bool {
        _ = self;
        for (slots) |slot| {
            if (slot == null) return false;
        }
        return true;
    }

    fn materializeKnownSlots(self: *Checker, slots: []?*const Type) Allocator.Error![]const *const Type {
        var type_args = try self.alloc.alloc(*const Type, slots.len);
        for (slots, 0..) |slot, i| {
            type_args[i] = slot orelse unreachable;
        }
        return type_args;
    }

    fn unconstrainedTypeParamNames(
        self: *Checker,
        decl: *const ast.FnDecl,
        slots: []?*const Type,
    ) Allocator.Error![]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        for (slots, 0..) |slot, i| {
            if (slot == null) try names.append(self.alloc, decl.type_params[i].name);
        }
        return names.toOwnedSlice(self.alloc);
    }

    fn unconstrainedSlotNames(
        self: *Checker,
        display_names: []const []const u8,
        slots: []?*const Type,
    ) Allocator.Error![]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        for (slots, 0..) |slot, i| {
            if (slot == null) try names.append(self.alloc, display_names[i]);
        }
        return names.toOwnedSlice(self.alloc);
    }

    fn instantiateFromSlots(
        self: *Checker,
        owner: TypeParamOwner,
        decl_index: u32,
        slots: []?*const Type,
        template: *const Type,
    ) Allocator.Error!*const Type {
        return switch (template.*) {
            .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .self_marker, .err_ => template,
            .type_param => |type_param| {
                if (type_param.owner != owner or type_param.decl_index != decl_index) return template;
                return slots[type_param.param_index] orelse unreachable;
            },
            .enum_ => |enum_ty| blk: {
                var type_args = try self.alloc.alloc(*const Type, enum_ty.type_args.len);
                for (enum_ty.type_args, 0..) |arg, i| {
                    type_args[i] = try self.instantiateFromSlots(owner, decl_index, slots, arg);
                }
                break :blk try self.allocEnumType(enum_ty.decl_index, type_args);
            },
            .builtin_vec => |vec_ty| self.allocType(.{
                .builtin_vec = .{
                    .elem = try self.instantiateFromSlots(owner, decl_index, slots, vec_ty.elem),
                },
            }),
            .builtin_hashmap => |map_ty| self.allocType(.{
                .builtin_hashmap = .{
                    .key = try self.instantiateFromSlots(owner, decl_index, slots, map_ty.key),
                    .value = try self.instantiateFromSlots(owner, decl_index, slots, map_ty.value),
                },
            }),
            .fn_ => |fn_ty| blk: {
                var params = try self.alloc.alloc(*const Type, fn_ty.params.len);
                for (fn_ty.params, 0..) |param, i| {
                    params[i] = try self.instantiateFromSlots(owner, decl_index, slots, param);
                }
                break :blk try self.allocType(.{ .fn_ = .{
                    .params = params,
                    .return_type = try self.instantiateFromSlots(owner, decl_index, slots, fn_ty.return_type),
                    .effects = fn_ty.effects,
                    .effect_polymorphic = fn_ty.effect_polymorphic,
                } });
            },
        };
    }

    fn replaceSelfList(
        self: *Checker,
        templates: []const *const Type,
        self_type: *const Type,
    ) Allocator.Error![]const *const Type {
        var out = try self.alloc.alloc(*const Type, templates.len);
        for (templates, 0..) |template, i| {
            out[i] = try self.replaceSelf(template, self_type);
        }
        return out;
    }

    fn replaceSelf(
        self: *Checker,
        template: *const Type,
        self_type: *const Type,
    ) Allocator.Error!*const Type {
        return switch (template.*) {
            .self_marker => self_type,
            .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .type_param, .err_ => template,
            .enum_ => |enum_ty| blk: {
                var type_args = try self.alloc.alloc(*const Type, enum_ty.type_args.len);
                for (enum_ty.type_args, 0..) |arg, i| {
                    type_args[i] = try self.replaceSelf(arg, self_type);
                }
                break :blk try self.allocEnumType(enum_ty.decl_index, type_args);
            },
            .builtin_vec => |vec_ty| try self.allocType(.{ .builtin_vec = .{
                .elem = try self.replaceSelf(vec_ty.elem, self_type),
            } }),
            .builtin_hashmap => |map_ty| try self.allocType(.{ .builtin_hashmap = .{
                .key = try self.replaceSelf(map_ty.key, self_type),
                .value = try self.replaceSelf(map_ty.value, self_type),
            } }),
            .fn_ => |fn_ty| blk: {
                var params = try self.alloc.alloc(*const Type, fn_ty.params.len);
                for (fn_ty.params, 0..) |param, i| {
                    params[i] = try self.replaceSelf(param, self_type);
                }
                break :blk try self.allocType(.{ .fn_ = .{
                    .params = params,
                    .return_type = try self.replaceSelf(fn_ty.return_type, self_type),
                    .effects = fn_ty.effects,
                    .effect_polymorphic = fn_ty.effect_polymorphic,
                } });
            },
        };
    }

    fn recordHashMapKeyCheck(
        self: *Checker,
        decl_index: usize,
        fn_name_span: Span,
        key_type: *const Type,
        span: Span,
        scope: ?TypeParamScope,
        is_body_context: bool,
    ) Allocator.Error!void {
        if (isSupportedHashMapKey(key_type)) return;
        if (key_type.* == .type_param) {
            try self.deferred_hashmap_key_checks.append(self.alloc, .{
                .key_type = key_type,
                .owner = ownerFromScope(scope),
                .lift_span = self.fileSpanForDecl(decl_index, span),
            });
            return;
        }
        if (!isErr(key_type)) {
            const err = TypeError{ .hashmap_unsupported_key = .{
                .key_type = key_type,
                .span = self.fileSpanForDecl(decl_index, span),
                .fn_name_span = self.fileSpanForDecl(decl_index, fn_name_span),
            } };
            // Body-context lifts (e.g. let-annotation `let m: HashMap(bool, V) = ...`)
            // route to pushBodyError so the diagnostic appears in source order with
            // other body errors for the same decl. Signature-context lifts stay sig.
            if (is_body_context) {
                try self.pushBodyError(decl_index, err);
            } else {
                try self.pushSigError(decl_index, err);
            }
        }
    }

    fn recordBuiltinHashMapChecks(
        self: *Checker,
        builtin_index: u32,
        type_args: []const *const Type,
        caller_owner: DeferredHashMapKeyOwner,
        span: FileSpan,
    ) Allocator.Error!void {
        const builtin = builtins.all[builtin_index];
        if (!std.mem.startsWith(u8, builtin.name, "hashmap_")) return;
        if (type_args.len == 0) return;
        if (type_args[0].* != .type_param) return;
        try self.classifyDeferredHashMapKey(type_args[0], caller_owner, span, caller_owner, span);
    }

    fn recordEnumInstantiationSite(
        self: *Checker,
        enum_decl_index: u32,
        type_args: []const *const Type,
        caller_owner: DeferredHashMapKeyOwner,
        site_span: FileSpan,
    ) Allocator.Error!void {
        if (type_args.len == 0) return;
        const site: EnumInstantiationSite = .{
            .enum_decl_index = enum_decl_index,
            .type_args = try self.alloc.dupe(*const Type, type_args),
            .caller_owner = caller_owner,
            .site_span = site_span,
        };
        for (self.enum_instantiation_sites.items) |existing| {
            if (existing.enum_decl_index != site.enum_decl_index) continue;
            if (!ownerEqual(existing.caller_owner, site.caller_owner)) continue;
            if (existing.site_span.file != site.site_span.file or
                existing.site_span.span.start != site.site_span.span.start or
                existing.site_span.span.end != site.site_span.span.end) continue;
            if (existing.type_args.len != site.type_args.len) continue;
            var same = true;
            for (existing.type_args, site.type_args) |lhs, rhs| {
                if (!equal(lhs, rhs)) {
                    same = false;
                    break;
                }
            }
            if (same) return;
        }
        try self.enum_instantiation_sites.append(self.alloc, site);
    }

    fn validateDeferredHashMapKeys(self: *Checker) Allocator.Error!void {
        // Depth-64 hard guard matches the locked design (Round 1 fix-up #2 decision #1).
        // The dedup check in classifyDeferredHashMapKey alone is sufficient for
        // termination, but the explicit bound makes the contract local to this
        // function and is the same guard Phase 9 introduced for codegen
        // CGN_INFINITE_INSTANTIATION at depth 64.
        const max_depth: usize = 64;
        var i: usize = 0;
        while (i < self.deferred_hashmap_key_checks.items.len) : (i += 1) {
            if (i >= max_depth) break;
            const deferred_check = self.deferred_hashmap_key_checks.items[i];
            switch (deferred_check.owner) {
                .none => try self.classifyDeferredHashMapKey(deferred_check.key_type, deferred_check.owner, deferred_check.lift_span, .none, null),
                .fn_ => |fn_decl_index| {
                    for (self.fn_call_instantiations.values()) |inst| {
                        if (inst.callee_decl_index != fn_decl_index) continue;
                        const substituted = try self.instantiateType(.fn_, fn_decl_index, inst.type_args, deferred_check.key_type);
                        try self.classifyDeferredHashMapKey(substituted, deferred_check.owner, deferred_check.lift_span, inst.caller_owner, inst.call_span);
                    }
                },
                .enum_ => |enum_decl_index| {
                    for (self.enum_instantiation_sites.items) |site| {
                        if (site.enum_decl_index != enum_decl_index) continue;
                        const substituted = try self.instantiateType(.enum_, enum_decl_index, site.type_args, deferred_check.key_type);
                        try self.classifyDeferredHashMapKey(substituted, deferred_check.owner, deferred_check.lift_span, site.caller_owner, site.site_span);
                    }
                },
            }
        }
    }

    fn validatePtrEqualityInstantiations(self: *Checker) Allocator.Error!void {
        var worklist: std.ArrayList(FnCallInstantiation) = .empty;
        var seen: std.ArrayList(FnCallInstantiation) = .empty;
        for (self.fn_call_instantiations.values()) |inst| {
            try self.appendPtrEqualityInstantiationIfNew(&worklist, &seen, inst);
        }

        var index: usize = 0;
        while (index < worklist.items.len) : (index += 1) {
            const inst = worklist.items[index];
            if (!(try self.instantiationHasPtrBearingTypeArg(inst))) continue;

            try self.enqueueNestedPtrEqualityInstantiations(&worklist, &seen, inst);

            const sig = self.fn_sigs[inst.callee_decl_index] orelse continue;
            const decl = sig.decl orelse continue;

            var emitted = false;
            for (decl.contracts) |clause| {
                if (try self.emitPtrEqualityInstantiationErrorInExpr(inst, clause.expr)) {
                    emitted = true;
                    break;
                }
            }
            if (emitted) continue;
            _ = try self.emitPtrEqualityInstantiationErrorInBlock(inst, decl.body);
        }
    }

    fn instantiationHasPtrBearingTypeArg(self: *Checker, inst: FnCallInstantiation) Allocator.Error!bool {
        for (inst.type_args) |type_arg| {
            if (try self.containsPtrCycleSafe(type_arg)) return true;
        }
        return false;
    }

    fn appendPtrEqualityInstantiationIfNew(
        self: *Checker,
        worklist: *std.ArrayList(FnCallInstantiation),
        seen: *std.ArrayList(FnCallInstantiation),
        inst: FnCallInstantiation,
    ) Allocator.Error!void {
        for (seen.items) |existing| {
            if (existing.callee_decl_index != inst.callee_decl_index) continue;
            if (!ownerEqual(existing.caller_owner, inst.caller_owner)) continue;
            if (!fileSpanEqual(existing.call_span, inst.call_span)) continue;
            if (existing.type_args.len != inst.type_args.len) continue;
            var same = true;
            for (existing.type_args, inst.type_args) |lhs, rhs| {
                if (!equal(lhs, rhs)) {
                    same = false;
                    break;
                }
            }
            if (same) return;
        }
        try seen.append(self.alloc, inst);
        try worklist.append(self.alloc, inst);
    }

    fn enqueueNestedPtrEqualityInstantiations(
        self: *Checker,
        worklist: *std.ArrayList(FnCallInstantiation),
        seen: *std.ArrayList(FnCallInstantiation),
        inst: FnCallInstantiation,
    ) Allocator.Error!void {
        const sig = self.fn_sigs[inst.callee_decl_index] orelse return;
        const decl = sig.decl orelse return;
        for (decl.contracts) |clause| {
            try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, clause.expr);
        }
        try self.enqueueNestedPtrEqualityInstantiationsInBlock(worklist, seen, inst, decl.body);
    }

    fn enqueueNestedPtrEqualityInstantiationsInBlock(
        self: *Checker,
        worklist: *std.ArrayList(FnCallInstantiation),
        seen: *std.ArrayList(FnCallInstantiation),
        inst: FnCallInstantiation,
        block: ast.Block,
    ) Allocator.Error!void {
        for (block.stmts) |stmt| {
            try self.enqueueNestedPtrEqualityInstantiationsInStmt(worklist, seen, inst, stmt);
        }
    }

    fn enqueueNestedPtrEqualityInstantiationsInStmt(
        self: *Checker,
        worklist: *std.ArrayList(FnCallInstantiation),
        seen: *std.ArrayList(FnCallInstantiation),
        inst: FnCallInstantiation,
        stmt: ast.Stmt,
    ) Allocator.Error!void {
        switch (stmt) {
            .let_ => |node| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.value),
            .return_ => |node| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.value),
            .defer_ => |node| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.expr),
            .assign => |node| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.value),
            .expr => |node| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.expr),
            .while_ => |node| {
                try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.cond);
                try self.enqueueNestedPtrEqualityInstantiationsInBlock(worklist, seen, inst, node.body);
            },
            .if_ => |node| try self.enqueueNestedPtrEqualityInstantiationsInIf(worklist, seen, inst, &node),
        }
    }

    fn enqueueNestedPtrEqualityInstantiationsInIf(
        self: *Checker,
        worklist: *std.ArrayList(FnCallInstantiation),
        seen: *std.ArrayList(FnCallInstantiation),
        inst: FnCallInstantiation,
        node: *const ast.IfStmt,
    ) Allocator.Error!void {
        try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.cond);
        try self.enqueueNestedPtrEqualityInstantiationsInBlock(worklist, seen, inst, node.then_block);
        if (node.else_branch) |branch| switch (branch) {
            .block => |else_block| try self.enqueueNestedPtrEqualityInstantiationsInBlock(worklist, seen, inst, else_block),
            .if_ => |nested| try self.enqueueNestedPtrEqualityInstantiationsInIf(worklist, seen, inst, nested),
        };
    }

    fn enqueueNestedPtrEqualityInstantiationsInExpr(
        self: *Checker,
        worklist: *std.ArrayList(FnCallInstantiation),
        seen: *std.ArrayList(FnCallInstantiation),
        inst: FnCallInstantiation,
        expr: *const ast.Expr,
    ) Allocator.Error!void {
        if (self.fn_call_instantiations.get(expr)) |nested| {
            if (nested.caller_owner == .fn_ and nested.caller_owner.fn_ == inst.callee_decl_index) {
                var type_args = try self.alloc.alloc(*const Type, nested.type_args.len);
                for (nested.type_args, 0..) |type_arg, i| {
                    type_args[i] = try self.instantiateType(.fn_, inst.callee_decl_index, inst.type_args, type_arg);
                }
                const propagated = FnCallInstantiation{
                    .callee_decl_index = nested.callee_decl_index,
                    .type_args = type_args,
                    .caller_owner = inst.caller_owner,
                    .call_span = inst.call_span,
                };
                if (try self.instantiationHasPtrBearingTypeArg(propagated)) {
                    try self.appendPtrEqualityInstantiationIfNew(worklist, seen, propagated);
                }
            }
        }

        switch (expr.*) {
            .binary => |node| {
                try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.lhs);
                try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.rhs);
            },
            .unary => |node| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.operand),
            .call => |node| {
                for (node.args) |arg| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, arg);
            },
            .qualified_call => |node| {
                for (node.args) |arg| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, arg);
            },
            .variant_ctor => |node| {
                for (node.args) |arg| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, arg);
            },
            .match_ => |node| {
                try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, node.scrutinee);
                for (node.arms) |arm| try self.enqueueNestedPtrEqualityInstantiationsInArmBody(worklist, seen, inst, arm.body);
            },
            .lambda => |node| try self.enqueueNestedPtrEqualityInstantiationsInLambdaBody(worklist, seen, inst, node.body),
            .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => {},
        }
    }

    fn enqueueNestedPtrEqualityInstantiationsInLambdaBody(
        self: *Checker,
        worklist: *std.ArrayList(FnCallInstantiation),
        seen: *std.ArrayList(FnCallInstantiation),
        inst: FnCallInstantiation,
        body: ast.LambdaBody,
    ) Allocator.Error!void {
        switch (body) {
            .expr => |expr| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, expr),
            .block => |block| {
                for (block.stmts) |stmt| {
                    try self.enqueueNestedPtrEqualityInstantiationsInStmt(worklist, seen, inst, stmt);
                }
                try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, block.value);
            },
        }
    }

    fn enqueueNestedPtrEqualityInstantiationsInArmBody(
        self: *Checker,
        worklist: *std.ArrayList(FnCallInstantiation),
        seen: *std.ArrayList(FnCallInstantiation),
        inst: FnCallInstantiation,
        body: ast.ArmBody,
    ) Allocator.Error!void {
        switch (body) {
            .expr => |expr| try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, expr),
            .block => |block| {
                for (block.stmts) |stmt| {
                    try self.enqueueNestedPtrEqualityInstantiationsInStmt(worklist, seen, inst, stmt);
                }
                try self.enqueueNestedPtrEqualityInstantiationsInExpr(worklist, seen, inst, block.value);
            },
        }
    }

    fn emitPtrEqualityInstantiationErrorInBlock(
        self: *Checker,
        inst: FnCallInstantiation,
        block: ast.Block,
    ) Allocator.Error!bool {
        for (block.stmts) |stmt| {
            if (try self.emitPtrEqualityInstantiationErrorInStmt(inst, stmt)) return true;
        }
        return false;
    }

    fn emitPtrEqualityInstantiationErrorInStmt(
        self: *Checker,
        inst: FnCallInstantiation,
        stmt: ast.Stmt,
    ) Allocator.Error!bool {
        return switch (stmt) {
            .let_ => |node| try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.value),
            .return_ => |node| try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.value),
            .defer_ => |node| try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.expr),
            .assign => |node| try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.value),
            .expr => |node| try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.expr),
            .while_ => |node| (try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.cond)) or
                (try self.emitPtrEqualityInstantiationErrorInBlock(inst, node.body)),
            .if_ => |node| blk: {
                if (try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.cond)) break :blk true;
                if (try self.emitPtrEqualityInstantiationErrorInBlock(inst, node.then_block)) break :blk true;
                if (node.else_branch) |branch| switch (branch) {
                    .block => |else_block| if (try self.emitPtrEqualityInstantiationErrorInBlock(inst, else_block)) break :blk true,
                    .if_ => |nested| if (try self.emitPtrEqualityInstantiationErrorInIf(inst, nested)) break :blk true,
                };
                break :blk false;
            },
        };
    }

    fn emitPtrEqualityInstantiationErrorInIf(
        self: *Checker,
        inst: FnCallInstantiation,
        node: *const ast.IfStmt,
    ) Allocator.Error!bool {
        if (try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.cond)) return true;
        if (try self.emitPtrEqualityInstantiationErrorInBlock(inst, node.then_block)) return true;
        if (node.else_branch) |branch| switch (branch) {
            .block => |else_block| if (try self.emitPtrEqualityInstantiationErrorInBlock(inst, else_block)) return true,
            .if_ => |nested| if (try self.emitPtrEqualityInstantiationErrorInIf(inst, nested)) return true,
        };
        return false;
    }

    fn emitPtrEqualityInstantiationErrorInExpr(
        self: *Checker,
        inst: FnCallInstantiation,
        expr: *const ast.Expr,
    ) Allocator.Error!bool {
        switch (expr.*) {
            .binary => |node| {
                if (node.op == .eq or node.op == .neq) {
                    if (try self.exprInstantiatesToPtrBearing(inst, node.lhs)) |actual| {
                        try self.emitPtrEqualityInstantiationError(inst, actual, node.op_span);
                        return true;
                    }
                    if (try self.exprInstantiatesToPtrBearing(inst, node.rhs)) |actual| {
                        try self.emitPtrEqualityInstantiationError(inst, actual, node.op_span);
                        return true;
                    }
                }
                return (try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.lhs)) or
                    (try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.rhs));
            },
            .unary => |node| return self.emitPtrEqualityInstantiationErrorInExpr(inst, node.operand),
            .call => |node| {
                for (node.args) |arg| {
                    if (try self.emitPtrEqualityInstantiationErrorInExpr(inst, arg)) return true;
                }
                return false;
            },
            .qualified_call => |node| {
                for (node.args) |arg| {
                    if (try self.emitPtrEqualityInstantiationErrorInExpr(inst, arg)) return true;
                }
                return false;
            },
            .variant_ctor => |node| {
                for (node.args) |arg| {
                    if (try self.emitPtrEqualityInstantiationErrorInExpr(inst, arg)) return true;
                }
                return false;
            },
            .match_ => |node| {
                if (try self.emitPtrEqualityInstantiationErrorInExpr(inst, node.scrutinee)) return true;
                for (node.arms) |arm| {
                    if (try self.emitPtrEqualityInstantiationErrorInArmBody(inst, arm.body)) return true;
                }
                return false;
            },
            .lambda => |node| return self.emitPtrEqualityInstantiationErrorInLambdaBody(inst, node.body),
            .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => return false,
        }
    }

    fn emitPtrEqualityInstantiationErrorInLambdaBody(
        self: *Checker,
        inst: FnCallInstantiation,
        body: ast.LambdaBody,
    ) Allocator.Error!bool {
        return switch (body) {
            .expr => |expr| try self.emitPtrEqualityInstantiationErrorInExpr(inst, expr),
            .block => |block| blk: {
                for (block.stmts) |stmt| {
                    if (try self.emitPtrEqualityInstantiationErrorInStmt(inst, stmt)) break :blk true;
                }
                break :blk try self.emitPtrEqualityInstantiationErrorInExpr(inst, block.value);
            },
        };
    }

    fn emitPtrEqualityInstantiationErrorInArmBody(
        self: *Checker,
        inst: FnCallInstantiation,
        body: ast.ArmBody,
    ) Allocator.Error!bool {
        return switch (body) {
            .expr => |expr| try self.emitPtrEqualityInstantiationErrorInExpr(inst, expr),
            .block => |block| blk: {
                for (block.stmts) |stmt| {
                    if (try self.emitPtrEqualityInstantiationErrorInStmt(inst, stmt)) break :blk true;
                }
                break :blk try self.emitPtrEqualityInstantiationErrorInExpr(inst, block.value);
            },
        };
    }

    fn exprInstantiatesToPtrBearing(
        self: *Checker,
        inst: FnCallInstantiation,
        expr: *const ast.Expr,
    ) Allocator.Error!?*const Type {
        const template = self.expr_types.get(expr) orelse return null;
        const substituted = try self.instantiateType(.fn_, inst.callee_decl_index, inst.type_args, template);
        if (try self.containsPtrCycleSafe(substituted)) return substituted;
        return null;
    }

    fn emitPtrEqualityInstantiationError(
        self: *Checker,
        inst: FnCallInstantiation,
        actual: *const Type,
        operator_span: Span,
    ) Allocator.Error!void {
        const err = TypeError{ .eq_unsupported_type = .{
            .actual = actual,
            .span = self.fileSpanForDecl(inst.callee_decl_index, operator_span),
            .fn_name_span = self.ownerNameSpan(inst.caller_owner),
            .note = "instantiation with ptr-bearing type forbids `==`/`!=`; compare with ptr_eq",
            .call_span = inst.call_span,
        } };
        switch (inst.caller_owner) {
            .fn_ => |decl_index| try self.pushBodyError(decl_index, err),
            .enum_ => |decl_index| try self.pushSigError(decl_index, err),
            .none => try self.file_errors.append(self.alloc, err),
        }
    }

    fn classifyDeferredHashMapKey(
        self: *Checker,
        key_type: *const Type,
        original_owner: DeferredHashMapKeyOwner,
        span: FileSpan,
        caller_owner: DeferredHashMapKeyOwner,
        site_span: ?FileSpan,
    ) Allocator.Error!void {
        if (isErr(key_type) or isSupportedHashMapKey(key_type)) return;
        if (key_type.* == .type_param) {
            if (caller_owner == .none) return;
            const propagated: DeferredHashMapKeyCheck = .{
                .key_type = key_type,
                .owner = caller_owner,
                .lift_span = span,
            };
            for (self.deferred_hashmap_key_checks.items) |existing| {
                if (existing.lift_span.file == propagated.lift_span.file and
                    existing.lift_span.span.start == propagated.lift_span.span.start and
                    existing.lift_span.span.end == propagated.lift_span.span.end and
                    ownerEqual(existing.owner, propagated.owner) and
                    equal(existing.key_type, propagated.key_type))
                {
                    return;
                }
            }
            try self.deferred_hashmap_key_checks.append(self.alloc, propagated);
            return;
        }
        try self.emitDeferredHashMapKeyError(original_owner, key_type, span, site_span);
    }

    fn emitDeferredHashMapKeyError(
        self: *Checker,
        owner: DeferredHashMapKeyOwner,
        key_type: *const Type,
        span: FileSpan,
        site_span: ?FileSpan,
    ) Allocator.Error!void {
        const err = TypeError{ .hashmap_unsupported_key = .{
            .key_type = key_type,
            .span = span,
            .fn_name_span = self.ownerNameSpan(owner),
            .site_span = site_span,
        } };
        switch (owner) {
            .fn_ => |decl_index| {
                if (hasHashMapUnsupportedKeyError(self.body_buffers[decl_index].items, key_type)) return;
                try self.pushBodyError(decl_index, err);
            },
            .enum_ => |decl_index| {
                if (hasHashMapUnsupportedKeyError(self.signature_buffers[decl_index].items, key_type)) return;
                try self.pushSigError(decl_index, err);
            },
            .none => {
                if (hasHashMapUnsupportedKeyError(self.file_errors.items, key_type)) return;
                try self.file_errors.append(self.alloc, err);
            },
        }
    }

    const EnumCollectionKey = struct {
        decl_index: u32,
        type_args: []const *const Type,
    };

    fn containsCollectionCycleSafe(self: *Checker, ty: *const Type) Allocator.Error!bool {
        var stack: std.ArrayList(EnumCollectionKey) = .empty;
        return self.containsCollectionInner(ty, &stack);
    }

    fn containsPtrCycleSafe(self: *Checker, ty: *const Type) Allocator.Error!bool {
        var stack: std.ArrayList(EnumCollectionKey) = .empty;
        return self.containsPtrInner(ty, &stack);
    }

    fn containsCollectionInner(
        self: *Checker,
        ty: *const Type,
        stack: *std.ArrayList(EnumCollectionKey),
    ) Allocator.Error!bool {
        return switch (ty.*) {
            .builtin_vec, .builtin_hashmap => true,
            .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .fn_, .type_param, .self_marker, .err_ => false,
            .enum_ => |enum_ty| blk: {
                for (enum_ty.type_args) |arg| {
                    if (try self.containsCollectionInner(arg, stack)) break :blk true;
                }
                const key: EnumCollectionKey = .{ .decl_index = enum_ty.decl_index, .type_args = enum_ty.type_args };
                for (stack.items) |existing| {
                    if (enumCollectionKeyEqual(existing, key)) break :blk false;
                }
                try stack.append(self.alloc, key);
                defer _ = stack.pop();

                const enum_info = self.enum_infos[enum_ty.decl_index] orelse break :blk false;
                for (enum_info.variants) |variant| {
                    for (variant.payload_types) |payload_template| {
                        const payload_ty = try self.instantiateType(.enum_, enum_ty.decl_index, enum_ty.type_args, payload_template);
                        if (try self.containsCollectionInner(payload_ty, stack)) break :blk true;
                    }
                }
                break :blk false;
            },
        };
    }

    fn containsPtrInner(
        self: *Checker,
        ty: *const Type,
        stack: *std.ArrayList(EnumCollectionKey),
    ) Allocator.Error!bool {
        return switch (ty.*) {
            .ptr_ => true,
            .i64_, .u64_, .f64_, .bool_, .str_, .allocator_, .unit_, .type_param, .self_marker, .err_ => false,
            .builtin_vec => |vec_ty| try self.containsPtrInner(vec_ty.elem, stack),
            .builtin_hashmap => |map_ty| (try self.containsPtrInner(map_ty.key, stack)) or
                (try self.containsPtrInner(map_ty.value, stack)),
            .fn_ => |fn_ty| blk: {
                for (fn_ty.params) |param| {
                    if (try self.containsPtrInner(param, stack)) break :blk true;
                }
                break :blk try self.containsPtrInner(fn_ty.return_type, stack);
            },
            .enum_ => |enum_ty| blk: {
                for (enum_ty.type_args) |arg| {
                    if (try self.containsPtrInner(arg, stack)) break :blk true;
                }
                const key: EnumCollectionKey = .{ .decl_index = enum_ty.decl_index, .type_args = enum_ty.type_args };
                for (stack.items) |existing| {
                    if (enumCollectionKeyEqual(existing, key)) break :blk false;
                }
                try stack.append(self.alloc, key);
                defer _ = stack.pop();

                const enum_info = self.enum_infos[enum_ty.decl_index] orelse break :blk false;
                for (enum_info.variants) |variant| {
                    for (variant.payload_types) |payload_template| {
                        const payload_ty = try self.instantiateType(.enum_, enum_ty.decl_index, enum_ty.type_args, payload_template);
                        if (try self.containsPtrInner(payload_ty, stack)) break :blk true;
                    }
                }
                break :blk false;
            },
        };
    }

    fn allCovered(self: *Checker, covered: []const bool) bool {
        _ = self;
        for (covered) |is_set| {
            if (!is_set) return false;
        }
        return true;
    }

    fn firstUncovered(self: *Checker, covered: []const bool) ?usize {
        _ = self;
        for (covered, 0..) |is_set, i| {
            if (!is_set) return i;
        }
        return null;
    }

    fn ownerNameSpan(self: *const Checker, owner: DeferredHashMapKeyOwner) FileSpan {
        return switch (owner) {
            .fn_ => |decl_index| self.fileSpanForDecl(decl_index, fnDeclAt(self.module, decl_index).name_span),
            .enum_ => |decl_index| self.fileSpanForDecl(decl_index, enumDeclAt(self.module, decl_index).name_span),
            .none => self.fileSpanForFile(.{ .start = 0, .end = 0 }, 0),
        };
    }
};

pub fn equal(a: *const Type, b: *const Type) bool {
    if (isErr(a) or isErr(b)) return true;
    if (std.meta.activeTag(a.*) != std.meta.activeTag(b.*)) return false;

    return switch (a.*) {
        .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .self_marker, .err_ => true,
        .type_param => |ax| switch (b.*) {
            .type_param => |bx| ax.owner == bx.owner and ax.decl_index == bx.decl_index and ax.param_index == bx.param_index,
            else => unreachable,
        },
        .enum_ => |ax| switch (b.*) {
            .enum_ => |bx| blk: {
                if (ax.decl_index != bx.decl_index) break :blk false;
                if (ax.type_args.len != bx.type_args.len) break :blk false;
                for (ax.type_args, bx.type_args) |lhs, rhs| {
                    if (!equal(lhs, rhs)) break :blk false;
                }
                break :blk true;
            },
            else => unreachable,
        },
        .builtin_vec => |ax| switch (b.*) {
            .builtin_vec => |bx| equal(ax.elem, bx.elem),
            else => unreachable,
        },
        .builtin_hashmap => |ax| switch (b.*) {
            .builtin_hashmap => |bx| equal(ax.key, bx.key) and equal(ax.value, bx.value),
            else => unreachable,
        },
        .fn_ => |ax| switch (b.*) {
            .fn_ => |bx| blk: {
                if (ax.params.len != bx.params.len) break :blk false;
                if (!ax.effects.eql(bx.effects)) break :blk false;
                for (ax.params, bx.params) |lhs, rhs| {
                    if (!equal(lhs, rhs)) break :blk false;
                }
                break :blk equal(ax.return_type, bx.return_type);
            },
            else => unreachable,
        },
    };
}

fn acceptsExpectedType(expected: *const Type, actual: *const Type) bool {
    if (isErr(expected) or isErr(actual)) return true;
    if (std.meta.activeTag(expected.*) != std.meta.activeTag(actual.*)) return false;

    return switch (expected.*) {
        .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .self_marker, .err_ => true,
        .type_param => |expected_param| switch (actual.*) {
            .type_param => |actual_param| expected_param.owner == actual_param.owner and
                expected_param.decl_index == actual_param.decl_index and
                expected_param.param_index == actual_param.param_index,
            else => unreachable,
        },
        .enum_ => |expected_enum| switch (actual.*) {
            .enum_ => |actual_enum| blk: {
                if (expected_enum.decl_index != actual_enum.decl_index) break :blk false;
                if (expected_enum.type_args.len != actual_enum.type_args.len) break :blk false;
                for (expected_enum.type_args, actual_enum.type_args) |expected_arg, actual_arg| {
                    if (!acceptsExpectedType(expected_arg, actual_arg)) break :blk false;
                }
                break :blk true;
            },
            else => unreachable,
        },
        .builtin_vec => |expected_vec| switch (actual.*) {
            .builtin_vec => |actual_vec| acceptsExpectedType(expected_vec.elem, actual_vec.elem),
            else => unreachable,
        },
        .builtin_hashmap => |expected_map| switch (actual.*) {
            .builtin_hashmap => |actual_map| acceptsExpectedType(expected_map.key, actual_map.key) and
                acceptsExpectedType(expected_map.value, actual_map.value),
            else => unreachable,
        },
        .fn_ => |expected_fn| switch (actual.*) {
            .fn_ => |actual_fn| blk: {
                if (expected_fn.params.len != actual_fn.params.len) break :blk false;
                if (!expected_fn.effect_polymorphic and !expected_fn.effects.eql(actual_fn.effects)) break :blk false;
                for (expected_fn.params, actual_fn.params) |expected_param, actual_param| {
                    if (!acceptsExpectedType(expected_param, actual_param)) break :blk false;
                }
                break :blk acceptsExpectedType(expected_fn.return_type, actual_fn.return_type);
            },
            else => unreachable,
        },
    };
}

fn typeContainsSelf(ty: *const Type) bool {
    return switch (ty.*) {
        .self_marker => true,
        .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .type_param, .err_ => false,
        .enum_ => |enum_ty| blk: {
            for (enum_ty.type_args) |arg| {
                if (typeContainsSelf(arg)) break :blk true;
            }
            break :blk false;
        },
        .builtin_vec => |vec_ty| typeContainsSelf(vec_ty.elem),
        .builtin_hashmap => |map_ty| typeContainsSelf(map_ty.key) or typeContainsSelf(map_ty.value),
        .fn_ => |fn_ty| blk: {
            for (fn_ty.params) |param| {
                if (typeContainsSelf(param)) break :blk true;
            }
            break :blk typeContainsSelf(fn_ty.return_type);
        },
    };
}

fn typeParamHasTraitConstraint(module: *const ast.Module, ty: *const Type, trait_name: []const u8) bool {
    return switch (ty.*) {
        .type_param => |type_param| blk: {
            const constraints: []const ast.Ident = switch (type_param.owner) {
                .fn_ => fnDeclAt(module, type_param.decl_index).type_params[type_param.param_index].constraints,
                .enum_ => enumDeclAt(module, type_param.decl_index).type_params[type_param.param_index].constraints,
                .builtin_, .trait_, .impl_ => &.{},
            };
            for (constraints) |constraint| {
                if (std.mem.eql(u8, constraint.name, trait_name)) break :blk true;
            }
            break :blk false;
        },
        else => false,
    };
}

fn effectSetFromRefs(refs: []const ast.EffectRef) effect_check.EffectSet {
    var effects: effect_check.EffectSet = .empty;
    for (refs) |effect_ref| {
        if (std.meta.stringToEnum(effect_check.Effect, effect_ref.name)) |effect| {
            effects.insert(effect);
        }
    }
    return effects;
}

pub fn instantiate(
    alloc: Allocator,
    owner: TypeParamOwner,
    decl_index: u32,
    type_args: []const *const Type,
    template: *const Type,
) Allocator.Error!*const Type {
    return switch (template.*) {
        .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .self_marker, .err_ => template,
        .type_param => |type_param| if (type_param.owner == owner and type_param.decl_index == decl_index)
            type_args[type_param.param_index]
        else blk: {
            const ptr = try alloc.create(Type);
            ptr.* = template.*;
            break :blk ptr;
        },
        .enum_ => |enum_ty| blk: {
            var instantiated_args = try alloc.alloc(*const Type, enum_ty.type_args.len);
            for (enum_ty.type_args, 0..) |arg, i| {
                instantiated_args[i] = try instantiate(alloc, owner, decl_index, type_args, arg);
            }
            const ptr = try alloc.create(Type);
            ptr.* = .{
                .enum_ = .{
                    .decl_index = enum_ty.decl_index,
                    .type_args = instantiated_args,
                },
            };
            break :blk ptr;
        },
        .builtin_vec => |vec_ty| blk: {
            const ptr = try alloc.create(Type);
            ptr.* = .{
                .builtin_vec = .{
                    .elem = try instantiate(alloc, owner, decl_index, type_args, vec_ty.elem),
                },
            };
            break :blk ptr;
        },
        .builtin_hashmap => |map_ty| blk: {
            const ptr = try alloc.create(Type);
            ptr.* = .{
                .builtin_hashmap = .{
                    .key = try instantiate(alloc, owner, decl_index, type_args, map_ty.key),
                    .value = try instantiate(alloc, owner, decl_index, type_args, map_ty.value),
                },
            };
            break :blk ptr;
        },
        .fn_ => |fn_ty| blk: {
            var params = try alloc.alloc(*const Type, fn_ty.params.len);
            for (fn_ty.params, 0..) |param, i| {
                params[i] = try instantiate(alloc, owner, decl_index, type_args, param);
            }
            const ptr = try alloc.create(Type);
            ptr.* = .{ .fn_ = .{
                .params = params,
                .return_type = try instantiate(alloc, owner, decl_index, type_args, fn_ty.return_type),
                .effects = fn_ty.effects,
                .effect_polymorphic = fn_ty.effect_polymorphic,
            } };
            break :blk ptr;
        },
    };
}

pub fn containsPtr(ty: *const Type) bool {
    return switch (ty.*) {
        .ptr_ => true,
        .i64_, .u64_, .f64_, .bool_, .str_, .allocator_, .unit_, .type_param, .self_marker, .err_ => false,
        .enum_ => |enum_ty| blk: {
            for (enum_ty.type_args) |arg| {
                if (containsPtr(arg)) break :blk true;
            }
            break :blk false;
        },
        .builtin_vec => |vec_ty| containsPtr(vec_ty.elem),
        .builtin_hashmap => |map_ty| containsPtr(map_ty.key) or containsPtr(map_ty.value),
        .fn_ => |fn_ty| blk: {
            for (fn_ty.params) |param| {
                if (containsPtr(param)) break :blk true;
            }
            break :blk containsPtr(fn_ty.return_type);
        },
    };
}

pub fn formatType(t: *const Type, module: *const ast.Module, w: *std.Io.Writer) !void {
    switch (t.*) {
        .i64_ => try w.writeAll("i64"),
        .u64_ => try w.writeAll("u64"),
        .f64_ => try w.writeAll("f64"),
        .bool_ => try w.writeAll("bool"),
        .str_ => try w.writeAll("str"),
        .ptr_ => try w.writeAll("ptr"),
        .allocator_ => try w.writeAll("allocator"),
        .unit_ => try w.writeAll("unit"),
        .self_marker => try w.writeAll("Self"),
        .err_ => try w.writeAll("<error>"),
        .enum_ => |enum_ty| {
            const enum_decl = enumDeclAt(module, enum_ty.decl_index);
            try w.writeAll(enum_decl.name);
            if (enum_ty.type_args.len == 0) return;

            try w.writeByte('(');
            for (enum_ty.type_args, 0..) |type_arg, i| {
                if (i != 0) try w.writeAll(", ");
                try formatType(type_arg, module, w);
            }
            try w.writeByte(')');
        },
        .builtin_vec => |vec_ty| {
            try w.writeAll("Vec(");
            try formatType(vec_ty.elem, module, w);
            try w.writeByte(')');
        },
        .builtin_hashmap => |map_ty| {
            try w.writeAll("HashMap(");
            try formatType(map_ty.key, module, w);
            try w.writeAll(", ");
            try formatType(map_ty.value, module, w);
            try w.writeByte(')');
        },
        .fn_ => |fn_ty| {
            try w.writeAll("fn(");
            for (fn_ty.params, 0..) |param, i| {
                if (i != 0) try w.writeAll(", ");
                try formatType(param, module, w);
            }
            try w.writeAll(") -> ");
            try formatType(fn_ty.return_type, module, w);
            var iter = fn_ty.effects.iterator();
            while (iter.next()) |effect| {
                try w.print(" !{s}", .{@tagName(effect)});
            }
        },
        .type_param => |type_param| {
            switch (type_param.owner) {
                .enum_ => {
                    const enum_decl = enumDeclAt(module, type_param.decl_index);
                    try w.writeAll(enum_decl.name);
                    try w.writeByte('.');
                    try w.writeAll(enum_decl.type_params[type_param.param_index].name);
                },
                .fn_ => {
                    const fn_decl = fnDeclAt(module, type_param.decl_index);
                    try w.writeAll(fn_decl.name);
                    try w.writeByte('.');
                    try w.writeAll(fn_decl.type_params[type_param.param_index].name);
                },
                .builtin_ => {
                    const builtin = builtins.all[type_param.decl_index];
                    try w.writeAll(builtin.name);
                    try w.writeByte('.');
                    try w.writeAll(builtin.type_params[type_param.param_index]);
                },
                .trait_ => try w.print("trait#{d}.{d}", .{ type_param.decl_index, type_param.param_index }),
                .impl_ => try w.print("impl#{d}.{d}", .{ type_param.decl_index, type_param.param_index }),
            }
        },
    }
}

pub fn check(gpa: Allocator, module: *const ast.Module) Allocator.Error!StaticCheckResult {
    return checkWithGraph(gpa, module, null);
}

pub fn checkGraph(gpa: Allocator, module: *const ast.Module, graph: *const GraphContext) Allocator.Error!StaticCheckResult {
    return checkWithGraph(gpa, module, graph);
}

fn checkWithGraph(
    gpa: Allocator,
    module: *const ast.Module,
    maybe_graph: ?*const GraphContext,
) Allocator.Error!StaticCheckResult {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();

    const alloc = arena.allocator();
    var default_graph: GraphContext = undefined;
    const graph = maybe_graph orelse blk: {
        const decl_files = try alloc.alloc(FileId, module.decls.len);
        @memset(decl_files, 0);
        const file_imports = try alloc.alloc([]const FileId, 1);
        file_imports[0] = &.{};
        const file_import_decls = try alloc.alloc([]const import_driver.ImportDeclRef, 1);
        file_import_decls[0] = &.{};
        default_graph = .{
            .files = &.{},
            .decl_files = decl_files,
            .file_imports = file_imports,
            .file_import_decls = file_import_decls,
        };
        break :blk &default_graph;
    };

    var checker = try Checker.init(alloc, module, graph);
    const type_errors = try checker.analyze();

    var effect_errors: []const effect_check.EffectError = &.{};
    const import_errors = try alloc.dupe(import_driver.ImportError, checker.import_errors.items);

    if (type_errors.len == 0 and import_errors.len == 0) {
        const typed_ctx = checker.effectTypedContext();
        var effect_result = try effect_check.checkGraphWithTypedContext(gpa, module, graph, &typed_ctx);
        defer effect_result.deinit();
        effect_errors = try alloc.dupe(effect_check.EffectError, effect_result.errors);
    }

    return .{
        .type_errors = type_errors,
        .import_errors = import_errors,
        .effect_errors = effect_errors,
        .arena = arena,
        .gpa = gpa,
        .files = graph.files,
        .decl_files = graph.decl_files,
        .file_imports = graph.file_imports,
        .file_import_decls = graph.file_import_decls,
        .expr_types = checker.expr_types,
        .lambda_construction = checker.lambda_construction,
        .lambda_construction_effects = checker.lambda_construction_effects,
        .closure_call_effects = checker.closure_call_effects,
        .fn_call_instantiations = checker.fn_call_instantiations,
        .builtin_call_instantiations = checker.builtin_call_instantiations,
        .impl_call_instantiations = checker.impl_call_instantiations,
        .deferred_hashmap_key_checks = checker.deferred_hashmap_key_checks,
        .enum_instantiation_sites = checker.enum_instantiation_sites,
    };
}

fn enumDeclAt(module: *const ast.Module, decl_index: u32) *const ast.EnumDecl {
    return switch (module.decls[decl_index]) {
        .enum_ => |*decl| decl,
        else => unreachable,
    };
}

fn fnDeclAt(module: *const ast.Module, decl_index: u32) *const ast.FnDecl {
    return switch (module.decls[decl_index]) {
        .fn_ => |*decl| decl,
        else => unreachable,
    };
}

fn isErr(ty: *const Type) bool {
    return switch (ty.*) {
        .err_ => true,
        else => false,
    };
}

fn isUnit(ty: *const Type) bool {
    return switch (ty.*) {
        .unit_ => true,
        else => false,
    };
}

fn isIntegerType(ty: *const Type) bool {
    return switch (ty.*) {
        .i64_, .u64_ => true,
        else => false,
    };
}

fn isNumericType(ty: *const Type) bool {
    return switch (ty.*) {
        .i64_, .u64_, .f64_ => true,
        else => false,
    };
}

fn isSupportedHashMapKey(ty: *const Type) bool {
    return switch (ty.*) {
        .i64_, .u64_, .str_ => true,
        else => false,
    };
}

fn ffiParamMarshalable(ty: *const Type) bool {
    return switch (ty.*) {
        .i64_, .u64_, .f64_, .bool_, .ptr_, .str_ => true,
        .err_ => true,
        else => false,
    };
}

fn ffiReturnMarshalable(ty: *const Type) bool {
    return switch (ty.*) {
        .i64_, .u64_, .f64_, .bool_, .ptr_, .unit_ => true,
        .err_ => true,
        else => false,
    };
}

fn hasHashMapUnsupportedKeyError(errors: []const TypeError, key_type: *const Type) bool {
    for (errors) |err| switch (err) {
        .hashmap_unsupported_key => |payload| {
            if (equal(payload.key_type, key_type)) return true;
        },
        else => {},
    };
    return false;
}

fn isReservedBuiltinTypeName(name: []const u8) bool {
    return std.mem.eql(u8, name, "Vec") or
        std.mem.eql(u8, name, "HashMap") or
        std.mem.eql(u8, name, "Result") or
        std.mem.eql(u8, name, "FsError") or
        std.mem.eql(u8, name, "Option") or
        std.mem.eql(u8, name, "NumError");
}

fn ownerFromScope(scope: ?TypeParamScope) DeferredHashMapKeyOwner {
    if (scope) |s| {
        return switch (s.owner) {
            .fn_ => .{ .fn_ = s.decl_index },
            .enum_ => .{ .enum_ = s.decl_index },
            .builtin_, .trait_, .impl_ => .none,
        };
    }
    return .none;
}

fn ownerEqual(a: DeferredHashMapKeyOwner, b: DeferredHashMapKeyOwner) bool {
    return switch (a) {
        .none => b == .none,
        .fn_ => |ai| switch (b) {
            .fn_ => |bi| ai == bi,
            else => false,
        },
        .enum_ => |ai| switch (b) {
            .enum_ => |bi| ai == bi,
            else => false,
        },
    };
}

fn fileSpanEqual(a: FileSpan, b: FileSpan) bool {
    return a.file == b.file and a.span.start == b.span.start and a.span.end == b.span.end;
}

fn enumCollectionKeyEqual(a: anytype, b: @TypeOf(a)) bool {
    if (a.decl_index != b.decl_index) return false;
    if (a.type_args.len != b.type_args.len) return false;
    for (a.type_args, b.type_args) |lhs, rhs| {
        if (!equal(lhs, rhs)) return false;
    }
    return true;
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

fn typeExprSpan(type_expr: ast.TypeExpr) Span {
    return switch (type_expr) {
        .ident => |node| node.span,
        .fn_ => |node| node.span,
    };
}

fn exprNeedsExpectedHint(expr: *const ast.Expr) bool {
    return switch (expr.*) {
        .call, .qualified_call, .variant_ctor, .match_, .lambda => true,
        else => false,
    };
}
