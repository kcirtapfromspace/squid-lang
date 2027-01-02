//! What the program declares: types, functions, traits, constants, and which name means what where.
//! Bodies are checked in check.zig.
const std = @import("std");
const ast = @import("ast.zig");
const diag = @import("diag.zig");
const types = @import("types.zig");
const tir = @import("tir.zig");
const check = @import("check.zig");
const constants = @import("constants.zig");
const web = @import("web.zig");
const manifest = @import("manifest.zig");
const Allocator = std.mem.Allocator;
const Type = types.Type;
const Effects = types.Effects;
const Span = ast.Span;

pub const Package = struct {
    name: []const u8,
    dir: []const u8,
    /// May use `trusted` and `extern`. The program's own manifest decides.
    trusted: bool,
    /// What its functions may do; null for no limit.
    allowed: ?Effects = null,
    /// Of the program's own package: what the finished program may reach.
    limits: manifest.Limits = .{},
    is_std: bool = false,
};

pub const Import = struct { module: u32, span: Span, used: bool = false };

pub const Module = struct {
    file: u32,
    package: u32,
    /// `flights`, `std/fs`.
    name: []const u8,
    ast: ast.Module,
    imports: std.StringArrayHashMapUnmanaged(Import) = .empty,
    names: std.StringArrayHashMapUnmanaged(Sym) = .empty,
};

pub const Sym = union(enum) { adt: u32, fn_: u32, const_: u32, trait_: u32 };

pub const TypeParam = struct { name: []const u8, bounds: u64 };

pub const bound_eq: u64 = 1;
pub const bound_hash: u64 = 2;
pub const bound_ord: u64 = 4;
pub const bound_show: u64 = 8;
/// How deep one type may be inside another. More comes only from code that never stops.
pub const max_depth = 60;
/// How many bytes a value with an array in it may take, so that a stack has room for many. Also how many elements there can be.
pub const max_bytes = 65536;
/// The bit of trait number 0.
pub const first_trait = 4;

pub const Field = struct { name: []const u8, ty: Type, default: ?*const ast.Expr, span: Span };
pub const Variant = struct { name: []const u8, payload: []const Type, span: Span };

pub const Adt = struct {
    module: u32,
    name: []const u8,
    decl: *const ast.Decl,
    is_enum: bool,
    type_params: []const TypeParam = &.{},
    fields: []const Field = &.{},
    variants: []const Variant = &.{},
    methods: std.StringArrayHashMapUnmanaged(u32) = .empty,
    /// Its defaults were checked by themselves, or that is going on: round number so and so of all, from 1.
    looked_at: bool = false,
    round: u32 = 0,

    pub fn variant(a: *const Adt, name: []const u8) ?u32 {
        for (a.variants, 0..) |v, i| if (std.mem.eql(u8, v.name, name)) return @intCast(i);
        return null;
    }
    pub fn field(a: *const Adt, name: []const u8) ?u32 {
        for (a.fields, 0..) |v, i| if (std.mem.eql(u8, v.name, name)) return @intCast(i);
        return null;
    }
};

pub const Param = struct { name: []const u8, ty: Type, is_mut: bool, span: Span };

pub const Fn = struct {
    module: u32,
    name: []const u8,
    /// `Flight.label`, for messages.
    full_name: []const u8,
    decl: *const ast.Decl,
    f: *const ast.Fn,
    type_params: []const TypeParam = &.{},
    params: []const Param = &.{},
    effects: Effects = 0,
    ret: Type = .unit,
    has_self: bool = false,
    is_pub: bool,
    /// The type an `impl` is for, which `Self` means inside.
    self_type: Type = .hole,
    is_extern: bool = false,

    pub fn takesAny(f: *const Fn, t: *const types.Types) bool {
        for (f.params) |p| if (t.kind(p.ty) == .fn_ and t.kind(p.ty).fn_.effects & types.any_effect != 0) return true;
        return false;
    }
};

pub const Const = struct {
    module: u32,
    name: []const u8,
    decl: *const ast.Decl,
    ty: Type = .hole,
    state: enum { new, busy, done } = .new,
    body: ?*const tir.Body = null,
    /// See constants.zig.
    needs: ?[]const u32 = null,
    known: ??constants.Whole = null,
};

pub const Trait = struct { module: u32, name: []const u8, decl: *const ast.Decl, methods: []const Fn = &.{} };

pub const Impl = struct { trait: u32, target: Type, methods: []const u32, span: Span };

/// A function with its type parameters filled in.
pub const Inst = struct { fn_: u32, args: []const Type, body: ?*const tir.Body = null };

pub const TestCase = struct { module: u32, title: []const u8, decl: *const ast.Decl, body: ?*const tir.Body = null };

/// For editors: what the name at `span` refers to.
pub const Use = struct { span: Span, def: ?Span, what: union(enum) { fn_: u32, adt: u32, trait_: u32, const_: u32, module: u32, value: struct { name: []const u8, ty: Type } } };

pub const Sema = struct {
    arena: Allocator,
    diags: *diag.Diags,
    types: types.Types,
    packages: []const Package,
    modules: []Module,
    adts: std.ArrayList(Adt) = .empty,
    fns: std.ArrayList(Fn) = .empty,
    consts: std.ArrayList(Const) = .empty,
    traits: std.ArrayList(Trait) = .empty,
    impls: std.ArrayList(Impl) = .empty,
    insts: std.ArrayList(Inst) = .empty,
    inst_index: std.StringHashMapUnmanaged(u32) = .empty,
    tests: std.ArrayList(TestCase) = .empty,
    /// Methods of built-in types, by `Vec.len`.
    core_methods: std.StringArrayHashMapUnmanaged(u32) = .empty,
    /// Key types written down, looked at once every type is known.
    /// Defaults being checked right now, to catch one that needs itself.
    open_defaults: std.ArrayList(*const ast.Expr) = .empty,
    /// Defaults that were checked by themselves, or where that is going on; and of those the ones that a struct
    /// literal needed before their turn, in that order. See `needed` in the checker.
    alone: std.AutoHashMapUnmanaged(*const ast.Expr, void) = .empty,
    needed: std.ArrayList(struct { default: *const ast.Expr, round: u32 }) = .empty,
    rounds: u32 = 0,
    keys: std.ArrayList(struct { ty: Type, span: Span }) = .empty,
    /// Where types stand that may have an array in them, for `checkSizes`.
    wide: std.ArrayList(struct { ty: Type, span: Span }) = .empty,
    /// So many types are in there already, or need no look.
    noted: usize = 0,
    /// Where the name of a trait's method stands in generic code, and where the trait has it. See `spot`.
    by_trait: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    /// Where `entry` is called on a map, and what that was when it was first checked: a trait's method of the
    /// program, or 0 for the map's own. See `ownEntry` in the checker.
    own_entry: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// There was a mistake in one of them.
    bad_constants: bool = false,
    /// Constants without a value that something takes as a length.
    unknown_lengths: std.ArrayList(struct { id: u32, span: Span }) = .empty,
    sizes: std.AutoHashMapUnmanaged(Type, Size) = .empty,
    uses: ?std.ArrayList(Use) = null,
    main: ?u32 = null,
    /// The module with `main`.
    root: u32,
    option: u32 = 0,
    result: u32 = 0,
    error_: Type = .err,
    target: types.Target = .native,

    pub fn init(arena: Allocator, diags: *diag.Diags, packages: []const Package, modules: []Module, root: u32) !Sema {
        return .{ .arena = arena, .diags = diags, .types = try .init(arena), .packages = packages, .modules = modules, .root = root };
    }

    pub fn use(s: *Sema, u: Use) void {
        if (s.uses) |*list| list.append(s.arena, u) catch @panic("out of memory");
    }

    pub fn package(s: *const Sema, module: u32) Package {
        return s.packages[s.modules[module].package];
    }

    pub fn isStd(s: *const Sema, module: u32) bool {
        return s.package(module).is_std;
    }

    // ---- collecting

    pub fn run(s: *Sema) !void {
        for (0..s.modules.len) |m| try s.collect(@intCast(m));
        const core = &s.modules[0];
        s.option = core.names.get("Option").?.adt;
        s.result = core.names.get("Result").?.adt;
        s.error_ = s.types.get(.{ .adt = .{ .id = core.names.get("Error").?.adt, .args = &.{} } });
        for (0..s.adts.items.len) |i| try s.resolveAdt(@intCast(i));
        // Nothing below could cope with a type that has no end.
        const before = s.diags.errors;
        for (0..s.adts.items.len) |i| s.hasEnd(@intCast(i));
        if (s.diags.errors > before) return;
        for (s.adts.items, 0..) |a, i| if (a.type_params.len == 0) s.widen(s.types.get(.{ .adt = .{ .id = @intCast(i), .args = &.{} } }), a.decl.name.span);
        for (0..s.traits.items.len) |i| try s.resolveTrait(@intCast(i));
        for (0..s.modules.len) |m| try s.resolveFns(@intCast(m));
        s.noted = s.types.kinds.items.len;
        try check.all(s);
        if (s.types.arrays) s.checkSizes();
        s.checkLengths();
        if (s.target.isWasm()) s.checkTarget();
        for (s.keys.items) |k| if (!s.satisfies(k.ty, bound_hash)) s.diags.err("TYP_BAD_KEY", k.span, "{s} cannot be a key: {s}", .{ s.show(k.ty), s.whyNot(k.ty, bound_hash) });
        for (s.modules) |m| for (m.imports.values()) |im| if (!im.used and !s.packages[m.package].is_std) {
            s.diags.add(.{ .severity = .@"error", .code = "IMP_UNUSED_IMPORT", .span = im.span, .message = "this import is not used", .fix = .{ .span = s.wholeLine(im.span), .text = "" } });
        };
        if (s.target == .web and s.diags.errors == 0) web.checkExports(s);
    }

    fn unsupportedWasm(name: []const u8) bool {
        for ([_][]const u8{ "std/http", "std/net", "std/sqlite", "std/gzip", "std/proc", "std/postgres", "std/ws", "std/native", "std/limits" }) |u| {
            if (std.mem.eql(u8, name, u)) return true;
        }
        return false;
    }

    /// The module that keeps `m` out of WebAssembly: itself, or one of the library that it uses. `seen` ends circles.
    fn wasmObstacle(s: *Sema, m: u32, seen: []bool) ?[]const u8 {
        if (unsupportedWasm(s.modules[m].name)) return s.modules[m].name;
        if (seen[m] or !s.isStd(m)) return null;
        seen[m] = true;
        for (s.modules[m].imports.values()) |im| if (s.wasmObstacle(im.module, seen)) |name| return name;
        return null;
    }

    fn whyNotWasm(s: *Sema, m: u32) ?[]const u8 {
        const seen = s.arena.alloc(bool, s.modules.len) catch @panic("out of memory");
        @memset(seen, false);
        const name = s.modules[m].name;
        const by = s.wasmObstacle(m, seen) orelse return null;
        if (std.mem.eql(u8, by, name)) return s.diags.print("{s} does not work in WebAssembly", .{name});
        return s.diags.print("{s} does not work in WebAssembly, as it needs {s}", .{ name, by });
    }

    fn checkTarget(s: *Sema) void {
        const root_mod = s.modules[s.root];
        if (s.whyNotWasm(s.root)) |why| s.diags.err("TGT_UNSUPPORTED", .{ .file = root_mod.file }, "{s}", .{why});
        const limits = s.packages[1].limits;
        if (limits.files or limits.network or limits.graphics) s.diags.err("TGT_UNSUPPORTED", .{ .file = root_mod.file }, "nobody holds `[limits]` in squid.toml in WebAssembly; there the host decides", .{});
        for (s.modules, 0..) |*m, i| {
            if (s.isStd(@intCast(i))) continue;
            for (m.imports.values()) |*im| {
                if (s.whyNotWasm(im.module)) |why| {
                    im.used = true;
                    s.diags.err("TGT_UNSUPPORTED", im.span, "{s}", .{why});
                }
            }
            for (m.ast.decls) |*d| if (d.kind == .fn_) if (d.kind.fn_.extern_lib) |lib| {
                if (!std.mem.eql(u8, lib.text, "c") and !std.mem.eql(u8, lib.text, "m")) {
                    s.diags.err("TGT_UNSUPPORTED", lib.span, "the library {s} is not there in WebAssembly", .{lib.text});
                }
            };
        }
    }

    fn wholeLine(s: *Sema, span: Span) Span {
        const src = s.diags.files.items[span.file].source;
        return .{ .file = span.file, .start = span.start, .end = if (span.end < src.len and src[span.end] == '\n') span.end + 1 else span.end };
    }

    fn declare(s: *Sema, m: u32, name: ast.Name, sym: Sym) !void {
        const found = try s.modules[m].names.getOrPut(s.arena, name.text);
        if (found.found_existing) {
            return s.diags.add(.{ .severity = .@"error", .code = "NAM_DUPLICATE", .span = name.span, .message = s.diags.print("`{s}` is already declared in this file", .{name.text}), .notes = s.notes(&.{.{ .span = s.symSpan(found.value_ptr.*), .text = "the first one is here" }}) });
        }
        if (types.primitives.has(name.text) or (m != 0 and (std.mem.eql(u8, name.text, "Vec") or std.mem.eql(u8, name.text, "HashMap") or (s.modules[0].names.get(name.text) != null and std.ascii.isUpper(name.text[0]))))) {
            s.diags.err("NAM_RESERVED", name.span, "`{s}` is built in; pick another name", .{name.text});
        }
        found.value_ptr.* = sym;
    }

    pub fn notes(s: *Sema, list: []const diag.Note) []const diag.Note {
        return s.arena.dupe(diag.Note, list) catch @panic("out of memory");
    }

    pub fn symSpan(s: *Sema, sym: Sym) Span {
        return switch (sym) {
            .adt => |i| s.adts.items[i].decl.name.span,
            .fn_ => |i| s.fns.items[i].decl.name.span,
            .const_ => |i| s.consts.items[i].decl.name.span,
            .trait_ => |i| s.traits.items[i].decl.name.span,
        };
    }

    fn collect(s: *Sema, m: u32) !void {
        for (s.modules[m].ast.decls) |*d| switch (d.kind) {
            .struct_, .enum_ => {
                try s.declare(m, d.name, .{ .adt = @intCast(s.adts.items.len) });
                try s.adts.append(s.arena, .{ .module = m, .name = d.name.text, .decl = d, .is_enum = d.kind == .enum_ });
            },
            .const_ => {
                try s.declare(m, d.name, .{ .const_ = @intCast(s.consts.items.len) });
                try s.consts.append(s.arena, .{ .module = m, .name = d.name.text, .decl = d });
            },
            .trait_ => {
                try s.declare(m, d.name, .{ .trait_ = @intCast(s.traits.items.len) });
                try s.traits.append(s.arena, .{ .module = m, .name = d.name.text, .decl = d });
                if (s.traits.items.len > 64 - first_trait) s.diags.err("NAM_TOO_MANY_TRAITS", d.name.span, "a program can have {d} traits at most", .{64 - first_trait});
            },
            .fn_ => |*f| {
                const id: u32 = @intCast(s.fns.items.len);
                const full = if (f.owner) |o| s.diags.print("{s}.{s}", .{ o.text, d.name.text }) else d.name.text;
                try s.fns.append(s.arena, .{ .module = m, .name = d.name.text, .full_name = full, .decl = d, .f = f, .is_pub = d.is_pub, .is_extern = f.extern_lib != null });
                if (f.owner == null) try s.declare(m, d.name, .{ .fn_ = id });
            },
            .test_ => |t| try s.tests.append(s.arena, .{ .module = m, .title = t.title, .decl = d }),
            .impl_ => {},
        };
    }

    fn typeParams(s: *Sema, m: u32, list: []const ast.TypeParam) ![]const TypeParam {
        const out = try s.arena.alloc(TypeParam, list.len);
        for (list, out) |p, *o| {
            var bounds: u64 = 0;
            for (p.bounds) |b| bounds |= s.bound(m, b);
            o.* = .{ .name = p.name.text, .bounds = bounds };
        }
        if (list.len > 8) s.diags.err("TYP_TOO_MANY_PARAMS", list[8].name.span, "eight type parameters at most", .{});
        return out[0..@min(8, out.len)];
    }

    fn bound(s: *Sema, m: u32, full: ast.Bound) u64 {
        if (full.module) |_| {
            const sym = s.findType(m, full.module, full.name) orelse return 0;
            if (sym == .trait_) return @as(u64, 1) << @intCast(first_trait + sym.trait_);
            s.diags.err("TRT_NOT_A_TRAIT", full.name.span, "`{s}` is not a trait", .{full.name.text});
            return 0;
        }
        const b = full.name;
        const table = .{ .{ "Eq", bound_eq }, .{ "Hash", bound_hash | bound_eq }, .{ "Ord", bound_ord | bound_eq }, .{ "Show", bound_show } };
        inline for (table) |t| if (std.mem.eql(u8, b.text, t[0])) return t[1];
        if (s.modules[m].names.get(b.text)) |sym| if (sym == .trait_) return @as(u64, 1) << @intCast(first_trait + sym.trait_);
        s.diags.err("NAM_UNKNOWN_TRAIT", b.span, "there is no trait `{s}` here; the built-in ones are Eq, Hash, Ord and Show", .{b.text});
        return 0;
    }

    /// The type parameters as types, for checking generic code by itself.
    pub fn ownArgs(s: *Sema, params: []const TypeParam) []const Type {
        const out = s.arena.alloc(Type, params.len) catch @panic("out of memory");
        for (params, out, 0..) |p, *o, i| o.* = s.types.get(.{ .param = .{ .name = p.name, .index = @intCast(i), .bounds = p.bounds } });
        return out;
    }

    fn resolveAdt(s: *Sema, id: u32) !void {
        const a = s.adts.items[id];
        const tp = try s.typeParams(a.module, switch (a.decl.kind) {
            .struct_ => |x| x.type_params,
            .enum_ => |x| x.type_params,
            else => unreachable,
        });
        s.adts.items[id].type_params = tp;
        const scope: Scope = .{ .module = a.module, .params = tp, .args = s.ownArgs(tp) };
        switch (a.decl.kind) {
            .struct_ => |x| {
                const out = try s.arena.alloc(Field, x.fields.len);
                for (x.fields, out, 0..) |f, *o, i| {
                    for (x.fields[0..i]) |g| if (std.mem.eql(u8, g.name.text, f.name.text)) s.diags.err("NAM_DUPLICATE", f.name.span, "the field `{s}` is already there", .{f.name.text});
                    o.* = .{ .name = f.name.text, .ty = s.resolve(scope, f.ty), .default = f.default, .span = f.name.span };
                }
                s.adts.items[id].fields = out;
            },
            .enum_ => |x| {
                const out = try s.arena.alloc(Variant, x.variants.len);
                for (x.variants, out, 0..) |v, *o, i| {
                    for (x.variants[0..i]) |g| if (std.mem.eql(u8, g.name.text, v.name.text)) s.diags.err("NAM_DUPLICATE", v.name.span, "the variant `{s}` is already there", .{v.name.text});
                    const payload = try s.arena.alloc(Type, v.payload.len);
                    for (v.payload, payload) |t, *q| q.* = s.resolve(scope, t);
                    o.* = .{ .name = v.name.text, .payload = payload, .span = v.name.span };
                }
                s.adts.items[id].variants = out;
            },
            else => unreachable,
        }
    }

    /// Reports a struct that holds itself, and a type that needs ever bigger versions of itself.
    fn hasEnd(s: *Sema, id: u32) void {
        const a = s.adts.items[id];
        const own = s.types.get(.{ .adt = .{ .id = id, .args = s.ownArgs(a.type_params) } });
        var seen: std.AutoArrayHashMapUnmanaged(Type, void) = .empty;
        s.inside(own, &seen, true);
        if (!a.is_enum and seen.contains(own)) return s.diags.err("TYP_ENDLESS", a.decl.name.span, "`{s}` holds itself, so it would never end; use `Option({s})` or `Vec({s})` for the part that repeats", .{ a.name, a.name, a.name });
        var k: usize = 0;
        seen.clearRetainingCapacity();
        s.inside(own, &seen, false);
        while (k < seen.count()) : (k += 1) {
            if (s.types.too_big or s.types.depth(seen.keys()[k]) > max_depth or k > 20000) {
                s.types.too_big = false;
                return s.diags.err("TYP_ENDLESS", a.decl.name.span, "`{s}` needs ever bigger versions of itself, such as {s}", .{ a.name, s.show(seen.keys()[@min(2, k)]) });
            }
            s.inside(seen.keys()[k], &seen, false);
        }
    }

    /// A payload that would make its own enum endless lives in a block of its own.
    pub fn boxed(s: *Sema, enum_: Type, payload: Type) bool {
        if (s.adtOf(payload) == null and s.types.kind(payload) != .array) return false;
        var seen: std.AutoHashMapUnmanaged(Type, void) = .empty;
        return s.holds(payload, enum_, &seen);
    }

    /// The variant of a boxed value for which no block is made: the first without a payload.
    pub fn hollow(s: *Sema, payload: Type) ?usize {
        for (s.adts.items[(s.adtOf(payload) orelse return null).id].variants, 0..) |v, i| if (v.payload.len == 0) return i;
        return null;
    }

    /// Whether a `t` holds a `target` without a heap block in between.
    fn holds(s: *Sema, t: Type, target: Type, seen: *std.AutoHashMapUnmanaged(Type, void)) bool {
        if (t == target) return true;
        if (s.types.kind(t) == .array) return s.holds(s.types.kind(t).array.elem, target, seen);
        const a = s.adtOf(t) orelse return false;
        if ((seen.getOrPut(s.arena, t) catch @panic("out of memory")).found_existing) return false;
        const d = s.adts.items[a.id];
        for (d.fields) |f| if (s.holds(s.types.subst(f.ty, a.args), target, seen)) return true;
        for (d.variants) |v| for (v.payload) |p| if (s.holds(s.types.subst(p, a.args), target, seen)) return true;
        return false;
    }

    /// Adds the types that a `t` is made of. With `flat` only those that lie in it: an enum keeps a part
    /// that contains it in a block of its own.
    fn inside(s: *Sema, t: Type, seen: *std.AutoArrayHashMapUnmanaged(Type, void), flat: bool) void {
        const add = struct {
            fn add(z: *Sema, x: Type, set: *std.AutoArrayHashMapUnmanaged(Type, void), f: bool) void {
                const new = !(set.getOrPut(z.arena, x) catch @panic("out of memory")).found_existing;
                if (new and f and z.types.depth(x) <= max_depth) z.inside(x, set, f);
            }
        }.add;
        switch (s.types.kind(t)) {
            .vec => |e| if (!flat) add(s, e, seen, flat),
            .array => |a| add(s, a.elem, seen, flat),
            .map => |m| if (!flat) {
                add(s, m.key, seen, flat);
                add(s, m.value, seen, flat);
            },
            .adt => |a| {
                const d = s.adts.items[a.id];
                for (d.fields) |f| add(s, s.types.subst(f.ty, a.args), seen, flat);
                if (!flat) for (d.variants) |v| for (v.payload) |p| add(s, s.types.subst(p, a.args), seen, flat);
            },
            else => {},
        }
    }

    pub const Size = struct { bytes: u64, unit: u64, array: bool = false };

    /// How many bytes a value takes in C where pointers have eight, on what it is aligned, and whether it has an array in it.
    pub fn sizeOf(s: *Sema, t: Type) Size {
        const one: Size = .{ .bytes = 8, .unit = 8 };
        switch (s.types.kind(t)) {
            .simple => return switch (t) {
                .i64, .u64, .f64, .ptr, .handle => one,
                .str => .{ .bytes = 24, .unit = 8 },
                else => if (t.isInt()) .{ .bytes = t.bits() / 8, .unit = t.bits() / 8 } else .{ .bytes = 1, .unit = 1 },
            },
            .param => return .{ .bytes = 1, .unit = 1 },
            .vec, .map => return one,
            .fn_ => return .{ .bytes = 16, .unit = 8 },
            .array => |a| {
                const e: Size = if (a.len == 0) .{ .bytes = 1, .unit = 1 } else s.sizeOf(a.elem);
                return .{ .bytes = @min(1 << 40, e.bytes * @max(1, a.len)), .unit = e.unit, .array = true };
            },
            .adt => |a| {
                if (s.sizes.get(t)) |x| return x;
                const d = s.adts.items[a.id];
                // An empty struct has a byte in C.
                var all: Size = .{ .bytes = if (d.is_enum or d.fields.len > 0) 0 else 1, .unit = if (d.is_enum) 4 else 1 };
                for (d.fields) |f| grow(&all, s.sizeOf(s.types.subst(f.ty, a.args)));
                var most: u64 = 0;
                for (d.variants) |v| {
                    var one_: Size = .{ .bytes = 0, .unit = 1 };
                    for (v.payload) |p| {
                        const ty = s.types.subst(p, a.args);
                        grow(&one_, if (s.boxed(t, ty)) one else s.sizeOf(ty));
                    }
                    most = @max(most, one_.bytes);
                    all.unit = @max(all.unit, one_.unit);
                    all.array = all.array or one_.array;
                }
                if (d.is_enum) all.bytes = all.unit + most;
                all.bytes = std.mem.alignForward(u64, all.bytes, all.unit);
                s.sizes.put(s.arena, t, all) catch @panic("out of memory");
                return all;
            },
        }
    }

    fn grow(all: *Size, x: Size) void {
        all.bytes = @min(1 << 40, std.mem.alignForward(u64, all.bytes, x.unit) + x.bytes);
        all.unit = @max(all.unit, x.unit);
        all.array = all.array or x.array;
    }

    /// Whether it has an array in it and takes too many bytes. The tag of an enum does not count.
    fn tooWide(s: *Sema, t: Type) bool {
        const x = s.sizeOf(t);
        const tag = if (s.adtOf(t)) |a| (if (s.adts.items[a.id].is_enum) x.unit else 0) else 0;
        return x.array and x.bytes - tag > max_bytes;
    }

    /// Notes a type that may be too wide.
    pub fn widen(s: *Sema, ty: Type, span: Span) void {
        if (s.types.arrays) s.wide.append(s.arena, .{ .ty = ty, .span = span }) catch @panic("out of memory");
    }

    /// Notes the types that have come up since the last time, such as those of a generic function that is called.
    pub fn widenNew(s: *Sema, span: Span) void {
        while (s.noted < s.types.kinds.items.len) : (s.noted += 1) s.widen(@enumFromInt(s.noted), span);
    }

    fn checkSizes(s: *Sema) void {
        var said: std.AutoHashMapUnmanaged(Type, void) = .empty;
        // First the types that stand there, then what they are made of, which may be too wide only for these arguments.
        for (s.wide.items) |x| _ = s.checkSize(x.ty, x.span, &said);
        var all: std.AutoArrayHashMapUnmanaged(Type, void) = .empty;
        for (s.wide.items) |x| {
            var k = all.count();
            all.put(s.arena, x.ty, {}) catch @panic("out of memory");
            while (k < all.count()) : (k += 1) if (s.checkSize(all.keys()[k], x.span, &said)) s.inside(all.keys()[k], &all, false);
        }
    }

    /// Whether what is in it may still be too wide.
    fn checkSize(s: *Sema, t: Type, span: Span, said: *std.AutoHashMapUnmanaged(Type, void)) bool {
        if (s.types.mentions(t, .err) or s.types.mentions(t, .param) or s.types.mentions(t, .hole)) return false;
        if (!s.tooWide(t) or s.wideInside(t)) return true;
        if (!(said.getOrPut(s.arena, t) catch @panic("out of memory")).found_existing)
            s.diags.err("TYP_TOO_WIDE", span, "{s} takes {d} bytes; with an array in it a value can have {d} at most, so use a `Vec`", .{ s.show(t), s.sizeOf(t).bytes, max_bytes });
        return false;
    }

    /// Mistakes in the constants themselves come first: they may be why one has no value.
    fn checkLengths(s: *Sema) void {
        if (s.bad_constants) return;
        for (s.unknown_lengths.items) |x| s.diags.err("TYP_ARRAY_LENGTH", x.span, "`{s}` cannot be a length: it has to be a whole number made of numbers and other constants", .{s.consts.items[x.id].name});
    }

    /// Whether a part is too wide by itself, which is said where that part is. Nobody says it of a part of a
    /// generic type that is only too wide for these arguments.
    fn wideInside(s: *Sema, t: Type) bool {
        switch (s.types.kind(t)) {
            .array => |a| return s.tooWide(a.elem),
            .adt => |a| {
                const d = s.adts.items[a.id];
                for (a.args) |x| if (s.tooWide(x)) return true;
                for (d.fields) |f| if (!s.types.mentions(f.ty, .param) and s.tooWide(f.ty)) return true;
                for (d.variants) |v| for (v.payload) |p| if (!s.types.mentions(p, .param) and s.tooWide(p)) return true;
                return false;
            },
            else => return false,
        }
    }

    /// The length in `[T; N]` and `[x; N]`: a number or the name of a constant.
    pub fn arrayLen(s: *Sema, m: u32, e: *const ast.Expr) ?u32 {
        var value: ?i64 = null;
        if (e.kind == .int) {
            if (e.kind.int > max_bytes) return s.tooMany(e.span, e.kind.int);
            value = @intCast(e.kind.int);
        }
        if (constants.named(s, m, e)) |id| {
            const k = s.consts.items[id];
            if (e.kind == .field) {
                const im = s.modules[m].imports.getPtr(e.kind.field.obj.kind.ident).?;
                im.used = true;
                s.use(.{ .span = e.kind.field.obj.span, .def = null, .what = .{ .module = im.module } });
                if (!k.decl.is_pub) s.diags.err("NAM_PRIVATE", e.kind.field.name.span, "`{s}` is private to `{s}`; put `pub` before it there", .{ k.name, s.modules[im.module].name });
            }
            s.use(.{ .span = if (e.kind == .field) e.kind.field.name.span else e.span, .def = k.decl.name.span, .what = .{ .const_ = id } });
            value = if (constants.known(s, id)) |x| x.value else {
                s.unknown_lengths.append(s.arena, .{ .id = id, .span = e.span }) catch @panic("out of memory");
                return null;
            };
        }
        const n = value orelse return s.noLength(e.span);
        if (n < 0 or n > max_bytes) return s.tooMany(e.span, n);
        return @intCast(n);
    }

    fn tooMany(s: *Sema, span: Span, n: anytype) ?u32 {
        s.diags.err("TYP_ARRAY_LENGTH", span, "an array has 0 to {d} elements, not {d}; more fit in a `Vec`", .{ max_bytes, n });
        return null;
    }

    pub fn spot(at: Span) u64 {
        return @as(u64, at.file) << 32 | at.start;
    }

    pub fn noLength(s: *Sema, span: Span) ?u32 {
        s.diags.err("TYP_ARRAY_LENGTH", span, "the length of an array is a number, or the name of a constant: `const SIZE = ...`; for one that only the running program knows there is `Vec.filled(n, x)`", .{});
        return null;
    }

    pub const Scope = struct {
        module: u32,
        params: []const TypeParam = &.{},
        args: []const Type = &.{},
        self_type: Type = .hole,
        /// `!any` is allowed: this is a parameter's own type.
        allow_any: bool = false,
    };

    pub fn resolve(s: *Sema, scope: Scope, t: *const ast.TypeExpr) Type {
        var inner = scope;
        inner.allow_any = false;
        switch (t.kind) {
            .fn_ => |f| {
                const params = s.arena.alloc(types.FnParam, f.params.len) catch @panic("out of memory");
                for (f.params, params) |p, *o| o.* = .{ .ty = s.resolve(inner, p.ty), .is_mut = p.is_mut };
                if (params.len > 16) s.diags.err("TYP_TOO_MANY_PARAMS", t.span, "sixteen parameters at most", .{});
                const effects = s.effectSet(f.effects, scope.allow_any);
                return s.types.get(.{ .fn_ = .{ .params = params, .effects = effects, .ret = if (f.ret) |r| s.resolve(inner, r) else .unit } });
            },
            .array => |a| {
                const elem = s.resolve(inner, a.elem);
                const ty = s.types.get(.{ .array = .{ .elem = elem, .len = s.arrayLen(scope.module, a.len) orelse return .err } });
                s.widen(ty, t.span);
                return ty;
            },
            .named => |n| {
                if (n.module == null) {
                    for (scope.params, scope.args) |p, a| if (std.mem.eql(u8, p.name, n.name.text)) return s.noArgs(t, a);
                    if (std.mem.eql(u8, n.name.text, "Self") and scope.self_type != .hole) return s.noArgs(t, scope.self_type);
                    if (types.primitives.get(n.name.text)) |p| {
                        if (p == .handle and !s.isStd(scope.module)) {
                            s.diags.err("TYP_UNKNOWN", n.name.span, "`handle` is for the standard library", .{});
                            return .err;
                        }
                        return s.noArgs(t, p);
                    }
                    if (std.mem.eql(u8, n.name.text, "Vec")) {
                        if (!s.arity(t, n.args.len, 1, 1)) return .err;
                        return s.types.get(.{ .vec = s.resolve(inner, n.args[0]) });
                    }
                    if (std.mem.eql(u8, n.name.text, "HashMap")) {
                        if (!s.arity(t, n.args.len, 2, 2)) return .err;
                        const key = s.resolve(inner, n.args[0]);
                        const value = s.resolve(inner, n.args[1]);
                        s.keys.append(s.arena, .{ .ty = key, .span = n.args[0].span }) catch @panic("out of memory");
                        return s.types.get(.{ .map = .{ .key = key, .value = value } });
                    }
                }
                const sym = s.findType(scope.module, n.module, n.name) orelse return .err;
                const id = switch (sym) {
                    .adt => |i| i,
                    .trait_ => {
                        s.diags.err("TYP_TRAIT_AS_TYPE", t.span, "`{s}` is a trait, not a type; write `<T: {s}>` and use `T`", .{ n.name.text, n.name.text });
                        return .err;
                    },
                    else => {
                        s.diags.err("TYP_UNKNOWN", t.span, "`{s}` is not a type", .{n.name.text});
                        return .err;
                    },
                };
                const a = &s.adts.items[id];
                const want = switch (a.decl.kind) {
                    .struct_ => |x| x.type_params.len,
                    .enum_ => |x| x.type_params.len,
                    else => unreachable,
                };
                // `Result(T)` is `Result(T, Error)`.
                const short = a.module == 0 and std.mem.eql(u8, a.name, "Result") and n.args.len == 1;
                if (!short and !s.arity(t, n.args.len, want, want)) return .err;
                var args: [8]Type = undefined;
                for (n.args, 0..) |x, i| args[i] = s.resolve(inner, x);
                if (short) args[1] = s.types.get(.{ .adt = .{ .id = s.modules[0].names.get("Error").?.adt, .args = &.{} } });
                const ty = s.types.get(.{ .adt = .{ .id = id, .args = args[0..want] } });
                if (want > 0) s.widen(ty, t.span);
                return ty;
            },
        }
    }

    fn noArgs(s: *Sema, t: *const ast.TypeExpr, ty: Type) Type {
        return if (s.arity(t, t.kind.named.args.len, 0, 0)) ty else .err;
    }

    fn arity(s: *Sema, t: *const ast.TypeExpr, got: usize, min: usize, max: usize) bool {
        if (got >= min and got <= max) return true;
        s.diags.err("TYP_ARITY", t.span, "`{s}` takes {d} type argument{s}, not {d}", .{ t.kind.named.name.text, max, if (max == 1) "" else "s", got });
        return false;
    }

    fn findType(s: *Sema, m: u32, mod: ?ast.Name, name: ast.Name) ?Sym {
        if (mod) |q| {
            const im = s.modules[m].imports.getPtr(q.text) orelse {
                s.diags.err("NAM_UNKNOWN", q.span, "no import is called `{s}`", .{q.text});
                return null;
            };
            im.used = true;
            s.use(.{ .span = q.span, .def = null, .what = .{ .module = im.module } });
            const sym = s.modules[im.module].names.get(name.text) orelse {
                s.diags.err("NAM_UNKNOWN", name.span, "`{s}` has no type `{s}`", .{ q.text, name.text });
                return null;
            };
            if (!s.isPub(sym)) s.diags.err("NAM_PRIVATE", name.span, "`{s}` is private to `{s}`; put `pub` before it there", .{ name.text, s.modules[im.module].name });
            s.use(.{ .span = name.span, .def = s.symSpan(sym), .what = asUse(sym) });
            return sym;
        }
        const sym = s.modules[m].names.get(name.text) orelse s.modules[0].names.get(name.text) orelse {
            const hint: []const u8 = inline for (.{
                .{ "String", "`str`" },        .{ "string", "`str`" },        .{ "int", "`i64`" },      .{ "float", "`f64`" },     .{ "usize", "`i64`" },     .{ "f32", "`f64`" },
                .{ "List", "`Vec(T)`" },       .{ "Map", "`HashMap(K, V)`" }, .{ "Array", "`Vec(T)`" }, .{ "Bytes", "`Vec(u8)`" }, .{ "bytes", "`Vec(u8)`" }, .{ "void", "`unit`" },
                .{ "char", "`str` or `u32`" }, .{ "Set", "`HashSet(T)`" },    .{ "boolean", "`bool`" },
            }) |h| {
                if (std.mem.eql(u8, h[0], name.text)) break "; write " ++ h[1];
            } else "";
            s.diags.err("TYP_UNKNOWN", name.span, "there is no type `{s}`{s}", .{ name.text, hint });
            return null;
        };
        s.use(.{ .span = name.span, .def = s.symSpan(sym), .what = asUse(sym) });
        return sym;
    }

    pub fn asUse(sym: Sym) @FieldType(Use, "what") {
        return switch (sym) {
            .adt => |i| .{ .adt = i },
            .fn_ => |i| .{ .fn_ = i },
            .const_ => |i| .{ .const_ = i },
            .trait_ => |i| .{ .trait_ = i },
        };
    }

    pub fn isPub(s: *const Sema, sym: Sym) bool {
        return switch (sym) {
            .adt => |i| s.adts.items[i].decl.is_pub,
            .fn_ => |i| s.fns.items[i].is_pub,
            .const_ => |i| s.consts.items[i].decl.is_pub,
            .trait_ => |i| s.traits.items[i].decl.is_pub,
        };
    }

    pub fn effectSet(s: *Sema, list: []const ast.Effect, allow_any: bool) Effects {
        var out: Effects = 0;
        for (list) |e| {
            const bit = types.effect(e.text) orelse {
                s.diags.err("EFF_UNKNOWN", e.span, "there is no effect `{s}`; there are alloc, db, env, ffi, fs, io, net, panic, proc, rand, thread and time", .{e.text});
                continue;
            };
            if (bit == types.any_effect and !allow_any) {
                s.diags.err("EFF_ANY_PLACE", e.span, "`!any` is only for a parameter that is a function: `f: fn(T) !any -> U`", .{});
                continue;
            }
            if (out & bit != 0) s.diags.err("EFF_DUPLICATE", e.span, "`!{s}` is already there", .{e.text});
            out |= bit;
        }
        return out;
    }

    // ---- functions

    fn signature(s: *Sema, fun: *Fn, scope_in: Scope, self_default: Type) !void {
        var scope = scope_in;
        const f = fun.f;
        const params = try s.arena.alloc(Param, f.params.len);
        for (f.params, params, 0..) |p, *o, i| {
            scope.allow_any = true;
            const ty = if (p.ty) |t| s.resolve(scope, t) else self_default;
            if (p.ty == null and self_default == .hole) s.diags.err("PRS_PARAM_TYPE", p.name.span, "`self` needs a type here", .{});
            for (f.params[0..i]) |q| if (std.mem.eql(u8, q.name.text, p.name.text)) s.diags.err("NAM_DUPLICATE", p.name.span, "the parameter `{s}` is already there", .{p.name.text});
            o.* = .{ .name = p.name.text, .ty = if (ty == .hole) .err else ty, .is_mut = p.is_mut, .span = p.name.span };
        }
        if (params.len > 16) s.diags.err("TYP_TOO_MANY_PARAMS", f.sig_span, "sixteen parameters at most", .{});
        scope.allow_any = false;
        fun.params = params;
        fun.effects = s.effectSet(f.effects, false);
        fun.ret = if (f.ret) |r| s.resolve(scope, r) else .unit;
        fun.has_self = f.params.len > 0 and std.mem.eql(u8, f.params[0].name.text, "self");
    }

    fn resolveTrait(s: *Sema, id: u32) !void {
        const t = s.traits.items[id];
        const list = t.decl.kind.trait_.methods;
        const out = try s.arena.alloc(Fn, list.len);
        const self_type = s.types.get(.{ .param = .{ .name = "Self", .index = 0, .bounds = @as(u64, 1) << @intCast(@min(63, first_trait + id)) } });
        for (list, out) |*d, *o| {
            o.* = .{ .module = t.module, .name = d.name.text, .full_name = s.diags.print("{s}.{s}", .{ t.name, d.name.text }), .decl = d, .f = &d.kind.fn_, .is_pub = true };
            try s.signature(o, .{ .module = t.module, .self_type = self_type }, self_type);
            if (!o.has_self) s.diags.err("TRT_SELF", d.name.span, "a trait's method takes `self` first", .{});
            if (d.kind.fn_.type_params.len > 0) s.diags.err("TRT_GENERIC", d.name.span, "a trait's method cannot have type parameters", .{});
        }
        s.traits.items[id].methods = out;
    }

    fn resolveFns(s: *Sema, m: u32) !void {
        const pkg = s.package(m);
        for (0..s.fns.items.len) |i| {
            var fun = s.fns.items[i];
            if (fun.module != m or fun.self_type != .hole) continue;
            const f = fun.f;
            fun.type_params = try s.typeParams(m, f.type_params);
            const args = s.ownArgs(fun.type_params);
            var self_default: Type = .hole;
            if (f.owner) |o| self_default = try s.attach(m, o, fun, args, @intCast(i));
            try s.signature(&fun, .{ .module = m, .params = fun.type_params, .args = args, .self_type = self_default }, self_default);
            if (s.adtOf(self_default) != null and std.mem.eql(u8, fun.name, "show")) {
                // Values are shown in places that do not say so: in `"${x}"`, by `print`, in a failed `assert_eq`.
                const right = fun.params.len == 1 and !fun.params[0].is_mut and fun.ret == .str and fun.effects & ~types.effect("alloc").? == 0;
                if (!right and !s.anyErr(fun)) s.diags.err("TYP_SHOW", fun.decl.name.span, "`show` says how a value is printed, so it is always `fn {s}.show(self: {s}) !alloc -> str`; pick another name for anything else", .{ f.owner.?.text, s.showPlain(self_default) });
            }
            if ((f.trusted or fun.is_extern) and !pkg.trusted) s.diags.err("PKG_NOT_TRUSTED", fun.decl.name.span, "the package `{s}` uses `{s}`, which the program's squid.toml does not allow; add `trusted = true` to the dependency if you trust it", .{ pkg.name, if (f.trusted) "trusted" else "extern" });
            if (f.symbol) |x| {
                if (!isCName(x.text)) s.diags.err("FFI_SYMBOL", x.span, "C has no names like this; letters, digits and `_` work", .{}) else if (std.mem.startsWith(u8, x.text, "sq_") or std.mem.startsWith(u8, x.text, "sqx_")) s.diags.err("FFI_SYMBOL", x.span, "names that begin with `sq_` belong to Squid itself", .{});
            }
            if (fun.is_extern and !pkg.is_std) {
                if (fun.effects & types.effect("ffi").? == 0) s.diags.err("EFF_EXTERN_NEEDS_FFI", fun.decl.name.span, "an `extern fn` needs `!ffi`", .{});
                for (fun.params) |p| if (!(s.crossesC(p.ty) or p.ty == .str or s.isNumbers(p.ty)) or p.is_mut) s.diags.err("FFI_TYPE", p.span, "{s} cannot be passed to C; numbers, `bool`, `ptr`, structs of these, `str` and lists of numbers can", .{s.show(p.ty)});
                if (fun.ret != .unit and !s.crossesC(fun.ret)) s.diags.err("FFI_TYPE", f.sig_span, "C cannot return {s} here; numbers, `bool`, `ptr` and structs of these work", .{s.show(fun.ret)});
            }
            if (pkg.allowed) |ok| if (fun.effects & ~ok != 0) s.diags.err("PKG_EFFECT", fun.decl.name.span, "the package `{s}` may not use {s}; the program's squid.toml limits it", .{ pkg.name, s.showEffects(fun.effects & ~ok) });
            s.fns.items[i] = fun;
            if (fun.f.owner == null and std.mem.eql(u8, fun.name, "main") and m == s.root) s.main = @intCast(i);
        }
        for (s.modules[m].ast.decls) |*d| if (d.kind == .impl_) try s.resolveImpl(m, &d.kind.impl_, d);
    }

    /// What C has too: numbers, `bool`, `ptr`, and structs of nothing else.
    fn crossesC(s: *const Sema, t: Type) bool {
        if (t.isNumber() or t == .bool_ or t == .ptr or t == .err) return true;
        const o = s.adtOf(t) orelse return false;
        const a = s.adts.items[o.id];
        if (a.is_enum or o.args.len > 0 or a.fields.len == 0) return false;
        for (a.fields) |x| if (x.ty == t or !s.crossesC(x.ty)) return false;
        return true;
    }

    fn isNumbers(s: *const Sema, t: Type) bool {
        return switch (s.types.kind(t)) {
            .vec => |e| e.isNumber(),
            else => false,
        };
    }

    /// Whether C could have something of this name.
    fn isCName(x: []const u8) bool {
        if (x.len == 0 or std.ascii.isDigit(x[0])) return false;
        for (x) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
        return true;
    }

    /// Files `fn Owner.name` under its type. Returns what `self` is.
    fn attach(s: *Sema, m: u32, owner: ast.Name, fun: Fn, args: []const Type, id: u32) !Type {
        const nm = fun.decl.name;
        if (types.primitives.get(owner.text) != null or std.mem.eql(u8, owner.text, "Vec") or std.mem.eql(u8, owner.text, "HashMap")) {
            if (!s.isStd(m)) {
                s.diags.err("NAM_FOREIGN_METHOD", owner.span, "`{s}` is built in, so only the standard library adds methods to it; write a plain function", .{owner.text});
                return .err;
            }
            try s.core_methods.put(s.arena, fun.full_name, id);
            if (types.primitives.get(owner.text)) |p| return p;
            if (std.mem.eql(u8, owner.text, "Vec")) return if (args.len > 0) s.types.get(.{ .vec = args[0] }) else .hole;
            return if (args.len > 1) s.types.get(.{ .map = .{ .key = args[0], .value = args[1] } }) else .hole;
        }
        const sym = s.modules[m].names.get(owner.text) orelse {
            s.diags.err("TYP_UNKNOWN", owner.span, "there is no type `{s}` in this file; a method is declared next to its type", .{owner.text});
            return .err;
        };
        if (sym != .adt) {
            s.diags.err("TYP_UNKNOWN", owner.span, "`{s}` is not a struct or enum", .{owner.text});
            return .err;
        }
        const a = &s.adts.items[sym.adt];
        s.use(.{ .span = owner.span, .def = s.symSpan(sym), .what = .{ .adt = sym.adt } });
        if (a.variant(nm.text) != null or a.field(nm.text) != null) s.diags.err("NAM_DUPLICATE", nm.span, "`{s}` already has a {s} called `{s}`", .{ owner.text, if (a.is_enum) "variant" else "field", nm.text });
        const slot = try a.methods.getOrPut(s.arena, nm.text);
        if (slot.found_existing) s.diags.err("NAM_DUPLICATE", nm.span, "`{s}` already has a method `{s}`", .{ owner.text, nm.text });
        slot.value_ptr.* = id;
        if (a.type_params.len > args.len) return .hole;
        return s.types.get(.{ .adt = .{ .id = sym.adt, .args = args[0..a.type_params.len] } });
    }

    fn resolveImpl(s: *Sema, m: u32, im: *const ast.Impl, d: *const ast.Decl) !void {
        if (im.trait_module == null and std.mem.eql(u8, im.trait.text, "Show") and s.modules[m].names.get("Show") == null) {
            return s.diags.err("TRT_BUILT_IN", im.trait.span, "to say how a value is printed, write a method: `fn T.show(self: T) !alloc -> str {{ ... }}`", .{});
        }
        for ([_][]const u8{ "Eq", "Hash", "Ord" }) |b| if (im.trait_module == null and std.mem.eql(u8, im.trait.text, b) and s.modules[m].names.get(b) == null) {
            return s.diags.err("TRT_BUILT_IN", im.trait.span, "`{s}` comes by itself for every type that can have it; drop this `impl`", .{b});
        };
        const sym = s.findType(m, im.trait_module, im.trait) orelse return;
        if (sym != .trait_) return s.diags.err("TRT_NOT_A_TRAIT", im.trait.span, "`{s}` is not a trait", .{im.trait.text});
        const target = s.resolve(.{ .module = m }, im.target);
        if (target == .err) return;
        const trait = s.traits.items[sym.trait_];
        for (s.impls.items) |old| if (old.trait == sym.trait_ and old.target == target) return s.diags.err("TRT_DUPLICATE", d.name.span, "`{s}` is already implemented for {s}", .{ trait.name, s.show(target) });
        const ids = try s.arena.alloc(u32, trait.methods.len);
        @memset(ids, 0);
        for (im.methods) |*md| {
            const at = for (trait.methods, 0..) |t, i| {
                if (std.mem.eql(u8, t.name, md.name.text)) break i;
            } else {
                s.diags.err("TRT_EXTRA_METHOD", md.name.span, "the trait `{s}` has no method `{s}`", .{ trait.name, md.name.text });
                continue;
            };
            var fun: Fn = .{ .module = m, .name = md.name.text, .full_name = s.diags.print("{s}.{s}", .{ s.showPlain(target), md.name.text }), .decl = md, .f = &md.kind.fn_, .is_pub = true, .self_type = target };
            try s.signature(&fun, .{ .module = m, .self_type = target }, target);
            const want = trait.methods[at];
            const self_arg = [_]Type{target};
            var same = want.params.len == fun.params.len and s.types.subst(want.ret, &self_arg) == fun.ret;
            if (same) for (want.params, fun.params) |a, b| {
                if (s.types.subst(a.ty, &self_arg) != b.ty or a.is_mut != b.is_mut) same = false;
            };
            if (!same and !s.anyErr(fun)) s.diags.add(.{ .severity = .@"error", .code = "TRT_SIGNATURE", .span = md.name.span, .message = s.diags.print("`{s}` does not match the trait", .{md.name.text}), .notes = s.notes(&.{.{ .span = want.decl.name.span, .text = "the trait's method is here" }}) });
            if (fun.effects & ~want.effects != 0) s.diags.err("TRT_EFFECTS", md.name.span, "the trait does not allow {s} here, and code that uses the trait relies on that", .{s.showEffects(fun.effects & ~want.effects)});
            ids[at] = @intCast(s.fns.items.len);
            try s.fns.append(s.arena, fun);
        }
        for (trait.methods, ids) |t, i| if (i == 0) s.diags.err("TRT_MISSING_METHOD", d.name.span, "`{s}` for {s} lacks the method `{s}`", .{ trait.name, s.show(target), t.name });
        try s.impls.append(s.arena, .{ .trait = sym.trait_, .target = target, .methods = ids, .span = d.name.span });
    }

    fn anyErr(s: *Sema, f: Fn) bool {
        for (f.params) |p| if (s.types.mentions(p.ty, .err)) return true;
        return s.types.mentions(f.ret, .err);
    }

    // ---- questions about types

    pub fn adtOf(s: *const Sema, ty: Type) ?struct { id: u32, args: []const Type } {
        return switch (s.types.kind(ty)) {
            .adt => |a| .{ .id = a.id, .args = a.args },
            else => null,
        };
    }

    /// What a `Vec` or an array has in it.
    pub fn elemOf(s: *const Sema, ty: Type) ?Type {
        return switch (s.types.kind(ty)) {
            .vec => |e| e,
            .array => |a| a.elem,
            else => null,
        };
    }

    pub fn optionOf(s: *Sema, ty: Type) Type {
        return s.types.get(.{ .adt = .{ .id = s.option, .args = &.{ty} } });
    }

    pub fn resultOf(s: *Sema, ok: Type, e: Type) Type {
        return s.types.get(.{ .adt = .{ .id = s.result, .args = &.{ ok, e } } });
    }

    /// Whether every bound holds. Structural: a struct is as comparable as its fields are.
    pub fn satisfies(s: *Sema, ty: Type, bounds: u64) bool {
        var seen: std.AutoHashMapUnmanaged(Type, void) = .empty;
        var b = bounds;
        while (b != 0) : (b &= b - 1) {
            const bit = b & (~b + 1);
            if (bit >= 1 << first_trait) {
                if (!s.implements(ty, @intCast(@ctz(bit) - first_trait))) return false;
            } else {
                seen.clearRetainingCapacity();
                if (!s.structural(ty, bit, &seen)) return false;
            }
        }
        return true;
    }

    pub fn sampleable(s: *Sema, ty: Type) bool {
        var seen: std.AutoHashMapUnmanaged(Type, void) = .empty;
        return s.structural(ty, 0, &seen);
    }

    fn structural(s: *Sema, ty: Type, bit: u64, seen: *std.AutoHashMapUnmanaged(Type, void)) bool {
        switch (s.types.kind(ty)) {
            .simple => return switch (ty) {
                .err, .never, .hole => true,
                .ptr => bit == bound_show,
                .handle => bit != 0 and bit != bound_ord,
                .f64 => bit != bound_hash,
                .bool_, .unit => bit != bound_ord,
                else => true,
            },
            .param => |p| return p.bounds & bit != 0,
            .fn_ => return false,
            .vec => |e| return bit != bound_ord and s.structural(e, bit, seen),
            .array => |a| return bit != bound_ord and s.structural(a.elem, bit, seen),
            .map => |m| return bit != bound_ord and bit != bound_hash and s.structural(m.key, bit, seen) and s.structural(m.value, bit, seen),
            .adt => |a| {
                if (bit == bound_ord) return false;
                if ((seen.getOrPut(s.arena, ty) catch @panic("out of memory")).found_existing) return true;
                const d = &s.adts.items[a.id];
                if (bit == bound_show) if (d.methods.get("show")) |m| if (s.showTypes(m, ty) != null) return true;
                for (d.fields) |f| if (!s.structural(s.types.subst(f.ty, a.args), bit, seen)) return false;
                for (d.variants) |v| for (v.payload) |p| if (!s.structural(s.types.subst(p, a.args), bit, seen)) return false;
                return true;
            },
        }
    }

    pub fn whyNot(s: *Sema, ty: Type, bounds: u64) []const u8 {
        if (bounds & bound_ord != 0 and !s.satisfies(ty, bound_ord)) return "only numbers and `str` have an order; compare a field, or use `sort_by_key`";
        if (bounds & bound_hash != 0 and !s.satisfies(ty, bound_hash)) return "it holds an `f64`, a map, a function or a shared object, whose hash could change";
        if (bounds & bound_eq != 0 and !s.satisfies(ty, bound_eq)) return "it holds a function or a shared object, which cannot be compared";
        if (bounds & bound_show != 0 and !s.satisfies(ty, bound_show)) return "it holds a function, which cannot be shown";
        var b = bounds >> first_trait;
        while (b != 0) : (b &= b - 1) {
            const i: u32 = @ctz(b);
            if (!s.implements(ty, i)) return s.diags.print("there is no `impl {s} for {s}`", .{ s.traits.items[i].name, s.showPlain(ty) });
        }
        return "";
    }

    fn implements(s: *Sema, ty: Type, trait: u32) bool {
        if (ty == .err) return true;
        if (s.types.kind(ty) == .param) return s.types.kind(ty).param.bounds & (@as(u64, 1) << @intCast(first_trait + trait)) != 0;
        for (s.impls.items) |im| if (im.trait == trait and im.target == ty) return true;
        return false;
    }

    // ---- instances

    /// The type arguments with which the `show` that a type declares fits a value of type `ty`. Its own type parameters can be in another order than
    /// those of the type, and it can be for some of its types only, as in `fn Pair.show(self: Pair(str, i64))`.
    pub fn showTypes(s: *Sema, show_: u32, ty: Type) ?[]const Type {
        const f = s.fns.items[show_];
        if (f.params.len != 1) return null;
        const slots = s.arena.alloc(Type, f.type_params.len) catch @panic("out of memory");
        @memset(slots, .hole);
        s.types.infer(f.params[0].ty, ty, slots);
        if (std.mem.indexOfScalar(Type, slots, .hole) != null or s.types.subst(f.params[0].ty, slots) != ty) return null;
        return slots;
    }

    pub fn inst(s: *Sema, fn_: u32, args: []const Type) u32 {
        const key = s.diags.print("{d}:{any}", .{ fn_, args });
        const found = s.inst_index.getOrPut(s.arena, key) catch @panic("out of memory");
        if (!found.found_existing) {
            found.value_ptr.* = @intCast(s.insts.items.len);
            s.insts.append(s.arena, .{ .fn_ = fn_, .args = s.arena.dupe(Type, args) catch @panic("out of memory") }) catch @panic("out of memory");
        }
        return found.value_ptr.*;
    }

    // ---- text

    pub fn show(s: *Sema, ty: Type) []const u8 {
        const text = s.showPlain(ty);
        return if (text.len > 300) s.diags.print("`{s}...`", .{text[0..200]}) else s.diags.print("`{s}`", .{text});
    }

    pub fn showPlain(s: *Sema, ty: Type) []const u8 {
        var out: std.Io.Writer.Allocating = .init(s.arena);
        s.writeType(&out.writer, ty) catch @panic("out of memory");
        return out.written();
    }

    fn writeType(s: *Sema, w: *std.Io.Writer, ty: Type) std.Io.Writer.Error!void {
        switch (s.types.kind(ty)) {
            .simple => try w.writeAll(switch (ty) {
                .bool_ => "bool",
                .hole => "_",
                .err => "?",
                else => @tagName(ty),
            }),
            .param => |p| try w.writeAll(p.name),
            .vec => |e| {
                try w.writeAll("Vec(");
                try s.writeType(w, e);
                try w.writeByte(')');
            },
            .array => |a| {
                try w.writeByte('[');
                try s.writeType(w, a.elem);
                try w.print("; {d}]", .{a.len});
            },
            .map => |m| {
                try w.writeAll("HashMap(");
                try s.writeType(w, m.key);
                try w.writeAll(", ");
                try s.writeType(w, m.value);
                try w.writeByte(')');
            },
            .adt => |a| {
                try w.writeAll(s.adts.items[a.id].name);
                if (a.args.len > 0) {
                    try w.writeByte('(');
                    for (a.args, 0..) |x, i| {
                        if (i > 0) try w.writeAll(", ");
                        try s.writeType(w, x);
                    }
                    try w.writeByte(')');
                }
            },
            .fn_ => |f| {
                try w.writeAll("fn(");
                for (f.params, 0..) |p, i| {
                    if (i > 0) try w.writeAll(", ");
                    if (p.is_mut) try w.writeAll("mut ");
                    try s.writeType(w, p.ty);
                }
                try w.writeByte(')');
                if (f.effects != 0) {
                    try w.writeByte(' ');
                    try w.writeAll(s.showEffects(f.effects));
                }
                if (f.ret != .unit) {
                    try w.writeAll(" -> ");
                    try s.writeType(w, f.ret);
                }
            },
        }
    }

    pub fn showEffects(s: *Sema, e: Effects) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (types.effect_names, 0..) |n, i| if (e & (@as(Effects, 1) << @intCast(i)) != 0) {
            if (out.items.len > 0) out.append(s.arena, ' ') catch @panic("out of memory");
            out.append(s.arena, '!') catch @panic("out of memory");
            out.appendSlice(s.arena, n) catch @panic("out of memory");
        };
        if (e & types.any_effect != 0) out.appendSlice(s.arena, if (out.items.len > 0) " !any" else "!any") catch @panic("out of memory");
        return out.items;
    }

    /// `fn load(path: str, mut stats: Stats) !fs -> Result(Vec(Flight), Error)`
    pub fn showSignature(s: *Sema, f: *const Fn) []const u8 {
        var out: std.Io.Writer.Allocating = .init(s.arena);
        s.writeSignature(&out.writer, f) catch @panic("out of memory");
        return out.written();
    }

    fn writeSignature(s: *Sema, w: *std.Io.Writer, f: *const Fn) !void {
        try w.print("fn {s}", .{f.full_name});
        if (f.type_params.len > 0) {
            try w.writeByte('<');
            for (f.type_params, 0..) |p, i| {
                if (i > 0) try w.writeAll(", ");
                try w.writeAll(p.name);
                var first = true;
                for ([_][]const u8{ "Hash", "Ord", "Eq", "Show" }, [_]u64{ bound_hash, bound_ord, bound_eq, bound_show }) |n, b| if (p.bounds & b != 0) {
                    if (b == bound_eq and p.bounds & (bound_hash | bound_ord) != 0) continue;
                    try w.writeAll(if (first) ": " else " + ");
                    try w.writeAll(n);
                    first = false;
                };
                for (s.traits.items, 0..) |t, j| if (p.bounds & (@as(u64, 1) << @intCast(@min(63, first_trait + j))) != 0) {
                    try w.writeAll(if (first) ": " else " + ");
                    try w.writeAll(t.name);
                    first = false;
                };
            }
            try w.writeByte('>');
        }
        try w.writeByte('(');
        for (f.params, 0..) |p, i| {
            if (i > 0) try w.writeAll(", ");
            if (p.is_mut) try w.writeAll("mut ");
            if (i == 0 and f.has_self) try w.writeAll("self") else {
                try w.print("{s}: ", .{p.name});
                try s.writeType(w, p.ty);
            }
        }
        try w.writeByte(')');
        if (f.effects != 0) try w.print(" {s}", .{s.showEffects(f.effects)});
        if (f.ret != .unit) {
            try w.writeAll(" -> ");
            try s.writeType(w, f.ret);
        }
    }
};
