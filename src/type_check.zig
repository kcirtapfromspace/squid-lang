const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const effect_check = @import("effect_check.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;

pub const TypeKind = enum {
    i64_,
    bool_,
    str_,
    allocator_,
    unit_,
    enum_,
    type_param,
    err_,
};

pub const TypeParamOwner = enum {
    fn_,
    enum_,
};

pub const Type = union(TypeKind) {
    i64_,
    bool_,
    str_,
    allocator_,
    unit_,
    enum_: struct {
        decl_index: u32,
        type_args: []const *const Type,
    },
    type_param: struct {
        owner: TypeParamOwner,
        decl_index: u32,
        param_index: u32,
    },
    err_,
};

pub const FnCallInstantiation = struct {
    callee_decl_index: u32,
    type_args: []const *const Type,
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
    cmp_requires_i64,
    eq_requires_same_type,
    eq_unsupported_type,
    neg_requires_i64,
    undefined_identifier,
    undefined_function,
    arity_mismatch,
    main_missing,
    main_signature_invalid,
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
};

pub const TypeError = union(TypeErrorKind) {
    type_mismatch: struct {
        expected: *const Type,
        actual: *const Type,
        span: Span,
        fn_name_span: Span,
    },
    return_type_mismatch: struct {
        expected: *const Type,
        actual: *const Type,
        return_span: Span,
        fn_name_span: Span,
    },
    cond_must_be_bool: struct {
        actual: *const Type,
        span: Span,
        fn_name_span: Span,
    },
    arith_requires_i64: struct {
        span: Span,
        fn_name_span: Span,
    },
    cmp_requires_i64: struct {
        span: Span,
        fn_name_span: Span,
    },
    eq_requires_same_type: struct {
        lhs: *const Type,
        rhs: *const Type,
        span: Span,
        fn_name_span: Span,
    },
    eq_unsupported_type: struct {
        actual: *const Type,
        span: Span,
        fn_name_span: Span,
    },
    neg_requires_i64: struct {
        actual: *const Type,
        span: Span,
        fn_name_span: Span,
    },
    undefined_identifier: struct {
        span: Span,
        fn_name_span: Span,
    },
    undefined_function: struct {
        call_span: Span,
        callee_name_span: Span,
        fn_name_span: Span,
    },
    arity_mismatch: struct {
        callee_name_span: Span,
        call_span: Span,
        expected: u32,
        actual: u32,
        fn_name_span: Span,
    },
    main_missing: struct {
        span: Span,
    },
    main_signature_invalid: struct {
        decl_span: Span,
        fn_name_span: Span,
        reason: MainSignatureInvalidReason,
    },
    unknown_type: struct {
        type_span: Span,
        name_span: Span,
        decl_name_span: Span,
    },
    type_arg_arity_mismatch: struct {
        type_span: Span,
        name_span: Span,
        decl_name_span: Span,
        expected: u32,
        actual: u32,
    },
    decl_redeclared: struct {
        first_name_span: Span,
        second_name_span: Span,
        reserved_by_stdlib: bool = false,
    },
    enum_variant_redeclared: struct {
        enum_name_span: Span,
        first_name_span: Span,
        second_name_span: Span,
    },
    duplicate_param: struct {
        fn_name_span: Span,
        first_name_span: Span,
        second_name_span: Span,
    },
    not_an_enum: struct {
        enum_name_span: Span,
        use_span: Span,
        fn_name_span: Span,
    },
    unknown_variant: struct {
        enum_name_span: Span,
        variant_name_span: Span,
        use_span: Span,
        fn_name_span: Span,
    },
    variant_arity_mismatch: struct {
        enum_name_span: Span,
        variant_name_span: Span,
        use_span: Span,
        expected: u32,
        actual: u32,
        fn_name_span: Span,
    },
    pattern_arity_mismatch: struct {
        enum_name: []const u8,
        variant_name: []const u8,
        variant_name_span: Span,
        pattern_span: Span,
        expected: u32,
        actual: u32,
        fn_name_span: Span,
    },
    match_scrutinee_must_be_enum: struct {
        span: Span,
        actual: *const Type,
        fn_name_span: Span,
    },
    non_exhaustive_match: struct {
        match_span: Span,
        fn_name_span: Span,
        enum_name: []const u8,
        missing_variant_name: []const u8,
    },
    unreachable_arm: struct {
        arm_span: Span,
        fn_name_span: Span,
    },
    match_arm_type_mismatch: struct {
        expected: *const Type,
        actual: *const Type,
        arm_span: Span,
        fn_name_span: Span,
    },
    cannot_infer_variant_type: struct {
        ctor_span: Span,
        enum_name_span: Span,
        variant_name_span: Span,
        fn_name_span: Span,
    },
    assign_to_undefined: struct {
        span: Span,
        fn_name_span: Span,
    },
    assign_type_mismatch: struct {
        expected: *const Type,
        actual: *const Type,
        span: Span,
        fn_name_span: Span,
    },
    contract_not_bool: struct {
        actual: *const Type,
        clause_kind: ast.ContractKind,
        span: Span,
        fn_name_span: Span,
    },
    contract_has_effects: struct {
        effects: effect_check.EffectSet,
        clause_kind: ast.ContractKind,
        span: Span,
        fn_name_span: Span,
    },
    result_outside_ensures: struct {
        span: Span,
        fn_name_span: Span,
    },
    cannot_infer_fn_type_args: struct {
        callee_name_span: Span,
        fn_name_span: Span,
        unconstrained: []const []const u8,
    },
};

pub const StaticCheckResult = struct {
    type_errors: []const TypeError,
    effect_errors: []const effect_check.EffectError,
    arena: *std.heap.ArenaAllocator,
    gpa: Allocator,
    expr_types: std.AutoArrayHashMapUnmanaged(*const ast.Expr, *const Type),
    fn_call_instantiations: std.AutoArrayHashMapUnmanaged(*const ast.Expr, FnCallInstantiation),

    pub fn ok(self: *const StaticCheckResult) bool {
        return self.type_errors.len == 0 and self.effect_errors.len == 0;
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
    enum_,
};

const DeclLookup = struct {
    kind: DeclKind,
    decl_index: u32,
};

const FnSig = struct {
    decl: *const ast.FnDecl,
    decl_index: u32,
    param_types: []const *const Type,
    return_type: *const Type,
    type_param_map: *const std.StringHashMap(u32),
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

const LocalBinding = struct {
    name: []const u8,
    ty: *const Type,
};

const LocalEnv = struct {
    alloc: Allocator,
    fn_name_span: Span,
    return_type: *const Type,
    type_param_scope: ?TypeParamScope = null,
    result_ref_allowed: bool = false,
    bindings: std.ArrayList(LocalBinding) = .empty,

    fn lookup(self: *const LocalEnv, name: []const u8) ?*const Type {
        var i: usize = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            const binding = self.bindings.items[i];
            if (std.mem.eql(u8, binding.name, name)) return binding.ty;
        }
        return null;
    }

    fn bind(self: *LocalEnv, name: []const u8, ty: *const Type) Allocator.Error!void {
        try self.bindings.append(self.alloc, .{ .name = name, .ty = ty });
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
};

const Checker = struct {
    alloc: Allocator,
    module: *const ast.Module,
    namespace: std.StringHashMap(DeclLookup),
    fn_sigs: []?FnSig,
    enum_infos: []?EnumInfo,
    fn_sig_resolved: []bool,
    enum_resolved: []bool,
    file_errors: std.ArrayList(TypeError),
    signature_buffers: []std.ArrayList(TypeError),
    body_buffers: []std.ArrayList(TypeError),
    i64_type: *const Type,
    bool_type: *const Type,
    str_type: *const Type,
    allocator_type: *const Type,
    unit_type: *const Type,
    err_type: *const Type,
    expr_types: std.AutoArrayHashMapUnmanaged(*const ast.Expr, *const Type),
    fn_call_instantiations: std.AutoArrayHashMapUnmanaged(*const ast.Expr, FnCallInstantiation),

    fn init(alloc: Allocator, module: *const ast.Module) Allocator.Error!Checker {
        var checker = Checker{
            .alloc = alloc,
            .module = module,
            .namespace = std.StringHashMap(DeclLookup).init(alloc),
            .fn_sigs = try alloc.alloc(?FnSig, module.decls.len),
            .enum_infos = try alloc.alloc(?EnumInfo, module.decls.len),
            .fn_sig_resolved = try alloc.alloc(bool, module.decls.len),
            .enum_resolved = try alloc.alloc(bool, module.decls.len),
            .file_errors = .empty,
            .signature_buffers = try alloc.alloc(std.ArrayList(TypeError), module.decls.len),
            .body_buffers = try alloc.alloc(std.ArrayList(TypeError), module.decls.len),
            .i64_type = undefined,
            .bool_type = undefined,
            .str_type = undefined,
            .allocator_type = undefined,
            .unit_type = undefined,
            .err_type = undefined,
            .expr_types = .empty,
            .fn_call_instantiations = .empty,
        };

        for (checker.fn_sigs) |*slot| slot.* = null;
        for (checker.enum_infos) |*slot| slot.* = null;
        @memset(checker.fn_sig_resolved, false);
        @memset(checker.enum_resolved, false);
        for (checker.signature_buffers) |*buf| buf.* = .empty;
        for (checker.body_buffers) |*buf| buf.* = .empty;

        checker.i64_type = try checker.allocType(.i64_);
        checker.bool_type = try checker.allocType(.bool_);
        checker.str_type = try checker.allocType(.str_);
        checker.allocator_type = try checker.allocType(.allocator_);
        checker.unit_type = try checker.allocType(.unit_);
        checker.err_type = try checker.allocType(.err_);

        return checker;
    }

    fn analyze(self: *Checker) Allocator.Error![]const TypeError {
        try self.registerDecls();
        try self.resolveAllSignatures();
        try self.checkAllBodies();
        try self.checkMain();
        return self.collectTypeErrors();
    }

    fn registerDecls(self: *Checker) Allocator.Error!void {
        for (self.module.decls, 0..) |*decl, decl_index_usize| {
            const decl_index: u32 = @intCast(decl_index_usize);
            const name, const name_span, const kind = switch (decl.*) {
                .fn_ => |*fn_decl| .{ fn_decl.name, fn_decl.name_span, DeclKind.fn_ },
                .enum_ => |*enum_decl| .{ enum_decl.name, enum_decl.name_span, DeclKind.enum_ },
            };

            const gop = try self.namespace.getOrPut(name);
            if (!gop.found_existing) {
                gop.value_ptr.* = .{ .kind = kind, .decl_index = decl_index };
                continue;
            }

            try self.pushSigError(decl_index_usize, .{
                .decl_redeclared = .{
                    .first_name_span = self.declNameSpan(gop.value_ptr.decl_index),
                    .second_name_span = name_span,
                    .reserved_by_stdlib = ast.isSyntheticDecl(self.module.decls[gop.value_ptr.decl_index]),
                },
            });
        }
    }

    fn resolveAllSignatures(self: *Checker) Allocator.Error!void {
        for (self.module.decls, 0..) |_, decl_index| {
            try self.ensureEnumInfo(decl_index);
            try self.ensureFnSig(decl_index);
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
                        .enum_name_span = decl.name_span,
                        .first_name_span = first_name_span,
                        .second_name_span = variant.name_span,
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

        const decl = switch (self.module.decls[decl_index]) {
            .fn_ => |*fn_decl| fn_decl,
            else => return,
        };

        self.fn_sig_resolved[decl_index] = true;

        const type_param_map = try self.alloc.create(std.StringHashMap(u32));
        type_param_map.* = std.StringHashMap(u32).init(self.alloc);
        for (decl.type_params, 0..) |type_param, i| {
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
        for (decl.params) |param| {
            if (seen_params.get(param.name)) |first_name_span| {
                try self.pushSigError(decl_index, .{
                    .duplicate_param = .{
                        .fn_name_span = decl.name_span,
                        .first_name_span = first_name_span,
                        .second_name_span = param.name_span,
                    },
                });
            } else {
                try seen_params.put(param.name, param.name_span);
            }

            try param_types.append(
                self.alloc,
                try self.resolveTypeExpr(decl_index, decl.name_span, param.type_ann, type_param_scope),
            );
        }

        self.fn_sigs[decl_index] = .{
            .decl = decl,
            .decl_index = @intCast(decl_index),
            .param_types = try param_types.toOwnedSlice(self.alloc),
            .return_type = try self.resolveTypeExpr(decl_index, decl.name_span, decl.return_type, type_param_scope),
            .type_param_map = type_param_map,
        };
    }

    fn resolveTypeExpr(
        self: *Checker,
        decl_index: usize,
        decl_name_span: Span,
        type_expr: ast.TypeExpr,
        maybe_type_params: ?TypeParamScope,
    ) Allocator.Error!*const Type {
        if (maybe_type_params) |type_params| {
            if (type_params.map.get(type_expr.name)) |param_index| {
                if (type_expr.args.len != 0) {
                    try self.pushSigError(decl_index, .{
                        .type_arg_arity_mismatch = .{
                            .type_span = type_expr.span,
                            .name_span = type_expr.name_span,
                            .decl_name_span = decl_name_span,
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
        if (std.mem.eql(u8, type_expr.name, "bool")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.bool_type;
        }
        if (std.mem.eql(u8, type_expr.name, "str")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.str_type;
        }
        if (std.mem.eql(u8, type_expr.name, "allocator")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.allocator_type;
        }
        if (std.mem.eql(u8, type_expr.name, "unit")) {
            try self.expectTypeArgArity(decl_index, decl_name_span, type_expr, 0);
            return self.unit_type;
        }

        const lookup = self.namespace.get(type_expr.name) orelse {
            try self.pushSigError(decl_index, .{
                .unknown_type = .{
                    .type_span = type_expr.span,
                    .name_span = type_expr.name_span,
                    .decl_name_span = decl_name_span,
                },
            });
            return self.err_type;
        };
        if (lookup.kind != .enum_) {
            try self.pushSigError(decl_index, .{
                .unknown_type = .{
                    .type_span = type_expr.span,
                    .name_span = type_expr.name_span,
                    .decl_name_span = decl_name_span,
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
                    .type_span = type_expr.span,
                    .name_span = type_expr.name_span,
                    .decl_name_span = decl_name_span,
                    .expected = expected_arity,
                    .actual = actual_arity,
                },
            });
            return self.err_type;
        }

        var type_args = try self.alloc.alloc(*const Type, type_expr.args.len);
        for (type_expr.args, 0..) |arg_expr, i| {
            type_args[i] = try self.resolveTypeExpr(
                decl_index,
                decl_name_span,
                arg_expr,
                maybe_type_params,
            );
        }

        return self.allocEnumType(lookup.decl_index, type_args);
    }

    fn expectTypeArgArity(
        self: *Checker,
        decl_index: usize,
        decl_name_span: Span,
        type_expr: ast.TypeExpr,
        expected_arity: u32,
    ) Allocator.Error!void {
        const actual_arity: u32 = @intCast(type_expr.args.len);
        if (actual_arity == expected_arity) return;
        try self.pushSigError(decl_index, .{
            .type_arg_arity_mismatch = .{
                .type_span = type_expr.span,
                .name_span = type_expr.name_span,
                .decl_name_span = decl_name_span,
                .expected = expected_arity,
                .actual = actual_arity,
            },
        });
    }

    fn checkAllBodies(self: *Checker) Allocator.Error!void {
        for (self.module.decls, 0..) |decl, decl_index| {
            switch (decl) {
                .fn_ => try self.checkFnBody(decl_index),
                .enum_ => {},
            }
        }
    }

    fn checkFnBody(self: *Checker, decl_index: usize) Allocator.Error!void {
        const sig = self.fn_sigs[decl_index] orelse return;

        var env = LocalEnv{
            .alloc = self.alloc,
            .fn_name_span = sig.decl.name_span,
            .return_type = sig.return_type,
            .type_param_scope = .{
                .owner = .fn_,
                .decl_index = sig.decl_index,
                .map = sig.type_param_map,
            },
        };
        for (sig.decl.params, sig.param_types) |param, param_type| {
            try env.bind(param.name, param_type);
        }

        try self.checkContracts(decl_index, &env, sig.decl.contracts);
        try self.walkBlock(decl_index, &env, sig.decl.body);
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
                    .span = exprSpan(clause.expr),
                    .fn_name_span = env.fn_name_span,
                },
            });
        }

        const effects = try effect_check.collectEffectsInExpr(self.alloc, self.module, clause.expr);
        if (!effects.eql(.empty)) {
            try self.pushBodyError(decl_index, .{
                .contract_has_effects = .{
                    .effects = effects,
                    .clause_kind = clause.kind,
                    .span = exprSpan(clause.expr),
                    .fn_name_span = env.fn_name_span,
                },
            });
        }
    }

    fn walkBlock(self: *Checker, decl_index: usize, env: *LocalEnv, block: ast.Block) Allocator.Error!void {
        const scope_mark = env.bindings.items.len;
        defer env.bindings.shrinkRetainingCapacity(scope_mark);

        for (block.stmts) |stmt| {
            try self.walkStmt(decl_index, env, stmt);
        }
    }

    fn walkStmt(self: *Checker, decl_index: usize, env: *LocalEnv, stmt: ast.Stmt) Allocator.Error!void {
        switch (stmt) {
            .let_ => |node| {
                const annotated_type = if (node.type_ann) |type_ann|
                    try self.resolveTypeExpr(
                        decl_index,
                        env.fn_name_span,
                        type_ann,
                        env.type_param_scope,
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
                                .span = exprSpan(node.value),
                                .fn_name_span = env.fn_name_span,
                            },
                        });
                    }
                    try env.bind(node.name, expected);
                } else {
                    try env.bind(node.name, value_type);
                }
            },
            .return_ => |node| {
                const actual = try self.checkExpr(decl_index, env, node.value, env.return_type, false);
                if (!equal(env.return_type, actual) and !isErr(env.return_type) and !isErr(actual)) {
                    try self.pushBodyError(decl_index, .{
                        .return_type_mismatch = .{
                            .expected = env.return_type,
                            .actual = actual,
                            .return_span = exprSpan(node.value),
                            .fn_name_span = env.fn_name_span,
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
                            .span = exprSpan(node.cond),
                            .fn_name_span = env.fn_name_span,
                        },
                    });
                }

                try self.walkBlock(decl_index, env, node.then_block);
                if (node.else_branch) |branch| switch (branch) {
                    .block => |else_block| try self.walkBlock(decl_index, env, else_block),
                    .if_ => |nested_if| try self.walkStmt(decl_index, env, .{ .if_ = nested_if.* }),
                };
            },
            .while_ => |node| {
                const cond_type = try self.checkExpr(decl_index, env, node.cond, self.bool_type, false);
                if (!equal(cond_type, self.bool_type) and !isErr(cond_type)) {
                    try self.pushBodyError(decl_index, .{
                        .cond_must_be_bool = .{
                            .actual = cond_type,
                            .span = exprSpan(node.cond),
                            .fn_name_span = env.fn_name_span,
                        },
                    });
                }

                try self.walkBlock(decl_index, env, node.body);
            },
            .assign => |node| {
                const target_type = env.lookup(node.target) orelse {
                    try self.pushBodyError(decl_index, .{
                        .assign_to_undefined = .{
                            .span = node.target_span,
                            .fn_name_span = env.fn_name_span,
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
                            .span = exprSpan(node.value),
                            .fn_name_span = env.fn_name_span,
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
            .int_lit => self.i64_type,
            .bool_lit => self.bool_type,
            .str_lit => self.str_type,
            .ident => |node| env.lookup(node.name) orelse blk: {
                try self.pushBodyError(decl_index, .{
                    .undefined_identifier = .{
                        .span = node.span,
                        .fn_name_span = env.fn_name_span,
                    },
                });
                break :blk self.err_type;
            },
            .result_ref => |node| blk: {
                if (env.result_ref_allowed) break :blk env.return_type;
                try self.pushBodyError(decl_index, .{
                    .result_outside_ensures = .{
                        .span = node.span,
                        .fn_name_span = env.fn_name_span,
                    },
                });
                break :blk self.err_type;
            },
            .binary => |node| try self.checkBinaryExpr(decl_index, env, node),
            .unary => |node| try self.checkUnaryExpr(decl_index, env, node),
            .call => |node| try self.checkCallExpr(decl_index, env, expr, node, expected_hint, suppress_infer_error),
            .variant_ctor => |node| try self.checkVariantCtorExpr(decl_index, env, node, expected_hint, suppress_infer_error),
            .match_ => |node| try self.checkMatchExpr(decl_index, env, node, expected_hint),
        };
        try self.recordExprType(expr, ty);
        return ty;
    }

    fn recordExprType(self: *Checker, expr: *const ast.Expr, ty: *const Type) Allocator.Error!void {
        try self.expr_types.put(self.alloc, expr, ty);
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
            .add, .sub => blk: {
                if (!equal(lhs, self.i64_type) or !equal(rhs, self.i64_type)) {
                    if (!isErr(lhs) and !isErr(rhs)) {
                        try self.pushBodyError(decl_index, .{
                            .arith_requires_i64 = .{
                                .span = node.span,
                                .fn_name_span = env.fn_name_span,
                            },
                        });
                    }
                    break :blk self.err_type;
                }
                break :blk self.i64_type;
            },
            .lt, .lte, .gt, .gte => blk: {
                if (!equal(lhs, self.i64_type) or !equal(rhs, self.i64_type)) {
                    if (!isErr(lhs) and !isErr(rhs)) {
                        try self.pushBodyError(decl_index, .{
                            .cmp_requires_i64 = .{
                                .span = node.span,
                                .fn_name_span = env.fn_name_span,
                            },
                        });
                    }
                    break :blk self.err_type;
                }
                break :blk self.bool_type;
            },
            .eq, .neq => blk: {
                if (isErr(lhs) or isErr(rhs)) break :blk self.err_type;
                if (!equal(lhs, rhs)) {
                    try self.pushBodyError(decl_index, .{
                        .eq_requires_same_type = .{
                            .lhs = lhs,
                            .rhs = rhs,
                            .span = node.span,
                            .fn_name_span = env.fn_name_span,
                        },
                    });
                    break :blk self.err_type;
                }
                if (isUnit(lhs)) {
                    try self.pushBodyError(decl_index, .{
                        .eq_unsupported_type = .{
                            .actual = lhs,
                            .span = node.span,
                            .fn_name_span = env.fn_name_span,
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
        const operand = try self.checkExpr(decl_index, env, node.operand, self.i64_type, false);
        if (equal(operand, self.i64_type)) return self.i64_type;
        if (!isErr(operand)) {
            try self.pushBodyError(decl_index, .{
                .neg_requires_i64 = .{
                    .actual = operand,
                    .span = node.span,
                    .fn_name_span = env.fn_name_span,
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

        if (self.lookupFn(node.callee.name)) |fn_sig| {
            expected_params = fn_sig.param_types;
            return_type = fn_sig.return_type;
            callee_decl_index = fn_sig.decl_index;
            callee_found = true;
        } else if (builtins.lookup(node.callee.name)) |builtin| {
            expected_params = try self.liftBuiltinParams(builtin.params);
            return_type = try self.liftBuiltinType(builtin.return_type);
            callee_found = true;
        }

        if (!callee_found) {
            try self.pushBodyError(decl_index, .{
                .undefined_function = .{
                    .call_span = node.span,
                    .callee_name_span = node.callee.span,
                    .fn_name_span = env.fn_name_span,
                },
            });
            for (node.args) |arg| {
                _ = try self.checkExpr(decl_index, env, arg, null, false);
            }
            return self.err_type;
        }

        if (callee_decl_index) |fn_decl_index| {
            const fn_sig = self.fn_sigs[fn_decl_index] orelse unreachable;
            if (fn_sig.decl.type_params.len != 0) {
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
                    .callee_name_span = node.callee.span,
                    .call_span = node.span,
                    .expected = @intCast(expected_params.len),
                    .actual = @intCast(node.args.len),
                    .fn_name_span = env.fn_name_span,
                },
            });
        }

        const shared_len = @min(expected_params.len, node.args.len);
        for (node.args[0..shared_len], expected_params[0..shared_len]) |arg, expected_param| {
            const actual = try self.checkExpr(decl_index, env, arg, expected_param, false);
            if (!equal(expected_param, actual) and !isErr(expected_param) and !isErr(actual)) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = expected_param,
                        .actual = actual,
                        .span = exprSpan(arg),
                        .fn_name_span = env.fn_name_span,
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
        const type_param_count = fn_sig.decl.type_params.len;
        const inferred_slots = try self.alloc.alloc(?*const Type, type_param_count);
        for (inferred_slots) |*slot| slot.* = null;

        if (expected_hint) |hint| {
            _ = self.inferTypeArgs(.fn_, fn_sig.decl_index, fn_sig.return_type, hint, inferred_slots);
        }

        if (fn_sig.param_types.len != node.args.len) {
            try self.pushBodyError(decl_index, .{
                .arity_mismatch = .{
                    .callee_name_span = node.callee.span,
                    .call_span = node.span,
                    .expected = @intCast(fn_sig.param_types.len),
                    .actual = @intCast(node.args.len),
                    .fn_name_span = env.fn_name_span,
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
                if (!equal(concrete_arg_type, actual_types[i]) and !isErr(concrete_arg_type) and !isErr(actual_types[i])) {
                    try self.pushBodyError(decl_index, .{
                        .type_mismatch = .{
                            .expected = concrete_arg_type,
                            .actual = actual_types[i],
                            .span = exprSpan(node.args[i]),
                            .fn_name_span = env.fn_name_span,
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
                        .callee_name_span = node.callee.span,
                        .fn_name_span = env.fn_name_span,
                        .unconstrained = try self.unconstrainedTypeParamNames(fn_sig.decl, inferred_slots),
                    },
                });
            }
            return self.err_type;
        }

        const type_args = try self.materializeKnownSlots(inferred_slots);
        for (0..shared_len) |i| {
            if (!deferred[i]) continue;
            const concrete_arg_type = try self.instantiateType(.fn_, fn_sig.decl_index, type_args, fn_sig.param_types[i]);
            actual_types[i] = try self.checkExpr(decl_index, env, node.args[i], concrete_arg_type, false);
            if (!equal(concrete_arg_type, actual_types[i]) and !isErr(concrete_arg_type) and !isErr(actual_types[i])) {
                try self.pushBodyError(decl_index, .{
                    .type_mismatch = .{
                        .expected = concrete_arg_type,
                        .actual = actual_types[i],
                        .span = exprSpan(node.args[i]),
                        .fn_name_span = env.fn_name_span,
                    },
                });
            }
        }

        if (fn_sig.param_types.len != node.args.len) return self.err_type;

        try self.fn_call_instantiations.put(self.alloc, call_expr_ptr, .{
            .callee_decl_index = fn_sig.decl_index,
            .type_args = try self.alloc.dupe(*const Type, type_args),
        });
        return self.instantiateType(.fn_, fn_sig.decl_index, type_args, fn_sig.return_type);
    }

    fn checkVariantCtorExpr(
        self: *Checker,
        decl_index: usize,
        env: *LocalEnv,
        node: ast.VariantCtorExpr,
        expected_hint: ?*const Type,
        suppress_infer_error: bool,
    ) Allocator.Error!*const Type {
        const enum_lookup = self.namespace.get(node.enum_name) orelse {
            try self.pushBodyError(decl_index, .{
                .not_an_enum = .{
                    .enum_name_span = node.enum_name_span,
                    .use_span = node.span,
                    .fn_name_span = env.fn_name_span,
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        };
        if (enum_lookup.kind != .enum_) {
            try self.pushBodyError(decl_index, .{
                .not_an_enum = .{
                    .enum_name_span = node.enum_name_span,
                    .use_span = node.span,
                    .fn_name_span = env.fn_name_span,
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        }

        const enum_info = self.enum_infos[enum_lookup.decl_index] orelse unreachable;
        const variant_index = self.lookupVariantIndex(enum_info, node.variant_name) orelse {
            try self.pushBodyError(decl_index, .{
                .unknown_variant = .{
                    .enum_name_span = node.enum_name_span,
                    .variant_name_span = node.variant_name_span,
                    .use_span = node.span,
                    .fn_name_span = env.fn_name_span,
                },
            });
            for (node.args) |arg| _ = try self.checkExpr(decl_index, env, arg, null, false);
            return self.err_type;
        };
        const variant = enum_info.variants[variant_index];

        if (variant.payload_types.len != node.args.len) {
            try self.pushBodyError(decl_index, .{
                .variant_arity_mismatch = .{
                    .enum_name_span = node.enum_name_span,
                    .variant_name_span = node.variant_name_span,
                    .use_span = node.span,
                    .expected = @intCast(variant.payload_types.len),
                    .actual = @intCast(node.args.len),
                    .fn_name_span = env.fn_name_span,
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
                            .span = exprSpan(node.args[i]),
                            .fn_name_span = env.fn_name_span,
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
                        .ctor_span = node.span,
                        .enum_name_span = node.enum_name_span,
                        .variant_name_span = node.variant_name_span,
                        .fn_name_span = env.fn_name_span,
                    },
                });
            }
            return self.err_type;
        }

        type_args = try self.materializeKnownSlots(inferred_slots);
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
                        .span = exprSpan(node.args[i]),
                        .fn_name_span = env.fn_name_span,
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
                        .span = exprSpan(arg),
                        .fn_name_span = env.fn_name_span,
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
                    .span = exprSpan(node.scrutinee),
                    .actual = scrutinee_type,
                    .fn_name_span = env.fn_name_span,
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
                            .arm_span = arm.span,
                            .fn_name_span = env.fn_name_span,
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
                            .arm_span = arm.span,
                            .fn_name_span = env.fn_name_span,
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
                        .match_span = node.span,
                        .fn_name_span = env.fn_name_span,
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
                    try self.walkStmt(decl_index, env, stmt);
                }
                break :blk try self.checkExpr(decl_index, env, block.value, expected_hint, false);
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
                const lookup = self.namespace.get(variant_pattern.enum_name) orelse {
                    try self.pushBodyError(decl_index, .{
                        .not_an_enum = .{
                            .enum_name_span = variant_pattern.enum_name_span,
                            .use_span = variant_pattern.span,
                            .fn_name_span = env.fn_name_span,
                        },
                    });
                    return null;
                };
                if (lookup.kind != .enum_) {
                    try self.pushBodyError(decl_index, .{
                        .not_an_enum = .{
                            .enum_name_span = variant_pattern.enum_name_span,
                            .use_span = variant_pattern.span,
                            .fn_name_span = env.fn_name_span,
                        },
                    });
                    return null;
                }

                const enum_info = self.enum_infos[scrutinee_decl_index] orelse unreachable;
                if (lookup.decl_index != scrutinee_decl_index) {
                    try self.pushBodyError(decl_index, .{
                        .unknown_variant = .{
                            .enum_name_span = variant_pattern.enum_name_span,
                            .variant_name_span = variant_pattern.variant_name_span,
                            .use_span = variant_pattern.span,
                            .fn_name_span = env.fn_name_span,
                        },
                    });
                    return null;
                }

                const variant_index = self.lookupVariantIndex(enum_info, variant_pattern.variant_name) orelse {
                    try self.pushBodyError(decl_index, .{
                        .unknown_variant = .{
                            .enum_name_span = variant_pattern.enum_name_span,
                            .variant_name_span = variant_pattern.variant_name_span,
                            .use_span = variant_pattern.span,
                            .fn_name_span = env.fn_name_span,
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
                            .variant_name_span = variant_pattern.variant_name_span,
                            .pattern_span = variant_pattern.span,
                            .expected = @intCast(variant.payload_types.len),
                            .actual = @intCast(variant_pattern.bindings.len),
                            .fn_name_span = env.fn_name_span,
                        },
                    });
                }

                const shared_len = @min(variant.payload_types.len, variant_pattern.bindings.len);
                for (variant_pattern.bindings[0..shared_len], variant.payload_types[0..shared_len]) |binding, payload_template| {
                    const binding_type = try self.instantiateType(.enum_, scrutinee_decl_index, scrutinee_type_args, payload_template);
                    switch (binding) {
                        .ident => |ident| try env.bind(ident.name, binding_type),
                        .wildcard => {},
                    }
                }
                return variant_index;
            },
        }
    }

    fn checkMain(self: *Checker) Allocator.Error!void {
        var main_sig: ?FnSig = null;
        for (self.module.decls, 0..) |decl, decl_index| {
            switch (decl) {
                .fn_ => {
                    const sig = self.fn_sigs[decl_index] orelse continue;
                    if (std.mem.eql(u8, sig.decl.name, "main")) {
                        main_sig = sig;
                        break;
                    }
                },
                .enum_ => {},
            }
        }

        if (main_sig == null) {
            try self.pushBodyError(0, .{ .main_missing = .{ .span = .{ .start = 0, .end = 0 } } });
            return;
        }

        const sig = main_sig.?;
        const reason: ?MainSignatureInvalidReason = if (sig.decl.type_params.len != 0)
            .has_type_params
        else if (sig.param_types.len != 0)
            .has_value_params
        else if (!equal(sig.return_type, self.i64_type))
            .wrong_return_type
        else
            null;
        if (reason) |invalid_reason| {
            const decl_index = self.findFnDeclIndex(sig.decl).?;
            try self.pushBodyError(decl_index, .{
                .main_signature_invalid = .{
                    .decl_span = sig.decl.span,
                    .fn_name_span = sig.decl.name_span,
                    .reason = invalid_reason,
                },
            });
        }
    }

    fn findFnDeclIndex(self: *const Checker, decl_ptr: *const ast.FnDecl) ?usize {
        for (self.module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .fn_ => |*fn_decl| if (fn_decl == decl_ptr) return i,
                .enum_ => {},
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

    fn declNameSpan(self: *const Checker, decl_index: u32) Span {
        return switch (self.module.decls[decl_index]) {
            .fn_ => |decl| decl.name_span,
            .enum_ => |decl| decl.name_span,
        };
    }

    fn lookupFn(self: *Checker, name: []const u8) ?FnSig {
        const lookup = self.namespace.get(name) orelse return null;
        if (lookup.kind != .fn_) return null;
        return self.fn_sigs[lookup.decl_index];
    }

    fn lookupVariantIndex(_: *const Checker, enum_info: EnumInfo, name: []const u8) ?usize {
        for (enum_info.variants, 0..) |variant, i| {
            if (std.mem.eql(u8, variant.name, name)) return i;
        }
        return null;
    }

    fn liftBuiltinType(self: *Checker, builtin_type: builtins.BuiltinTypeRef) Allocator.Error!*const Type {
        return switch (builtin_type) {
            .i64_ => self.i64_type,
            .bool_ => self.bool_type,
            .str_ => self.str_type,
            .allocator_ => self.allocator_type,
            .unit_ => self.unit_type,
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
                    type_args[i] = try self.liftBuiltinType(arg);
                }
                break :blk try self.allocEnumType(lookup.decl_index, type_args);
            },
        };
    }

    fn liftBuiltinParams(self: *Checker, params: []const builtins.BuiltinTypeRef) Allocator.Error![]const *const Type {
        var lifted = try self.alloc.alloc(*const Type, params.len);
        for (params, 0..) |param, i| lifted[i] = try self.liftBuiltinType(param);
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
            .i64_, .bool_, .str_, .allocator_, .unit_, .err_ => equal(template, actual),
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
            .i64_, .bool_, .str_, .allocator_, .unit_, .err_ => true,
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

    fn instantiateFromSlots(
        self: *Checker,
        owner: TypeParamOwner,
        decl_index: u32,
        slots: []?*const Type,
        template: *const Type,
    ) Allocator.Error!*const Type {
        return self.instantiateType(owner, decl_index, try self.materializeKnownSlots(slots), template);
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
};

pub fn equal(a: *const Type, b: *const Type) bool {
    if (isErr(a) or isErr(b)) return true;
    if (std.meta.activeTag(a.*) != std.meta.activeTag(b.*)) return false;

    return switch (a.*) {
        .i64_, .bool_, .str_, .allocator_, .unit_, .err_ => true,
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
    };
}

pub fn instantiate(
    alloc: Allocator,
    owner: TypeParamOwner,
    decl_index: u32,
    type_args: []const *const Type,
    template: *const Type,
) Allocator.Error!*const Type {
    return switch (template.*) {
        .i64_, .bool_, .str_, .allocator_, .unit_, .err_ => template,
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
    };
}

pub fn formatType(t: *const Type, module: *const ast.Module, w: *std.Io.Writer) !void {
    switch (t.*) {
        .i64_ => try w.writeAll("i64"),
        .bool_ => try w.writeAll("bool"),
        .str_ => try w.writeAll("str"),
        .allocator_ => try w.writeAll("allocator"),
        .unit_ => try w.writeAll("unit"),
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
            }
        },
    }
}

pub fn check(gpa: Allocator, module: *const ast.Module) Allocator.Error!StaticCheckResult {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();

    const alloc = arena.allocator();
    var checker = try Checker.init(alloc, module);
    const type_errors = try checker.analyze();

    var effect_errors: []const effect_check.EffectError = &.{};
    if (type_errors.len == 0) {
        var effect_result = try effect_check.check(gpa, module);
        defer effect_result.deinit();
        effect_errors = try alloc.dupe(effect_check.EffectError, effect_result.errors);
    }

    return .{
        .type_errors = type_errors,
        .effect_errors = effect_errors,
        .arena = arena,
        .gpa = gpa,
        .expr_types = checker.expr_types,
        .fn_call_instantiations = checker.fn_call_instantiations,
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

fn exprSpan(expr: *const ast.Expr) Span {
    return switch (expr.*) {
        .int_lit => |node| node.span,
        .bool_lit => |node| node.span,
        .str_lit => |node| node.span,
        .ident => |node| node.span,
        .result_ref => |node| node.span,
        .binary => |node| node.span,
        .unary => |node| node.span,
        .call => |node| node.span,
        .variant_ctor => |node| node.span,
        .match_ => |node| node.span,
    };
}

fn exprNeedsExpectedHint(expr: *const ast.Expr) bool {
    return switch (expr.*) {
        .call, .variant_ctor, .match_ => true,
        else => false,
    };
}
