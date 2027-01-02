//! Checks bodies and turns them into the typed tree.
const std = @import("std");
const ast = @import("ast.zig");
const types = @import("types.zig");
const tir = @import("tir.zig");
const constants = @import("constants.zig");
const sema = @import("sema.zig");
const Type = types.Type;
const Effects = types.Effects;
const Span = ast.Span;
const Sema = sema.Sema;
const Node = tir.Node;

pub fn all(s: *Sema) !void {
    for (0..s.consts.items.len) |i| constant(s, @intCast(i), null);
    // Generic code is checked by itself first, so that mistakes show even when nobody uses it.
    const count = s.fns.items.len;
    for (0..count) |i| {
        const f = s.fns.items[i];
        if (f.is_extern) continue;
        if (f.type_params.len == 0) {
            _ = s.inst(@intCast(i), &.{});
        } else _ = function(s, @intCast(i), s.ownArgs(f.type_params), true);
    }
    for (0..s.adts.items.len) |i| defaults(s, @intCast(i));
    for (0..s.tests.items.len) |i| {
        const t = s.tests.items[i];
        const ret = s.resultOf(.unit, s.error_);
        var c: Ctx = .{ .s = s, .module = t.module, .ret = ret, .is_test = true };
        const d = t.decl.kind.test_;
        c.push();
        const params = c.list(u32, d.params.len);
        for (d.params, params) |p, *id| {
            const ty = c.resolve(p.ty.?);
            if (p.is_mut or !s.sampleable(ty)) s.diags.err("TYP_SAMPLE", p.name.span, "test inputs must be immutable values without functions, pointers or handles", .{});
            id.* = c.declare(p.name.text, ty, .param, p.name.span);
        }
        const pre = c.list(*const Node, d.contracts.len);
        for (d.contracts, pre) |k, *n| {
            c.push();
            c.in_contract = true;
            n.* = c.expect(k.expr, .bool_);
            c.in_contract = false;
            c.pop();
            if (c.effects != 0) s.diags.err("CTR_EFFECT", k.span, "a contract cannot have effects; this one uses {s}", .{s.showEffects(c.effects)});
            c.effects = 0;
        }
        const body = c.fnBody(d.body, ret, true);
        c.pop();
        const checked = c.finish(s.diags.print("test \"{s}\"", .{t.title}), params, body);
        checked.requires = pre;
        s.tests.items[i].body = checked;
    }
    if (s.main) |m| mainSignature(s, m);
    var done: usize = 0;
    while (done < s.insts.items.len) : (done += 1) {
        const in = s.insts.items[done];
        if (s.fns.items[in.fn_].is_extern) continue;
        const deep = for (in.args) |t| {
            if (s.types.depth(t) > sema.max_depth) break true;
        } else false;
        if (deep or done > 20000) {
            const f = s.fns.items[in.fn_];
            s.diags.err("TYP_ENDLESS_GENERIC", f.decl.name.span, "`{s}` needs ever new versions of itself", .{f.full_name});
            break;
        }
        ensure(s, @intCast(done));
    }
    // Written out in a signature, or in a function that nobody called.
    if (s.types.too_big and s.diags.errors == 0) s.diags.err("TYP_TOO_BIG", .{ .file = s.modules[s.root].file, .start = 0, .end = 0 }, "a type here has more than 2,000 parts", .{});
    if (s.diags.errors == 0) constants.cycles(s);
}

/// Checks an instance unless that is done. The backend asks for some late, such as `show`.
pub fn ensure(s: *Sema, id: u32) void {
    const in = s.insts.items[id];
    if (in.body != null or s.fns.items[in.fn_].is_extern) return;
    const body = function(s, in.fn_, in.args, false);
    s.insts.items[id].body = body;
}

fn mainSignature(s: *Sema, m: u32) void {
    const f = s.fns.items[m];
    const ok = f.ret == .unit or f.ret == .i64 or f.ret == .err or f.ret == .never or
        (s.adtOf(f.ret) != null and s.adtOf(f.ret).?.id == s.result and (s.adtOf(f.ret).?.args[0] == .unit or s.adtOf(f.ret).?.args[0] == .i64) and s.satisfies(s.adtOf(f.ret).?.args[1], sema.bound_show));
    if (f.params.len != 0 or f.type_params.len != 0 or !ok)
        s.diags.err("TYP_MAIN", f.decl.name.span, "`main` takes nothing and returns nothing, `i64` (the exit code), or `Result(unit)`; arguments come from `env.args()`", .{});
}

fn constant(s: *Sema, id: u32, from: ?Span) void {
    const k = s.consts.items[id];
    if (k.state == .done) return;
    if (k.state == .busy) {
        s.bad_constants = true;
        s.diags.err("CST_CYCLE", from orelse k.decl.name.span, "the constant `{s}` depends on itself", .{k.name});
        s.consts.items[id].ty = .err;
        return;
    }
    s.consts.items[id].state = .busy;
    const errors = s.diags.errors;
    const d = k.decl.kind.const_;
    const want: Type = if (d.ty) |t| s.resolve(.{ .module = k.module }, t) else .hole;
    if (d.ty != null) s.consts.items[id].ty = want;
    var c: Ctx = .{ .s = s, .module = k.module, .ret = .hole, .is_const = true };
    c.push();
    const node = c.expect(d.value, want);
    c.pop();
    const bad = c.effects & ~types.effect("alloc").?;
    if (bad != 0) s.diags.err("CST_EFFECT", c.effectSpan(bad), "a constant cannot use {s}: {s} does", .{ s.showEffects(bad), c.effectWhy(bad) });
    s.consts.items[id].ty = if (want != .hole and want != .err) want else node.ty;
    s.consts.items[id].body = c.finish(k.name, &.{}, node);
    s.consts.items[id].state = .done;
    if (s.diags.errors > errors) s.bad_constants = true;
}

fn defaults(s: *Sema, id: u32) void {
    const a = s.adts.items[id];
    if (a.looked_at) return;
    s.adts.items[id].looked_at = true;
    s.rounds += 1;
    s.adts.items[id].round = s.rounds;
    const args = s.ownArgs(a.type_params);
    for (a.fields) |f| if (f.default) |e| alone(s, &a, f, e, args);
}

/// The default of a field that a struct literal leaves out, by itself before that use of it. The round above is
/// nearly always through by then. It is not for a struct that is made inside one of its own defaults, and what a
/// method means in a default has to be settled by the default itself and not by who uses it.
fn needed(s: *Sema, id: u32, field: usize) void {
    const a = s.adts.items[id];
    const f = a.fields[field];
    if (s.alone.contains(f.default.?)) return;
    s.needed.append(s.arena, .{ .default = f.default.?, .round = a.round }) catch @panic("out of memory");
    alone(s, &a, f, f.default.?, s.ownArgs(a.type_params));
}

fn alone(s: *Sema, a: *const sema.Adt, f: sema.Field, e: *const ast.Expr, args: []const Type) void {
    if ((s.alone.getOrPut(s.arena, e) catch @panic("out of memory")).found_existing) return;
    const open = s.open_defaults;
    s.open_defaults = .empty;
    defer s.open_defaults = open;
    var c: Ctx = .{ .s = s, .module = a.module, .ret = .hole, .tparams = a.type_params, .targs = args, .is_const = true };
    c.push();
    _ = c.expect(e, f.ty);
    const bad = c.effects & ~types.effect("alloc").?;
    if (bad != 0) s.diags.err("CST_EFFECT", c.effectSpan(bad), "a default cannot use {s}: {s} does", .{ s.showEffects(bad), c.effectWhy(bad) });
}

fn function(s: *Sema, id: u32, args: []const Type, generic: bool) ?*const tir.Body {
    const info = s.fns.items[id];
    const f = info.f;
    const block = f.body orelse return null;
    const ret = s.types.subst(info.ret, args);
    var c: Ctx = .{ .s = s, .module = info.module, .ret = ret, .tparams = info.type_params, .targs = args, .generic = generic, .fn_id = id };
    if (info.self_type != .hole) c.self_type = info.self_type else if (f.owner != null and info.params.len > 0 and info.has_self) c.self_type = s.types.subst(info.params[0].ty, args);
    c.push();
    const params = s.arena.alloc(u32, info.params.len) catch @panic("out of memory");
    for (info.params, params) |p, *o| o.* = c.declare(p.name, s.types.subst(p.ty, args), if (p.is_mut) .param_mut else .param, p.span);

    var requires: std.ArrayList(*const Node) = .empty;
    var ensures: std.ArrayList(*const Node) = .empty;
    var result_local: ?u32 = null;
    for (f.contracts) |k| {
        const before = c.effects;
        c.push();
        if (k.ensures and ret != .unit) {
            if (result_local == null) result_local = c.newLocal("result", ret, .result, k.span);
            c.scope().names.append(s.arena, .{ .name = "result", .local = result_local.? }) catch @panic("out of memory");
        }
        c.in_contract = true;
        c.in_ensures = k.ensures;
        const e = c.expect(k.expr, .bool_);
        c.in_contract = false;
        c.in_ensures = false;
        c.pop();
        if (c.effects != before) s.diags.err("CTR_EFFECT", k.span, "a contract cannot have effects; this one uses {s}", .{s.showEffects(c.effects & ~before)});
        c.effects = before;
        (if (k.ensures) &ensures else &requires).append(s.arena, e) catch @panic("out of memory");
    }
    const body = c.fnBody(block, ret, false);
    c.pop();
    if (generic or info.type_params.len == 0) c.reportEffects(info);
    const out = c.finish(info.full_name, params, body);
    const b = s.arena.create(tir.Body) catch @panic("out of memory");
    b.* = out.*;
    b.proved = f.proved;
    b.snapshots = c.snapshots.items;
    b.requires = requires.items;
    b.ensures = ensures.items;
    b.result_local = result_local;
    return b;
}

const NameEntry = struct { name: []const u8, local: u32 };
const Scope = struct { names: std.ArrayList(NameEntry) = .empty };

const Loop = struct { has_break: bool = false };

const EffectSite = struct { span: Span, why: []const u8 };

const Ctx = struct {
    s: *Sema,
    /// Types written at calls that are being checked.
    given: std.ArrayList(struct { span: Span, types: []const *const ast.TypeExpr, used: bool = false }) = .empty,
    module: u32,
    ret: Type,
    tparams: []const sema.TypeParam = &.{},
    targs: []const Type = &.{},
    self_type: Type = .hole,
    generic: bool = false,
    fn_id: ?u32 = null,
    is_test: bool = false,
    is_const: bool = false,
    in_contract: bool = false,
    in_ensures: bool = false,
    read_only: usize = 0,
    snapshots: std.ArrayList(tir.Snapshot) = .empty,
    in_defer: bool = false,
    parent: ?*Ctx = null,
    locals: std.ArrayList(tir.Local) = .empty,
    scopes: std.ArrayList(Scope) = .empty,
    loops: std.ArrayList(Loop) = .empty,
    captures: std.ArrayList(tir.Capture) = .empty,
    /// How much work the check of one `match` was so far.
    match_steps: u32 = 0,
    effects: Effects = 0,
    sites: [16]EffectSite = undefined,

    // ---- plumbing

    fn node(c: *Ctx, ty: Type, span: Span, kind: Node.Kind) *const Node {
        const n = c.s.arena.create(Node) catch @panic("out of memory");
        n.* = .{ .ty = ty, .span = span, .kind = kind };
        return n;
    }

    /// Checking a generic function for one use: `T` may turn out to be `unit`, which is no mistake.
    fn isInstance(c: *const Ctx) bool {
        return c.targs.len > 0 and !c.generic;
    }

    fn bad(c: *Ctx, span: Span) *const Node {
        return c.node(.err, span, .bad);
    }

    fn fail(c: *Ctx, code: []const u8, span: Span, comptime fmt: []const u8, args: anytype) *const Node {
        c.s.diags.err(code, span, fmt, args);
        return c.bad(span);
    }

    fn list(c: *Ctx, comptime T: type, n: usize) []T {
        return c.s.arena.alloc(T, n) catch @panic("out of memory");
    }

    fn scope(c: *Ctx) *Scope {
        return &c.scopes.items[c.scopes.items.len - 1];
    }

    fn push(c: *Ctx) void {
        c.scopes.append(c.s.arena, .{}) catch @panic("out of memory");
    }

    fn pop(c: *Ctx) void {
        const sc = c.scopes.pop().?;
        for (sc.names.items) |e| {
            const l = c.locals.items[e.local];
            if (l.used or l.kind == .param or l.kind == .param_mut or l.kind == .result or e.name[0] == '_') continue;
            c.s.diags.add(.{
                .severity = .@"error",
                .code = "TYP_UNUSED_BINDING",
                .span = l.span,
                .message = c.s.diags.print("`{s}` is never read", .{e.name}),
                .fix = if (l.written) null else .{ .span = .{ .file = l.span.file, .start = l.span.start, .end = l.span.start }, .text = "_" },
            });
        }
    }

    fn newLocal(c: *Ctx, name: []const u8, ty: Type, kind: tir.LocalKind, span: Span) u32 {
        const id: u32 = @intCast(c.locals.items.len);
        c.locals.append(c.s.arena, .{ .name = name, .ty = ty, .kind = kind, .span = span }) catch @panic("out of memory");
        c.s.use(.{ .span = span, .def = span, .what = .{ .value = .{ .name = name, .ty = ty } } });
        return id;
    }

    fn declare(c: *Ctx, name: []const u8, ty: Type, kind: tir.LocalKind, span: Span) u32 {
        const id = c.newLocal(name, ty, kind, span);
        if (std.mem.eql(u8, name, "_")) return id;
        for (c.scope().names.items) |e| if (std.mem.eql(u8, e.name, name)) {
            c.s.diags.add(.{ .severity = .@"error", .code = "TYP_SHADOWED_BINDING", .span = span, .message = c.s.diags.print("`{s}` already exists in this block; assign to it with `{s} = ...`, or pick another name", .{ name, name }), .notes = c.s.notes(&.{.{ .span = c.locals.items[e.local].span, .text = "it is declared here" }}) });
            break;
        };
        c.scope().names.append(c.s.arena, .{ .name = name, .local = id }) catch @panic("out of memory");
        return id;
    }

    /// A variable of this function, or of one around it, which is then captured by value.
    fn lookup(c: *Ctx, name: []const u8) ?u32 {
        var i = c.scopes.items.len;
        while (i > 0) {
            i -= 1;
            const names = c.scopes.items[i].names.items;
            var j = names.len;
            while (j > 0) {
                j -= 1;
                if (std.mem.eql(u8, names[j].name, name)) return names[j].local;
            }
        }
        const p = c.parent orelse return null;
        const outer = p.lookup(name) orelse return null;
        return c.capture(p, outer);
    }

    fn snapshot(c: *Ctx, name: []const u8) ?u32 {
        if (c.parent) |p| return c.capture(p, p.snapshot(name) orelse return null);
        return c.remember(c.oldParam(name) orelse return null, null, "");
    }

    fn oldParam(c: *Ctx, name: []const u8) ?u32 {
        if (!c.in_ensures or std.mem.eql(u8, name, "_")) return null;
        for (c.locals.items, 0..) |l, i| if ((l.kind == .param or l.kind == .param_mut) and std.mem.eql(u8, name, l.name)) return @intCast(i);
        return null;
    }

    fn remember(c: *Ctx, outer: u32, value: ?*const Node, path_: []const u8) u32 {
        for (c.snapshots.items) |k| if (k.outer == outer and std.mem.eql(u8, k.path, path_)) return k.inner;
        const l = c.locals.items[outer];
        const id: u32 = @intCast(c.locals.items.len);
        c.locals.append(c.s.arena, .{ .name = l.name, .ty = if (value) |v| v.ty else l.ty, .kind = .result, .span = l.span }) catch @panic("out of memory");
        c.snapshots.append(c.s.arena, .{ .outer = outer, .inner = id, .value = value, .path = path_ }) catch @panic("out of memory");
        return id;
    }

    /// `old(x).a` and `old(x).a.len()` keep that part alone. If all of `x` were held, the first change to it would copy it.
    fn oldPart(c: *Ctx, e: *const ast.Expr) ?*const Node {
        var steps: std.ArrayList(ast.Name) = .empty;
        var at = e;
        var counted: ?ast.Name = null;
        if (at.kind == .call and at.kind.call.callee.kind == .field and at.kind.call.args.len == 0 and at.kind.call.types.len == 0) {
            const f = at.kind.call.callee.kind.field;
            if (!std.mem.eql(u8, f.name.text, "len")) return null;
            counted = f.name;
            at = f.obj;
        }
        while (at.kind == .field) : (at = at.kind.field.obj) steps.append(c.s.arena, at.kind.field.name) catch @panic("out of memory");
        if (at.kind != .call or (counted == null and steps.items.len == 0)) return null;
        const k = at.kind.call;
        if (k.callee.kind != .ident or !std.mem.eql(u8, k.callee.kind.ident, "old")) return null;
        if (k.types.len != 0 or k.args.len != 1 or k.args[0].is_mut or k.args[0].expr.kind != .ident) return null;
        std.mem.reverse(ast.Name, steps.items);
        const id = c.snapshotPart(k.args[0].expr.kind.ident, steps.items, counted, e.span) orelse return null;
        return c.node(c.locals.items[id].ty, e.span, .{ .local = id });
    }

    fn snapshotPart(c: *Ctx, name: []const u8, steps: []const ast.Name, counted: ?ast.Name, span: Span) ?u32 {
        if (c.parent) |p| return c.capture(p, p.snapshotPart(name, steps, counted, span) orelse return null);
        const s = c.s;
        const outer = c.oldParam(name) orelse return null;
        var ty = c.locals.items[outer].ty;
        var path_: []const u8 = "";
        for (steps) |step| {
            const a = s.adtOf(ty) orelse return null;
            const d = &s.adts.items[a.id];
            ty = s.types.subst(d.fields[d.field(step.text) orelse return null].ty, a.args);
            path_ = s.diags.print("{s}.{s}", .{ path_, step.text });
        }
        if (counted != null and ty != .str and s.elemOf(ty) == null and s.types.kind(ty) != .map) return null;
        var n = c.node(c.locals.items[outer].ty, span, .{ .local = outer });
        for (steps) |step| n = c.fieldOf(n, step, span);
        if (counted) |m| {
            path_ = s.diags.print("{s}.len()", .{path_});
            n = c.methodCall(n, null, m, &.{}, .hole, span);
        }
        return c.remember(outer, n, path_);
    }

    fn capture(c: *Ctx, p: *Ctx, outer: u32) u32 {
        for (c.captures.items) |k| if (k.outer == outer) return k.inner;
        p.locals.items[outer].used = true;
        const l = p.locals.items[outer];
        const inner: u32 = @intCast(c.locals.items.len);
        c.locals.append(c.s.arena, .{ .name = l.name, .ty = l.ty, .kind = .captured, .span = l.span, .used = true }) catch @panic("out of memory");
        c.captures.append(c.s.arena, .{ .outer = outer, .inner = inner }) catch @panic("out of memory");
        return inner;
    }

    fn hasLocal(c: *Ctx, name: []const u8) bool {
        for (c.scopes.items) |sc| for (sc.names.items) |e| if (std.mem.eql(u8, e.name, name)) return true;
        return if (c.parent) |p| p.hasLocal(name) else false;
    }

    fn finish(c: *Ctx, name: []const u8, params: []const u32, body: *const Node) *tir.Body {
        const b = c.s.arena.create(tir.Body) catch @panic("out of memory");
        b.* = .{ .name = name, .locals = c.locals.items, .params = params, .captures = c.captures.items, .ret = c.ret, .body = body };
        return b;
    }

    /// Whether each length in it is something else than a variable, which could have the name of a constant.
    fn fixed(c: *Ctx, t: *const ast.TypeExpr) bool {
        return switch (t.kind) {
            .named => |n| for (n.args) |x| {
                if (!c.fixed(x)) break false;
            } else true,
            .fn_ => |f| for (f.params) |p| {
                if (!c.fixed(p.ty)) break false;
            } else if (f.ret) |r| c.fixed(r) else true,
            .array => |a| c.fixedLen(a.len) and c.fixed(a.elem),
        };
    }

    fn fixedLen(c: *Ctx, e: *const ast.Expr) bool {
        if (e.kind != .ident) return true;
        c.locals.items[c.lookup(e.kind.ident) orelse return true].used = true;
        _ = c.s.noLength(e.span);
        return false;
    }

    fn resolve(c: *Ctx, t: *const ast.TypeExpr) Type {
        if (!c.fixed(t)) return .err;
        return c.s.resolve(.{ .module = c.module, .params = c.tparams, .args = c.targs, .self_type = c.self_type }, t);
    }

    // ---- effects

    fn addEffects(c: *Ctx, e: Effects, span: Span, why: []const u8) void {
        const new = e & ~c.effects;
        if (new == 0) return;
        for (0..16) |i| if (new & (@as(Effects, 1) << @intCast(i)) != 0) {
            c.sites[i] = .{ .span = span, .why = why };
        };
        c.effects |= new;
    }

    fn alloc(c: *Ctx, span: Span, why: []const u8) void {
        c.addEffects(types.effect("alloc").?, span, why);
    }

    fn effectSpan(c: *Ctx, e: Effects) Span {
        return c.sites[@ctz(e)].span;
    }

    fn effectWhy(c: *Ctx, e: Effects) []const u8 {
        return c.sites[@ctz(e)].why;
    }

    fn reportEffects(c: *Ctx, info: sema.Fn) void {
        const used = c.effects & ~types.any_effect;
        const absent = used & ~info.effects;
        const nm = info.decl.name;
        if (absent != 0 and !info.f.trusted) {
            var notes: std.ArrayList(@import("diag.zig").Note) = .empty;
            for (0..types.effect_names.len) |i| if (absent & (@as(Effects, 1) << @intCast(i)) != 0) {
                notes.append(c.s.arena, .{ .span = c.sites[i].span, .text = c.s.diags.print("`!{s}` comes from {s}", .{ types.effect_names[i], c.sites[i].why }) }) catch @panic("out of memory");
            };
            const at: Span = .{ .file = nm.span.file, .start = info.f.effects_end, .end = info.f.effects_end };
            c.s.diags.add(.{
                .severity = .@"error",
                .code = "EFF_MISSING",
                .span = nm.span,
                .message = c.s.diags.print("`{s}` uses {s} but its signature does not say so", .{ info.full_name, c.s.showEffects(absent) }),
                .notes = notes.items,
                .fix = .{ .span = at, .text = c.s.diags.print(" {s}", .{c.s.showEffects(absent)}) },
            });
        }
        const idle = info.effects & ~used;
        // A trait's method may promise more than one type needs.
        if (idle != 0 and !info.f.trusted and info.self_type == .hole and c.s.diags.errors == 0) for (info.f.effects) |e| {
            const bit = types.effect(e.text) orelse continue;
            if (bit & idle != 0) c.s.diags.add(.{ .severity = .warning, .code = "EFF_UNUSED", .span = e.span, .message = c.s.diags.print("`{s}` never uses `!{s}`", .{ info.full_name, e.text }), .fix = .{ .span = .{ .file = e.span.file, .start = e.span.start - 1, .end = e.span.end }, .text = "" } });
        };
    }

    // ---- fitting types together

    fn assignable(c: *Ctx, from: Type, to: Type) bool {
        if (from == to or from == .err or to == .err or from == .never or to == .hole) return true;
        const t = &c.s.types;
        if (t.mentions(from, .err) or t.mentions(to, .err)) return true;
        const a = t.kind(from);
        const b = t.kind(to);
        if (a == .fn_ and b == .fn_) {
            if (a.fn_.params.len != b.fn_.params.len) return false;
            for (a.fn_.params, b.fn_.params) |p, q| if (p.is_mut != q.is_mut or !(p.ty == q.ty or (t.mentions(q.ty, .hole) and c.assignable(p.ty, q.ty)))) return false;
            if (a.fn_.effects & ~b.fn_.effects != 0 and b.fn_.effects & types.any_effect == 0) return false;
            return a.fn_.ret == b.fn_.ret or a.fn_.ret == .never or (t.mentions(b.fn_.ret, .hole) and c.assignable(a.fn_.ret, b.fn_.ret));
        }
        if (t.mentions(to, .hole)) {
            // Only the known parts can disagree.
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            return switch (a) {
                .vec => c.assignable(a.vec, b.vec),
                .array => a.array.len == b.array.len and c.assignable(a.array.elem, b.array.elem),
                .map => c.assignable(a.map.key, b.map.key) and c.assignable(a.map.value, b.map.value),
                .adt => blk: {
                    if (a.adt.id != b.adt.id) break :blk false;
                    for (a.adt.args, b.adt.args) |x, y| if (!c.assignable(x, y)) break :blk false;
                    break :blk true;
                },
                else => false,
            };
        }
        return false;
    }

    fn mismatch(c: *Ctx, n: *const Node, want: Type) *const Node {
        const s = c.s;
        const got = n.ty;
        var hint: []const u8 = "";
        if (want == .unit) {
            if (s.adtOf(got)) |a| if (a.id == s.result) return c.fail("TYP_UNUSED_RESULT", n.span, "this can fail and nothing looks at the error; use `?`, `match`, or `let _ = ...` to ignore it", .{});
            return c.fail("TYP_UNUSED_VALUE", n.span, "this value ({s}) is not used; write `let _ = ...` to drop it", .{s.show(got)});
        }
        if (s.adtOf(got)) |a| {
            if (a.id == s.result and c.assignable(a.args[0], want)) hint = "; `?` passes the error on, `??` gives a default";
            if (a.id == s.option and c.assignable(a.args[0], want)) hint = "; `??` gives a default, `if let .some(x) = ...` looks inside";
        }
        if (s.adtOf(want)) |a| {
            if (a.id == s.option and c.assignable(got, a.args[0])) hint = "; wrap it: `.some(...)`";
            if (a.id == s.result and c.assignable(got, a.args[0])) hint = "; wrap it: `.ok(...)`";
        }
        if (got.isNumber() and want.isNumber()) hint = s.diags.print("; convert it with `.to_{s}()`", .{@tagName(want)});
        if (want == .str and got != .unit and hint.len == 0) hint = "; put it in a string: `\"${...}\"`";
        if (got == .unit and hint.len == 0) hint = "; it has no value";
        const a = s.types.kind(got);
        const b = s.types.kind(want);
        if (a == .array and b == .vec and c.assignable(a.array.elem, b.vec)) hint = if (n.kind == .repeat) "; write `Vec.filled(n, x)`" else "; `.to_vec()` makes a `Vec` of it";
        if (a == .vec and b == .array and c.assignable(a.vec, b.array.elem)) hint = s.diags.print("; say so where the list is made: `let x: {s} = [...]`", .{s.showPlain(want)});
        if (a == .fn_ and b == .fn_ and a.fn_.effects & ~b.fn_.effects != 0) hint = s.diags.print("; the function uses {s}, which this place does not allow", .{s.showEffects(a.fn_.effects & ~b.fn_.effects)});
        return c.fail("TYP_MISMATCH", n.span, "expected {s}, found {s}{s}", .{ s.show(want), s.show(got), hint });
    }

    fn fit(c: *Ctx, n: *const Node, want: Type) *const Node {
        if (want == .hole or c.assignable(n.ty, want)) return n;
        return c.mismatch(n, want);
    }

    fn expect(c: *Ctx, e: *const ast.Expr, want: Type) *const Node {
        return c.fit(c.expr(e, want), want);
    }

    /// A part of something bigger, which has to be there: not a `return` or `panic`.
    fn part(c: *Ctx, n: *const Node) *const Node {
        if (n.ty != .never) return n;
        return c.fail("FLW_NEVER_HERE", n.span, "this never gives a value, so what is around it would not run; make it a statement of its own", .{});
    }

    /// The type of a value that must be known by now.
    fn settled(c: *Ctx, n: *const Node) *const Node {
        if (!c.s.types.mentions(n.ty, .hole)) return n;
        return c.fail("TYP_CANNOT_INFER", n.span, "the type is not clear here ({s}); say it: `let x: T = ...`", .{c.s.show(n.ty)});
    }

    // ---- blocks and statements

    fn fnBody(c: *Ctx, b: *const ast.Block, ret: Type, is_test: bool) *const Node {
        if (is_test) {
            const n = c.block(b, .unit);
            return n;
        }
        return c.block(b, ret);
    }

    fn block(c: *Ctx, b: *const ast.Block, want: Type) *const Node {
        c.push();
        defer c.pop();
        var stmts: std.ArrayList(tir.Stmt) = .empty;
        var ends = false;
        for (b.stmts) |*st| {
            if (ends) {
                c.s.diags.err("FLW_UNREACHABLE", st.span, "this is never reached", .{});
                break;
            }
            ends = c.statement(st, &stmts);
        }
        if (b.value) |v| {
            if (ends) {
                c.s.diags.err("FLW_UNREACHABLE", v.span, "this is never reached", .{});
                return c.node(.never, b.span, .{ .block = .{ .stmts = stmts.items, .value = null } });
            }
            const n = c.expect(v, want);
            if (n.ty == .unit or n.ty == .never) {
                stmts.append(c.s.arena, .{ .expr = n }) catch @panic("out of memory");
                return c.node(n.ty, b.span, .{ .block = .{ .stmts = stmts.items, .value = null } });
            }
            return c.node(n.ty, b.span, .{ .block = .{ .stmts = stmts.items, .value = n } });
        }
        if (!ends and want != .unit and want != .hole and want != .err) {
            const end: Span = .{ .file = b.span.file, .start = b.span.end - 1, .end = b.span.end };
            c.s.diags.err("TYP_NO_VALUE", end, "this block ends without a value; expected {s}", .{c.s.show(want)});
            return c.bad(b.span);
        }
        return c.node(if (ends) .never else .unit, b.span, .{ .block = .{ .stmts = stmts.items, .value = null } });
    }

    /// Check effects separately even if earlier statements already used them.
    fn invariants(c: *Ctx, xs: []const *const ast.Expr) []const *const Node {
        if (xs.len == 0) return &.{};
        const saved = .{ c.in_contract, c.read_only, c.effects, c.sites };
        defer c.in_contract, c.read_only, c.effects, c.sites = saved;
        c.in_contract = true;
        c.read_only = c.locals.items.len;
        const out = c.list(*const Node, xs.len);
        for (xs, out) |x, *v| {
            c.effects = 0;
            v.* = c.expect(x, .bool_);
            if (c.effects != 0) c.s.diags.err("CTR_EFFECT", x.span, "an invariant cannot have effects; this one uses {s}", .{c.s.showEffects(c.effects)});
        }
        return out;
    }

    /// Returns whether control never gets past it.
    fn statement(c: *Ctx, st: *const ast.Stmt, out: *std.ArrayList(tir.Stmt)) bool {
        const s = c.s;
        switch (st.kind) {
            .let_ => |l| {
                const want: Type = if (l.ty) |t| c.resolve(t) else .hole;
                const value = c.settled(c.expect(l.value, want));
                const ty = if (want != .hole) want else value.ty;
                if (l.pattern.kind == .bind) {
                    if (l.else_) |e| s.diags.err("PAT_ALWAYS_MATCHES", e.span, "a plain name always matches, so `else` never runs", .{});
                    if (ty == .unit and !c.isInstance()) s.diags.err("TYP_UNIT_BINDING", l.value.span, "there is no value here to give a name to", .{});
                    const id = c.declare(l.pattern.kind.bind, ty, .let_, l.pattern.span);
                    out.append(s.arena, .{ .let_ = .{ .local = id, .value = value } }) catch @panic("out of memory");
                    return value.ty == .never;
                }
                if (l.pattern.kind == .wildcard) {
                    const id = c.newLocal("_", ty, .let_, l.pattern.span);
                    out.append(s.arena, .{ .let_ = .{ .local = id, .value = value } }) catch @panic("out of memory");
                    return value.ty == .never;
                }
                var else_: ?*const Node = null;
                if (l.else_) |e| {
                    const n = c.block(e, .hole);
                    if (n.ty != .never and n.ty != .err) s.diags.err("FLW_ELSE_FALLS_THROUGH", e.span, "this `else` must leave: `return`, `break`, `continue` or `panic`", .{});
                    else_ = n;
                }
                const pat = c.pattern(l.pattern, ty, .let_);
                if (l.else_ == null) c.exhaustive(ty, &.{pat}, l.pattern.span, "add `else { ... }`");
                out.append(s.arena, .{ .let_pattern = .{ .pattern = pat, .value = value, .else_ = else_ } }) catch @panic("out of memory");
                return value.ty == .never;
            },
            .assign => |a| {
                // `map[key] = value` inserts.
                if (a.op == null and a.target.kind == .index) {
                    const quiet = c.placeType(a.target.kind.index.obj);
                    if (quiet != null and s.types.kind(quiet.?) == .map) {
                        const m = s.types.kind(quiet.?).map;
                        const obj = c.place(a.target.kind.index.obj);
                        const key = c.expect(a.target.kind.index.index, m.key);
                        const value = c.expect(a.value, m.value);
                        c.alloc(st.span, "inserting into a `HashMap`");
                        const args = c.list(tir.Arg, 3);
                        args[0] = .{ .node = obj, .is_mut = true };
                        args[1] = .{ .node = key, .is_mut = false };
                        args[2] = .{ .node = value, .is_mut = false };
                        const inst = c.instance(s.core_methods.get("HashMap.insert").?, &.{ m.key, m.value });
                        out.append(s.arena, .{ .expr = c.node(.unit, st.span, .{ .call = .{ .inst = inst, .args = args } }) }) catch @panic("out of memory");
                        return false;
                    }
                }
                const target = c.place(a.target);
                const want = target.ty;
                var op: ?tir.BinOp = null;
                if (a.op) |o| {
                    op = std.meta.stringToEnum(tir.BinOp, @tagName(o)).?;
                    if (want != .err and !want.isNumber() and !(want == .str and o == .add)) s.diags.err("TYP_OPERATOR", st.span, "`{s}=` works on numbers{s}, not on {s}", .{ o.text(), if (o == .add) " and `str`" else "", s.show(want) });
                    if (want == .f64 and o == .rem) s.diags.err("TYP_OPERATOR", st.span, "`%` works on integers", .{});
                    if (want == .str) c.alloc(st.span, "adding to a `str`");
                }
                const value = c.expect(a.value, want);
                if (value.ty == .unit and !c.isInstance()) s.diags.err("TYP_NO_VALUE", a.value.span, "there is no value here to assign", .{});
                out.append(s.arena, .{ .assign = .{ .target = target, .op = op, .value = value, .span = st.span } }) catch @panic("out of memory");
                return value.ty == .never;
            },
            .expr => |e| {
                const n = c.expect(e, .unit);
                out.append(s.arena, .{ .expr = n }) catch @panic("out of memory");
                return n.ty == .never;
            },
            .while_ => |w| {
                c.push();
                defer c.pop();
                // A `break` in the condition leaves this loop.
                c.loops.append(s.arena, .{}) catch @panic("out of memory");
                const inv = c.invariants(w.invariants);
                const conds = c.conditions(w.conds);
                const body = c.block(w.body, .unit);
                const loop = c.loops.pop().?;
                out.append(s.arena, .{ .while_ = .{ .conds = conds, .invariants = inv, .body = body } }) catch @panic("out of memory");
                return w.conds.len == 1 and w.conds[0].pattern == null and w.conds[0].expr.kind == .bool_ and w.conds[0].expr.kind.bool_ and !loop.has_break;
            },
            .for_ => |f| {
                c.push();
                defer c.pop();
                if (f.iter.kind == .range) {
                    const r = f.iter.kind.range;
                    var from: *const Node = undefined;
                    var to: *const Node = undefined;
                    if (needsContext(r.from) and !needsContext(r.to)) {
                        to = c.expr(r.to, .hole);
                        from = c.expect(r.from, to.ty);
                    } else {
                        from = c.expr(r.from, .hole);
                        to = c.expect(r.to, from.ty);
                    }
                    from = c.part(from);
                    to = c.part(to);
                    if (from.ty != .err and !from.ty.isInt()) s.diags.err("TYP_RANGE", f.iter.span, "a range counts integers, not {s}", .{s.show(from.ty)});
                    if (f.second) |n| s.diags.err("TYP_FOR_NAMES", n.span, "a range gives one value", .{});
                    const id = c.declare(f.first.text, from.ty, .bind, f.first.span);
                    c.locals.items[id].used = true; // Counting without looking at the number is fine.
                    c.loops.append(s.arena, .{}) catch @panic("out of memory");
                    const inv = c.invariants(f.invariants);
                    const body = c.block(f.body, .unit);
                    _ = c.loops.pop();
                    out.append(s.arena, .{ .for_range = .{ .local = id, .from = from, .to = to, .invariants = inv, .body = body } }) catch @panic("out of memory");
                    return false;
                }
                const iter = c.settled(c.expr(f.iter, .hole));
                const inv = c.invariants(f.invariants);
                var first: ?u32 = null;
                var second: ?u32 = null;
                switch (s.types.kind(iter.ty)) {
                    .vec, .array => {
                        const t = s.elemOf(iter.ty).?;
                        if (f.second) |n| {
                            first = c.declare(f.first.text, .i64, .bind, f.first.span);
                            second = c.declare(n.text, t, .bind, n.span);
                        } else second = c.declare(f.first.text, t, .bind, f.first.span);
                    },
                    .map => |m| if (f.second) |n| {
                        first = c.declare(f.first.text, m.key, .bind, f.first.span);
                        second = c.declare(n.text, m.value, .bind, n.span);
                    } else {
                        first = c.declare(f.first.text, m.key, .bind, f.first.span);
                    },
                    else => {
                        if (iter.ty != .err) {
                            const hint: []const u8 = if (iter.ty.isInt()) "; count with `0..n`" else if (iter.ty == .str) "; use `.chars()`, `.bytes()`, `.lines()` or `.split(...)`" else "";
                            s.diags.err("TYP_NOT_ITERABLE", f.iter.span, "`for` goes over a range, a `Vec`, an array or a `HashMap`, not {s}{s}", .{ s.show(iter.ty), hint });
                        }
                        first = c.declare(f.first.text, .err, .bind, f.first.span);
                        if (f.second) |n| second = c.declare(n.text, .err, .bind, n.span);
                        c.locals.items[first.?].used = true;
                    },
                }
                c.loops.append(s.arena, .{}) catch @panic("out of memory");
                const body = c.block(f.body, .unit);
                _ = c.loops.pop();
                out.append(s.arena, .{ .for_each = .{ .first = first, .second = second, .iter = iter, .invariants = inv, .body = body } }) catch @panic("out of memory");
                return false;
            },
            .defer_ => |e| {
                const saved = c.loops;
                c.loops = .empty;
                const was = c.in_defer;
                c.in_defer = true;
                const n = c.expect(e, .unit);
                c.in_defer = was;
                c.loops = saved;
                out.append(s.arena, .{ .defer_ = n }) catch @panic("out of memory");
                return false;
            },
        }
    }

    fn conditions(c: *Ctx, conds: []const ast.Cond) []const tir.Cond {
        const out = c.list(tir.Cond, conds.len);
        for (conds, out) |k, *o| {
            if (k.pattern) |p| {
                const n = c.settled(c.expr(k.expr, .hole));
                o.* = .{ .pattern = c.pattern(p, n.ty, .bind), .node = n };
            } else {
                const n = c.expr(k.expr, .bool_);
                if (n.ty != .bool_ and n.ty != .err and n.ty != .never) {
                    const hint: []const u8 = if (c.s.adtOf(n.ty)) |a| (if (a.id == c.s.option) "; write `if let .some(x) = ...`" else if (a.id == c.s.result) "; write `if let .ok(x) = ...`" else "") else if (n.ty.isNumber()) "; compare it with something" else "";
                    c.s.diags.err("TYP_CONDITION", k.expr.span, "a condition is a `bool`, not {s}{s}", .{ c.s.show(n.ty), hint });
                }
                o.* = .{ .pattern = null, .node = n };
            }
        }
        return out;
    }

    // ---- patterns

    fn pattern(c: *Ctx, p: *const ast.Pattern, ty: Type, kind: tir.LocalKind) *const tir.Pattern {
        const s = c.s;
        const out = s.arena.create(tir.Pattern) catch @panic("out of memory");
        out.* = .{ .ty = ty, .kind = .wildcard };
        switch (p.kind) {
            .wildcard => {},
            .bind => |name| {
                // `red => ...` would match everything; surely the variant is meant.
                if (s.adtOf(ty)) |a| if (s.adts.items[a.id].variant(name) != null) {
                    s.diags.add(.{ .severity = .@"error", .code = "PAT_VARIANT_NAME", .span = p.span, .message = s.diags.print("`{s}` is a variant, written `.{s}`; as a plain name it would match everything", .{ name, name }), .fix = .{ .span = .{ .file = p.span.file, .start = p.span.start, .end = p.span.start }, .text = "." } });
                    return out;
                };
                out.kind = .{ .bind = c.declare(name, ty, kind, p.span) };
            },
            .int => |n| {
                if (ty == .err) return out;
                if (!ty.isInt()) {
                    _ = c.fail("PAT_TYPE", p.span, "a number cannot match {s}", .{s.show(ty)});
                    return out;
                }
                _ = c.intLiteral(n.value, n.negative, ty, p.span);
                out.kind = .{ .int = if (n.negative) 0 -% n.value else n.value };
            },
            .bool_ => |b| {
                if (ty != .bool_ and ty != .err) _ = c.fail("PAT_TYPE", p.span, "`true` and `false` cannot match {s}", .{s.show(ty)});
                if (ty == .bool_) out.kind = .{ .bool_ = b };
            },
            .str => |t| {
                if (ty != .str and ty != .err) _ = c.fail("PAT_TYPE", p.span, "a string cannot match {s}", .{s.show(ty)});
                if (ty == .str) out.kind = .{ .str = t };
            },
            .or_ => |alts| {
                const list_ = c.list(*const tir.Pattern, alts.len);
                const before = c.scope().names.items.len;
                for (alts, list_) |a, *o| o.* = c.pattern(a, ty, kind);
                if (c.scope().names.items.len != before) _ = c.fail("PAT_OR_BINDS", p.span, "alternatives joined by `|` cannot name parts; use `_`, or separate arms", .{});
                out.kind = .{ .or_ = list_ };
            },
            .list => |l| {
                const elem = s.elemOf(ty) orelse .err;
                if (elem == .err and ty != .err) _ = c.fail("PAT_TYPE", p.span, "`[...]` matches a `Vec` or an array, not {s}", .{s.show(ty)});
                var rest = l.rest;
                var fits = elem != .err;
                if (s.types.kind(ty) == .array) {
                    const len = s.types.kind(ty).array.len;
                    const n = l.front.len + l.back.len;
                    fits = n == len or n < len and rest;
                    if (!fits) _ = c.fail("PAT_ARITY", p.span, "{s} has {d} element{s}, not {d}{s}", .{ s.show(ty), len, if (len == 1) "" else "s", n, if (n < len) "; `..` stands for the others" else "" });
                    if (n == len) rest = false;
                }
                const front = c.list(*const tir.Pattern, l.front.len);
                const back = c.list(*const tir.Pattern, l.back.len);
                for (l.front, front) |x, *o| o.* = c.pattern(x, elem, kind);
                for (l.back, back) |x, *o| o.* = c.pattern(x, elem, kind);
                if (!fits) return out;
                // Without a gap there is no end to count from.
                out.kind = .{ .list = if (rest) .{ .front = front, .back = back, .rest = true } else .{ .front = std.mem.concat(s.arena, *const tir.Pattern, &.{ front, back }) catch @panic("out of memory"), .back = &.{}, .rest = false } };
            },
            .variant => |v| {
                if (ty == .err) {
                    for (v.args) |a| _ = c.pattern(a, .err, kind);
                    return out;
                }
                const a = s.adtOf(ty) orelse {
                    _ = c.fail("PAT_TYPE", p.span, "`.{s}` cannot match {s}, which is not an enum", .{ v.name.text, s.show(ty) });
                    for (v.args) |x| _ = c.pattern(x, .err, kind);
                    return out;
                };
                const d = s.adts.items[a.id];
                if (v.enum_name) |n| if (!std.mem.eql(u8, n.text, d.name)) {
                    _ = c.fail("PAT_TYPE", n.span, "`{s}` cannot match {s}", .{ n.text, s.show(ty) });
                };
                if (v.enum_name) |n| s.use(.{ .span = n.span, .def = d.decl.name.span, .what = .{ .adt = a.id } });
                const i = d.variant(v.name.text) orelse {
                    s.use(.{ .span = v.name.span, .def = null, .what = .{ .adt = a.id } });
                    _ = c.fail("PAT_UNKNOWN_VARIANT", v.name.span, "{s} has no variant `{s}`{s}", .{ s.show(ty), v.name.text, c.variantList(d) });
                    for (v.args) |x| _ = c.pattern(x, .err, kind);
                    return out;
                };
                s.use(.{ .span = v.name.span, .def = d.variants[i].span, .what = .{ .adt = a.id } });
                const payload = d.variants[i].payload;
                if (payload.len != v.args.len) {
                    _ = c.fail("PAT_ARITY", p.span, "`.{s}` holds {d} value{s}, not {d}", .{ v.name.text, payload.len, if (payload.len == 1) "" else "s", v.args.len });
                    for (v.args) |x| _ = c.pattern(x, .err, kind);
                    return out;
                }
                const args = c.list(*const tir.Pattern, payload.len);
                for (v.args, payload, args) |x, t, *o| o.* = c.pattern(x, s.types.subst(t, a.args), kind);
                out.kind = .{ .variant = .{ .index = i, .args = args } };
            },
            .struct_ => |v| {
                const a = s.adtOf(ty);
                if (a == null or s.adts.items[a.?.id].is_enum or !std.mem.eql(u8, s.adts.items[a.?.id].name, v.name.text)) {
                    if (ty != .err) _ = c.fail("PAT_TYPE", v.name.span, "`{s}` cannot match {s}", .{ v.name.text, s.show(ty) });
                    for (v.fields) |x| _ = c.pattern(x.pattern, .err, kind);
                    return out;
                }
                const d = s.adts.items[a.?.id];
                s.use(.{ .span = v.name.span, .def = d.decl.name.span, .what = .{ .adt = a.?.id } });
                var fields: std.ArrayList(tir.FieldPattern) = .empty;
                for (v.fields) |x| {
                    const i = d.field(x.name.text) orelse {
                        _ = c.fail("NAM_UNKNOWN_FIELD", x.name.span, "{s} has no field `{s}`", .{ s.show(ty), x.name.text });
                        _ = c.pattern(x.pattern, .err, kind);
                        continue;
                    };
                    if (x.name.text[0] == '_' and d.module != c.module) _ = c.fail("NAM_PRIVATE", x.name.span, "`{s}` is private: a name that starts with `_` stays in its file", .{x.name.text});
                    s.use(.{ .span = x.name.span, .def = d.fields[i].span, .what = .{ .value = .{ .name = x.name.text, .ty = d.fields[i].ty } } });
                    fields.append(s.arena, .{ .index = i, .pattern = c.pattern(x.pattern, s.types.subst(d.fields[i].ty, a.?.args), kind) }) catch @panic("out of memory");
                }
                if (!v.rest and v.fields.len < d.fields.len) _ = c.fail("PAT_FIELDS", p.span, "{d} fields are left out; name them or end with `..`", .{d.fields.len - v.fields.len});
                out.kind = .{ .struct_ = fields.items };
            },
        }
        return out;
    }

    fn variantList(c: *Ctx, d: sema.Adt) []const u8 {
        if (!d.is_enum or d.variants.len == 0 or d.variants.len > 12) return "";
        var out: std.ArrayList(u8) = .empty;
        out.appendSlice(c.s.arena, "; it has ") catch @panic("out of memory");
        for (d.variants, 0..) |v, i| {
            if (i > 0) out.appendSlice(c.s.arena, ", ") catch @panic("out of memory");
            out.appendSlice(c.s.arena, v.name) catch @panic("out of memory");
        }
        return out.items;
    }

    const any_pattern: tir.Pattern = .{ .ty = .hole, .kind = .wildcard };

    /// Whether `a` plainly matches all that `b` does.
    fn covers(c: *Ctx, a: *const tir.Pattern, b: *const tir.Pattern) bool {
        if (a.kind == .wildcard or a.kind == .bind) return true;
        if (b.kind == .or_) {
            for (b.kind.or_) |x| if (!c.covers(a, x)) return false;
            return true;
        }
        if (a.kind == .or_) {
            for (a.kind.or_) |x| if (c.covers(x, b)) return true;
            return false;
        }
        if (std.meta.activeTag(a.kind) != std.meta.activeTag(b.kind)) return false;
        switch (a.kind) {
            .int => |x| return x == b.kind.int,
            .bool_ => |x| return x == b.kind.bool_,
            .str => |x| return std.mem.eql(u8, x, b.kind.str),
            .variant => |x| {
                if (x.index != b.kind.variant.index) return false;
                return c.coverAll(x.args, b.kind.variant.args);
            },
            .struct_ => |fs| {
                for (fs) |f| {
                    const other = for (b.kind.struct_) |g| {
                        if (g.index == f.index) break g.pattern;
                    } else &any_pattern;
                    if (!c.covers(f.pattern, other)) return false;
                }
                return true;
            },
            .list => |x| {
                const y = b.kind.list;
                if (c.s.types.kind(a.ty) == .array) {
                    // `[a, ..]` and `[a, _]` ask for the same.
                    const n = c.s.types.kind(a.ty).array.len;
                    for (x.front, 0..) |p, i| if (!c.covers(p, element(y, n, i))) return false;
                    for (x.back, n - x.back.len..) |p, i| if (!c.covers(p, element(y, n, i))) return false;
                    return true;
                }
                return x.rest == y.rest and x.front.len == y.front.len and x.back.len == y.back.len and c.coverAll(x.front, y.front) and c.coverAll(x.back, y.back);
            },
            else => return false,
        }
    }

    fn coverAll(c: *Ctx, a: []const *const tir.Pattern, b: []const *const tir.Pattern) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (!c.covers(x, y)) return false;
        return true;
    }

    /// What a pattern of an array of `n` asks of element `i`.
    fn element(l: anytype, n: usize, i: usize) *const tir.Pattern {
        if (i < l.front.len) return l.front[i];
        return if (i >= n - l.back.len) l.back[i - (n - l.back.len)] else &any_pattern;
    }

    fn exhaustive(c: *Ctx, ty: Type, rows: []const *const tir.Pattern, span: Span, hint: []const u8) void {
        if (ty == .err) return;
        const table = c.list([]const *const tir.Pattern, rows.len);
        for (rows, table) |r, *o| o.* = c.s.arena.dupe(*const tir.Pattern, &.{r}) catch @panic("out of memory");
        c.match_steps = 0;
        const gap = c.missing(&.{ty}, table);
        if (c.match_steps > 200000) return c.s.diags.err("PAT_TOO_COMPLEX", span, "these patterns have too many combinations to check; match in two steps, or end with `_ => ...`", .{});
        if (gap) |w| {
            if (std.mem.eql(u8, w[0], "_") or std.mem.eql(u8, w[0], "[..]")) c.s.diags.err("PAT_NOT_EXHAUSTIVE", span, "not every {s} is covered; {s}", .{ c.s.show(ty), hint }) else c.s.diags.err("PAT_NOT_EXHAUSTIVE", span, "`{s}` is not covered; {s}", .{ w[0], hint });
        }
    }

    /// A combination of values that no row matches.
    fn missing(c: *Ctx, tys: []const Type, rows: []const []const *const tir.Pattern) ?[]const []const u8 {
        const s = c.s;
        // A row that asks nothing takes everything.
        for (rows) |r| {
            for (r) |p| {
                if (p.kind != .wildcard and p.kind != .bind) break;
            } else return null;
        }
        if (tys.len == 0) return &.{};
        c.match_steps += 1;
        if (c.match_steps > 200000) return null;
        // Alternatives become rows of their own.
        var flat: std.ArrayList([]const *const tir.Pattern) = .empty;
        for (rows) |r| c.flatten(r, &flat);
        const Ctor = struct { name: []const u8, payload: []const Type, more: bool = false, front: usize = 0 };
        var ctors: std.ArrayList(Ctor) = .empty;
        const a = s.adtOf(tys[0]);
        var any_ctor = false;
        for (flat.items) |r| switch (r[0].kind) {
            .wildcard, .bind => {},
            else => any_ctor = true,
        };
        if (any_ctor) {
            if (tys[0] == .bool_) {
                ctors.append(s.arena, .{ .name = "false", .payload = &.{} }) catch @panic("out of memory");
                ctors.append(s.arena, .{ .name = "true", .payload = &.{} }) catch @panic("out of memory");
            } else if (s.types.kind(tys[0]) == .vec) {
                // One for each length that a row can tell apart, and one for all that is longer.
                var longest: usize = 0;
                var front: usize = 0;
                for (flat.items) |r| if (r[0].kind == .list) {
                    longest = @max(longest, r[0].kind.list.front.len + r[0].kind.list.back.len);
                    front = @max(front, r[0].kind.list.front.len);
                };
                for (0..longest + 2) |n| {
                    const payload = c.list(Type, n);
                    @memset(payload, s.types.kind(tys[0]).vec);
                    ctors.append(s.arena, .{ .name = "[", .payload = payload, .more = n == longest + 1, .front = front }) catch @panic("out of memory");
                }
            } else if (s.types.kind(tys[0]) == .array) {
                // Always the same length. What no row looks at is left out.
                const x = s.types.kind(tys[0]).array;
                var front: usize = 0;
                var back: usize = 0;
                for (flat.items) |r| if (r[0].kind == .list) {
                    front = @max(front, r[0].kind.list.front.len);
                    back = @max(back, r[0].kind.list.back.len);
                };
                const payload = c.list(Type, @min(x.len, front + back));
                @memset(payload, x.elem);
                ctors.append(s.arena, .{ .name = "[", .payload = payload, .more = payload.len < x.len, .front = front }) catch @panic("out of memory");
            } else if (a) |x| {
                const d = s.adts.items[x.id];
                if (d.is_enum) {
                    for (d.variants) |v| {
                        const payload = c.list(Type, v.payload.len);
                        for (v.payload, payload) |p, *o| o.* = s.types.subst(p, x.args);
                        ctors.append(s.arena, .{ .name = s.diags.print(".{s}", .{v.name}), .payload = payload }) catch @panic("out of memory");
                    }
                } else {
                    const payload = c.list(Type, d.fields.len);
                    for (d.fields, payload) |f, *o| o.* = s.types.subst(f.ty, x.args);
                    ctors.append(s.arena, .{ .name = d.name, .payload = payload }) catch @panic("out of memory");
                }
            }
        }
        if (ctors.items.len == 0) {
            var rest: std.ArrayList([]const *const tir.Pattern) = .empty;
            for (flat.items) |r| switch (r[0].kind) {
                .wildcard, .bind => rest.append(s.arena, r[1..]) catch @panic("out of memory"),
                else => {},
            };
            const w = c.missing(tys[1..], rest.items) orelse return null;
            const out = c.list([]const u8, tys.len);
            out[0] = "_";
            @memcpy(out[1..], w);
            return out;
        }
        // The variants that no row names all fare alike: one of them is enough.
        const enum_ = a != null and s.adts.items[a.?.id].is_enum;
        var other = false;
        for (ctors.items, 0..) |k, i| {
            if (enum_) {
                const named = for (flat.items) |r| {
                    if (r[0].kind == .variant and r[0].kind.variant.index == i) break true;
                } else false;
                if (!named and other) continue;
                if (!named) other = true;
            }
            const sub_types = c.list(Type, k.payload.len + tys.len - 1);
            @memcpy(sub_types[0..k.payload.len], k.payload);
            @memcpy(sub_types[k.payload.len..], tys[1..]);
            var sub: std.ArrayList([]const *const tir.Pattern) = .empty;
            for (flat.items) |r| {
                const row = c.list(*const tir.Pattern, sub_types.len);
                @memcpy(row[k.payload.len..], r[1..]);
                for (row[0..k.payload.len]) |*o| o.* = &any_pattern;
                switch (r[0].kind) {
                    .wildcard, .bind => {},
                    .bool_ => |b| if (b != (i == 1)) continue,
                    .variant => |v| {
                        if (v.index != i) continue;
                        @memcpy(row[0..k.payload.len], v.args);
                    },
                    .struct_ => |fs| for (fs) |f| {
                        row[f.index] = f.pattern;
                    },
                    .list => |l| {
                        const n = k.payload.len;
                        if (if (l.rest) n < l.front.len + l.back.len else n != l.front.len) continue;
                        @memcpy(row[0..l.front.len], l.front);
                        @memcpy(row[n - l.back.len .. n], l.back);
                    },
                    else => continue,
                }
                sub.append(s.arena, row) catch @panic("out of memory");
            }
            if (c.missing(sub_types, sub.items)) |w| {
                const out = c.list([]const u8, tys.len);
                @memcpy(out[1..], w[k.payload.len..]);
                var text: std.ArrayList(u8) = .empty;
                text.appendSlice(s.arena, k.name) catch @panic("out of memory");
                if (k.name[0] == '[') {
                    var from: usize = 0;
                    var to = k.payload.len;
                    if (k.more) {
                        // `..` stands for whatever does not matter around it.
                        from = k.front;
                        to = k.front;
                        while (from > 0 and std.mem.eql(u8, w[from - 1], "_")) from -= 1;
                        while (to < k.payload.len and std.mem.eql(u8, w[to], "_")) to += 1;
                    }
                    for (w[0..k.payload.len], 0..) |x, j| {
                        if (k.more and j == from) text.appendSlice(s.arena, if (j > 0) ", .." else "..") catch @panic("out of memory");
                        if (k.more and j >= from and j < to) continue;
                        if (j > 0 or (k.more and from == 0)) text.appendSlice(s.arena, ", ") catch @panic("out of memory");
                        text.appendSlice(s.arena, x) catch @panic("out of memory");
                    }
                    if (k.more and from == k.payload.len) text.appendSlice(s.arena, if (from > 0) ", .." else "..") catch @panic("out of memory");
                    text.append(s.arena, ']') catch @panic("out of memory");
                } else if (k.payload.len > 0) {
                    text.append(s.arena, '(') catch @panic("out of memory");
                    for (w[0..k.payload.len], 0..) |x, j| {
                        if (j > 0) text.appendSlice(s.arena, ", ") catch @panic("out of memory");
                        text.appendSlice(s.arena, x) catch @panic("out of memory");
                    }
                    text.append(s.arena, ')') catch @panic("out of memory");
                }
                out[0] = text.items;
                return out;
            }
        }
        return null;
    }

    fn flatten(c: *Ctx, row: []const *const tir.Pattern, out: *std.ArrayList([]const *const tir.Pattern)) void {
        if (row[0].kind != .or_) return out.append(c.s.arena, row) catch @panic("out of memory");
        for (row[0].kind.or_) |alt| {
            const r = c.s.arena.dupe(*const tir.Pattern, row) catch @panic("out of memory");
            r[0] = alt;
            c.flatten(r, out);
        }
    }

    // ---- places: what can be assigned to

    /// The type of a place without reporting anything, or null.
    fn placeType(c: *Ctx, e: *const ast.Expr) ?Type {
        const s = c.s;
        switch (e.kind) {
            .ident => |name| {
                const id = c.lookup(name) orelse return null;
                return c.locals.items[id].ty;
            },
            .field => |f| {
                const o = c.placeType(f.obj) orelse return null;
                const a = s.adtOf(o) orelse return null;
                const d = &s.adts.items[a.id];
                const i = d.field(f.name.text) orelse return null;
                return s.types.subst(d.fields[i].ty, a.args);
            },
            .index => |x| {
                // `xs[a..b]` is a new list and no element.
                if (x.index.kind == .range) return null;
                const o = c.placeType(x.obj) orelse return null;
                return switch (s.types.kind(o)) {
                    .vec => |t| t,
                    .array => |a| a.elem,
                    .map => |m| m.value,
                    else => null,
                };
            },
            .call => {
                const map = c.entryMap(e) orelse return null;
                return s.types.kind(map).map.value;
            },
            else => return null,
        }
    }

    /// The type of the map in `m.entry(key, start)` or `m.entry_with(key, make)`, the calls that are places:
    /// `m[key]` that makes the entry when the key is missing.
    fn entryMap(c: *Ctx, e: *const ast.Expr) ?Type {
        if (e.kind != .call or e.kind.call.callee.kind != .field) return null;
        const f = e.kind.call.callee.kind.field;
        const lazy = std.mem.eql(u8, f.name.text, "entry_with");
        if ((!lazy and !std.mem.eql(u8, f.name.text, "entry")) or c.path(f.obj) != null) return null;
        const ty = c.placeType(f.obj) orelse return null;
        if (c.s.types.kind(ty) != .map or c.askedTrait(ty, f.name)) return null;
        // A method of that name which a trait gave the map is a call like any other.
        const m = c.traitMethod(ty, f.name) orelse c.ownEntry(ty, f.name) orelse c.method(ty, f.name.text) orelse return null;
        const id = c.s.core_methods.get(if (lazy) "HashMap.entry_with" else "HashMap.entry").?;
        return if (m == .fn_ and m.fn_ == id) ty else null;
    }

    fn place(c: *Ctx, e: *const ast.Expr) *const Node {
        return c.placeAs(e, null);
    }

    /// `checked` is what checking `e` as a value has just given, where that was done: the receiver of a method that
    /// changes it. A call of `entry` in it is not checked a second time.
    fn placeAs(c: *Ctx, e: *const ast.Expr, checked: ?*const Node) *const Node {
        const s = c.s;
        switch (e.kind) {
            .ident => |name| {
                const id = c.lookup(name) orelse {
                    if (s.modules[c.module].names.get(name)) |sym| if (sym == .const_) return c.fail("MUT_CONST", e.span, "`{s}` is a constant; copy it first: `let x = {s}`", .{ name, name });
                    return c.expr(e, .hole);
                };
                const l = &c.locals.items[id];
                s.use(.{ .span = e.span, .def = l.span, .what = .{ .value = .{ .name = name, .ty = l.ty } } });
                if (l.kind != .let_ and l.kind != .param_mut) l.used = true; // One complaint is enough.
                l.written = true;
                if (c.in_contract and (id < c.read_only or l.kind != .let_)) return c.fail("CTR_EFFECT", e.span, "a contract only looks; it cannot change `{s}`", .{name});
                switch (l.kind) {
                    .let_, .param_mut => {},
                    .param => return c.failNote("MUT_PARAM", e.span, l.span, "it is declared here", "the parameter `{s}` is read-only; write `mut {s}: ...` in the signature to change the caller's value, or copy it with `let`", .{ name, name }),
                    .bind => return c.fail("MUT_BINDING", e.span, "`{s}` is a read-only view of what was matched or looped over; copy it with `let`, or change it through its owner (`xs[i] = ...`)", .{name}),
                    .captured => return c.fail("MUT_CAPTURED", e.span, "a closure holds a copy of `{s}`, so changing it here would be lost; return the new value, or share a `Mutex`", .{name}),
                    .result => return c.fail("MUT_RESULT", e.span, "`result` is read-only", .{}),
                }
                return c.node(l.ty, e.span, .{ .local = id });
            },
            .field => |f| {
                if (c.path(f.obj) != null) return c.fail("MUT_NOT_A_PLACE", e.span, "this cannot be changed", .{});
                // What a `Mutex` guards is shared, so any copy of the mutex leads to it.
                if (s.isStd(c.module) and std.mem.eql(u8, f.name.text, "guarded")) {
                    const obj = c.expr(f.obj, .hole);
                    if (s.adtOf(obj.ty)) |a| if (std.mem.eql(u8, s.adts.items[a.id].name, "Mutex")) return c.fieldOf(obj, f.name, e.span);
                }
                const obj = c.placeAs(f.obj, if (checked) |n| (if (n.kind == .field) n.kind.field.obj else null) else null);
                return c.fieldOf(obj, f.name, e.span);
            },
            .index => |x| {
                const obj = c.placeAs(x.obj, if (checked) |n| (if (n.kind == .index) n.kind.index.obj else null) else null);
                if (obj.ty == .str) return c.fail("MUT_STR", e.span, "a `str` cannot be changed in place; build a new one", .{});
                if (s.types.kind(obj.ty) != .array) c.alloc(e.span, "writing into a `Vec` or `HashMap`, which copies it when it is shared");
                return c.indexOf(obj, x.index, e.span);
            },
            .call => |k| {
                const map = c.entryMap(e) orelse return c.fail("MUT_NOT_A_PLACE", e.span, "only a variable, a field or an element can be changed", .{});
                const lazy = std.mem.eql(u8, k.callee.kind.field.name.text, "entry_with");
                const id = s.core_methods.get(if (lazy) "HashMap.entry_with" else "HashMap.entry").?;
                // The call as it was checked: of this map, and of `entry` / `entry_with` where the node says of what
                // (generic code by itself does not).
                if (checked) |n| if (n.kind == .call and n.kind.call.args.len == 3 and n.kind.call.args[0].node.ty == map and n.ty == s.types.kind(map).map.value) {
                    const made = n.kind.call;
                    if (made.inst == 0 or s.insts.items[made.inst].fn_ == id)
                        return c.node(n.ty, e.span, .{ .entry = .{ .obj = made.args[0].node, .key = made.args[1].node, .start = made.args[2].node, .lazy = lazy } });
                };
                const name = k.callee.kind.field.name;
                const obj = c.place(k.callee.kind.field.obj);
                s.use(.{ .span = name.span, .def = s.fns.items[id].decl.name.span, .what = .{ .fn_ = id } });
                if (obj.ty == .err) {
                    for (k.args) |a| _ = c.expr(a.expr, .hole);
                    return obj;
                }
                // Checked as the call that it is, with the types written at it; only what is made of it differs.
                if (k.types.len != 0) c.given.append(s.arena, .{ .span = e.span, .types = k.types }) catch @panic("out of memory");
                const n = c.callFn(id, obj, k.args, .hole, name.span, e.span);
                if (k.types.len != 0) _ = c.given.pop();
                if (n.kind != .call) return n;
                const args = n.kind.call.args;
                return c.node(n.ty, e.span, .{ .entry = .{ .obj = args[0].node, .key = args[1].node, .start = args[2].node, .lazy = lazy } });
            },
            else => return c.fail("MUT_NOT_A_PLACE", e.span, "only a variable, a field or an element can be changed", .{}),
        }
    }

    fn failNote(c: *Ctx, code: []const u8, span: Span, note: Span, note_text: []const u8, comptime fmt: []const u8, args: anytype) *const Node {
        c.s.diags.add(.{ .severity = .@"error", .code = code, .span = span, .message = c.s.diags.print(fmt, args), .notes = c.s.notes(&.{.{ .span = note, .text = note_text }}) });
        return c.bad(span);
    }

    /// The variable a place belongs to.
    fn root(n: *const Node) ?u32 {
        return switch (n.kind) {
            .local => |i| i,
            .field => |f| root(f.obj),
            .index => |x| root(x.obj),
            .entry => |x| root(x.obj),
            else => null,
        };
    }

    fn fieldOf(c: *Ctx, obj: *const Node, name: ast.Name, span: Span) *const Node {
        const s = c.s;
        if (obj.ty == .err) return c.bad(span);
        const a = s.adtOf(obj.ty) orelse {
            s.use(.{ .span = name.span, .def = null, .what = .{ .value = .{ .name = name.text, .ty = obj.ty } } });
            if (c.method(obj.ty, name.text) != null) return c.fail("TYP_METHOD_NOT_CALLED", name.span, "`{s}` is a method; call it: `.{s}()`", .{ name.text, name.text });
            return c.fail("NAM_UNKNOWN_FIELD", name.span, "{s} has no field `{s}`", .{ s.show(obj.ty), name.text });
        };
        const d = s.adts.items[a.id];
        if (s.isStd(c.module) and std.mem.eql(u8, name.text, "guarded") and std.mem.eql(u8, d.name, "Mutex")) return c.node(a.args[0], span, .{ .cell = obj });
        const i = d.field(name.text) orelse {
            s.use(.{ .span = name.span, .def = null, .what = .{ .value = .{ .name = name.text, .ty = obj.ty } } });
            if (d.methods.get(name.text) != null) return c.fail("TYP_METHOD_NOT_CALLED", name.span, "`{s}` is a method; call it: `.{s}()`", .{ name.text, name.text });
            if (a.id == s.option) return c.fail("NAM_UNKNOWN_FIELD", name.span, "{s} may be empty; look inside first: `if let .some(x) = ...`", .{s.show(obj.ty)});
            if (a.id == s.result) return c.fail("NAM_UNKNOWN_FIELD", name.span, "{s} may be an error; use `?` or `match` first", .{s.show(obj.ty)});
            return c.fail("NAM_UNKNOWN_FIELD", name.span, "{s} has no field `{s}`{s}", .{ s.show(obj.ty), name.text, c.closest(d, name.text) });
        };
        if (name.text[0] == '_' and d.module != c.module) return c.fail("NAM_PRIVATE", name.span, "`{s}` is private: a name that starts with `_` stays in its file", .{name.text});
        s.use(.{ .span = name.span, .def = d.fields[i].span, .what = .{ .value = .{ .name = d.fields[i].name, .ty = s.types.subst(d.fields[i].ty, a.args) } } });
        return c.node(s.types.subst(d.fields[i].ty, a.args), span, .{ .field = .{ .obj = obj, .index = i } });
    }

    fn closest(c: *Ctx, d: sema.Adt, name: []const u8) []const u8 {
        for (d.fields) |f| if (near(f.name, name)) return c.s.diags.print("; did you mean `{s}`?", .{f.name});
        return "";
    }

    fn near(a: []const u8, b: []const u8) bool {
        if (a.len > 64 or b.len > 64) return false;
        var row: [65]usize = undefined;
        for (0..b.len + 1) |j| row[j] = j;
        for (a, 0..) |x, i| {
            var diag_ = row[0];
            row[0] = i + 1;
            for (b, 0..) |y, j| {
                const old = row[j + 1];
                row[j + 1] = @min(@min(row[j], old) + 1, diag_ + @intFromBool(std.ascii.toLower(x) != std.ascii.toLower(y)));
                diag_ = old;
            }
        }
        return row[b.len] <= @max(1, @min(a.len, b.len) / 4);
    }

    fn indexOf(c: *Ctx, obj: *const Node, index: *const ast.Expr, span: Span) *const Node {
        const s = c.s;
        switch (s.types.kind(obj.ty)) {
            .vec => |t| {
                const i = c.expr(index, .i64);
                if (i.ty != .i64 and i.ty != .err and i.ty != .never) _ = c.mismatch(i, .i64);
                return c.node(t, span, .{ .index = .{ .obj = obj, .index = i } });
            },
            .array => |a| {
                const i = c.expr(index, .i64);
                if (i.ty != .i64 and i.ty != .err and i.ty != .never) _ = c.mismatch(i, .i64);
                if (constants.number(s, i)) |v| if (v < 0 or v >= a.len) {
                    if (a.len == 0) return c.fail("TYP_INDEX", index.span, "{s} has no elements", .{s.show(obj.ty)});
                    return c.fail("TYP_INDEX", index.span, "there is no element {d} in {s}, which has 0 to {d}", .{ v, s.show(obj.ty), a.len - 1 });
                };
                return c.node(a.elem, span, .{ .index = .{ .obj = obj, .index = i } });
            },
            .map => |m| {
                const k = c.expect(index, m.key);
                return c.node(m.value, span, .{ .index = .{ .obj = obj, .index = k } });
            },
            else => {
                if (obj.ty == .err) return c.bad(span);
                if (obj.ty == .str) return c.fail("TYP_INDEX", span, "a `str` is not indexed by number; use `.byte(i)`, `s[a..b]` or `.chars()`", .{});
                return c.fail("TYP_INDEX", span, "{s} cannot be indexed", .{s.show(obj.ty)});
            },
        }
    }

    // ---- names

    const Path = union(enum) { module: u32, adt: u32, builtin: struct { name: []const u8, ty: Type } };

    /// Whether the expression names a module or a type, not a value.
    fn path(c: *Ctx, e: *const ast.Expr) ?Path {
        const s = c.s;
        switch (e.kind) {
            .ident => |name| {
                if (c.hasLocal(name)) return null;
                if (s.modules[c.module].imports.getPtr(name)) |im| {
                    im.used = true;
                    s.use(.{ .span = e.span, .def = null, .what = .{ .module = im.module } });
                    return .{ .module = im.module };
                }
                for (c.tparams, c.targs) |p, t| if (std.mem.eql(u8, p.name, name)) return .{ .builtin = .{ .name = name, .ty = t } };
                if (std.mem.eql(u8, name, "Self") and c.self_type != .hole) return if (s.adtOf(c.self_type)) |a| .{ .adt = a.id } else .{ .builtin = .{ .name = name, .ty = c.self_type } };
                if (types.primitives.get(name)) |t| return .{ .builtin = .{ .name = name, .ty = t } };
                if (std.mem.eql(u8, name, "Vec") or std.mem.eql(u8, name, "HashMap")) return .{ .builtin = .{ .name = name, .ty = .hole } };
                const sym = c.find(name) orelse return null;
                if (sym != .adt) return null;
                s.use(.{ .span = e.span, .def = s.symSpan(sym), .what = .{ .adt = sym.adt } });
                return .{ .adt = sym.adt };
            },
            .field => |f| {
                const p = c.path(f.obj) orelse return null;
                if (p != .module) return null;
                const sym = s.modules[p.module].names.get(f.name.text) orelse return null;
                if (sym != .adt) return null;
                if (!s.isPub(sym)) c.private(f.name, p.module);
                s.use(.{ .span = f.name.span, .def = s.symSpan(sym), .what = .{ .adt = sym.adt } });
                return .{ .adt = sym.adt };
            },
            else => return null,
        }
    }

    /// What a name means in this file.
    fn find(c: *Ctx, name: []const u8) ?sema.Sym {
        return c.s.modules[c.module].names.get(name) orelse c.s.modules[0].names.get(name);
    }

    /// The core is in every file, but what it keeps to itself is not. `_from_bytes` believes that the bytes are UTF-8.
    fn closed(c: *Ctx, name: ast.Name, sym: sema.Sym) void {
        if (c.module != 0 and std.mem.startsWith(u8, name.text, "_") and c.s.modules[c.module].names.get(name.text) == null and !c.s.isPub(sym)) c.private(name, 0);
    }

    fn private(c: *Ctx, name: ast.Name, module: u32) void {
        c.s.diags.err("NAM_PRIVATE", name.span, "`{s}` is private to `{s}`; put `pub` before it there", .{ name.text, c.s.modules[module].name });
    }

    fn symbol(c: *Ctx, sym: sema.Sym, span: Span) *const Node {
        const s = c.s;
        s.use(.{ .span = span, .def = s.symSpan(sym), .what = Sema.asUse(sym) });
        switch (sym) {
            .const_ => |i| {
                constant(s, i, span);
                return c.node(s.consts.items[i].ty, span, .{ .const_ = i });
            },
            .fn_ => |i| {
                const f = s.fns.items[i];
                if (f.type_params.len > 0) return c.fail("TYP_GENERIC_VALUE", span, "`{s}` is generic, so it cannot be a value; wrap it in a closure", .{f.full_name});
                if (f.takesAny(&s.types)) return c.fail("TYP_GENERIC_VALUE", span, "`{s}` takes a function with `!any` effects, so it cannot be a value; wrap it in a closure", .{f.full_name});
                if (f.is_extern) return c.fail("TYP_GENERIC_VALUE", span, "`{s}` is C code, so it cannot be a value; wrap it in a closure", .{f.full_name});
                const params = c.list(types.FnParam, f.params.len);
                for (f.params, params) |p, *o| o.* = .{ .ty = p.ty, .is_mut = p.is_mut };
                const ty = s.types.get(.{ .fn_ = .{ .params = params, .effects = f.effects, .ret = f.ret } });
                return c.node(ty, span, .{ .fn_ref = c.instance(i, &.{}) });
            },
            .adt => |i| return c.fail("NAM_TYPE_AS_VALUE", span, "`{s}` is a type, not a value", .{s.adts.items[i].name}),
            .trait_ => |i| return c.fail("NAM_TYPE_AS_VALUE", span, "`{s}` is a trait, not a value", .{s.traits.items[i].name}),
        }
    }

    fn instance(c: *Ctx, fn_: u32, args: []const Type) u32 {
        for (args) |a| if (c.s.types.mentions(a, .param) or c.s.types.mentions(a, .hole) or c.s.types.mentions(a, .err)) return 0;
        return c.s.inst(fn_, args);
    }

    fn unknown(c: *Ctx, name: []const u8, span: Span) *const Node {
        const s = c.s;
        const hint: []const u8 = blk: {
            if (s.diags.errors > 100) break :blk ""; // The search is long, and nobody reads on.
            inline for (.{
                .{ "null", "; there is no null, use `Option` and `.none`" }, .{ "nil", "; there is no nil, use `Option` and `.none`" }, .{ "None", "; write `.none`" },
                .{ "Some", "; write `.some(...)`" },                         .{ "Ok", "; write `.ok(...)`" },                           .{ "Err", "; write `.err(...)`" },
                .{ "println", "; write `print(...)`, which ends the line" }, .{ "eprintln", "; write `eprint(...)`" },                  .{ "len", "; it is a method: `x.len()`" },
                .{ "String", "; text is `str`" },                            .{ "this", "; the receiver is `self`" },
            }) |h| if (std.mem.eql(u8, h[0], name)) break :blk h[1];
            for (c.scopes.items) |sc| for (sc.names.items) |e| if (near(e.name, name)) break :blk s.diags.print("; did you mean `{s}`?", .{e.name});
            for (s.modules[c.module].names.keys()) |k| if (near(k, name)) break :blk s.diags.print("; did you mean `{s}`?", .{k});
            inline for (.{ "fs", "env", "io", "time", "proc", "math", "rand", "path", "json", "csv", "http", "net", "sqlite", "postgres", "task", "bytes", "log" }) |m| if (std.mem.eql(u8, m, name)) {
                break :blk "; add `import \"std/" ++ m ++ "\"`";
            };
            break :blk "";
        };
        return c.fail("NAM_UNKNOWN", span, "there is no `{s}` here{s}", .{ name, hint });
    }

    // ---- expressions

    /// Whether the type of a literal like this comes from around it.
    fn needsContext(e: *const ast.Expr) bool {
        return switch (e.kind) {
            .int, .byte, .float, .dot, .lambda, .vec_lit, .repeat => true,
            .neg => |x| needsContext(x),
            .binary => |b| switch (b.op) {
                .add, .sub, .mul, .div, .rem, .bit_and, .bit_or, .bit_xor => needsContext(b.lhs) and needsContext(b.rhs),
                .shl, .shr => needsContext(b.lhs),
                else => false,
            },
            .block => |b| b.stmts.len == 0 and b.value != null and needsContext(b.value.?),
            .call => |k| k.callee.kind == .field and k.args.len == 0 and k.callee.kind.field.obj.kind == .ident and std.ascii.isUpper(k.callee.kind.field.obj.kind.ident[0]),
            else => false,
        };
    }

    fn intLiteral(c: *Ctx, value: u64, negative: bool, want: Type, span: Span) *const Node {
        if (want == .f64) {
            const v: f64 = @floatFromInt(value);
            return c.node(.f64, span, .{ .float = if (negative) -v else v });
        }
        const ty: Type = if (want.isInt()) want else .i64;
        const bits = ty.bits();
        const max: u64 = if (ty.isSigned()) (@as(u64, 1) << @intCast(bits - 1)) - 1 + @intFromBool(negative) else if (negative) 0 else if (bits == 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(bits)) - 1;
        if (value > max) return c.fail("TYP_LITERAL_RANGE", span, "`{s}{d}` does not fit in {s}", .{ if (negative) "-" else "", value, c.s.show(ty) });
        return c.node(ty, span, .{ .int = if (negative) 0 -% value else value });
    }

    pub fn expr(c: *Ctx, e: *const ast.Expr, want: Type) *const Node {
        const n = c.exprKind(e, want);
        if (c.s.types.arrays) c.s.widenNew(e.span);
        if (!c.s.types.too_big) return n;
        c.s.types.too_big = false;
        return c.fail("TYP_TOO_BIG", e.span, "this needs a type with more than 2,000 parts", .{});
    }

    fn exprKind(c: *Ctx, e: *const ast.Expr, want: Type) *const Node {
        const s = c.s;
        if (c.in_contract) switch (e.kind) {
            .return_, .try_, .break_, .continue_ => return c.fail("CTR_CONTROL", e.span, "a contract or invariant cannot use `return`, `?`, `break` or `continue`", .{}),
            else => {},
        };
        switch (e.kind) {
            .int => |v| return c.intLiteral(v, false, want, e.span),
            .byte => |v| return c.intLiteral(v, false, if (want.isInt() or want == .f64) want else .u8, e.span),
            .float => |v| return c.node(.f64, e.span, .{ .float = v }),
            .bool_ => |v| return c.node(.bool_, e.span, .{ .bool_ = v }),
            .str => |v| return c.node(.str, e.span, .{ .str = v }),
            .interp => |parts| {
                const out = c.list(tir.Part, parts.len);
                for (parts, out) |p, *o| switch (p) {
                    .text => |t| o.* = .{ .text = t },
                    .expr => |x| {
                        const n = c.part(c.settled(c.expr(x, .hole)));
                        if (n.ty == .unit and !c.isInstance()) _ = c.fail("TYP_NO_VALUE", x.span, "there is no value here to show", .{});
                        c.need(n.ty, sema.bound_show, x.span, "be shown");
                        o.* = .{ .node = n };
                    },
                };
                c.alloc(e.span, "building a string");
                return c.node(.str, e.span, .{ .interp = out });
            },
            .ident => |name| {
                if (c.lookup(name)) |id| {
                    const l = &c.locals.items[id];
                    l.used = true;
                    s.use(.{ .span = e.span, .def = l.span, .what = .{ .value = .{ .name = name, .ty = l.ty } } });
                    return c.node(l.ty, e.span, .{ .local = id });
                }
                if (c.find(name)) |sym| {
                    c.closed(.{ .text = name, .span = e.span }, sym);
                    return c.symbol(sym, e.span);
                }
                if (s.modules[c.module].imports.getPtr(name)) |im| {
                    im.used = true;
                    return c.fail("NAM_MODULE_AS_VALUE", e.span, "`{s}` is a module; use something in it: `{s}.name`", .{ name, name });
                }
                return c.unknown(name, e.span);
            },
            .field => |f| {
                if (c.path(f.obj)) |p| return c.member(p, f.name, null, want, e.span);
                if (c.oldPart(e)) |n| return n;
                return c.fieldOf(c.expr(f.obj, .hole), f.name, e.span);
            },
            .index => |x| {
                const obj = c.settled(c.expr(x.obj, .hole));
                if (x.index.kind == .range) {
                    const r = x.index.kind.range;
                    const name: ast.Name = .{ .text = "slice", .span = x.index.span };
                    if (s.types.kind(obj.ty) == .array) return c.fail("TYP_INDEX", e.span, "an array has no slices; `.to_vec()` makes a `Vec`, which has them", .{});
                    if (obj.ty != .str and s.types.kind(obj.ty) != .vec and obj.ty != .err) return c.fail("TYP_INDEX", e.span, "{s} has no slices", .{s.show(obj.ty)});
                    const args = c.list(ast.Arg, 2);
                    args[0] = .{ .is_mut = false, .expr = r.from };
                    args[1] = .{ .is_mut = false, .expr = r.to };
                    const call_node = c.methodCall(obj, null, name, args, want, e.span);
                    if (!r.open_end) return call_node;
                    const open = s.arena.create(Node) catch @panic("out of memory");
                    open.* = call_node.*;
                    open.open_end = true;
                    return open;
                }
                return c.indexOf(obj, x.index, e.span);
            },
            .range => return c.fail("TYP_RANGE", e.span, "a range only works in `for i in a..b` and `x[a..b]`", .{}),
            .call => |k| {
                if (c.oldPart(e)) |n| return n;
                if (k.callee.kind == .ident and std.mem.eql(u8, k.callee.kind.ident, "old")) {
                    if (k.types.len == 0 and k.args.len == 1 and !k.args[0].is_mut and k.args[0].expr.kind == .ident) {
                        if (c.snapshot(k.args[0].expr.kind.ident)) |id| return c.node(c.locals.items[id].ty, e.span, .{ .local = id });
                    }
                    return c.fail("CTR_OLD", e.span, "`old` takes one parameter name in an `ensures` clause", .{});
                }
                if (k.types.len == 0) return c.call(k.callee, k.args, want, e.span);
                // The function to be called picks its types up again by where the call is.
                c.given.append(s.arena, .{ .span = e.span, .types = k.types }) catch @panic("out of memory");
                const had = s.diags.errors;
                const n = c.call(k.callee, k.args, want, e.span);
                if (c.given.pop()) |g| if (!g.used and s.diags.errors == had) return c.fail("TYP_NOT_GENERIC", e.span, "this call takes no types", .{});
                return n;
            },
            .dot => |d| {
                if (want == .err) {
                    if (d.args) |args| for (args) |a| {
                        _ = c.expr(a.expr, .err);
                    };
                    return c.bad(e.span);
                }
                const a = s.adtOf(want) orelse {
                    // `.some(x)` says enough by itself, and so do the others when nothing else is asked for.
                    if (want == .hole and d.args != null and std.mem.eql(u8, d.name.text, "some")) return c.variant(s.option, d.name, d.args, s.optionOf(.hole), e.span);
                    if (want == .hole and d.args == null and std.mem.eql(u8, d.name.text, "none")) return c.variant(s.option, d.name, d.args, s.optionOf(.hole), e.span);
                    if (want == .hole and d.args != null and (std.mem.eql(u8, d.name.text, "ok") or std.mem.eql(u8, d.name.text, "err"))) return c.variant(s.result, d.name, d.args, s.resultOf(.hole, .hole), e.span);
                    // What is inside is still looked at, so that nothing there counts as unused.
                    if (d.args) |args| for (args) |x| {
                        _ = c.expr(x.expr, .err);
                    };
                    if (want == .hole) return c.fail("TYP_CANNOT_INFER", e.span, "it is not clear which enum `.{s}` belongs to; write `SomeEnum.{s}`", .{ d.name.text, d.name.text });
                    return c.fail("TYP_MISMATCH", e.span, "expected {s}, which has no variant `{s}`", .{ s.show(want), d.name.text });
                };
                return c.variant(a.id, d.name, d.args, want, e.span);
            },
            .struct_lit => |l| return c.structLit(l.path, l.fields, want, e.span),
            .vec_lit => |xs| {
                const want_elem = s.elemOf(want) orelse .hole;
                const fixed_ = s.types.kind(want) == .array;
                if (fixed_ and xs.len != s.types.kind(want).array.len) {
                    for (xs) |x| _ = c.expr(x, want_elem);
                    const len = s.types.kind(want).array.len;
                    return c.fail("TYP_ARRAY_LENGTH", e.span, "{s} has {d} element{s}, and here {s} {d}", .{ s.show(want), len, if (len == 1) "" else "s", if (xs.len == 1) "is" else "are", xs.len });
                }
                if (xs.len == 0) return c.node(if (fixed_) want else s.types.get(.{ .vec = want_elem }), e.span, .{ .vec_new = &.{} });
                const out = c.list(*const Node, xs.len);
                var elem = want_elem;
                for (xs, out) |x, *o| {
                    const hint = if (want_elem == .hole and s.types.kind(elem) == .fn_) s.types.fnHint(elem) else elem;
                    const raw = c.part(c.expr(x, hint));
                    if (want_elem == .hole and raw.ty != .never) {
                        if (elem == .hole or s.types.mentions(elem, .hole)) elem = raw.ty else if (s.types.joinFn(elem, raw.ty)) |joined| elem = joined;
                    } else if ((elem == .hole or s.types.mentions(elem, .hole)) and raw.ty != .never) elem = raw.ty;
                    o.* = c.fit(raw, elem);
                    if (o.*.ty == .unit) _ = c.fail("TYP_NO_VALUE", x.span, "there is no value here", .{});
                }
                for (out) |*o| o.* = c.settle(o.*, elem);
                if (fixed_) return c.array(elem, @intCast(xs.len), e.span, .{ .vec_new = out });
                c.alloc(e.span, "making a `Vec`");
                return c.node(s.types.get(.{ .vec = elem }), e.span, .{ .vec_new = out });
            },
            .repeat => |r| {
                const len = if (c.fixedLen(r.len)) s.arrayLen(c.module, r.len) else null;
                const want_elem = s.elemOf(want) orelse .hole;
                const x = c.part(c.expect(r.value, want_elem));
                if (x.ty == .unit) return c.fail("TYP_NO_VALUE", r.value.span, "there is no value here", .{});
                const elem = if (want_elem == .hole or s.types.mentions(want_elem, .hole)) x.ty else want_elem;
                return c.array(elem, len orelse return c.bad(e.span), e.span, .{ .repeat = c.settle(x, elem) });
            },
            .lambda => |l| return c.lambda(l, want, e.span),
            .neg => |x| {
                if (x.kind == .int) return c.intLiteral(x.kind.int, true, want, e.span);
                const n = c.expr(x, want);
                if (n.ty == .err) return n;
                if (!n.ty.isSigned() and n.ty != .f64) return c.fail("TYP_OPERATOR", e.span, "`-` works on signed numbers, not on {s}", .{s.show(n.ty)});
                return c.node(n.ty, e.span, .{ .neg = n });
            },
            .not => |x| {
                const n = c.expr(x, .bool_);
                if (n.ty != .bool_ and n.ty != .err and n.ty != .never) return c.fail("TYP_OPERATOR", e.span, "`!` works on `bool`, not on {s}", .{s.show(n.ty)});
                return c.node(.bool_, e.span, .{ .not = n });
            },
            .bit_not => |x| {
                const n = c.expr(x, want);
                if (n.ty == .err) return n;
                if (!n.ty.isInt()) return c.fail("TYP_OPERATOR", e.span, "`~` works on integers, not on {s}", .{s.show(n.ty)});
                return c.node(n.ty, e.span, .{ .bit_not = n });
            },
            .binary => |b| return c.binary(b.op, b.op_span, b.lhs, b.rhs, want, e.span),
            .try_ => |x| return c.try_(x, want, e.span),
            .block => |b| return c.block(b, want),
            .if_ => |f| {
                c.push();
                const conds = c.conditions(f.conds);
                if (f.else_ == null) {
                    const then = c.block(f.then, .unit);
                    c.pop();
                    if (want != .unit and want != .hole and want != .err) return c.fail("TYP_NO_VALUE", e.span, "this `if` has no `else`, so it has no value; expected {s}", .{s.show(want)});
                    return c.node(.unit, e.span, .{ .if_ = .{ .conds = conds, .then = then, .else_ = null } });
                }
                const any_fn = s.types.isAnyFn(want);
                const flex = want == .hole or any_fn;
                const partial = want == .hole or s.types.mentions(want, .hole) or any_fn;
                // `if x { 0 } else { n }`: the 0 is what n is.
                const first: ?*const Node = if (partial and needsContext(&.{ .kind = .{ .block = f.then }, .span = f.then.span }) and !needsContext(f.else_.?)) c.expr(f.else_.?, want) else null;
                const then_hint = if (first) |x| (if (x.ty != .never and x.ty != .err) (if (flex and s.types.kind(x.ty) == .fn_) s.types.fnHint(x.ty) else x.ty) else want) else want;
                var then = c.block(f.then, then_hint);
                c.pop();
                var ty = if (first) |x| (if (x.ty == .never) then.ty else if (flex and then.ty != .never and then.ty != .err) (s.types.joinFn(x.ty, then.ty) orelse then.ty) else then.ty) else then.ty;
                const other = if (first) |x| x else blk: {
                    const else_want = if (partial and then.ty != .never and then.ty != .err) then.ty else want;
                    if (flex and s.types.kind(else_want) == .fn_) {
                        const raw = c.expr(f.else_.?, s.types.fnHint(else_want));
                        if (s.types.joinFn(else_want, raw.ty)) |joined| {
                            ty = joined;
                            break :blk raw;
                        }
                        break :blk c.fit(raw, else_want);
                    }
                    break :blk c.expect(f.else_.?, else_want);
                };
                if (then.ty == .never) ty = other.ty;
                // The first branch may have been vague, such as `.none`.
                if (partial and s.types.mentions(ty, .hole) and other.ty != .never) {
                    ty = other.ty;
                    then = c.retype(then, ty);
                }
                if (!partial and ty != .never and ty != .err) ty = want;
                if (then.ty == .err or other.ty == .err) ty = .err;
                return c.node(ty, e.span, .{ .if_ = .{ .conds = conds, .then = then, .else_ = other } });
            },
            .match_ => |m| return c.match(m.subject, m.arms, want, e.span),
            .return_ => |v| {
                if (c.in_defer) return c.fail("FLW_IN_DEFER", e.span, "`defer` cannot leave the function", .{});
                if (c.is_const) return c.fail("FLW_NO_FUNCTION", e.span, "there is no function to return from", .{});
                if (v) |x| {
                    if (c.is_test) return c.fail("FLW_NO_FUNCTION", e.span, "a test returns nothing", .{});
                    const n = c.expect(x, c.ret);
                    if (c.ret == .hole or (s.types.mentions(c.ret, .hole) and !s.types.mentions(n.ty, .hole) and n.ty != .err and n.ty != .never)) c.ret = n.ty;
                    return c.node(.never, e.span, .{ .return_ = n });
                }
                if (c.is_test) return c.node(.never, e.span, .{ .return_ = null });
                if (c.ret == .hole) c.ret = .unit;
                if (c.ret != .unit and c.ret != .err) return c.fail("TYP_MISMATCH", e.span, "expected {s} after `return`", .{s.show(c.ret)});
                return c.node(.never, e.span, .{ .return_ = null });
            },
            .break_, .continue_ => {
                if (c.loops.items.len == 0) return c.fail("FLW_NO_LOOP", e.span, "there is no loop here{s}", .{if (c.in_defer) " that `defer` could leave" else ""});
                if (e.kind == .break_) {
                    c.loops.items[c.loops.items.len - 1].has_break = true;
                    return c.node(.never, e.span, .break_);
                }
                return c.node(.never, e.span, .continue_);
            },
        }
    }

    fn array(c: *Ctx, elem: Type, len: u32, span: Span, kind: Node.Kind) *const Node {
        const ty = c.s.types.get(.{ .array = .{ .elem = elem, .len = len } });
        c.s.widen(ty, span);
        return c.node(ty, span, kind);
    }

    /// Fills in what was not known about a part when it was checked.
    fn settle(c: *Ctx, n: *const Node, ty: Type) *const Node {
        return if (c.s.types.mentions(n.ty, .hole)) c.retype(n, ty) else n;
    }

    /// The same node with a type that was filled in later.
    fn retype(c: *Ctx, n: *const Node, ty: Type) *const Node {
        if (n.ty == .never or n.ty == .err) return n;
        const s = c.s;
        var kind = n.kind;
        switch (kind) {
            .block => |*b| if (b.value) |v| {
                b.value = c.retype(v, ty);
            },
            .if_ => |*f| {
                f.then = c.retype(f.then, ty);
                if (f.else_) |x| f.else_ = c.retype(x, ty);
            },
            .match_ => |*m| {
                const arms = c.list(tir.Arm, m.arms.len);
                for (m.arms, arms) |a, *o| o.* = .{ .pattern = a.pattern, .guard = a.guard, .body = c.retype(a.body, ty) };
                m.arms = arms;
            },
            .coalesce => |*k| {
                if (k.value.ty == n.ty) k.value = c.retype(k.value, ty);
                k.other = c.settle(k.other, ty);
            },
            .vec_new => |xs| if (s.elemOf(ty)) |elem| {
                const out = c.list(*const Node, xs.len);
                for (xs, out) |x, *o| o.* = c.settle(x, elem);
                kind = .{ .vec_new = out };
            },
            .repeat => |x| if (s.elemOf(ty)) |elem| {
                kind = .{ .repeat = c.settle(x, elem) };
            },
            .struct_new => |fs| if (s.adtOf(ty)) |a| {
                const out = c.list(tir.FieldInit, fs.len);
                for (fs, out) |f, *o| o.* = .{ .index = f.index, .node = c.settle(f.node, s.types.subst(s.adts.items[a.id].fields[f.index].ty, a.args)) };
                kind = .{ .struct_new = out };
            },
            .enum_new => |e| if (s.adtOf(ty)) |a| {
                const out = c.list(*const Node, e.args.len);
                for (e.args, s.adts.items[a.id].variants[e.variant].payload, out) |x, p, *o| o.* = c.settle(x, s.types.subst(p, a.args));
                kind = .{ .enum_new = .{ .variant = e.variant, .args = out } };
            },
            else => {},
        }
        return c.node(ty, n.span, kind);
    }

    fn need(c: *Ctx, ty: Type, bounds: u64, span: Span, what: []const u8) void {
        if (ty == .err or c.s.satisfies(ty, bounds)) return;
        if (c.s.types.kind(ty) == .param) {
            const p = c.s.types.kind(ty).param;
            const nm = if (bounds & sema.bound_ord != 0) "Ord" else if (bounds & sema.bound_hash != 0) "Hash" else if (bounds & sema.bound_eq != 0) "Eq" else "Show";
            return c.s.diags.err("TYP_BOUND", span, "`{s}` can be anything, so it may not {s}; write `<{s}: {s}>`", .{ p.name, what, p.name, nm });
        }
        c.s.diags.err("TYP_BOUND", span, "{s} cannot {s}: {s}", .{ c.s.show(ty), what, c.s.whyNot(ty, bounds) });
    }

    fn binary(c: *Ctx, op: ast.BinOp, op_span: Span, l: *const ast.Expr, r: *const ast.Expr, want: Type, span: Span) *const Node {
        const s = c.s;
        switch (op) {
            .and_, .or_ => {
                const a = c.expr(l, .bool_);
                const b = c.expr(r, .bool_);
                for ([_]*const Node{ a, b }) |n| if (n.ty != .bool_ and n.ty != .err and n.ty != .never) {
                    return c.fail("TYP_OPERATOR", n.span, "`{s}` joins `bool`s, not {s}", .{ op.text(), s.show(n.ty) });
                };
                return c.node(.bool_, span, if (op == .and_) .{ .and_ = .{ .lhs = a, .rhs = b } } else .{ .or_ = .{ .lhs = a, .rhs = b } });
            },
            .coalesce => {
                const a = c.expr(l, .hole);
                if (a.ty == .err) {
                    _ = c.expr(r, want);
                    return c.bad(span);
                }
                const x = s.adtOf(a.ty);
                if (x == null or (x.?.id != s.option and x.?.id != s.result)) return c.fail("TYP_OPERATOR", op_span, "`??` gives a default for an `Option` or a `Result`, not for {s}", .{s.show(a.ty)});
                const inner = x.?.args[0];
                // `a ?? b` where b may be missing too.
                const flex = want == .hole or s.types.isAnyFn(want);
                const hint = if (flex and s.types.kind(inner) == .fn_) s.types.fnHint(inner) else inner;
                const other = c.expr(r, hint);
                if (other.ty == a.ty and other.ty != inner) return c.node(a.ty, span, .{ .coalesce = .{ .value = a, .other = other } });
                if (flex) if (s.types.joinFn(inner, other.ty)) |joined| return c.node(joined, span, .{ .coalesce = .{ .value = a, .other = other } });
                return c.node(if (inner == .hole) other.ty else inner, span, .{ .coalesce = .{ .value = a, .other = c.fit(other, inner) } });
            },
            else => {},
        }
        const compares = switch (op) {
            .eq, .ne, .lt, .le, .gt, .ge => true,
            else => false,
        };
        const hint: Type = if (compares) .hole else want;
        var a: *const Node = undefined;
        var b: *const Node = undefined;
        // How far to shift says nothing about what is shifted.
        if (needsContext(l) and !needsContext(r) and op != .shl and op != .shr) {
            b = c.expr(r, hint);
            a = c.expr(l, b.ty);
        } else {
            a = c.expr(l, hint);
            b = c.expr(r, a.ty);
        }
        if (a.ty == .err or b.ty == .err) return c.bad(span);
        if (a.ty == .never) return c.part(a);
        if (b.ty == .never) return c.part(b);
        const out_op = std.meta.stringToEnum(tir.BinOp, @tagName(op)).?;
        if (a.ty != b.ty and !(op == .shl or op == .shr)) {
            const partial = s.types.mentions(a.ty, .hole) and c.assignable(b.ty, a.ty);
            if (partial) a = c.retype(a, b.ty) else {
                if (a.ty.isNumber() and b.ty.isNumber()) return c.fail("TYP_MIXED_NUMBERS", op_span, "`{s}` needs the same type on both sides: {s} and {s}; convert one with `.to_{s}()`", .{ op.text(), s.show(a.ty), s.show(b.ty), @tagName(if (b.ty == .f64) b.ty else a.ty) });
                if (op == .add and (a.ty == .str or b.ty == .str)) return c.fail("TYP_OPERATOR", op_span, "`+` cannot join {s} and {s}; write `\"${{a}}${{b}}\"`", .{ s.show(a.ty), s.show(b.ty) });
                return c.fail("TYP_OPERATOR", op_span, "`{s}` needs the same type on both sides, not {s} and {s}", .{ op.text(), s.show(a.ty), s.show(b.ty) });
            }
        }
        const ty = a.ty;
        switch (op) {
            .eq, .ne => {
                if (ty == .unit and !c.isInstance()) return c.fail("TYP_NO_VALUE", span, "there is no value here to compare", .{});
                c.need(ty, sema.bound_eq, op_span, "be compared");
                return c.node(.bool_, span, .{ .binary = .{ .op = out_op, .lhs = a, .rhs = b } });
            },
            .lt, .le, .gt, .ge => {
                c.need(ty, sema.bound_ord, op_span, "be ordered");
                return c.node(.bool_, span, .{ .binary = .{ .op = out_op, .lhs = a, .rhs = b } });
            },
            .add => if (ty == .str) {
                c.alloc(span, "joining strings");
                return c.node(.str, span, .{ .binary = .{ .op = .add, .lhs = a, .rhs = b } });
            },
            .rem, .bit_and, .bit_or, .bit_xor, .shl, .shr => if (ty == .f64) return c.fail("TYP_OPERATOR", op_span, "`{s}` works on integers, not on `f64`", .{op.text()}),
            else => {},
        }
        if (!ty.isNumber()) return c.fail("TYP_OPERATOR", op_span, "`{s}` works on numbers, not on {s}", .{ op.text(), s.show(ty) });
        if ((op == .shl or op == .shr) and !b.ty.isInt()) return c.fail("TYP_OPERATOR", b.span, "shift by an integer", .{});
        return c.node(ty, span, .{ .binary = .{ .op = out_op, .lhs = a, .rhs = b } });
    }

    fn try_(c: *Ctx, x: *const ast.Expr, want: Type, span: Span) *const Node {
        const s = c.s;
        // Ask for what the caller wants inside, whatever the error is.
        const hint: Type = if (want == .hole or want == .err) .hole else if (s.adtOf(c.ret) != null and s.adtOf(c.ret).?.id == s.option) s.optionOf(want) else s.resultOf(want, .hole);
        const n = c.expr(x, hint);
        if (n.ty == .err) return n;
        if (n.ty == .never) return n;
        const a = s.adtOf(n.ty);
        if (a == null or (a.?.id != s.option and a.?.id != s.result)) return c.fail("TYP_TRY", span, "`?` works on a `Result` or an `Option`, not on {s}", .{s.show(n.ty)});
        if (c.in_defer) return c.fail("FLW_IN_DEFER", span, "`defer` cannot leave the function; handle the error here", .{});
        if (c.is_const) return c.fail("FLW_NO_FUNCTION", span, "there is no function to return the error from", .{});
        const inner = a.?.args[0];
        // In a closure that does not say what it returns, the first `?` decides.
        if (s.types.mentions(c.ret, .hole)) c.ret = c.merged(c.ret, if (a.?.id == s.option) s.optionOf(.hole) else s.resultOf(.hole, a.?.args[1]));
        if (s.adtOf(c.ret)) |r| if (r.id == s.result and r.args[1] == .hole) return c.fail("TYP_CLOSURE_RESULT", span, "say what this closure returns, so `?` knows where the error goes: `|x| -> Result(T, E) {{ ... }}`", .{});
        const r = s.adtOf(c.ret);
        if (c.ret == .err) return c.node(inner, span, .{ .try_ = .{ .value = n, .convert = .none } });
        if (a.?.id == s.option) {
            if (r == null or r.?.id != s.option) return c.fail("TYP_TRY", span, "`?` on an `Option` needs a function that returns an `Option`; this one returns {s}. Use `?? return ...`, or `.ok_or(...)?`", .{s.show(c.ret)});
            return c.node(inner, span, .{ .try_ = .{ .value = n, .convert = .option } });
        }
        if (r == null or r.?.id != s.result) return c.fail("TYP_TRY", span, "`?` passes the error on, so the function must return a `Result`; this one returns {s}", .{s.show(c.ret)});
        const from = a.?.args[1];
        const to = r.?.args[1];
        if (from == to or from == .hole or from == .err or to == .err) return c.node(inner, span, .{ .try_ = .{ .value = n, .convert = .none } });
        if (to == s.error_) {
            if (!s.satisfies(from, sema.bound_show)) return c.fail("TYP_TRY", span, "{s} cannot become an `Error`: {s}", .{ s.show(from), s.whyNot(from, sema.bound_show) });
            c.alloc(span, "turning an error into `Error`");
            return c.node(inner, span, .{ .try_ = .{ .value = n, .convert = .show } });
        }
        if (s.adtOf(to)) |t| {
            const d = s.adts.items[t.id];
            var found: ?u32 = null;
            for (d.variants, 0..) |v, i| if (v.payload.len == 1 and s.types.subst(v.payload[0], t.args) == from) {
                if (found != null) return c.fail("TYP_TRY", span, "both `{s}` and `{s}` hold {s}; choose with `.map_err(...)`", .{ d.variants[found.?].name, v.name, s.show(from) });
                found = @intCast(i);
            };
            if (found) |i| {
                c.alloc(span, "wrapping an error");
                return c.node(inner, span, .{ .try_ = .{ .value = n, .convert = .{ .wrap = i } } });
            }
        }
        return c.fail("TYP_TRY", span, "the error here is {s}, but this function's is {s}; add a variant that holds it, or use `.map_err(...)`", .{ s.show(from), s.show(to) });
    }

    fn match(c: *Ctx, subject: *const ast.Expr, arms: []const ast.Arm, want: Type, span: Span) *const Node {
        const s = c.s;
        const n = c.settled(c.expr(subject, .hole));
        const out = c.list(tir.Arm, arms.len);
        var rows: std.ArrayList(*const tir.Pattern) = .empty;
        const any_fn = s.types.isAnyFn(want);
        const flex = want == .hole or any_fn;
        const partial = want == .hole or s.types.mentions(want, .hole) or any_fn;
        var ty: Type = if (partial) .never else want;
        var ends = true;
        var failed = false;
        var wrong = false;
        // Arms that are only a literal or `.name` come last, when the others have said what the type is.
        for (0..2) |round| for (arms, out) |a, *o| {
            if (@intFromBool(partial and needsContext(a.body)) != round) continue;
            c.push();
            const before = s.diags.errors;
            const pat = c.pattern(a.pattern, n.ty, .bind);
            if (s.diags.errors > before) wrong = true;
            const guard = if (a.guard) |g| c.expect(g, .bool_) else null;
            const arm_want = if (partial and ty != .never) ty else want;
            const body = if (flex and s.types.kind(arm_want) == .fn_) blk: {
                const raw = c.expr(a.body, s.types.fnHint(arm_want));
                if (ty == .never) break :blk if (any_fn) c.fit(raw, want) else raw;
                if (s.types.joinFn(arm_want, raw.ty)) |joined| {
                    ty = joined;
                    break :blk raw;
                }
                break :blk c.fit(raw, arm_want);
            } else c.expect(a.body, arm_want);
            c.pop();
            if (body.ty != .never) ends = false;
            if (body.ty == .err) failed = true;
            if (partial and body.ty != .never and body.ty != .err and (ty == .never or s.types.mentions(ty, .hole))) ty = body.ty;
            o.* = .{ .pattern = pat, .guard = guard, .body = body };
        };
        for (arms, out) |a, o| {
            // A pattern that is wrong counts as one that takes everything.
            if (n.ty != .err and !wrong) for (rows.items) |r| if (c.covers(r, o.pattern)) {
                s.diags.err("PAT_UNREACHABLE", a.pattern.span, "an arm above already matches {s}", .{if (r.kind == .wildcard or r.kind == .bind) "everything" else "this"});
                break;
            };
            if (a.guard == null) rows.append(s.arena, o.pattern) catch @panic("out of memory");
        }
        c.exhaustive(n.ty, rows.items, .{ .file = span.file, .start = span.start, .end = span.start + 5 }, "add an arm for it, or `_ => ...`");
        if (failed) return c.bad(span);
        if (partial) for (out) |*o| if (s.types.mentions(o.body.ty, .hole)) {
            o.body = c.retype(o.body, ty);
        };
        return c.node(if (ends) .never else ty, span, .{ .match_ = .{ .subject = n, .arms = out } });
    }

    /// What two half-known types say together: `Result(i64, _)` and `Result(_, E)` make `Result(i64, E)`.
    fn merged(c: *Ctx, a: Type, b: Type) Type {
        const s = c.s;
        if (a == .hole) return b;
        const x = s.adtOf(a) orelse return a;
        const y = s.adtOf(b) orelse return a;
        if (x.id != y.id) return a;
        const args = c.list(Type, x.args.len);
        for (x.args, y.args, args) |p, q, *o| o.* = c.merged(p, q);
        return s.types.get(.{ .adt = .{ .id = x.id, .args = args } });
    }

    fn lambda(c: *Ctx, l: ast.Lambda, want: Type, span: Span) *const Node {
        const s = c.s;
        const wf = if (s.types.kind(want) == .fn_) s.types.kind(want).fn_ else null;
        if (wf == null and want != .hole and want != .err) return c.fail("TYP_MISMATCH", span, "expected {s}, found a closure", .{s.show(want)});
        if (wf) |f| if (f.params.len != l.params.len) return c.fail("TYP_ARITY", span, "this closure should take {d} parameter{s}: {s}", .{ f.params.len, if (f.params.len == 1) "" else "s", s.show(want) });
        var ret: Type = if (l.ret) |t| c.resolve(t) else if (wf) |f| f.ret else .hole;
        const loose = ret != .hole and s.types.mentions(ret, .hole);
        const before = .{ s.diags.list.items.len, s.diags.errors, s.needed.items.len, s.rounds };
        var in: Ctx = .{ .s = s, .module = c.module, .ret = ret, .tparams = c.tparams, .targs = c.targs, .self_type = c.self_type, .generic = c.generic, .parent = c };
        in.push();
        const params = c.list(types.FnParam, l.params.len);
        const ids = c.list(u32, l.params.len);
        for (l.params, params, ids, 0..) |p, *o, *id, i| {
            const given: Type = if (wf) |f| f.params[i].ty else .hole;
            var ty: Type = if (p.ty) |t| c.resolve(t) else given;
            if (ty == .hole or s.types.mentions(ty, .hole)) {
                s.diags.err("TYP_CANNOT_INFER", p.name.span, "the type of `{s}` is not clear; write `|{s}: T|`", .{ p.name.text, p.name.text });
                ty = .err;
            }
            if (wf) |f| {
                if (given != .hole and !s.types.mentions(given, .hole) and ty != given and ty != .err and given != .err) s.diags.err("TYP_MISMATCH", p.name.span, "expected {s}, found {s}", .{ s.show(given), s.show(ty) });
                if (f.params[i].is_mut != p.is_mut) s.diags.err("TYP_MUT_MISMATCH", p.name.span, "{s}", .{if (p.is_mut) "this parameter cannot be `mut`: the caller does not allow changes" else "write `mut` before the name: the function is called to change it"});
            }
            const is_mut = if (wf) |f| f.params[i].is_mut else p.is_mut;
            o.* = .{ .ty = ty, .is_mut = is_mut };
            id.* = in.declare(p.name.text, ty, if (is_mut) .param_mut else .param, p.name.span);
        }
        const body = in.expect(l.body, ret);
        in.pop();
        if (l.ret == null and (loose or (ret == .hole and in.ret != .hole))) {
            // The body says the rest. With all of it known, look at the body again: what was vague
            // the first time, like a `return .err(...)` above the first `.ok(...)`, is clear now.
            const full = if (body.ty == .never or body.ty == .err) in.ret else c.merged(body.ty, in.ret);
            if ((ret == .hole or !s.types.mentions(full, .hole)) and !s.types.mentions(full, .err) and full != .never) {
                s.diags.list.shrinkRetainingCapacity(before[0]);
                s.diags.errors = before[1];
                // A default that was needed in there was read by itself, and its messages went with the rest. The
                // round of its struct would have said them later, so it is read once more. Not if that round began
                // in here too: then it has lost the messages of all its defaults, as it always did.
                while (s.needed.items.len > before[2]) {
                    const early = s.needed.pop().?;
                    if (early.round <= before[3]) _ = s.alone.remove(early.default);
                }
                return c.lambda(l, s.types.get(.{ .fn_ = .{ .params = params, .effects = if (wf) |f| f.effects else types.any_effect, .ret = full } }), span);
            }
        }
        if (ret == .hole or loose) {
            // One that never comes back gives nothing.
            ret = if (in.ret != .hole) in.ret else if (body.ty == .never) .unit else body.ty;
            if (in.ret != .hole and body.ty != .never and body.ty != .err and !c.assignable(body.ty, in.ret)) _ = c.mismatch(body, in.ret);
        }
        in.ret = ret;
        if (in.captures.items.len > 0) c.alloc(span, "making a closure that holds variables");
        const ty = s.types.get(.{ .fn_ = .{ .params = params, .effects = in.effects, .ret = ret } });
        if (body.ty == .err or (s.types.mentions(ret, .hole) and s.diags.errors != before[1])) return c.bad(span);
        return c.node(ty, span, .{ .lambda = in.finish("closure", ids, body) });
    }

    fn structLit(c: *Ctx, p: *const ast.Expr, inits: []const ast.FieldInit, want: Type, span: Span) *const Node {
        const s = c.s;
        const found = c.path(p) orelse {
            for (inits) |f| _ = c.expr(f.value, .hole);
            return c.fail("TYP_UNKNOWN", p.span, "there is no struct with this name here", .{});
        };
        const id = switch (found) {
            .adt => |i| i,
            else => return c.fail("TYP_NOT_A_STRUCT", p.span, "this is not a struct", .{}),
        };
        const d = s.adts.items[id];
        if (d.is_enum) return c.fail("TYP_NOT_A_STRUCT", p.span, "`{s}` is an enum; make a value with `{s}.variant(...)`", .{ d.name, d.name });
        var slots: [8]Type = @splat(.hole);
        const n = d.type_params.len;
        if (s.adtOf(want)) |w| if (w.id == id) @memcpy(slots[0..n], w.args);
        const out = c.list(tir.FieldInit, d.fields.len);
        var count: usize = 0;
        var whole = true;
        for (inits, 0..) |f, k| {
            const i = d.field(f.name.text) orelse {
                _ = c.expr(f.value, .hole);
                _ = c.fail("NAM_UNKNOWN_FIELD", f.name.span, "`{s}` has no field `{s}`{s}", .{ d.name, f.name.text, c.closest(d, f.name.text) });
                continue;
            };
            for (inits[0..k]) |g| if (std.mem.eql(u8, g.name.text, f.name.text)) {
                _ = c.fail("NAM_DUPLICATE", f.name.span, "`{s}` is given twice", .{f.name.text});
                whole = false;
            };
            if (f.name.text[0] == '_' and d.module != c.module) _ = c.fail("NAM_PRIVATE", f.name.span, "`{s}` is private: a name that starts with `_` stays in its file", .{f.name.text});
            s.use(.{ .span = f.name.span, .def = d.fields[i].span, .what = .{ .value = .{ .name = f.name.text, .ty = d.fields[i].ty } } });
            const v = c.part(c.expect(f.value, s.types.subst(d.fields[i].ty, slots[0..n])));
            s.types.infer(d.fields[i].ty, v.ty, slots[0..n]);
            if (count < out.len) {
                out[count] = .{ .index = i, .node = v };
                count += 1;
            }
        }
        var lacking: std.ArrayList(u8) = .empty;
        for (d.fields, 0..) |f, i| {
            const given = for (inits) |g| {
                if (std.mem.eql(u8, g.name.text, f.name)) break true;
            } else false;
            if (given) continue;
            if (f.default) |e| {
                // What a trait's method means in there does not depend on who uses it.
                if (n > 0) {
                    defaults(s, id);
                    needed(s, id, i);
                }
                // Defaults see the names of the struct's own file.
                for (s.open_defaults.items) |o| if (o == e) return c.fail("TYP_ENDLESS", e.span, "the default of `{s}.{s}` needs itself", .{ d.name, f.name });
                s.open_defaults.append(s.arena, e) catch @panic("out of memory");
                const v = c.elsewhere(d.module, d.type_params, slots[0..n], e, s.types.subst(f.ty, slots[0..n]));
                _ = s.open_defaults.pop();
                if (count < out.len) {
                    out[count] = .{ .index = @intCast(i), .node = v };
                    count += 1;
                }
                continue;
            }
            if (lacking.items.len > 0) lacking.appendSlice(s.arena, ", ") catch @panic("out of memory");
            lacking.appendSlice(s.arena, f.name) catch @panic("out of memory");
        }
        if (lacking.items.len > 0) return c.fail("TYP_MISSING_FIELDS", span, "`{s}` also needs: {s}", .{ d.name, lacking.items });
        if (!whole or count < out.len) return c.bad(span);
        const ty = s.types.get(.{ .adt = .{ .id = id, .args = slots[0..n] } });
        if (n > 0) s.widen(ty, span);
        for (out) |*o| o.node = c.settle(o.node, s.types.subst(d.fields[o.index].ty, slots[0..n]));
        return c.settled(c.node(ty, span, .{ .struct_new = out[0..count] }));
    }

    fn elsewhere(c: *Ctx, module: u32, tparams: []const sema.TypeParam, targs: []const Type, e: *const ast.Expr, want: Type) *const Node {
        const saved = .{ c.module, c.tparams, c.targs, c.scopes, c.parent };
        c.module = module;
        c.tparams = tparams;
        c.targs = c.s.arena.dupe(Type, targs) catch @panic("out of memory");
        c.scopes = .empty;
        c.parent = null;
        c.push();
        const n = c.expect(e, want);
        c.pop();
        c.module, c.tparams, c.targs, c.scopes, c.parent = saved;
        return n;
    }

    fn variant(c: *Ctx, id: u32, name: ast.Name, args: ?[]const ast.Arg, want: Type, span: Span) *const Node {
        const s = c.s;
        const d = s.adts.items[id];
        const i = d.variant(name.text) orelse {
            s.use(.{ .span = name.span, .def = null, .what = .{ .adt = id } });
            if (args) |list_| for (list_) |a| {
                _ = c.expr(a.expr, .hole);
            };
            return c.fail("NAM_UNKNOWN_VARIANT", name.span, "`{s}` has no {s} `{s}`{s}", .{ d.name, if (d.is_enum) "variant" else "function", name.text, c.variantList(d) });
        };
        s.use(.{ .span = name.span, .def = d.variants[i].span, .what = .{ .adt = id } });
        const payload = d.variants[i].payload;
        const given = args orelse &.{};
        // `.ok` is a whole value when all it would hold is `unit`.
        if (given.len == 0 and payload.len > 0) if (s.adtOf(want)) |w| if (w.id == id) {
            const units = for (payload) |p| {
                if (s.types.subst(p, w.args) != .unit) break false;
            } else true;
            if (units) {
                const out = c.list(*const Node, payload.len);
                for (out) |*o| o.* = c.node(.unit, span, .unit);
                return c.node(want, span, .{ .enum_new = .{ .variant = i, .args = out } });
            }
        };
        if (payload.len != given.len) {
            for (given) |a| _ = c.expr(a.expr, .hole);
            return c.fail("TYP_ARITY", span, "`.{s}` holds {d} value{s}, not {d}", .{ name.text, payload.len, if (payload.len == 1) "" else "s", given.len });
        }
        var slots: [8]Type = @splat(.hole);
        const n = d.type_params.len;
        if (s.adtOf(want)) |w| if (w.id == id) @memcpy(slots[0..n], w.args);
        const out = c.list(*const Node, payload.len);
        for (given, payload, out) |a, p, *o| {
            if (a.is_mut) s.diags.err("TYP_MUT_MISMATCH", a.expr.span, "a variant holds a value; drop the `mut`", .{});
            o.* = c.part(c.expect(a.expr, s.types.subst(p, slots[0..n])));
            s.types.infer(p, o.*.ty, slots[0..n]);
            if (o.*.ty == .unit and p != .unit and s.types.subst(p, slots[0..n]) != .unit) _ = c.fail("TYP_NO_VALUE", a.expr.span, "there is no value here", .{});
        }
        const ty = s.types.get(.{ .adt = .{ .id = id, .args = slots[0..n] } });
        if (n > 0) s.widen(ty, span);
        for (out, payload) |*o, p| {
            const whole = s.types.subst(p, slots[0..n]);
            o.* = c.settle(o.*, whole);
            if (s.boxed(ty, whole)) c.alloc(span, "a value inside a value of the same type, which lies on the heap");
        }
        return c.node(ty, span, .{ .enum_new = .{ .variant = i, .args = out } });
    }

    // ---- calls

    /// `module.name`, `Type.name`, `Enum.variant`, called or not.
    fn member(c: *Ctx, p: Path, name: ast.Name, args: ?[]const ast.Arg, want: Type, span: Span) *const Node {
        const s = c.s;
        switch (p) {
            .module => |m| {
                const sym = s.modules[m].names.get(name.text) orelse {
                    if (args) |list_| for (list_) |a| {
                        _ = c.expr(a.expr, .hole);
                    };
                    const hint: []const u8 = for (s.modules[m].names.keys()) |k| {
                        if (near(k, name.text)) break s.diags.print("; did you mean `{s}`?", .{k});
                    } else "";
                    return c.fail("NAM_UNKNOWN", name.span, "`{s}` has no `{s}`{s}", .{ s.modules[m].name, name.text, hint });
                };
                if (!s.isPub(sym)) c.private(name, m);
                if (args == null) return c.symbol(sym, name.span);
                if (sym == .fn_) {
                    s.use(.{ .span = name.span, .def = s.symSpan(sym), .what = .{ .fn_ = sym.fn_ } });
                    return c.callFn(sym.fn_, null, args.?, want, name.span, span);
                }
                return c.callValue(c.symbol(sym, name.span), args.?, span);
            },
            .adt => |id| {
                const d = &s.adts.items[id];
                if (d.methods.get(name.text)) |f| {
                    s.use(.{ .span = name.span, .def = s.fns.items[f].decl.name.span, .what = .{ .fn_ = f } });
                    if (!s.fns.items[f].is_pub and d.module != c.module) c.private(name, d.module);
                    if (args == null) return c.symbol(.{ .fn_ = f }, name.span);
                    return c.callFn(f, null, args.?, want, name.span, span);
                }
                return c.variant(id, name, args, want, span);
            },
            .builtin => |b| {
                const key = s.diags.print("{s}.{s}", .{ b.name, name.text });
                if (s.core_methods.get(key)) |f| {
                    s.use(.{ .span = name.span, .def = s.fns.items[f].decl.name.span, .what = .{ .fn_ = f } });
                    if (!s.fns.items[f].is_pub and c.module != 0) c.private(name, 0);
                    if (args == null) return c.symbol(.{ .fn_ = f }, name.span);
                    return c.callFn(f, null, args.?, want, name.span, span);
                }
                if (args) |list_| for (list_) |a| {
                    _ = c.expr(a.expr, .hole);
                };
                return c.fail("NAM_UNKNOWN", name.span, "`{s}` has no `{s}`", .{ b.name, name.text });
            },
        }
    }

    fn call(c: *Ctx, callee: *const ast.Expr, args: []const ast.Arg, want: Type, span: Span) *const Node {
        const s = c.s;
        switch (callee.kind) {
            .ident => |name| if (!c.hasLocal(name)) {
                const sym = c.find(name) orelse {
                    for (args) |a| _ = c.expr(a.expr, .hole);
                    if (types.primitives.has(name)) return c.fail("NAM_TYPE_AS_VALUE", callee.span, "convert a number with a method: `x.to_{s}()`", .{name});
                    return c.unknown(name, callee.span);
                };
                c.closed(.{ .text = name, .span = callee.span }, sym);
                if (sym == .fn_) {
                    s.use(.{ .span = callee.span, .def = s.symSpan(sym), .what = .{ .fn_ = sym.fn_ } });
                    return c.callFn(sym.fn_, null, args, want, callee.span, span);
                }
                if (sym == .adt) return c.fail("NAM_TYPE_AS_VALUE", callee.span, "`{s}` is a type; make a value with `{s} {{ ... }}`", .{ name, name });
            },
            .field => |f| {
                if (c.path(f.obj)) |p| return c.member(p, f.name, args, want, span);
                // The receiver is changed in place when the method says `mut self`.
                const obj = c.expr(f.obj, c.receiverHint(f.name.text, want));
                return c.methodCall(obj, f.obj, f.name, args, want, span);
            },
            else => {},
        }
        return c.callValue(c.expr(callee, .hole), args, span);
    }

    /// What the caller wants, seen from inside `decode(x).context("...")`.
    fn receiverHint(c: *Ctx, name: []const u8, want: Type) Type {
        const w = c.s.adtOf(want) orelse return .hole;
        if (w.id != c.s.result) return .hole;
        if (std.mem.eql(u8, name, "context") or std.mem.eql(u8, name, "map_err")) return c.s.resultOf(w.args[0], .hole);
        if (std.mem.eql(u8, name, "ok_or")) return c.s.optionOf(w.args[0]);
        return .hole;
    }

    const Method = union(enum) { fn_: u32, trait: *const sema.Fn, convert: struct { to: Type, wrap: bool } };

    fn method(c: *Ctx, ty: Type, name: []const u8) ?Method {
        const s = c.s;
        if (ty.isNumber()) {
            for ([_][]const u8{ "to_", "wrap_" }, 0..) |prefix, i| if (std.mem.startsWith(u8, name, prefix)) {
                const to = types.primitives.get(name[prefix.len..]) orelse continue;
                if (to.isInt() or (to == .f64 and i == 0)) return .{ .convert = .{ .to = to, .wrap = i == 1 } };
            };
        }
        switch (s.types.kind(ty)) {
            .adt => |a| if (s.adts.items[a.id].methods.get(name)) |id| return .{ .fn_ = id },
            .vec => if (s.core_methods.get(s.diags.print("Vec.{s}", .{name}))) |id| return .{ .fn_ = id },
            .map => if (s.core_methods.get(s.diags.print("HashMap.{s}", .{name}))) |id| return .{ .fn_ = id },
            .param => |p| {
                var b = p.bounds >> sema.first_trait;
                while (b != 0) : (b &= b - 1) for (s.traits.items[@ctz(b)].methods) |*m| {
                    if (std.mem.eql(u8, m.name, name)) return .{ .trait = m };
                };
                return null;
            },
            .simple => {
                const prim = if (ty == .bool_) "bool" else @tagName(ty);
                if (s.core_methods.get(s.diags.print("{s}.{s}", .{ prim, name }))) |id| return .{ .fn_ = id };
            },
            .array, .fn_ => {},
        }
        for (s.impls.items) |im| if (im.target == ty) for (s.traits.items[im.trait].methods, im.methods) |m, id| {
            if (id != 0 and std.mem.eql(u8, m.name, name)) return .{ .fn_ = id };
        };
        return null;
    }

    /// Maps got `entry` after 0.2.1. A map that a trait of the program gave a method of that name still means that one.
    /// What a call means is settled where it is first checked, and that is a function or the default of a field by
    /// itself: one use of it may have such a map where the code by itself means the map's own `entry`.
    fn ownEntry(c: *Ctx, ty: Type, name: ast.Name) ?Method {
        const s = c.s;
        if (s.types.kind(ty) != .map or !std.mem.eql(u8, name.text, "entry")) return null;
        // Where the code by itself asked a trait, every use has a type of its own, and nothing is settled for all.
        const asked = c.askedTrait(ty, name);
        if (!asked) if (s.own_entry.get(Sema.spot(name.span))) |id| return if (id == 0) null else .{ .fn_ = id };
        const found: u32 = found: {
            for (s.impls.items) |im| if (im.target == ty) for (s.traits.items[im.trait].methods, im.methods) |m, id| {
                if (id != 0 and std.mem.eql(u8, m.name, "entry")) break :found id;
            };
            break :found 0;
        };
        if (!asked) s.own_entry.put(s.arena, Sema.spot(name.span), found) catch @panic("out of memory");
        return if (found == 0) null else .{ .fn_ = found };
    }

    /// The code by itself asked a trait for `entry` here, through a bound, and this use has a map. If the map lacks
    /// the trait, the map's own `entry` is not what was asked for: there is no method, as before maps had one. (It
    /// is the one place that notices such a bound of a struct, which is not looked at where the struct is used.)
    fn askedTrait(c: *Ctx, ty: Type, name: ast.Name) bool {
        return c.s.types.kind(ty) == .map and std.mem.eql(u8, name.text, "entry") and c.s.by_trait.contains(Sema.spot(name.span));
    }

    /// What generic code asks of a trait is what the trait has, also where the type has a method of that name by itself.
    fn traitMethod(c: *Ctx, ty: Type, name: ast.Name) ?Method {
        const s = c.s;
        const from = s.by_trait.get(Sema.spot(name.span)) orelse return null;
        if (s.types.kind(ty) == .param) for (s.traits.items) |t| for (t.methods) |*m| if (Sema.spot(m.decl.name.span) == from) return .{ .trait = m };
        for (s.impls.items) |im| if (im.target == ty) for (s.traits.items[im.trait].methods, im.methods) |m, id| {
            if (id != 0 and Sema.spot(m.decl.name.span) == from) return .{ .fn_ = id };
        };
        return null;
    }

    fn methodCall(c: *Ctx, obj: *const Node, obj_ast: ?*const ast.Expr, name: ast.Name, args: []const ast.Arg, want: Type, span: Span) *const Node {
        const s = c.s;
        if (obj.ty == .err or obj.ty == .never) {
            for (args) |a| _ = c.expr(a.expr, .err);
            return if (obj.ty == .never) obj else c.bad(span);
        }
        const by_trait = c.traitMethod(obj.ty, name) orelse c.ownEntry(obj.ty, name);
        if (by_trait == null and s.types.kind(obj.ty) == .array) if (c.arrayMethod(obj, name, args, span)) |n| return n;
        const m = by_trait orelse (if (c.askedTrait(obj.ty, name)) null else c.method(obj.ty, name.text)) orelse {
            s.use(.{ .span = name.span, .def = null, .what = .{ .value = .{ .name = name.text, .ty = obj.ty } } });
            if (s.adtOf(obj.ty)) |a| if (s.adts.items[a.id].field(name.text) != null) return c.callValue(c.fieldOf(obj, name, name.span), args, span);
            for (args) |a| if (a.expr.kind != .lambda and a.expr.kind != .dot) {
                _ = c.expr(a.expr, .hole);
            };
            return c.noMethod(obj.ty, name);
        };
        switch (m) {
            .convert => |k| {
                if (args.len != 0) return c.fail("TYP_ARITY", span, "`{s}` takes nothing", .{name.text});
                return c.node(k.to, span, .{ .convert = .{ .node = obj, .wrap = k.wrap } });
            },
            .trait => |t| {
                // Only while generic code is checked by itself: with real types it is a plain function.
                s.use(.{ .span = name.span, .def = t.decl.name.span, .what = .{ .trait_ = 0 } });
                if (s.open_defaults.items.len == 0) s.by_trait.put(s.arena, Sema.spot(name.span), Sema.spot(t.decl.name.span)) catch @panic("out of memory");
                if (args.len + 1 != t.params.len) return c.fail("TYP_ARITY", span, "`{s}` takes {d} argument{s}, not {d}", .{ name.text, t.params.len - 1, if (t.params.len == 2) "" else "s", args.len });
                if (t.params[0].is_mut) {
                    if (obj_ast) |o| _ = c.placeAs(o, obj);
                }
                for (args, t.params[1..]) |a, p| {
                    const x = if (p.is_mut) c.fit(c.place(a.expr), s.types.subst(p.ty, &.{obj.ty})) else c.expect(a.expr, s.types.subst(p.ty, &.{obj.ty}));
                    c.passed(x, p.ty, t.full_name);
                }
                c.addEffects(t.effects, name.span, s.diags.print("`{s}`", .{t.full_name}));
                return c.node(s.types.subst(t.ret, &.{obj.ty}), span, .bad);
            },
            .fn_ => |id| {
                const info = &s.fns.items[id];
                s.use(.{ .span = name.span, .def = info.decl.name.span, .what = .{ .fn_ = id } });
                if (!info.has_self) return c.fail("TYP_NOT_A_METHOD", name.span, "`{s}` has no `self`; call it on the type: `{s}(...)`", .{ info.full_name, info.full_name });
                if (!info.is_pub and info.module != c.module) c.private(name, info.module);
                var receiver = obj;
                if (info.params[0].is_mut) {
                    const o = obj_ast orelse return c.bad(span);
                    switch (o.kind) {
                        .ident, .field, .index => receiver = c.placeAs(o, obj),
                        else => if (c.entryMap(o) != null) {
                            receiver = c.placeAs(o, obj);
                        } else return c.fail("MUT_NOT_A_PLACE", o.span, "`{s}` changes its receiver, but this value would be thrown away; give it a name with `let` first", .{name.text}),
                    }
                    if (receiver.ty == .err) {
                        for (args) |a| _ = c.expr(a.expr, .hole);
                        return receiver;
                    }
                }
                return c.callFn(id, receiver, args, want, name.span, span);
            },
        }
    }

    /// `a.len()` and `a.to_vec()`.
    fn arrayMethod(c: *Ctx, obj: *const Node, name: ast.Name, args: []const ast.Arg, span: Span) ?*const Node {
        const s = c.s;
        const a = s.types.kind(obj.ty).array;
        const counts = std.mem.eql(u8, name.text, "len");
        if (!counts and !std.mem.eql(u8, name.text, "to_vec")) return null;
        const list_ = s.types.get(.{ .vec = a.elem });
        s.use(.{ .span = name.span, .def = null, .what = .{ .value = .{ .name = name.text, .ty = if (counts) .i64 else list_ } } });
        if (args.len != 0) {
            for (args) |x| _ = c.expr(x.expr, .hole);
            return c.fail("TYP_ARITY", span, "`{s}` takes nothing", .{name.text});
        }
        if (!counts) {
            c.alloc(span, "making a `Vec`");
            const out = c.list(tir.Arg, 1);
            out[0] = .{ .node = obj, .is_mut = false };
            return c.node(list_, span, .{ .call = .{ .inst = c.instance(s.core_methods.get("Vec._from_array").?, &.{ a.elem, obj.ty }), .args = out } });
        }
        const n = c.node(.i64, span, .{ .int = a.len });
        var at = obj;
        while (at.kind == .field) at = at.kind.field.obj;
        if (at.kind == .local or at.kind == .const_) return n;
        // What gives the array still has to run.
        const id: u32 = @intCast(c.locals.items.len);
        c.locals.append(s.arena, .{ .name = "_", .ty = obj.ty, .kind = .let_, .span = span }) catch @panic("out of memory");
        const stmts = c.list(tir.Stmt, 1);
        stmts[0] = .{ .let_ = .{ .local = id, .value = obj } };
        return c.node(.i64, span, .{ .block = .{ .stmts = stmts, .value = n } });
    }

    fn noMethod(c: *Ctx, ty: Type, name: ast.Name) *const Node {
        const s = c.s;
        const hint: []const u8 = blk: {
            if (c.askedTrait(ty, name)) break :blk "; a trait is asked for it here, and this map has no `impl` of that trait";
            if (s.types.kind(ty) == .array) {
                if (std.mem.eql(u8, name.text, "append")) break :blk "; an array keeps its length; `.to_vec()` makes a `Vec`, which has `push` and `extend`";
                if (s.core_methods.get(s.diags.print("Vec.{s}", .{name.text}))) |f| if (s.fns.items[f].has_self) break :blk "; `.to_vec()` makes a `Vec`, which has one";
            }
            if (s.adtOf(ty)) |a| {
                if (a.id == s.option) if (c.method(a.args[0], name.text) != null) break :blk "; it may be empty, look inside first: `if let .some(x) = ...`, or `??`";
                if (a.id == s.result) if (c.method(a.args[0], name.text) != null) break :blk "; it may be an error, use `?` first";
                for (s.adts.items[a.id].methods.keys()) |k| if (near(k, name.text)) break :blk s.diags.print("; did you mean `{s}`?", .{k});
            }
            inline for (.{
                .{ "to_string", "; write `\"${x}\"`" },            .{ "to_str", "; write `\"${x}\"`" },                  .{ "unwrap_or", "; write `x ?? default`" },          .{ "clone", "; values are copied by themselves" },
                .{ "length", "; it is `len()`" },                  .{ "size", "; it is `len()`" },                       .{ "append", "; it is `push(x)`, or `extend(xs)`" }, .{ "iter", "; loop over the value itself, or call `map`, `filter`... on it" },
                .{ "is_some", "; write `if let .some(x) = ...`" }, .{ "to_owned", "; values are copied by themselves" }, .{ "as_str", "; it is a `str` already" },            .{ "collect", "; `map` and `filter` give a `Vec` already" },
                .{ "push_str", "; write `s += text`" },            .{ "push", "; write `s += text`" },                   .{ "contains_key", "; it is `contains(key)`" },      .{ "has", "; it is `contains(x)`" },
                .{ "len_utf8", "; it is `len()`" },                .{ "min", "; write `min(a, b)`" },                    .{ "max", "; write `max(a, b)`" },                   .{ "clamp", "; write `clamp(x, low, high)`" },
            }) |h| if (std.mem.eql(u8, h[0], name.text)) break :blk h[1];
            const prefix: []const u8 = switch (s.types.kind(ty)) {
                .vec => "Vec.",
                .map => "HashMap.",
                .simple => s.diags.print("{s}.", .{if (ty == .bool_) "bool" else @tagName(ty)}),
                else => break :blk "",
            };
            for (s.core_methods.keys()) |k| if (std.mem.startsWith(u8, k, prefix) and near(k[prefix.len..], name.text)) break :blk s.diags.print("; did you mean `{s}`?", .{k[prefix.len..]});
            break :blk "";
        };
        return c.fail("NAM_UNKNOWN_METHOD", name.span, "{s} has no method `{s}`{s}", .{ s.show(ty), name.text, hint });
    }

    fn callValue(c: *Ctx, callee: *const Node, args: []const ast.Arg, span: Span) *const Node {
        const s = c.s;
        if (callee.ty == .err) {
            for (args) |a| _ = c.expr(a.expr, .err);
            return c.bad(span);
        }
        if (s.types.kind(callee.ty) != .fn_) return c.fail("TYP_NOT_CALLABLE", callee.span, "{s} cannot be called", .{s.show(callee.ty)});
        const f = s.types.kind(callee.ty).fn_;
        if (args.len != f.params.len) return c.fail("TYP_ARITY", span, "this takes {d} argument{s}, not {d}: {s}", .{ f.params.len, if (f.params.len == 1) "" else "s", args.len, s.show(callee.ty) });
        const out = c.list(tir.Arg, args.len);
        for (args, f.params, out) |a, p, *o| o.* = c.argument(a, p.ty, p.is_mut, null);
        c.distinct(out);
        c.addEffects(f.effects, span, "the function called here");
        return c.node(f.ret, span, .{ .call_value = .{ .callee = callee, .args = out } });
    }

    fn argument(c: *Ctx, a: ast.Arg, want: Type, is_mut: bool, name: ?[]const u8) tir.Arg {
        if (is_mut) {
            if (!a.is_mut) {
                _ = c.expr(a.expr, .hole);
                c.s.diags.add(.{ .severity = .@"error", .code = "MUT_ARGUMENT", .span = a.expr.span, .message = c.s.diags.print("the function changes {s}{s}{s}; say so at the call: `mut ...`", .{ if (name != null) "`" else "", name orelse "this argument", if (name != null) "`" else "" }), .fix = .{ .span = .{ .file = a.expr.span.file, .start = a.expr.span.start, .end = a.expr.span.start }, .text = "mut " } });
                return .{ .node = c.bad(a.expr.span), .is_mut = true };
            }
            const n = c.place(a.expr);
            if (root(n)) |r| c.locals.items[r].used = true;
            // Invariant: the function may write anything of its own type.
            const same = if (c.s.types.mentions(want, .hole)) c.assignable(n.ty, want) else n.ty == want or n.ty == .err or want == .err;
            if (!same) return .{ .node = c.mismatch(n, want), .is_mut = true };
            return .{ .node = n, .is_mut = true };
        }
        if (a.is_mut) c.s.diags.err("TYP_MUT_MISMATCH", a.expr.span, "the function only reads this; drop the `mut`", .{});
        const n = c.part(c.expect(a.expr, want));
        if (n.ty == .unit and want != .unit and want != .hole and !c.isInstance()) return .{ .node = c.fail("TYP_NO_VALUE", a.expr.span, "there is no value here to pass", .{}), .is_mut = false };
        return .{ .node = n, .is_mut = false };
    }

    /// Two arguments of one call may not change the same variable.
    fn distinct(c: *Ctx, args: []const tir.Arg) void {
        for (args, 0..) |a, i| if (a.is_mut) if (root(a.node)) |r| for (args[0..i]) |b| if (b.is_mut and root(b.node) == r) {
            _ = c.failNote("MUT_TWICE", a.node.span, b.node.span, "it is already changed here", "one call cannot change `{s}` through two arguments", .{c.locals.items[r].name});
        };
    }

    fn callFn(c: *Ctx, id: u32, receiver: ?*const Node, args: []const ast.Arg, want: Type, name_span: Span, span: Span) *const Node {
        const s = c.s;
        const info = s.fns.items[id];
        const skip: usize = if (receiver != null) 1 else 0;
        if (args.len + skip != info.params.len) {
            for (args) |a| if (a.expr.kind != .lambda and a.expr.kind != .dot) {
                _ = c.expr(a.expr, .hole);
            };
            s.diags.add(.{ .severity = .@"error", .code = "TYP_ARITY", .span = span, .message = s.diags.print("`{s}` takes {d} argument{s}, not {d}", .{ info.full_name, info.params.len - skip, if (info.params.len - skip == 1) "" else "s", args.len }), .notes = s.notes(&.{.{ .span = info.decl.name.span, .text = s.showSignature(&info) }}) });
            return c.bad(span);
        }
        var slots: [8]Type = @splat(.hole);
        var pinned: [8]bool = @splat(false);
        const n = info.type_params.len;
        if (receiver) |r| {
            s.types.infer(info.params[0].ty, r.ty, slots[0..n]);
            for (0..n) |k| if (slots[k] != .hole) {
                pinned[k] = true;
            };
        }
        for (c.given.items) |*g| if (std.meta.eql(g.span, span)) {
            // Only the types that the receiver does not tell.
            var open: usize = 0;
            for (slots[0..n]) |t| open += @intFromBool(t == .hole);
            g.used = true;
            if (g.types.len != open) return c.fail("TYP_ARITY", span, "`{s}` takes {d} type{s} here, not {d}", .{ info.full_name, open, if (open == 1) "" else "s", g.types.len });
            var next: usize = 0;
            for (slots[0..n], 0..) |*slot, k| if (slot.* == .hole) {
                slot.* = c.resolve(g.types[next]);
                pinned[k] = true;
                next += 1;
            };
        };
        const out = c.list(tir.Arg, info.params.len);
        if (receiver) |r| out[0] = .{ .node = r, .is_mut = info.params[0].is_mut };
        // First what has a type of its own, then the caller's wishes, then literals, then closures.
        for (0..3) |round| {
            if (round == 1 and want != .hole and want != .err) {
                s.types.infer(info.ret, want, slots[0..n]);
                for (0..n) |k| if (slots[k] != .hole) {
                    pinned[k] = true;
                };
            }
            for (args, info.params[skip..], out[skip..]) |a, p, *o| {
                const turn: usize = if (n == 0) 0 else if (a.expr.kind == .lambda) 2 else if (needsContext(a.expr)) 1 else 0;
                if (turn != round) continue;
                const wanted = s.types.subst(p.ty, slots[0..n]);
                if (!p.is_mut and s.types.kind(p.ty) == .param and !pinned[s.types.kind(p.ty).param.index] and s.types.kind(wanted) == .fn_) {
                    const slot_idx = s.types.kind(p.ty).param.index;
                    var arg = c.argument(a, s.types.fnHint(wanted), false, p.name);
                    if (s.types.joinFn(wanted, arg.node.ty)) |joined| {
                        slots[slot_idx] = joined;
                    } else arg.node = c.fit(arg.node, wanted);
                    o.* = arg;
                } else {
                    o.* = c.argument(a, wanted, p.is_mut, p.name);
                    s.types.infer(p.ty, o.node.ty, slots[0..n]);
                    if (p.is_mut) for (0..n) |k| if (slots[k] != .hole) {
                        pinned[k] = true;
                    };
                }
            }
        }
        for (out) |o| if (o.node.ty == .err) return c.bad(span);
        c.distinct(out);
        for (info.type_params, slots[0..n]) |p, t| {
            if (t == .hole or s.types.mentions(t, .hole)) return c.fail("TYP_CANNOT_INFER", span, "it is not clear what `{s}` is in `{s}`; write it: `{s}<...>(...)`", .{ p.name, info.full_name, info.decl.name.text });
            if (!s.satisfies(t, p.bounds)) return c.fail("TYP_BOUND", span, "`{s}` needs {s}: {s}", .{ info.full_name, c.boundNames(p.bounds), s.whyNot(t, p.bounds) });
        }
        // What came in vague is settled by now.
        for (out, info.params) |*o, p| if (s.types.mentions(o.node.ty, .hole)) {
            o.node = c.retype(o.node, s.types.subst(p.ty, slots[0..n]));
        };
        for (out, info.params) |o, p| if (p.is_mut and n > 0) {
            const wanted = s.types.subst(p.ty, slots[0..n]);
            if (o.node.ty != wanted) return c.mismatch(o.node, wanted);
        };
        // A method can be for some types of its struct only, as in `fn Pair.first(self: Pair(str, i64))`.
        if (receiver != null) {
            const wanted = s.types.subst(info.params[0].ty, slots[0..n]);
            if (out[0].node.ty != wanted and out[0].node.ty != .never) return c.mismatch(out[0].node, wanted);
        }
        c.addEffects(info.effects, name_span, s.diags.print("`{s}`", .{info.full_name}));
        if (s.target.isWasm() and std.mem.eql(u8, s.modules[info.module].name, "std/task") and
            (std.mem.eql(u8, info.name, "spawn") or std.mem.eql(u8, info.name, "_spawn") or
                std.mem.eql(u8, info.name, "group") or std.mem.eql(u8, info.name, "group_within")))
        {
            var top: *const Ctx = c;
            while (top.parent) |p| top = p;
            const allow_spawn = (top.is_test and s.modules[top.module].package != s.modules[s.root].package) or
                (!top.is_test and top.fn_id != null and
                    std.mem.eql(u8, s.modules[top.module].name, "std/task") and
                    (std.mem.eql(u8, s.fns.items[top.fn_id.?].name, "map") or std.mem.eql(u8, s.fns.items[top.fn_id.?].name, "spawn")));
            if (!allow_spawn) s.diags.err("TGT_NO_THREADS", name_span, "threads do not work in WebAssembly; `task.spawn` cannot be used here", .{});
        }
        for (out, info.params) |o, p| c.passed(o.node, p.ty, info.full_name);
        // Count without materializing matches. Both calls have already been checked.
        if (std.mem.eql(u8, info.full_name, "Vec.len") and out.len == 1 and out[0].node.kind == .call) {
            const inner = out[0].node.kind.call;
            if (inner.inst < s.insts.items.len and inner.args.len == 2) {
                const f = s.fns.items[s.insts.items[inner.inst].fn_];
                if (std.mem.eql(u8, f.full_name, "Regex.find_all") and std.mem.eql(u8, s.modules[f.module].name, "std/regex")) {
                    if (c.method(inner.args[0].node.ty, "_count")) |m| {
                        if (m == .fn_) return c.node(info.ret, span, .{ .call = .{ .inst = c.instance(m.fn_, &.{}), .args = inner.args } });
                    }
                }
            }
        }
        const inst = c.instance(id, slots[0..n]);
        return c.node(s.types.subst(info.ret, slots[0..n]), span, .{ .call = .{ .inst = inst, .args = out } });
    }

    /// A function given to a `!any` parameter counts as called here.
    fn passed(c: *Ctx, n: *const Node, param: Type, callee: []const u8) void {
        const s = c.s;
        if (s.types.kind(param) != .fn_ or s.types.kind(param).fn_.effects & types.any_effect == 0 or s.types.kind(n.ty) != .fn_) return;
        c.addEffects(s.types.kind(n.ty).fn_.effects, n.span, s.diags.print("the function given to `{s}`", .{callee}));
    }

    fn boundNames(c: *Ctx, bounds: u64) []const u8 {
        var out: std.ArrayList(u8) = .empty;
        const s = c.s;
        const w = struct {
            fn add(o: *std.ArrayList(u8), a: std.mem.Allocator, t: []const u8) void {
                if (o.items.len > 0) o.appendSlice(a, " + ") catch @panic("out of memory");
                o.appendSlice(a, t) catch @panic("out of memory");
            }
        };
        if (bounds & sema.bound_ord != 0) w.add(&out, s.arena, "Ord");
        if (bounds & sema.bound_hash != 0) w.add(&out, s.arena, "Hash");
        if (bounds & sema.bound_eq != 0 and bounds & (sema.bound_ord | sema.bound_hash) == 0) w.add(&out, s.arena, "Eq");
        if (bounds & sema.bound_show != 0) w.add(&out, s.arena, "Show");
        for (s.traits.items, 0..) |t, i| if (bounds & (@as(u64, 1) << @intCast(@min(63, sema.first_trait + i))) != 0) w.add(&out, s.arena, t.name);
        return out.items;
    }
};

/// A field's default for one use of its struct, for decoders.
pub fn defaultValue(s: *Sema, adt: u32, args: []const Type, e: *const ast.Expr, ty: Type) *const tir.Body {
    const a = s.adts.items[adt];
    var c: Ctx = .{ .s = s, .module = a.module, .ret = .hole, .tparams = a.type_params, .targs = args, .is_const = true };
    c.push();
    const n = c.expect(e, ty);
    c.pop();
    return c.finish(a.name, &.{}, n);
}
