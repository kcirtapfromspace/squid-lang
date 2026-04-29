const std = @import("std");
const effect_check = @import("effect_check.zig");

pub const Builtin = struct {
    name: []const u8,
    effects: effect_check.EffectSet,
};

pub const all = [_]Builtin{
    .{ .name = "get", .effects = effect_check.EffectSet.initOne(.net) },
    .{ .name = "print", .effects = effect_check.EffectSet.initOne(.io) },
    .{ .name = "read_file", .effects = effect_check.EffectSet.initMany(&.{ .fs, .alloc }) },
    .{ .name = "now", .effects = effect_check.EffectSet.initOne(.time) },
};

pub fn lookup(name: []const u8) ?Builtin {
    for (all) |builtin| {
        if (std.mem.eql(u8, builtin.name, name)) return builtin;
    }
    return null;
}
