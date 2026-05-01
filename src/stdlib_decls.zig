const std = @import("std");
const ast = @import("ast.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;

const synthetic_span: Span = .{ .start = 0, .end = 0 };

pub const result_name = "Result";
pub const fs_error_name = "FsError";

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

    const decls = try arena.alloc(ast.Decl, 2);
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
