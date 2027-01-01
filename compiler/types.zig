//! Types, each stored once, so that equal types have equal numbers.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Effects = u16;

pub const Target = enum {
    native,
    wasm,
    web,

    pub fn isWasm(t: Target) bool {
        return t == .wasm or t == .web;
    }
};

pub const effect_names = [_][]const u8{ "alloc", "db", "env", "ffi", "fs", "io", "net", "panic", "proc", "rand", "thread", "time" };
/// `!any`: whatever the callback does. Only a parameter's type can have it.
pub const any_effect: Effects = 1 << 15;

pub fn effect(name: []const u8) ?Effects {
    if (std.mem.eql(u8, name, "any")) return any_effect;
    for (effect_names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return @as(Effects, 1) << @intCast(i);
    return null;
}

pub const Type = enum(u32) {
    err,
    never,
    unit,
    bool_,
    i8,
    i16,
    i32,
    i64,
    u8,
    u16,
    u32,
    u64,
    f64,
    str,
    ptr,
    /// A counted C object: a socket, a lock, a database.
    handle,
    /// Not known yet. Only in what an expression is expected to be.
    hole,
    _,

    pub fn isInt(t: Type) bool {
        return @intFromEnum(t) >= @intFromEnum(Type.i8) and @intFromEnum(t) <= @intFromEnum(Type.u64);
    }
    pub fn isNumber(t: Type) bool {
        return t.isInt() or t == .f64;
    }
    pub fn isSigned(t: Type) bool {
        return @intFromEnum(t) >= @intFromEnum(Type.i8) and @intFromEnum(t) <= @intFromEnum(Type.i64);
    }
    pub fn bits(t: Type) u7 {
        return switch (t) {
            .i8, .u8 => 8,
            .i16, .u16 => 16,
            .i32, .u32 => 32,
            else => 64,
        };
    }
};

pub const primitives = std.StaticStringMap(Type).initComptime(.{
    .{ "never", .never }, .{ "unit", .unit }, .{ "bool", .bool_ }, .{ "i8", .i8 },   .{ "i16", .i16 },
    .{ "i32", .i32 },     .{ "i64", .i64 },   .{ "u8", .u8 },      .{ "u16", .u16 }, .{ "u32", .u32 },
    .{ "u64", .u64 },     .{ "f64", .f64 },   .{ "str", .str },    .{ "ptr", .ptr }, .{ "handle", .handle },
});

pub const FnParam = struct { ty: Type, is_mut: bool };

pub const Kind = union(enum) {
    simple,
    /// A type parameter, while generic code is checked by itself.
    param: struct { name: []const u8, index: u32, bounds: u64 },
    vec: Type,
    array: struct { elem: Type, len: u32 },
    map: struct { key: Type, value: Type },
    adt: struct { id: u32, args: []const Type },
    fn_: struct { params: []const FnParam, effects: Effects, ret: Type },
};

/// A type can double with each call of a generic function. What goes through all parts of one would then take for ever.
pub const max_parts = 2000;

pub const Types = struct {
    arena: Allocator,
    kinds: std.ArrayList(Kind) = .empty,
    /// How many types stand inside each other, and how many there are in all, for each of `kinds`.
    sizes: std.ArrayList(struct { depth: u32, parts: u32 }) = .empty,
    /// Someone asked for a type with too many parts and got `err`. Whoever sees this reports it.
    too_big: bool = false,
    /// There is an array somewhere.
    arrays: bool = false,
    index: std.HashMapUnmanaged(Type, void, Ctx, 80) = .empty,

    const Ctx = struct {
        kinds: []const Kind,
        pub fn hash(c: Ctx, t: Type) u64 {
            return hashKind(c.kinds[@intFromEnum(t)]);
        }
        pub fn eql(c: Ctx, a: Type, b: Type) bool {
            return eqlKind(c.kinds[@intFromEnum(a)], c.kinds[@intFromEnum(b)]);
        }
    };

    const Lookup = struct {
        kinds: []const Kind,
        pub fn hash(_: Lookup, k: Kind) u64 {
            return hashKind(k);
        }
        pub fn eql(c: Lookup, k: Kind, t: Type) bool {
            return eqlKind(k, c.kinds[@intFromEnum(t)]);
        }
    };

    fn hashKind(k: Kind) u64 {
        var h = std.hash.Wyhash.init(@intFromEnum(k));
        switch (k) {
            .simple => {},
            .param => |p| {
                h.update(p.name);
                h.update(std.mem.asBytes(&p.index));
                h.update(std.mem.asBytes(&p.bounds));
            },
            .vec => |t| h.update(std.mem.asBytes(&t)),
            .array => |a| {
                h.update(std.mem.asBytes(&a.elem));
                h.update(std.mem.asBytes(&a.len));
            },
            .map => |m| {
                h.update(std.mem.asBytes(&m.key));
                h.update(std.mem.asBytes(&m.value));
            },
            .adt => |a| {
                h.update(std.mem.asBytes(&a.id));
                h.update(std.mem.sliceAsBytes(a.args));
            },
            .fn_ => |f| {
                for (f.params) |p| {
                    h.update(std.mem.asBytes(&p.ty));
                    h.update(&.{@intFromBool(p.is_mut)});
                }
                h.update(std.mem.asBytes(&f.effects));
                h.update(std.mem.asBytes(&f.ret));
            },
        }
        return h.final();
    }

    fn eqlKind(a: Kind, b: Kind) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .simple => false,
            .param => |p| p.index == b.param.index and p.bounds == b.param.bounds and std.mem.eql(u8, p.name, b.param.name),
            .vec => |t| t == b.vec,
            .array => |x| x.elem == b.array.elem and x.len == b.array.len,
            .map => |m| m.key == b.map.key and m.value == b.map.value,
            .adt => |x| x.id == b.adt.id and std.mem.eql(Type, x.args, b.adt.args),
            .fn_ => |f| blk: {
                const g = b.fn_;
                if (f.effects != g.effects or f.ret != g.ret or f.params.len != g.params.len) break :blk false;
                for (f.params, g.params) |p, q| if (p.ty != q.ty or p.is_mut != q.is_mut) break :blk false;
                break :blk true;
            },
        };
    }

    pub fn init(arena: Allocator) !Types {
        var t: Types = .{ .arena = arena };
        try t.kinds.appendNTimes(arena, .simple, @intFromEnum(Type.hole) + 1);
        try t.sizes.appendNTimes(arena, .{ .depth = 1, .parts = 1 }, @intFromEnum(Type.hole) + 1);
        return t;
    }

    pub fn kind(t: *const Types, ty: Type) Kind {
        return t.kinds.items[@intFromEnum(ty)];
    }

    pub fn get(t: *Types, k: Kind) Type {
        return t.intern(k) catch @panic("out of memory");
    }

    fn intern(t: *Types, k: Kind) !Type {
        const found = try t.index.getOrPutContextAdapted(t.arena, k, Lookup{ .kinds = t.kinds.items }, Ctx{ .kinds = t.kinds.items });
        if (found.found_existing) return found.key_ptr.*;
        const own: Kind = switch (k) {
            .adt => |a| .{ .adt = .{ .id = a.id, .args = try t.arena.dupe(Type, a.args) } },
            .fn_ => |f| .{ .fn_ = .{ .params = try t.arena.dupe(FnParam, f.params), .effects = f.effects, .ret = f.ret } },
            else => k,
        };
        var depth_: u32 = 0;
        var parts: u32 = 1;
        switch (own) {
            .simple, .param => {},
            .vec => |e| t.add(e, &depth_, &parts),
            .array => |a| t.add(a.elem, &depth_, &parts),
            .map => |m| for ([_]Type{ m.key, m.value }) |x| t.add(x, &depth_, &parts),
            .adt => |a| for (a.args) |x| t.add(x, &depth_, &parts),
            .fn_ => |f| {
                t.add(f.ret, &depth_, &parts);
                for (f.params) |p| t.add(p.ty, &depth_, &parts);
            },
        }
        if (parts > max_parts) {
            t.too_big = true;
            t.index.removeByPtr(found.key_ptr);
            return .err;
        }
        if (own == .array) t.arrays = true;
        const ty: Type = @enumFromInt(t.kinds.items.len);
        try t.kinds.append(t.arena, own);
        try t.sizes.append(t.arena, .{ .depth = depth_ + 1, .parts = parts });
        found.key_ptr.* = ty;
        return ty;
    }

    /// Puts `args` in place of the type parameters.
    pub fn subst(t: *Types, ty: Type, args: []const Type) Type {
        switch (t.kind(ty)) {
            .simple => return ty,
            .param => |p| return if (p.index < args.len) args[p.index] else ty,
            .vec => |e| return t.get(.{ .vec = t.subst(e, args) }),
            .array => |a| return t.get(.{ .array = .{ .elem = t.subst(a.elem, args), .len = a.len } }),
            .map => |m| return t.get(.{ .map = .{ .key = t.subst(m.key, args), .value = t.subst(m.value, args) } }),
            .adt => |a| {
                if (a.args.len == 0) return ty;
                var buf: [8]Type = undefined;
                for (a.args, 0..) |x, i| buf[i] = t.subst(x, args);
                return t.get(.{ .adt = .{ .id = a.id, .args = buf[0..a.args.len] } });
            },
            .fn_ => |f| {
                var buf: [16]FnParam = undefined;
                for (f.params, 0..) |p, i| buf[i] = .{ .ty = t.subst(p.ty, args), .is_mut = p.is_mut };
                return t.get(.{ .fn_ = .{ .params = buf[0..f.params.len], .effects = f.effects, .ret = t.subst(f.ret, args) } });
            },
        }
    }

    /// How many types stand inside each other: 3 for `Vec(Option(i64))`.
    pub fn depth(t: *const Types, ty: Type) u32 {
        return t.sizes.items[@intFromEnum(ty)].depth;
    }

    fn add(t: *const Types, part: Type, depth_: *u32, parts: *u32) void {
        const s = t.sizes.items[@intFromEnum(part)];
        depth_.* = @max(depth_.*, s.depth);
        parts.* += s.parts;
    }

    /// Whether `what` holds for the type or anything it is made of by name.
    pub fn mentions(t: *const Types, ty: Type, what: enum { hole, param, err }) bool {
        switch (t.kind(ty)) {
            .simple => return (what == .hole and ty == .hole) or (what == .err and ty == .err),
            .param => return what == .param,
            .vec => |e| return t.mentions(e, what),
            .array => |a| return t.mentions(a.elem, what),
            .map => |m| return t.mentions(m.key, what) or t.mentions(m.value, what),
            .adt => |a| {
                for (a.args) |x| if (t.mentions(x, what)) return true;
                return false;
            },
            .fn_ => |f| {
                for (f.params) |p| if (t.mentions(p.ty, what)) return true;
                return t.mentions(f.ret, what);
            },
        }
    }

    /// Fills `slots` so that `pattern` becomes `actual` where it can. Mismatches are left for later.
    pub fn infer(t: *Types, pattern: Type, actual: Type, slots: []Type) void {
        if (actual == .hole) return;
        switch (t.kind(pattern)) {
            .simple => {},
            // An error has been reported where `actual` comes from. It is better than nothing, so that no other follows.
            .param => |p| if (p.index < slots.len and actual != .never and (slots[p.index] == .hole or slots[p.index] == .err or (actual != .err and t.mentions(slots[p.index], .hole) and !t.mentions(actual, .hole)))) {
                slots[p.index] = actual;
            },
            .vec => |e| if (t.kind(actual) == .vec) t.infer(e, t.kind(actual).vec, slots),
            .array => |a| if (t.kind(actual) == .array and t.kind(actual).array.len == a.len) t.infer(a.elem, t.kind(actual).array.elem, slots),
            .map => |m| if (t.kind(actual) == .map) {
                t.infer(m.key, t.kind(actual).map.key, slots);
                t.infer(m.value, t.kind(actual).map.value, slots);
            },
            .adt => |a| if (t.kind(actual) == .adt and t.kind(actual).adt.id == a.id) {
                for (a.args, t.kind(actual).adt.args) |x, y| t.infer(x, y, slots);
            },
            .fn_ => |f| if (t.kind(actual) == .fn_ and t.kind(actual).fn_.params.len == f.params.len) {
                const g = t.kind(actual).fn_;
                for (f.params, g.params) |p, q| t.infer(p.ty, q.ty, slots);
                t.infer(f.ret, g.ret, slots);
            },
        }
    }

    /// Type arguments still missing become holes.
    pub fn substHoles(t: *Types, ty: Type, slots: []const Type) Type {
        return t.subst(ty, slots);
    }

    /// When two function types share parameters and return type, their join carries both sets of effects.
    pub fn joinFn(t: *Types, a: Type, b: Type) ?Type {
        if (a == b) return if (t.kind(a) == .fn_) a else null;
        const ka = t.kind(a);
        const kb = t.kind(b);
        if (ka != .fn_ or kb != .fn_) return null;
        if (ka.fn_.params.len != kb.fn_.params.len or ka.fn_.ret != kb.fn_.ret) return null;
        if ((ka.fn_.effects | kb.fn_.effects) & any_effect != 0) return null;
        for (ka.fn_.params, kb.fn_.params) |p, q| if (p.ty != q.ty or p.is_mut != q.is_mut) return null;
        return t.get(.{ .fn_ = .{ .params = ka.fn_.params, .effects = ka.fn_.effects | kb.fn_.effects, .ret = ka.fn_.ret } });
    }

    /// Same signature as `ty`, allowing any effects while inferring a peer closure or function value.
    pub fn fnHint(t: *Types, ty: Type) Type {
        const k = t.kind(ty);
        if (k != .fn_ or k.fn_.effects & any_effect != 0) return ty;
        return t.get(.{ .fn_ = .{ .params = k.fn_.params, .effects = any_effect, .ret = k.fn_.ret } });
    }

    pub fn isAnyFn(t: *const Types, ty: Type) bool {
        return t.kind(ty) == .fn_ and t.kind(ty).fn_.effects & any_effect != 0;
    }
};
