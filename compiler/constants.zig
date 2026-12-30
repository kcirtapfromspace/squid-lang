//! Which constant needs which, also through functions and through the `show` of what they print.
const std = @import("std");
const sema = @import("sema.zig");
const tir = @import("tir.zig");
const types = @import("types.zig");
const check = @import("check.zig");
const Sema = sema.Sema;
const Type = types.Type;

/// The constants that must be ready before `id`: those it reads, and those read by what it calls.
pub fn needs(s: *Sema, id: u32) []const u32 {
    if (s.consts.items[id].needs) |n| return n;
    var w: Walk = .{ .s = s };
    if (s.consts.items[id].body) |b| tir.walk(b.body, &w);
    s.consts.items[id].needs = w.found.keys();
    return w.found.keys();
}

/// Reports constants that need themselves. Every body is checked by now, without a mistake.
pub fn cycles(s: *Sema) void {
    next: for (0..s.consts.items.len) |i| {
        const id: u32 = @intCast(i);
        var seen: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
        seen.put(s.arena, id, {}) catch @panic("out of memory");
        var k: usize = 0;
        while (k < seen.count()) : (k += 1) for (needs(s, seen.keys()[k])) |n| {
            if (n == id) {
                s.diags.err("CST_CYCLE", s.consts.items[id].decl.name.span, "the constant `{s}` needs itself, through what it calls", .{s.consts.items[id].name});
                continue :next;
            }
            seen.put(s.arena, n, {}) catch @panic("out of memory");
        };
    }
}

const Walk = struct {
    s: *Sema,
    found: std.AutoArrayHashMapUnmanaged(u32, void) = .empty,
    fns: std.AutoHashMapUnmanaged(u32, void) = .empty,
    shown: std.AutoHashMapUnmanaged(Type, void) = .empty,

    pub fn visit(w: *Walk, n: *const tir.Node) bool {
        switch (n.kind) {
            .const_ => |id| w.found.put(w.s.arena, id, {}) catch @panic("out of memory"),
            .call => |c| w.function(c.inst),
            .fn_ref => |id| w.function(id),
            .interp => |ps| for (ps) |p| if (p == .node) w.show(p.node.ty),
            else => {},
        }
        return true;
    }

    fn function(w: *Walk, id: u32) void {
        if ((w.fns.getOrPut(w.s.arena, id) catch @panic("out of memory")).found_existing) return;
        check.ensure(w.s, id);
        const in = w.s.insts.items[id];
        for (w.s.fns.items[in.fn_].type_params, in.args) |p, t| if (p.bounds & sema.bound_show != 0) w.show(t);
        if (in.body) |b| {
            // A contract runs with the call, so what it reads must be there too.
            for (b.requires) |c| tir.walk(c, w);
            for (b.ensures) |c| tir.walk(c, w);
            tir.walk(b.body, w);
        }
    }

    fn show(w: *Walk, t: Type) void {
        if ((w.shown.getOrPut(w.s.arena, t) catch @panic("out of memory")).found_existing) return;
        switch (w.s.types.kind(t)) {
            .vec => |e| w.show(e),
            .map => |m| {
                w.show(m.key);
                w.show(m.value);
            },
            .adt => |a| {
                const d = w.s.adts.items[a.id];
                if (d.methods.get("show")) |m| return w.function(w.s.inst(m, a.args));
                for (d.fields) |f| w.show(w.s.types.subst(f.ty, a.args));
                for (d.variants) |v| for (v.payload) |p| w.show(w.s.types.subst(p, a.args));
            },
            else => {},
        }
    }
};
