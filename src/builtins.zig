const std = @import("std");
const effect_check = @import("effect_check.zig");

pub const BuiltinTypeRef = union(enum) {
    i64_,
    bool_,
    str_,
    allocator_,
    unit_,
    stdlib_enum: StdlibEnumRef,
};

pub const StdlibEnumRef = struct {
    name: []const u8,
    args: []const BuiltinTypeRef,
};

pub const Builtin = struct {
    name: []const u8,
    params: []const BuiltinTypeRef,
    return_type: BuiltinTypeRef,
    effects: effect_check.EffectSet,
};

pub const all = [_]Builtin{
    .{ .name = "c_allocator", .params = &.{}, .return_type = .allocator_, .effects = .empty },
    .{ .name = "get", .params = &.{.str_}, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.net) },
    .{ .name = "int_to_str", .params = &.{ .allocator_, .i64_ }, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "print", .params = &.{.str_}, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.io) },
    .{
        .name = "read_file",
        .params = &.{ .allocator_, .str_ },
        .return_type = .{ .stdlib_enum = .{
            .name = "Result",
            .args = &.{
                .str_,
                .{ .stdlib_enum = .{ .name = "FsError", .args = &.{} } },
            },
        } },
        .effects = effect_check.EffectSet.initMany(&.{ .fs, .alloc }),
    },
    .{ .name = "now", .params = &.{}, .return_type = .i64_, .effects = effect_check.EffectSet.initOne(.time) },
    .{ .name = "str_at", .params = &.{ .str_, .i64_ }, .return_type = .i64_, .effects = .empty },
    .{ .name = "str_concat", .params = &.{ .allocator_, .str_, .str_ }, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "str_free", .params = &.{ .allocator_, .str_ }, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.alloc) },
    .{ .name = "str_len", .params = &.{.str_}, .return_type = .i64_, .effects = .empty },
    .{ .name = "str_slice", .params = &.{ .allocator_, .str_, .i64_, .i64_ }, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.alloc) },
};

pub fn lookup(name: []const u8) ?Builtin {
    for (all) |builtin| {
        if (std.mem.eql(u8, builtin.name, name)) return builtin;
    }
    return null;
}
