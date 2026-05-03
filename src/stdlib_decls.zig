const std = @import("std");
const ast = @import("ast.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;

const synthetic_span: Span = .{ .start = 0, .end = 0 };

pub const result_name = "Result";
pub const fs_error_name = "FsError";
pub const option_name = "Option";
pub const num_error_name = "NumError";

pub const option_unwrap_or_name = "option_unwrap_or";
pub const option_is_some_name = "option_is_some";
pub const option_is_none_name = "option_is_none";
pub const result_unwrap_or_name = "result_unwrap_or";
pub const result_is_ok_name = "result_is_ok";
pub const result_is_err_name = "result_is_err";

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

    const decls = try arena.alloc(ast.Decl, 10);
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
    return decls;
}

fn ident(name: []const u8) ast.Ident {
    return .{ .name = name, .span = synthetic_span };
}

fn typeList(arena: Allocator, names: []const []const u8) Allocator.Error![]const ast.TypeExpr {
    const items = try arena.alloc(ast.TypeExpr, names.len);
    for (names, 0..) |name, i| {
        items[i] = .{
            .name = name,
            .name_span = synthetic_span,
            .args = &.{},
            .span = synthetic_span,
        };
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
    return .{
        .name = name,
        .name_span = synthetic_span,
        .type_params = type_params,
        .params = params,
        .effects = &.{},
        .return_type = return_type,
        .contracts = &.{},
        .body = body,
        .span = synthetic_span,
        .synthetic = true,
    };
}

fn simpleType(name: []const u8) ast.TypeExpr {
    return .{
        .name = name,
        .name_span = synthetic_span,
        .args = &.{},
        .span = synthetic_span,
    };
}

fn appliedType(arena: Allocator, name: []const u8, arg_names: []const []const u8) Allocator.Error!ast.TypeExpr {
    return .{
        .name = name,
        .name_span = synthetic_span,
        .args = try typeList(arena, arg_names),
        .span = synthetic_span,
    };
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

fn allocExpr(arena: Allocator, expr: ast.Expr) Allocator.Error!*const ast.Expr {
    const ptr = try arena.create(ast.Expr);
    ptr.* = expr;
    return ptr;
}
