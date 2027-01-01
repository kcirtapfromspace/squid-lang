//! Which constant needs which, also through functions and through the `show` of what they print. And the values of those
//! that are plain whole numbers, which the length of an array needs before anything is checked.
const std = @import("std");
const ast = @import("ast.zig");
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
                s.bad_constants = true;
                s.diags.err("CST_CYCLE", s.consts.items[id].decl.name.span, "the constant `{s}` needs itself, through what it calls", .{s.consts.items[id].name});
                continue :next;
            }
            seen.put(s.arena, n, {}) catch @panic("out of memory");
        };
    }
}

pub const Whole = struct { value: i64, ty: Type };

/// The value of a constant that is made of whole numbers and other constants, exactly as the program would work it out.
/// Null is no mistake yet: perhaps the program stops there, or this here does not know how.
pub fn known(s: *Sema, id: u32) ?Whole {
    if (s.consts.items[id].known) |x| return x;
    // One that needs itself has no value.
    s.consts.items[id].known = @as(?Whole, null);
    // A chain of constants may be longer than the stack is deep, so what one needs comes before it.
    var open: std.ArrayList(u32) = .empty;
    open.append(s.arena, id) catch @panic("out of memory");
    while (open.items.len > 0) {
        const at = open.items[open.items.len - 1];
        const k = s.consts.items[at];
        if (waits(s, k.module, k.decl.kind.const_.value)) |next| {
            s.consts.items[next].known = @as(?Whole, null);
            open.append(s.arena, next) catch @panic("out of memory");
            continue;
        }
        s.consts.items[at].known = @as(?Whole, valueOf(s, at));
        _ = open.pop();
    }
    return s.consts.items[id].known.?;
}

/// The first constant in the expression that nobody has looked at yet.
fn waits(s: *Sema, m: u32, e: *const ast.Expr) ?u32 {
    switch (e.kind) {
        .neg => |x| return waits(s, m, x),
        .binary => |b| return waits(s, m, b.lhs) orelse waits(s, m, b.rhs),
        else => {
            const id = named(s, m, e) orelse return null;
            return if (s.consts.items[id].known == null) id else null;
        },
    }
}

fn valueOf(s: *Sema, id: u32) ?Whole {
    const k = s.consts.items[id];
    const d = k.decl.kind.const_;
    var want: Type = .hole;
    if (d.ty) |t| {
        if (t.kind != .named or t.kind.named.module != null) return null;
        want = types.primitives.get(t.kind.named.name.text) orelse return null;
        if (!want.isInt()) return null;
    }
    return whole(s, k.module, d.value, want);
}

/// The value of an expression that is made of whole numbers and such constants, after it was checked.
pub fn number(s: *Sema, n: *const tir.Node) ?i64 {
    return if (settled(s, n)) |x| x.value else null;
}

fn settled(s: *Sema, n: *const tir.Node) ?Whole {
    return switch (n.kind) {
        .int => |v| if (n.ty.isSigned() or v <= std.math.maxInt(i64)) .{ .value = @bitCast(v), .ty = n.ty } else null,
        .const_ => |id| known(s, id),
        .neg => |x| if (settled(s, x)) |v| negated(v) else null,
        .binary => |b| workOut(b.op, settled(s, b.lhs) orelse return null, settled(s, b.rhs) orelse return null),
        else => null,
    };
}

/// The constant that `N` or `mod.N` names in module `m`.
pub fn named(s: *Sema, m: u32, e: *const ast.Expr) ?u32 {
    const sym = switch (e.kind) {
        .ident => |name| s.modules[m].names.get(name) orelse return null,
        .field => |f| blk: {
            if (f.obj.kind != .ident) return null;
            const im = s.modules[m].imports.get(f.obj.kind.ident) orelse return null;
            break :blk s.modules[im.module].names.get(f.name.text) orelse return null;
        },
        else => return null,
    };
    return if (sym == .const_) sym.const_ else null;
}

fn whole(s: *Sema, m: u32, e: *const ast.Expr, want: Type) ?Whole {
    switch (e.kind) {
        .int => |v| return if (v <= std.math.maxInt(i64)) fits(@intCast(v), if (want == .hole) .i64 else want) else null,
        .neg => |x| {
            if (x.kind == .int) return if (x.kind.int <= std.math.maxInt(i64)) fits(-@as(i64, @intCast(x.kind.int)), if (want == .hole) .i64 else want) else null;
            return negated(whole(s, m, x, want) orelse return null);
        },
        .ident, .field => {
            const x = known(s, named(s, m, e) orelse return null) orelse return null;
            return if (want == .hole or want == x.ty) x else null;
        },
        .binary => |b| {
            const shift = b.op == .shl or b.op == .shr;
            var l: Whole = undefined;
            var r: Whole = undefined;
            if (bare(b.lhs) and !bare(b.rhs) and !shift) {
                r = whole(s, m, b.rhs, want) orelse return null;
                l = whole(s, m, b.lhs, r.ty) orelse return null;
            } else {
                l = whole(s, m, b.lhs, want) orelse return null;
                r = whole(s, m, b.rhs, if (shift and (b.rhs.kind == .ident or b.rhs.kind == .field)) .hole else l.ty) orelse return null;
            }
            return workOut(std.meta.stringToEnum(tir.BinOp, @tagName(b.op)) orelse return null, l, r);
        },
        else => return null,
    }
}

fn negated(v: Whole) ?Whole {
    return fits(std.math.negate(v.value) catch return null, v.ty);
}

/// Null where the program would stop, and where the way there needs more than an `i64`.
fn workOut(op: tir.BinOp, l: Whole, r: Whole) ?Whole {
    const x = l.value;
    const y = r.value;
    const bits = l.ty.bits();
    const math = std.math;
    return fits(switch (op) {
        .add => math.add(i64, x, y) catch return null,
        .sub => math.sub(i64, x, y) catch return null,
        .mul => math.mul(i64, x, y) catch return null,
        .div => math.divTrunc(i64, x, y) catch return null,
        .rem => if (y == 0) return null else if (y == -1) 0 else @rem(x, y),
        .bit_and => x & y,
        .bit_or => x | y,
        .bit_xor => x ^ y,
        .shl => blk: {
            if (y < 0 or y >= bits) return null;
            // Bits move out of a number without a sign.
            var v = if (l.ty.isSigned() or bits == 64) x else x & ((@as(i64, 1) << @intCast(bits - y)) - 1);
            for (0..@intCast(y)) |_| v = math.mul(i64, v, 2) catch return null;
            break :blk v;
        },
        .shr => if (y < 0 or y >= bits) return null else x >> @intCast(y),
        else => return null,
    }, l.ty);
}

/// Whether a number takes its type from what is next to it.
fn bare(e: *const ast.Expr) bool {
    return switch (e.kind) {
        .int => true,
        .neg => |x| bare(x),
        .binary => |b| bare(b.lhs) and (b.op == .shl or b.op == .shr or bare(b.rhs)),
        else => false,
    };
}

fn fits(v: i64, ty: Type) ?Whole {
    const bits = ty.bits();
    if (!ty.isSigned() and v < 0) return null;
    if (bits < 64) {
        const end = @as(i64, 1) << @intCast(if (ty.isSigned()) bits - 1 else bits);
        if (v >= end or v < -end) return null;
    }
    return .{ .value = v, .ty = ty };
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
            .array => |x| w.show(x.elem),
            .map => |m| {
                w.show(m.key);
                w.show(m.value);
            },
            .adt => |a| {
                const d = w.s.adts.items[a.id];
                if (d.methods.get("show")) |m| if (w.s.showTypes(m, t)) |types_| return w.function(w.s.inst(m, types_));
                for (d.fields) |f| w.show(w.s.types.subst(f.ty, a.args));
                for (d.variants) |v| for (v.payload) |p| w.show(w.s.types.subst(p, a.args));
            },
            else => {},
        }
    }
};
