const std = @import("std");
const ast = @import("ast.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;

const synthetic_span: Span = .{ .start = 0, .end = 0 };

pub const result_name = "Result";
pub const fs_error_name = "FsError";
pub const option_name = "Option";
pub const num_error_name = "NumError";
pub const hash_trait_name = "Hash";
pub const eq_trait_name = "Eq";

pub const option_unwrap_or_name = "option_unwrap_or";
pub const option_is_some_name = "option_is_some";
pub const option_is_none_name = "option_is_none";
pub const result_unwrap_or_name = "result_unwrap_or";
pub const result_is_ok_name = "result_is_ok";
pub const result_is_err_name = "result_is_err";
pub const hash_method_name = "hash";
pub const eq_method_name = "eq";

pub const fs_error_variants = [_][]const u8{
    "not_found",
    "permission_denied",
    "is_directory",
    "not_directory",
    "name_too_long",
    "out_of_memory",
    "io",
    "too_many_open_files",
    "too_many_open_files_system",
    "symlink_loop",
    "no_space",
    "busy",
    "file_too_large",
    "no_device",
    "already_exists",
    "other",
};

pub const num_error_variants = [_][]const u8{
    "invalid_format",
    "overflow",
    "underflow",
};

pub fn synthesizeStdlibDecls(arena: Allocator) Allocator.Error![]const ast.Decl {
    const result_type_params = try arena.alloc(ast.Ident, 2);
    result_type_params[0] = ident("T");
    result_type_params[1] = ident("E");

    const result_variants = try arena.alloc(ast.EnumVariant, 2);
    result_variants[0] = .{
        .name = "ok",
        .name_span = synthetic_span,
        .payload_types = try typeList(arena, &.{"T"}),
        .span = synthetic_span,
    };
    result_variants[1] = .{
        .name = "err",
        .name_span = synthetic_span,
        .payload_types = try typeList(arena, &.{"E"}),
        .span = synthetic_span,
    };

    const fs_variants = try arena.alloc(ast.EnumVariant, fs_error_variants.len);
    for (fs_error_variants, 0..) |name, i| {
        fs_variants[i] = .{
            .name = name,
            .name_span = synthetic_span,
            .payload_types = &.{},
            .span = synthetic_span,
        };
    }

    const option_type_params = try arena.alloc(ast.Ident, 1);
    option_type_params[0] = ident("T");

    const option_variants = try arena.alloc(ast.EnumVariant, 2);
    option_variants[0] = .{
        .name = "some",
        .name_span = synthetic_span,
        .payload_types = try typeList(arena, &.{"T"}),
        .span = synthetic_span,
    };
    option_variants[1] = .{
        .name = "none",
        .name_span = synthetic_span,
        .payload_types = &.{},
        .span = synthetic_span,
    };

    const num_variants = try arena.alloc(ast.EnumVariant, num_error_variants.len);
    for (num_error_variants, 0..) |name, i| {
        num_variants[i] = .{
            .name = name,
            .name_span = synthetic_span,
            .payload_types = &.{},
            .span = synthetic_span,
        };
    }

    const decls = try arena.alloc(ast.Decl, 23);
    decls[0] = .{ .enum_ = .{
        .name = result_name,
        .name_span = synthetic_span,
        .type_params = result_type_params,
        .variants = result_variants,
        .span = synthetic_span,
        .synthetic = true,
    } };
    decls[1] = .{ .enum_ = .{
        .name = fs_error_name,
        .name_span = synthetic_span,
        .type_params = &.{},
        .variants = fs_variants,
        .span = synthetic_span,
        .synthetic = true,
    } };
    decls[2] = .{ .enum_ = .{
        .name = option_name,
        .name_span = synthetic_span,
        .type_params = option_type_params,
        .variants = option_variants,
        .span = synthetic_span,
        .synthetic = true,
    } };
    decls[3] = .{ .fn_ = try optionUnwrapOr(arena) };
    decls[4] = .{ .fn_ = try optionIsSome(arena) };
    decls[5] = .{ .fn_ = try optionIsNone(arena) };
    decls[6] = .{ .fn_ = try resultUnwrapOr(arena) };
    decls[7] = .{ .fn_ = try resultIsOk(arena) };
    decls[8] = .{ .fn_ = try resultIsErr(arena) };
    decls[9] = .{ .enum_ = .{
        .name = num_error_name,
        .name_span = synthetic_span,
        .type_params = &.{},
        .variants = num_variants,
        .span = synthetic_span,
        .synthetic = true,
    } };
    decls[10] = .{ .fn_ = try optionMap(arena) };
    decls[11] = .{ .fn_ = try vecMap(arena) };
    decls[12] = .{ .fn_ = try vecFilter(arena) };
    decls[13] = .{ .fn_ = try vecFold(arena) };
    decls[14] = .{ .fn_ = try vecEach(arena) };
    decls[15] = .{ .trait_ = try hashTrait(arena) };
    decls[16] = .{ .trait_ = try eqTrait(arena) };
    decls[17] = .{ .impl = try hashI64Impl(arena) };
    decls[18] = .{ .impl = try eqI64Impl(arena) };
    decls[19] = .{ .impl = try hashStrImpl(arena) };
    decls[20] = .{ .impl = try eqStrImpl(arena) };
    decls[21] = .{ .impl = try hashU64Impl(arena) };
    decls[22] = .{ .impl = try eqU64Impl(arena) };
    return decls;
}

fn ident(name: []const u8) ast.Ident {
    return .{ .name = name, .span = synthetic_span };
}

fn typeList(arena: Allocator, names: []const []const u8) Allocator.Error![]const ast.TypeExpr {
    const items = try arena.alloc(ast.TypeExpr, names.len);
    for (names, 0..) |name, i| {
        items[i] = .{ .ident = .{
            .name = name,
            .name_span = synthetic_span,
            .args = &.{},
            .span = synthetic_span,
        } };
    }
    return items;
}

fn optionUnwrapOr(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{"T"});
    const params = try paramsList(arena, &.{
        .{ .name = "opt", .ty = try appliedType(arena, option_name, &.{"T"}) },
        .{ .name = "default", .ty = simpleType("T") },
    });
    return syntheticFn(
        option_unwrap_or_name,
        type_params,
        params,
        simpleType("T"),
        try returnMatch(arena, "opt", &.{
            .{ .enum_name = option_name, .variant_name = "some", .binding = "x", .body = try identExpr(arena, "x") },
            .{ .enum_name = option_name, .variant_name = "none", .binding = null, .body = try identExpr(arena, "default") },
        }),
    );
}

fn optionIsSome(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{"T"});
    const params = try paramsList(arena, &.{
        .{ .name = "opt", .ty = try appliedType(arena, option_name, &.{"T"}) },
    });
    return syntheticFn(
        option_is_some_name,
        type_params,
        params,
        simpleType("bool"),
        try returnMatch(arena, "opt", &.{
            .{ .enum_name = option_name, .variant_name = "some", .binding = "_", .body = try boolExpr(arena, true) },
            .{ .enum_name = option_name, .variant_name = "none", .binding = null, .body = try boolExpr(arena, false) },
        }),
    );
}

fn optionIsNone(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{"T"});
    const params = try paramsList(arena, &.{
        .{ .name = "opt", .ty = try appliedType(arena, option_name, &.{"T"}) },
    });
    return syntheticFn(
        option_is_none_name,
        type_params,
        params,
        simpleType("bool"),
        try returnMatch(arena, "opt", &.{
            .{ .enum_name = option_name, .variant_name = "some", .binding = "_", .body = try boolExpr(arena, false) },
            .{ .enum_name = option_name, .variant_name = "none", .binding = null, .body = try boolExpr(arena, true) },
        }),
    );
}

fn resultUnwrapOr(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{ "T", "E" });
    const params = try paramsList(arena, &.{
        .{ .name = "r", .ty = try appliedType(arena, result_name, &.{ "T", "E" }) },
        .{ .name = "default", .ty = simpleType("T") },
    });
    return syntheticFn(
        result_unwrap_or_name,
        type_params,
        params,
        simpleType("T"),
        try returnMatch(arena, "r", &.{
            .{ .enum_name = result_name, .variant_name = "ok", .binding = "x", .body = try identExpr(arena, "x") },
            .{ .enum_name = result_name, .variant_name = "err", .binding = "_", .body = try identExpr(arena, "default") },
        }),
    );
}

fn resultIsOk(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{ "T", "E" });
    const params = try paramsList(arena, &.{
        .{ .name = "r", .ty = try appliedType(arena, result_name, &.{ "T", "E" }) },
    });
    return syntheticFn(
        result_is_ok_name,
        type_params,
        params,
        simpleType("bool"),
        try returnMatch(arena, "r", &.{
            .{ .enum_name = result_name, .variant_name = "ok", .binding = "_", .body = try boolExpr(arena, true) },
            .{ .enum_name = result_name, .variant_name = "err", .binding = "_", .body = try boolExpr(arena, false) },
        }),
    );
}

fn resultIsErr(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{ "T", "E" });
    const params = try paramsList(arena, &.{
        .{ .name = "r", .ty = try appliedType(arena, result_name, &.{ "T", "E" }) },
    });
    return syntheticFn(
        result_is_err_name,
        type_params,
        params,
        simpleType("bool"),
        try returnMatch(arena, "r", &.{
            .{ .enum_name = result_name, .variant_name = "ok", .binding = "_", .body = try boolExpr(arena, false) },
            .{ .enum_name = result_name, .variant_name = "err", .binding = "_", .body = try boolExpr(arena, true) },
        }),
    );
}

fn optionMap(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{ "T", "U" });
    const params = try paramsList(arena, &.{
        .{ .name = "opt", .ty = try appliedType(arena, option_name, &.{"T"}) },
        .{ .name = "f", .ty = try effectPolymorphicFnType(arena, &.{"T"}, "U", &.{}) },
    });
    return syntheticFn(
        "option_map",
        type_params,
        params,
        try appliedType(arena, option_name, &.{"U"}),
        try returnMatch(arena, "opt", &.{
            .{ .enum_name = option_name, .variant_name = "some", .binding = "x", .body = try variantExpr(arena, option_name, "some", &.{try callExpr(arena, "f", &.{try identExpr(arena, "x")})}) },
            .{ .enum_name = option_name, .variant_name = "none", .binding = null, .body = try variantExpr(arena, option_name, "none", &.{}) },
        }),
    );
}

fn vecMap(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{ "T", "U" });
    const params = try paramsList(arena, &.{
        .{ .name = "a", .ty = simpleType("allocator") },
        .{ .name = "v", .ty = try appliedType(arena, "Vec", &.{"T"}) },
        .{ .name = "f", .ty = try effectPolymorphicFnType(arena, &.{"T"}, "U", &.{}) },
    });
    return syntheticFnWithEffects(
        "vec_map",
        type_params,
        params,
        try appliedType(arena, "Vec", &.{"U"}),
        try vecMapBody(arena, "out", try appliedType(arena, "Vec", &.{"U"}), .{ .block = .{
            .stmts = try stmtList(arena, &.{.{ .expr = .{
                .expr = try callExpr(arena, "vec_push", &.{
                    try identExpr(arena, "out"),
                    try callExpr(arena, "f", &.{try identExpr(arena, "x")}),
                }),
                .span = synthetic_span,
            } }}),
            .value = try intExpr(arena, 0),
            .span = synthetic_span,
        } }),
        &.{"alloc"},
    );
}

fn vecFilter(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{"T"});
    const params = try paramsList(arena, &.{
        .{ .name = "a", .ty = simpleType("allocator") },
        .{ .name = "v", .ty = try appliedType(arena, "Vec", &.{"T"}) },
        .{ .name = "pred", .ty = try effectPolymorphicFnType(arena, &.{"T"}, "bool", &.{}) },
    });
    return syntheticFnWithEffects(
        "vec_filter",
        type_params,
        params,
        try appliedType(arena, "Vec", &.{"T"}),
        try vecFilterBody(arena),
        &.{"alloc"},
    );
}

fn vecFold(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{ "T", "A" });
    const params = try paramsList(arena, &.{
        .{ .name = "v", .ty = try appliedType(arena, "Vec", &.{"T"}) },
        .{ .name = "init", .ty = simpleType("A") },
        .{ .name = "f", .ty = try effectPolymorphicFnType(arena, &.{ "A", "T" }, "A", &.{}) },
    });
    return syntheticFn(
        "vec_fold",
        type_params,
        params,
        simpleType("A"),
        try vecFoldBody(arena),
    );
}

fn vecEach(arena: Allocator) Allocator.Error!ast.FnDecl {
    const type_params = try typeParams(arena, &.{"T"});
    const params = try paramsList(arena, &.{
        .{ .name = "v", .ty = try appliedType(arena, "Vec", &.{"T"}) },
        .{ .name = "f", .ty = try effectPolymorphicFnType(arena, &.{"T"}, "unit", &.{}) },
    });
    return syntheticFn(
        "vec_each",
        type_params,
        params,
        simpleType("unit"),
        try vecEachBody(arena),
    );
}

fn hashTrait(arena: Allocator) Allocator.Error!ast.TraitDecl {
    const methods = try arena.alloc(ast.TraitMethodSig, 1);
    methods[0] = traitMethodSig(
        hash_method_name,
        &.{},
        try paramsList(arena, &.{.{ .name = "self", .ty = simpleType("Self") }}),
        simpleType("i64"),
        &.{},
    );
    return .{
        .name = hash_trait_name,
        .name_span = synthetic_span,
        .methods = methods,
        .span = synthetic_span,
        .synthetic = true,
    };
}

fn eqTrait(arena: Allocator) Allocator.Error!ast.TraitDecl {
    const methods = try arena.alloc(ast.TraitMethodSig, 1);
    methods[0] = traitMethodSig(
        eq_method_name,
        &.{},
        try paramsList(arena, &.{
            .{ .name = "self", .ty = simpleType("Self") },
            .{ .name = "other", .ty = simpleType("Self") },
        }),
        simpleType("bool"),
        &.{},
    );
    return .{
        .name = eq_trait_name,
        .name_span = synthetic_span,
        .methods = methods,
        .span = synthetic_span,
        .synthetic = true,
    };
}

fn hashI64Impl(arena: Allocator) Allocator.Error!ast.ImplDecl {
    const methods = try arena.alloc(ast.FnDecl, 1);
    methods[0] = syntheticFn(
        hash_method_name,
        &.{},
        try paramsList(arena, &.{.{ .name = "self", .ty = simpleType("Self") }}),
        simpleType("i64"),
        try returnExprBlock(arena, try identExpr(arena, "self")),
    );
    return syntheticImpl(hash_trait_name, simpleType("i64"), methods);
}

fn eqI64Impl(arena: Allocator) Allocator.Error!ast.ImplDecl {
    const methods = try arena.alloc(ast.FnDecl, 1);
    methods[0] = syntheticFn(
        eq_method_name,
        &.{},
        try paramsList(arena, &.{
            .{ .name = "self", .ty = simpleType("Self") },
            .{ .name = "other", .ty = simpleType("Self") },
        }),
        simpleType("bool"),
        try returnExprBlock(arena, try binaryExpr(arena, .eq, try identExpr(arena, "self"), try identExpr(arena, "other"))),
    );
    return syntheticImpl(eq_trait_name, simpleType("i64"), methods);
}

fn hashU64Impl(arena: Allocator) Allocator.Error!ast.ImplDecl {
    const methods = try arena.alloc(ast.FnDecl, 1);
    methods[0] = syntheticFn(
        hash_method_name,
        &.{},
        try paramsList(arena, &.{.{ .name = "self", .ty = simpleType("Self") }}),
        simpleType("i64"),
        try returnExprBlock(arena, try callExpr(arena, "u64_to_i64", &.{try identExpr(arena, "self")})),
    );
    return syntheticImpl(hash_trait_name, simpleType("u64"), methods);
}

fn eqU64Impl(arena: Allocator) Allocator.Error!ast.ImplDecl {
    const methods = try arena.alloc(ast.FnDecl, 1);
    methods[0] = syntheticFn(
        eq_method_name,
        &.{},
        try paramsList(arena, &.{
            .{ .name = "self", .ty = simpleType("Self") },
            .{ .name = "other", .ty = simpleType("Self") },
        }),
        simpleType("bool"),
        try returnExprBlock(arena, try binaryExpr(arena, .eq, try identExpr(arena, "self"), try identExpr(arena, "other"))),
    );
    return syntheticImpl(eq_trait_name, simpleType("u64"), methods);
}

fn hashStrImpl(arena: Allocator) Allocator.Error!ast.ImplDecl {
    const methods = try arena.alloc(ast.FnDecl, 1);
    methods[0] = syntheticFn(
        hash_method_name,
        &.{},
        try paramsList(arena, &.{.{ .name = "self", .ty = simpleType("Self") }}),
        simpleType("i64"),
        try returnExprBlock(arena, try intExpr(arena, 0)),
    );
    return syntheticImpl(hash_trait_name, simpleType("str"), methods);
}

fn eqStrImpl(arena: Allocator) Allocator.Error!ast.ImplDecl {
    const methods = try arena.alloc(ast.FnDecl, 1);
    methods[0] = syntheticFn(
        eq_method_name,
        &.{},
        try paramsList(arena, &.{
            .{ .name = "self", .ty = simpleType("Self") },
            .{ .name = "other", .ty = simpleType("Self") },
        }),
        simpleType("bool"),
        try returnExprBlock(arena, try binaryExpr(arena, .eq, try identExpr(arena, "self"), try identExpr(arena, "other"))),
    );
    return syntheticImpl(eq_trait_name, simpleType("str"), methods);
}

const ParamSpec = struct {
    name: []const u8,
    ty: ast.TypeExpr,
};

const MatchArmSpec = struct {
    enum_name: []const u8,
    variant_name: []const u8,
    binding: ?[]const u8,
    body: *const ast.Expr,
};

const MatchArmBodySpec = struct {
    enum_name: []const u8,
    variant_name: []const u8,
    binding: ?[]const u8,
    body: ast.ArmBody,
};

fn typeParams(arena: Allocator, names: []const []const u8) Allocator.Error![]const ast.Ident {
    const items = try arena.alloc(ast.Ident, names.len);
    for (names, 0..) |name, i| items[i] = ident(name);
    return items;
}

fn paramsList(arena: Allocator, specs: []const ParamSpec) Allocator.Error![]const ast.Param {
    const items = try arena.alloc(ast.Param, specs.len);
    for (specs, 0..) |spec, i| {
        items[i] = .{
            .name = spec.name,
            .name_span = synthetic_span,
            .type_ann = spec.ty,
        };
    }
    return items;
}

fn syntheticFn(
    name: []const u8,
    type_params: []const ast.Ident,
    params: []const ast.Param,
    return_type: ast.TypeExpr,
    body: ast.Block,
) ast.FnDecl {
    return syntheticFnWithEffects(name, type_params, params, return_type, body, &.{});
}

fn syntheticFnWithEffects(
    name: []const u8,
    type_params: []const ast.Ident,
    params: []const ast.Param,
    return_type: ast.TypeExpr,
    body: ast.Block,
    effect_names: []const []const u8,
) ast.FnDecl {
    return .{
        .name = name,
        .name_span = synthetic_span,
        .type_params = type_params,
        .params = params,
        .effects = effectsListStatic(effect_names),
        .return_type = return_type,
        .contracts = &.{},
        .body = body,
        .span = synthetic_span,
        .synthetic = true,
    };
}

fn traitMethodSig(
    name: []const u8,
    type_params: []const ast.Ident,
    params: []const ast.Param,
    return_type: ast.TypeExpr,
    effect_names: []const []const u8,
) ast.TraitMethodSig {
    return .{
        .name = name,
        .name_span = synthetic_span,
        .type_params = type_params,
        .params = params,
        .effects = effectsListStatic(effect_names),
        .return_type = return_type,
        .span = synthetic_span,
    };
}

fn syntheticImpl(
    trait_name: []const u8,
    type_expr: ast.TypeExpr,
    methods: []const ast.FnDecl,
) ast.ImplDecl {
    return .{
        .trait_name = trait_name,
        .trait_name_span = synthetic_span,
        .type_expr = type_expr,
        .methods = methods,
        .span = synthetic_span,
        .synthetic = true,
    };
}

fn simpleType(name: []const u8) ast.TypeExpr {
    return .{ .ident = .{
        .name = name,
        .name_span = synthetic_span,
        .args = &.{},
        .span = synthetic_span,
    } };
}

fn appliedType(arena: Allocator, name: []const u8, arg_names: []const []const u8) Allocator.Error!ast.TypeExpr {
    return .{ .ident = .{
        .name = name,
        .name_span = synthetic_span,
        .args = try typeList(arena, arg_names),
        .span = synthetic_span,
    } };
}

fn fnType(arena: Allocator, param_names: []const []const u8, return_name: []const u8, effect_names: []const []const u8) Allocator.Error!ast.TypeExpr {
    return fnTypeWithEffectPolymorphism(arena, param_names, return_name, effect_names, false);
}

fn effectPolymorphicFnType(arena: Allocator, param_names: []const []const u8, return_name: []const u8, effect_names: []const []const u8) Allocator.Error!ast.TypeExpr {
    return fnTypeWithEffectPolymorphism(arena, param_names, return_name, effect_names, true);
}

fn fnTypeWithEffectPolymorphism(
    arena: Allocator,
    param_names: []const []const u8,
    return_name: []const u8,
    effect_names: []const []const u8,
    effect_polymorphic: bool,
) Allocator.Error!ast.TypeExpr {
    const ret = try arena.create(ast.TypeExpr);
    ret.* = simpleType(return_name);
    return .{ .fn_ = .{
        .params = try typeList(arena, param_names),
        .return_type = ret,
        .effects = try effectsList(arena, effect_names),
        .effect_polymorphic = effect_polymorphic,
        .span = synthetic_span,
    } };
}

fn effectsList(arena: Allocator, names: []const []const u8) Allocator.Error![]const ast.EffectRef {
    if (names.len == 0) return &.{};
    const refs = try arena.alloc(ast.EffectRef, names.len);
    for (names, 0..) |name, i| refs[i] = .{ .name = name, .span = synthetic_span };
    return refs;
}

fn effectsListStatic(names: []const []const u8) []const ast.EffectRef {
    if (names.len == 0) return &.{};
    // Synthetic declarations are arena-owned everywhere else; this helper is
    // only used by a non-erroring constructor, so allocate from the page
    // allocator for this process-lifetime static declaration data.
    const refs = std.heap.page_allocator.alloc(ast.EffectRef, names.len) catch unreachable;
    for (names, 0..) |name, i| refs[i] = .{ .name = name, .span = synthetic_span };
    return refs;
}

fn vecMapBody(arena: Allocator, out_name: []const u8, out_type: ast.TypeExpr, some_body: ast.ArmBody) Allocator.Error!ast.Block {
    const stmts = try arena.alloc(ast.Stmt, 4);
    stmts[0] = .{ .let_ = .{
        .name = out_name,
        .name_span = synthetic_span,
        .type_ann = out_type,
        .value = try callExpr(arena, "vec_new", &.{try identExpr(arena, "a")}),
        .span = synthetic_span,
    } };
    stmts[1] = .{ .let_ = .{
        .name = "i",
        .name_span = synthetic_span,
        .type_ann = null,
        .value = try intExpr(arena, 0),
        .span = synthetic_span,
    } };
    stmts[2] = .{ .while_ = .{
        .cond = try binaryExpr(arena, .lt, try identExpr(arena, "i"), try callExpr(arena, "vec_len", &.{try identExpr(arena, "v")})),
        .body = try vecLoopBody(arena, some_body),
        .span = synthetic_span,
    } };
    stmts[3] = .{ .return_ = .{
        .value = try identExpr(arena, out_name),
        .span = synthetic_span,
    } };
    return .{ .stmts = stmts, .span = synthetic_span };
}

fn vecFilterBody(arena: Allocator) Allocator.Error!ast.Block {
    const push_stmt = try callExpr(arena, "vec_push", &.{ try identExpr(arena, "out"), try identExpr(arena, "x") });
    const block = ast.ArmBody{ .block = .{
        .stmts = try stmtList(arena, &.{.{ .if_ = .{
            .cond = try callExpr(arena, "pred", &.{try identExpr(arena, "x")}),
            .then_block = .{ .stmts = try stmtList(arena, &.{.{ .expr = .{ .expr = push_stmt, .span = synthetic_span } }}), .span = synthetic_span },
            .else_branch = null,
            .span = synthetic_span,
        } }}),
        .value = try intExpr(arena, 0),
        .span = synthetic_span,
    } };
    return vecMapBody(arena, "out", try appliedType(arena, "Vec", &.{"T"}), block);
}

fn vecFoldBody(arena: Allocator) Allocator.Error!ast.Block {
    const stmts = try arena.alloc(ast.Stmt, 4);
    stmts[0] = .{ .let_ = .{
        .name = "acc",
        .name_span = synthetic_span,
        .type_ann = null,
        .value = try identExpr(arena, "init"),
        .span = synthetic_span,
    } };
    stmts[1] = .{ .let_ = .{
        .name = "i",
        .name_span = synthetic_span,
        .type_ann = null,
        .value = try intExpr(arena, 0),
        .span = synthetic_span,
    } };
    const some_block = ast.ArmBody{ .block = .{
        .stmts = try stmtList(arena, &.{.{ .assign = .{
            .target = "acc",
            .target_span = synthetic_span,
            .value = try callExpr(arena, "f", &.{ try identExpr(arena, "acc"), try identExpr(arena, "x") }),
            .span = synthetic_span,
        } }}),
        .value = try intExpr(arena, 0),
        .span = synthetic_span,
    } };
    stmts[2] = .{ .while_ = .{
        .cond = try binaryExpr(arena, .lt, try identExpr(arena, "i"), try callExpr(arena, "vec_len", &.{try identExpr(arena, "v")})),
        .body = try vecLoopBody(arena, some_block),
        .span = synthetic_span,
    } };
    stmts[3] = .{ .return_ = .{
        .value = try identExpr(arena, "acc"),
        .span = synthetic_span,
    } };
    return .{ .stmts = stmts, .span = synthetic_span };
}

fn vecEachBody(arena: Allocator) Allocator.Error!ast.Block {
    const stmts = try arena.alloc(ast.Stmt, 2);
    stmts[0] = .{ .let_ = .{
        .name = "i",
        .name_span = synthetic_span,
        .type_ann = null,
        .value = try intExpr(arena, 0),
        .span = synthetic_span,
    } };
    const some_block = ast.ArmBody{ .block = .{
        .stmts = try stmtList(arena, &.{.{ .expr = .{
            .expr = try callExpr(arena, "f", &.{try identExpr(arena, "x")}),
            .span = synthetic_span,
        } }}),
        .value = try intExpr(arena, 0),
        .span = synthetic_span,
    } };
    stmts[1] = .{ .while_ = .{
        .cond = try binaryExpr(arena, .lt, try identExpr(arena, "i"), try callExpr(arena, "vec_len", &.{try identExpr(arena, "v")})),
        .body = try vecLoopBody(arena, some_block),
        .span = synthetic_span,
    } };
    return .{ .stmts = stmts, .span = synthetic_span };
}

fn vecLoopBody(arena: Allocator, some_body: ast.ArmBody) Allocator.Error!ast.Block {
    const stmts = try arena.alloc(ast.Stmt, 3);
    stmts[0] = .{ .let_ = .{
        .name = "maybe",
        .name_span = synthetic_span,
        .type_ann = null,
        .value = try callExpr(arena, "vec_get", &.{ try identExpr(arena, "v"), try identExpr(arena, "i") }),
        .span = synthetic_span,
    } };
    stmts[1] = .{ .expr = .{
        .expr = try matchExprBodies(arena, try identExpr(arena, "maybe"), &.{
            .{ .enum_name = option_name, .variant_name = "some", .binding = "x", .body = some_body },
            .{ .enum_name = option_name, .variant_name = "none", .binding = null, .body = .{ .expr = try intExpr(arena, 0) } },
        }),
        .span = synthetic_span,
    } };
    stmts[2] = .{ .assign = .{
        .target = "i",
        .target_span = synthetic_span,
        .value = try binaryExpr(arena, .add, try identExpr(arena, "i"), try intExpr(arena, 1)),
        .span = synthetic_span,
    } };
    return .{ .stmts = stmts, .span = synthetic_span };
}

fn returnMatch(arena: Allocator, scrutinee_name: []const u8, specs: []const MatchArmSpec) Allocator.Error!ast.Block {
    const arms = try arena.alloc(ast.MatchArm, specs.len);
    for (specs, 0..) |spec, i| {
        arms[i] = .{
            .pattern = try variantPattern(arena, spec.enum_name, spec.variant_name, spec.binding),
            .body = .{ .expr = spec.body },
            .span = synthetic_span,
        };
    }

    const match_expr = try allocExpr(arena, .{
        .match_ = .{
            .scrutinee = try identExpr(arena, scrutinee_name),
            .arms = arms,
            .span = synthetic_span,
        },
    });

    const stmts = try arena.alloc(ast.Stmt, 1);
    stmts[0] = .{
        .return_ = .{
            .value = match_expr,
            .span = synthetic_span,
        },
    };
    return .{ .stmts = stmts, .span = synthetic_span };
}

fn returnExprBlock(arena: Allocator, expr: *const ast.Expr) Allocator.Error!ast.Block {
    const stmts = try arena.alloc(ast.Stmt, 1);
    stmts[0] = .{ .return_ = .{
        .value = expr,
        .span = synthetic_span,
    } };
    return .{ .stmts = stmts, .span = synthetic_span };
}

fn matchExprBodies(arena: Allocator, scrutinee: *const ast.Expr, specs: []const MatchArmBodySpec) Allocator.Error!*const ast.Expr {
    const arms = try arena.alloc(ast.MatchArm, specs.len);
    for (specs, 0..) |spec, i| {
        arms[i] = .{
            .pattern = try variantPattern(arena, spec.enum_name, spec.variant_name, spec.binding),
            .body = spec.body,
            .span = synthetic_span,
        };
    }

    return allocExpr(arena, .{
        .match_ = .{
            .scrutinee = scrutinee,
            .arms = arms,
            .span = synthetic_span,
        },
    });
}

fn variantPattern(
    arena: Allocator,
    enum_name: []const u8,
    variant_name: []const u8,
    maybe_binding: ?[]const u8,
) Allocator.Error!ast.Pattern {
    var bindings: []const ast.PatternBinding = &.{};
    if (maybe_binding) |binding| {
        const allocated = try arena.alloc(ast.PatternBinding, 1);
        allocated[0] = if (std.mem.eql(u8, binding, "_"))
            .{ .wildcard = synthetic_span }
        else
            .{ .ident = ident(binding) };
        bindings = allocated;
    }

    return .{
        .variant = .{
            .enum_name = enum_name,
            .enum_name_span = synthetic_span,
            .variant_name = variant_name,
            .variant_name_span = synthetic_span,
            .bindings = bindings,
            .span = synthetic_span,
        },
    };
}

fn identExpr(arena: Allocator, name: []const u8) Allocator.Error!*const ast.Expr {
    return allocExpr(arena, .{ .ident = ident(name) });
}

fn boolExpr(arena: Allocator, value: bool) Allocator.Error!*const ast.Expr {
    return allocExpr(arena, .{ .bool_lit = .{ .value = value, .span = synthetic_span } });
}

fn intExpr(arena: Allocator, value: i64) Allocator.Error!*const ast.Expr {
    return allocExpr(arena, .{ .int_lit = .{ .value = @intCast(value), .span = synthetic_span } });
}

fn callExpr(arena: Allocator, callee: []const u8, args: []const *const ast.Expr) Allocator.Error!*const ast.Expr {
    const copied_args = try arena.alloc(*const ast.Expr, args.len);
    for (args, 0..) |arg, i| copied_args[i] = arg;
    return allocExpr(arena, .{ .call = .{
        .callee = ident(callee),
        .args = copied_args,
        .span = synthetic_span,
    } });
}

fn variantExpr(arena: Allocator, enum_name: []const u8, variant_name: []const u8, args: []const *const ast.Expr) Allocator.Error!*const ast.Expr {
    const copied_args = try arena.alloc(*const ast.Expr, args.len);
    for (args, 0..) |arg, i| copied_args[i] = arg;
    return allocExpr(arena, .{ .variant_ctor = .{
        .enum_name = enum_name,
        .enum_name_span = synthetic_span,
        .variant_name = variant_name,
        .variant_name_span = synthetic_span,
        .args = copied_args,
        .span = synthetic_span,
    } });
}

fn binaryExpr(arena: Allocator, op: ast.BinaryOp, lhs: *const ast.Expr, rhs: *const ast.Expr) Allocator.Error!*const ast.Expr {
    return allocExpr(arena, .{ .binary = .{
        .op = op,
        .op_span = synthetic_span,
        .lhs = lhs,
        .rhs = rhs,
        .span = synthetic_span,
    } });
}

fn stmtList(arena: Allocator, stmts: []const ast.Stmt) Allocator.Error![]const ast.Stmt {
    const copied = try arena.alloc(ast.Stmt, stmts.len);
    for (stmts, 0..) |stmt, i| copied[i] = stmt;
    return copied;
}

fn allocExpr(arena: Allocator, expr: ast.Expr) Allocator.Error!*const ast.Expr {
    const ptr = try arena.create(ast.Expr);
    ptr.* = expr;
    return ptr;
}
