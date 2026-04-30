const std = @import("std");
const effect_check = @import("effect_check.zig");

pub const BuiltinTypeRef = enum {
    i64_,
    bool_,
    str_,
    unit_,
};

pub const Builtin = struct {
    name: []const u8,
    params: []const BuiltinTypeRef,
    return_type: BuiltinTypeRef,
    effects: effect_check.EffectSet,
};

pub const all = [_]Builtin{
    .{ .name = "get", .params = &.{.str_}, .return_type = .str_, .effects = effect_check.EffectSet.initOne(.net) },
    .{ .name = "print", .params = &.{.str_}, .return_type = .unit_, .effects = effect_check.EffectSet.initOne(.io) },
    .{ .name = "read_file", .params = &.{.str_}, .return_type = .str_, .effects = effect_check.EffectSet.initMany(&.{ .fs, .alloc }) },
    .{ .name = "now", .params = &.{}, .return_type = .i64_, .effects = effect_check.EffectSet.initOne(.time) },
};

pub fn lookup(name: []const u8) ?Builtin {
    for (all) |builtin| {
        if (std.mem.eql(u8, builtin.name, name)) return builtin;
    }
    return null;
}
