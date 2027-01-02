//! The typed tree to one C file.
//!
//! Every value is either borrowed (someone else holds the count) or owned (in a C variable listed in
//! the innermost frame that will drop it). An all-zero value holds nothing, so moving is copying the
//! bits and zeroing the source. A read of a variable stays plain text until something later could
//! change that variable; then it is copied first.
const std = @import("std");
const ast = @import("ast.zig");
const types = @import("types.zig");
const tir = @import("tir.zig");
const sema = @import("sema.zig");
const check = @import("check.zig");
const constants = @import("constants.zig");
const web = @import("web.zig");
const Type = types.Type;
const Node = tir.Node;
const Sema = sema.Sema;
const Buf = std.ArrayList(u8);

pub const Options = struct {
    tests: bool = false,
    filter: ?[]const u8 = null,
    /// Tells the C compiler which line of the program each line of C comes from.
    lines: bool = false,
    target: types.Target = .native,
};

pub const Output = struct {
    code: []const u8,
    libs: []const []const u8,
    /// What each C function is called in the program; only with `lines`.
    names: std.StringHashMapUnmanaged(Name),
    /// `sq_may`.
    may: u32 = 0,
};
pub const Name = struct { name: []const u8, path: []const u8, line: u32, std_: bool };

fn oom() noreturn {
    @panic("out of memory");
}

pub fn generate(s: *Sema, options: Options) Output {
    var g: Gen = .{ .s = s, .a = s.arena, .lines = options.lines };
    g.program(options);
    var out: Buf = .empty;
    for ([_][]const u8{
        "\n// types\n",     g.types_out.items, "\n// constants and descriptions\n", g.decls.items,
        "\n// functions\n", g.protos.items,    "\n",                                g.sites.items,
        g.descs.items,      "\n// bodies\n",   g.bodies.items,
    }) |part| out.appendSlice(s.arena, part) catch oom();
    const may = if (options.target == .native) g.may(options.tests) else 0;
    if (options.target == .native) g.put(&out, "const uint32_t sq_may = {d};\nconst char sq_limits[] = {s};\n", .{ may, g.cString(if (may >= 64) s.packages[1].limits.text else "") });
    if (options.target == .native) g.put(&out, "const SqTraceName sq_trace_names[] = {{\n{s}    {{0, 0}}\n}};\n", .{g.trace_names.items});
    return .{ .code = out.items, .libs = g.libs.keys(), .names = g.names, .may = may };
}

/// Whether a C type is passed as a copy in memory.
fn isStruct(c: []const u8) bool {
    return std.mem.startsWith(u8, c, "T") and !std.mem.endsWith(u8, c, "*") or std.mem.eql(u8, c, "SqStr") or std.mem.eql(u8, c, "SqFn");
}

const Gen = struct {
    s: *Sema,
    a: std.mem.Allocator,
    draws: std.AutoHashMapUnmanaged(Type, void) = .empty,
    types_out: Buf = .empty,
    decls: Buf = .empty,
    protos: Buf = .empty,
    sites: Buf = .empty,
    descs: Buf = .empty,
    bodies: Buf = .empty,
    /// Types whose C struct exists or is being made.
    made: std.AutoHashMapUnmanaged(Type, void) = .empty,
    /// How many of them are being made, one inside the other.
    making: u32 = 0,
    /// Boxes that wait for that.
    boxes: std.ArrayList(Type) = .empty,
    described: std.AutoHashMapUnmanaged(Type, void) = .empty,
    managed_: std.AutoHashMapUnmanaged(Type, bool) = .empty,
    helpers: std.StringHashMapUnmanaged(void) = .empty,
    fns: std.AutoHashMapUnmanaged(u32, void) = .empty,
    thunks: std.AutoHashMapUnmanaged(u32, void) = .empty,
    queue: std.ArrayList(u32) = .empty,
    consts: std.AutoArrayHashMapUnmanaged(u32, void) = .empty,
    const_order: std.ArrayList(u32) = .empty,
    libs: std.StringArrayHashMapUnmanaged(void) = .empty,
    /// The program calls C that is not ours, or can start other programs, which C says with `!proc` in its own signature: for `may`.
    foreign: bool = false,
    /// The names of C's functions here, by signature, and how many a symbol has.
    foreigns: std.StringHashMapUnmanaged([]const u8) = .empty,
    symbols: std.StringHashMapUnmanaged(u32) = .empty,
    spawns: bool = false,
    /// The calls of `std/limits` that are in the program, as bits of `sq_may`.
    narrows: u32 = 0,
    /// It has a `trusted fn` of its own or of a package, whose effects nobody checked.
    believed: bool = false,
    lines: bool,
    trace_names: Buf = .empty,
    names: std.StringHashMapUnmanaged(Name) = .empty,
    n_sites: u32 = 0,
    n_lambdas: u32 = 0,

    fn fmt(g: *Gen, comptime f: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(g.a, f, args) catch oom();
    }

    fn put(g: *Gen, b: *Buf, comptime f: []const u8, args: anytype) void {
        b.print(g.a, f, args) catch oom();
    }

    // ---- types

    fn cType(g: *Gen, t: Type) []const u8 {
        switch (g.s.types.kind(t)) {
            .simple => return switch (t) {
                .unit, .never => "SqUnit",
                .bool_ => "bool",
                .i8 => "int8_t",
                .i16 => "int16_t",
                .i32 => "int32_t",
                .i64 => "int64_t",
                .u8 => "uint8_t",
                .u16 => "uint16_t",
                .u32 => "uint32_t",
                .u64 => "uint64_t",
                .f64 => "double",
                .str => "SqStr",
                .ptr => "void *",
                .handle => "SqHandle *",
                else => "SqUnit",
            },
            .vec => return "SqVec *",
            .map => return "SqMap *",
            .fn_ => return "SqFn",
            .param => return "SqUnit",
            .adt, .array => {
                g.make(t);
                return g.fmt("T{d}", .{@intFromEnum(t)});
            },
        }
    }

    fn payload(g: *Gen, t: Type, variant: usize) []const Type {
        const a = g.s.adtOf(t).?;
        const v = g.s.adts.items[a.id].variants[variant];
        const out = g.a.alloc(Type, v.payload.len) catch oom();
        for (v.payload, out) |p, *o| o.* = g.s.types.subst(p, a.args);
        return out;
    }

    fn fields(g: *Gen, t: Type) []const Type {
        const a = g.s.adtOf(t).?;
        const d = g.s.adts.items[a.id];
        const out = g.a.alloc(Type, d.fields.len) catch oom();
        for (d.fields, out) |f, *o| o.* = g.s.types.subst(f.ty, a.args);
        return out;
    }

    fn isEnum(g: *Gen, t: Type) bool {
        return g.s.adts.items[g.s.adtOf(t).?.id].is_enum;
    }

    fn boxed(g: *Gen, enum_: Type, p: Type) bool {
        return g.s.boxed(enum_, p);
    }

    fn make(g: *Gen, t: Type) void {
        if ((g.made.getOrPut(g.a, t) catch oom()).found_existing) return;
        g.making += 1;
        defer {
            g.making -= 1;
            g.writeBoxes();
        }
        const id = @intFromEnum(t);
        if (g.s.types.kind(t) == .array) {
            const x = g.s.types.kind(t).array;
            const elem = if (x.len == 0) "SqUnit" else g.cType(x.elem);
            return g.put(&g.types_out, "typedef struct {{ // {s}\n    {s} a[{d}];\n}} T{d};\n", .{ g.s.showPlain(t), elem, @max(1, x.len), id });
        }
        const a = g.s.adtOf(t).?;
        const d = g.s.adts.items[a.id];
        var out: Buf = .empty;
        if (d.is_enum) {
            var any = false;
            var inner: Buf = .empty;
            for (0..d.variants.len) |v| {
                const ps = g.payload(t, v);
                if (ps.len == 0) continue;
                any = true;
                g.put(&inner, "        struct {{ ", .{});
                for (ps, 0..) |p, i| {
                    if (g.boxed(t, p)) {
                        g.box(p);
                        g.put(&inner, "struct B{d} *p{d}; ", .{ @intFromEnum(p), i });
                    } else g.put(&inner, "{s} p{d}; ", .{ g.cType(p), i });
                }
                g.put(&inner, "}} v{d};\n", .{v});
            }
            g.put(&out, "typedef struct {{ // {s}\n    int32_t tag;\n", .{g.s.showPlain(t)});
            if (any) g.put(&out, "    union {{\n{s}    }} u;\n", .{inner.items});
        } else {
            g.put(&out, "typedef struct {{ // {s}\n", .{g.s.showPlain(t)});
            for (g.fields(t), 0..) |f, i| g.put(&out, "    {s} f{d}; // {s}\n", .{ g.cType(f), i, d.fields[i].name });
            if (d.fields.len == 0) g.put(&out, "    SqUnit empty;\n", .{});
        }
        g.put(&out, "}} T{d};\n", .{id});
        g.types_out.appendSlice(g.a, out.items) catch oom();
    }

    /// The elements of the array `x`. One without elements still has a byte in C.
    fn cells(g: *Gen, t: Type, x: []const u8) []const u8 {
        const a = g.s.types.kind(t).array;
        return if (a.len == 0) g.fmt("(({s} *){s}.a)", .{ g.cType(a.elem), x }) else g.fmt("{s}.a", .{x});
    }

    /// Whether it has an array in it. Such a value is not copied only to look at it.
    fn wide(g: *Gen, t: Type) bool {
        return g.s.types.arrays and g.s.sizeOf(t).array;
    }

    /// Whether a function gets it as a pointer.
    fn byPointer(g: *Gen, t: Type) bool {
        return g.s.sizeOf(t).bytes > 64;
    }

    /// The C type of a parameter.
    fn paramType(g: *Gen, t: Type, is_mut: bool) []const u8 {
        const c = g.cType(t);
        return if (is_mut) g.fmt("{s} *", .{c}) else if (g.byPointer(t)) g.fmt("const {s} *", .{c}) else c;
    }

    /// `Vec.len`.
    fn isLen(g: *Gen, inst: u32) bool {
        const info = g.s.fns.items[g.s.insts.items[inst].fn_];
        return info.is_extern and std.mem.eql(u8, info.full_name, "Vec.len");
    }

    /// What runs after the argument `i`: those that follow, and the checks in the places of those before it.
    fn after(g: *Gen, args: []const tir.Arg, i: usize) []const *const Node {
        var out: std.ArrayList(*const Node) = .empty;
        for (args, 0..) |x, j| if (j > i or j < i and x.is_mut) out.append(g.a, x.node) catch oom();
        return out.items;
    }

    /// The text in `text[a..b]`.
    fn sliced(g: *Gen, n: *const Node) ?*const Node {
        if (n.kind != .call) return null;
        const info = g.s.fns.items[g.s.insts.items[n.kind.call.inst].fn_];
        return if (info.module == 0 and std.mem.eql(u8, info.full_name, "str.slice")) n.kind.call.args[0].node else null;
    }

    /// The variable whose value is read there, or a part of it.
    fn holder(g: *Gen, n: *const Node) ?u32 {
        return if (g.sliced(n)) |x| g.holder(x) else root(n);
    }

    /// `HashMap.get`, where the value lies in the `Option` itself.
    fn isGet(g: *Gen, inst: u32) bool {
        const in = g.s.insts.items[inst];
        const info = g.s.fns.items[in.fn_];
        return info.module == 0 and std.mem.eql(u8, info.full_name, "HashMap.get") and !g.s.boxed(g.s.optionOf(in.args[1]), in.args[1]);
    }

    /// What gives the next piece of a text, when a loop goes through `text.words()` and the like. It then needs no list.
    fn pieces(g: *Gen, iter: *const Node) ?[]const u8 {
        if (iter.kind != .call) return null;
        const info = g.s.fns.items[g.s.insts.items[iter.kind.call.inst].fn_];
        if (info.module != 0) return null;
        const names = [_][2][]const u8{ .{ "str.words", "sq_next_word" }, .{ "str.lines", "sq_next_line" }, .{ "str.split", "sq_next_part" }, .{ "str.chars", "sq_next_char" } };
        for (names) |x| if (std.mem.eql(u8, info.full_name, x[0])) return x[1];
        return null;
    }

    fn once(g: *Gen, name: []const u8) bool {
        return !(g.helpers.getOrPut(g.a, name) catch oom()).found_existing;
    }

    /// A symbol of C has one type there. Each signature that it has in Squid gets a name of its own.
    fn foreignName(g: *Gen, symbol_: []const u8, ret: []const u8, params: []const u8) []const u8 {
        const key = g.fmt("{s} {s}({s})", .{ ret, symbol_, params });
        if (g.foreigns.get(key)) |name| return name;
        const n = (g.symbols.get(symbol_) orelse 0) + 1;
        g.symbols.put(g.a, symbol_, n) catch oom();
        const name = if (n == 1) g.fmt("x_{s}", .{symbol_}) else g.fmt("xf{d}_{s}", .{ n, symbol_ });
        g.foreigns.put(g.a, key, name) catch oom();
        g.put(&g.protos, "extern {s} {s}({s}) __asm__(SQ_SYMBOL({s}));\n", .{ ret, name, params, symbol_ });
        return name;
    }

    /// `struct B12 { header, value }`, and how to free one. What is in it may hold the type that is being
    /// made right now, so it waits until that is complete.
    fn box(g: *Gen, p: Type) void {
        if (!g.once(g.fmt("box{d}", .{@intFromEnum(p)}))) return;
        g.boxes.append(g.a, p) catch oom();
        g.writeBoxes();
    }

    fn writeBoxes(g: *Gen) void {
        while (g.making == 0) g.writeBox(g.boxes.pop() orelse return);
    }

    fn writeBox(g: *Gen, p: Type) void {
        const id = @intFromEnum(p);
        const c = g.cType(p);
        g.put(&g.decls, "struct B{d} {{ SqHdr h; {s} v; }};\nstatic void free_B{d}(void *, const SqType *);\n", .{ id, c, id });
        g.put(&g.decls, "static inline struct B{d} *to_B{d}({s} v) {{\n", .{ id, id, c });
        if (g.s.hollow(p)) |v| g.put(&g.decls, "    if (v.tag == {d}) return 0;\n", .{v});
        g.put(&g.decls, "    struct B{d} *b = sq_block(sizeof *b);\n    b->h.rc = 1; b->v = v;\n    return b;\n}}\n", .{id});
        if (g.s.hollow(p)) |v| g.put(&g.decls, "static const {s} N{d} SQ_WHOLE = {{ .tag = {d} }};\nstatic inline {s} *in_B{d}(const struct B{d} *b) {{ return ({s} *)(b ? &b->v : &N{d}); }}\n", .{ c, id, v, c, id, id, c, id });
        g.put(&g.bodies, "static void free_B{d}(void *p, const SqType *t SQ_UNUSED) {{ struct B{d} *b = p; {s} sq_block_free(b, sizeof *b); }}\n", .{ id, id, g.dropText(p, "b->v") });
    }

    /// The payload at `at`, wherever it lies.
    fn unbox(g: *Gen, enum_: Type, p: Type, at: []const u8) []const u8 {
        if (!g.boxed(enum_, p)) return at;
        return if (g.s.hollow(p) == null) g.fmt("{s}->v", .{at}) else g.fmt("(*in_B{d}({s}))", .{ @intFromEnum(p), at });
    }

    /// Whether copies are counted.
    fn managed(g: *Gen, t: Type) bool {
        switch (g.s.types.kind(t)) {
            .simple => return t == .str or t == .handle,
            .vec, .map, .fn_ => return true,
            .param => return false,
            .array => |a| return a.len > 0 and g.managed(a.elem),
            .adt => {
                const found = g.managed_.getOrPut(g.a, t) catch oom();
                if (found.found_existing) return found.value_ptr.*;
                found.value_ptr.* = true; // Only a boxed payload leads back here, and that is counted.
                const m = blk: {
                    for (g.fields(t)) |f| if (g.managed(f)) break :blk true;
                    for (0..g.s.adts.items[g.s.adtOf(t).?.id].variants.len) |v| for (g.payload(t, v)) |p| if (g.boxed(t, p) or g.managed(p)) break :blk true;
                    break :blk false;
                };
                g.managed_.put(g.a, t, m) catch oom();
                return m;
            },
        }
    }

    /// One statement that gives up the count held by the C lvalue `x`.
    fn dropText(g: *Gen, t: Type, x: []const u8) []const u8 {
        if (!g.managed(t)) return "";
        return switch (g.s.types.kind(t)) {
            .simple => if (t == .str) g.fmt("sq_str_drop({s});", .{x}) else g.fmt("sq_handle_drop({s});", .{x}),
            .vec => |e| g.fmt("sq_vec_drop({s}, {s});", .{ x, g.desc(e) }),
            .map => |m| g.fmt("sq_map_drop({s}, {s}, {s});", .{ x, g.desc(m.key), g.desc(m.value) }),
            .fn_ => g.fmt("sq_fn_drop({s});", .{x}),
            .adt, .array => blk: {
                g.counting(t);
                break :blk g.fmt("drop_T{d}(&{s});", .{ @intFromEnum(t), x });
            },
            .param => "",
        };
    }

    fn retainText(g: *Gen, t: Type, x: []const u8) []const u8 {
        if (!g.managed(t)) return "";
        return switch (g.s.types.kind(t)) {
            .simple => if (t == .str) g.fmt("sq_str_retain({s});", .{x}) else g.fmt("sq_retain((SqHdr *){s});", .{x}),
            .vec, .map => g.fmt("sq_retain((SqHdr *){s});", .{x}),
            .fn_ => g.fmt("sq_retain((SqHdr *){s}.env);", .{x}),
            .adt, .array => blk: {
                g.counting(t);
                break :blk g.fmt("retain_T{d}(&{s});", .{ @intFromEnum(t), x });
            },
            .param => "",
        };
    }

    /// `retain_T12` and `drop_T12`.
    fn counting(g: *Gen, t: Type) void {
        const id = @intFromEnum(t);
        if (!g.once(g.fmt("count{d}", .{id}))) return;
        const c = g.cType(t);
        g.put(&g.protos, "static void retain_T{d}(const void *);\nstatic void drop_T{d}(void *);\n", .{ id, id });
        var r: Buf = .empty;
        var d: Buf = .empty;
        g.put(&r, "static void retain_T{d}(const void *p) {{\n    const {s} *x = p;\n", .{ id, c });
        g.put(&d, "static void drop_T{d}(void *p) {{\n    {s} *x = p;\n", .{ id, c });
        if (g.s.types.kind(t) == .array) {
            const a = g.s.types.kind(t).array;
            g.put(&r, "    for (int64_t i = 0; i < {d}; i++) {{ {s} }}\n", .{ a.len, g.retainText(a.elem, "x->a[i]") });
            g.put(&d, "    for (int64_t i = 0; i < {d}; i++) {{ {s} }}\n", .{ a.len, g.dropText(a.elem, "x->a[i]") });
        } else if (g.isEnum(t)) {
            for ([_]*Buf{ &r, &d }) |b| g.put(b, "    switch (x->tag) {{\n", .{});
            for (0..g.s.adts.items[g.s.adtOf(t).?.id].variants.len) |v| {
                var rs: Buf = .empty;
                var ds: Buf = .empty;
                for (g.payload(t, v), 0..) |p, i| {
                    const at = g.fmt("x->u.v{d}.p{d}", .{ v, i });
                    if (g.boxed(t, p)) {
                        g.put(&rs, " sq_retain((SqHdr *){s});", .{at});
                        g.put(&ds, " if ({s} && sq_release((SqHdr *){s})) sq_free_deep({s}, free_B{d}, 0);", .{ at, at, at, @intFromEnum(p) });
                    } else if (g.managed(p)) {
                        g.put(&rs, " {s}", .{g.retainText(p, at)});
                        g.put(&ds, " {s}", .{g.dropText(p, at)});
                    }
                }
                if (rs.items.len == 0) continue;
                g.put(&r, "    case {d}:{s} break;\n", .{ v, rs.items });
                g.put(&d, "    case {d}:{s} break;\n", .{ v, ds.items });
            }
            for ([_]*Buf{ &r, &d }) |b| g.put(b, "    }}\n", .{});
        } else for (g.fields(t), 0..) |f, i| if (g.managed(f)) {
            g.put(&r, "    {s}\n", .{g.retainText(f, g.fmt("x->f{d}", .{i}))});
            g.put(&d, "    {s}\n", .{g.dropText(f, g.fmt("x->f{d}", .{i}))});
        };
        g.put(&g.bodies, "{s}}}\n{s}}}\n", .{ r.items, d.items });
    }

    /// `&D12`, the type's description for the runtime.
    fn desc(g: *Gen, t: Type) []const u8 {
        const prim: ?[]const u8 = switch (g.s.types.kind(t)) {
            .simple => switch (t) {
                .unit, .never, .err, .hole => "sq_t_unit",
                .bool_ => "sq_t_bool",
                .str => "sq_t_str",
                .handle => "sq_t_handle",
                .ptr => "sq_t_ptr",
                else => g.fmt("sq_t_{s}", .{@tagName(t)}),
            },
            .fn_ => "sq_t_fn",
            .param => "sq_t_unit",
            else => null,
        };
        if (prim) |p| return g.fmt("&{s}", .{p});
        const id = @intFromEnum(t);
        const name = g.fmt("&D{d}", .{id});
        if ((g.described.getOrPut(g.a, t) catch oom()).found_existing) return name;
        const c = g.cType(t);
        g.put(&g.decls, "static const SqType D{d};\n", .{id});
        const shown = g.s.showPlain(t);
        var b: Buf = .empty;
        switch (g.s.types.kind(t)) {
            .vec => |e| {
                const ed = g.desc(e);
                const has_eq = g.s.satisfies(t, sema.bound_eq);
                const has_hash = g.s.satisfies(t, sema.bound_hash);
                g.put(&g.protos, "static void retain_D{d}(const void *);\nstatic void drop_D{d}(void *);\n", .{ id, id });
                g.put(&g.bodies, "static void retain_D{d}(const void *p) {{ sq_retain(*(SqHdr *const *)p); }}\nstatic void drop_D{d}(void *p) {{ sq_vec_drop(*(SqVec **)p, {s}); }}\n", .{ id, id, ed });
                if (has_eq) g.put(&g.bodies, "static bool eq_D{d}(const void *a, const void *b) {{ return sq_vec_eq(*(SqVec *const *)a, *(SqVec *const *)b, {s}); }}\n", .{ id, ed });
                if (has_hash) g.put(&g.bodies, "static uint64_t hash_D{d}(const void *a, uint64_t s) {{ return sq_vec_hash(*(SqVec *const *)a, {s}, s); }}\n", .{ id, ed });
                g.put(&b, ".kind = SQ_VEC, .elem = {s}", .{ed});
                g.put(&b, ", .retain = retain_D{d}, .drop = drop_D{d}", .{ id, id });
                if (has_eq) {
                    g.put(&b, ", .eq = eq_D{d}", .{id});
                    g.put(&g.protos, "static bool eq_D{d}(const void *, const void *);\n", .{id});
                }
                if (has_hash) {
                    g.put(&b, ", .hash = hash_D{d}", .{id});
                    g.put(&g.protos, "static uint64_t hash_D{d}(const void *, uint64_t);\n", .{id});
                }
            },
            .map => |m| {
                const kd = g.desc(m.key);
                const vd = g.desc(m.value);
                g.put(&g.protos, "static void retain_D{d}(const void *);\nstatic void drop_D{d}(void *);\n", .{ id, id });
                g.put(&g.bodies, "static void retain_D{d}(const void *p) {{ sq_retain(*(SqHdr *const *)p); }}\nstatic void drop_D{d}(void *p) {{ sq_map_drop(*(SqMap **)p, {s}, {s}); }}\n", .{ id, id, kd, vd });
                g.put(&b, ".kind = SQ_MAP, .elem = {s}, .value = {s}, .retain = retain_D{d}, .drop = drop_D{d}", .{ kd, vd, id, id });
                if (g.s.satisfies(t, sema.bound_eq)) {
                    g.put(&g.protos, "static bool eq_D{d}(const void *, const void *);\n", .{id});
                    g.put(&g.bodies, "static bool eq_D{d}(const void *a, const void *b) {{ return sq_map_eq(*(SqMap *const *)a, *(SqMap *const *)b, {s}, {s}); }}\n", .{ id, kd, vd });
                    g.put(&b, ", .eq = eq_D{d}", .{id});
                }
            },
            .array => |a| {
                g.inlineDesc(t, &b);
                g.put(&b, ".kind = SQ_ARRAY, .n = {d}, .elem = {s}", .{ a.len, g.desc(a.elem) });
            },
            .adt => |a| {
                const d = g.s.adts.items[a.id];
                g.inlineDesc(t, &b);
                if (d.methods.get("show")) |m| if (g.s.showTypes(m, t)) |types_| if (g.s.fns.items[m].params.len == 1 and g.s.fns.items[m].ret == .str and !g.s.fns.items[m].params[0].is_mut) {
                    const f = g.function(g.s.inst(m, types_));
                    g.put(&g.protos, "static SqStr show_T{d}(const void *);\n", .{id});
                    g.put(&g.bodies, "static SqStr show_T{d}(const void *p) {{ return {s}({s}(const {s} *)p); }}\n", .{ id, f, if (g.byPointer(t)) "" else "*", c });
                    g.put(&b, ".show = show_T{d}, ", .{id});
                };
                if (d.is_enum) {
                    var vs: Buf = .empty;
                    for (d.variants, 0..) |v, i| {
                        const ps = g.payload(t, i);
                        if (ps.len > 0) {
                            var fs: Buf = .empty;
                            for (ps, 0..) |p, j| {
                                const hollow: []const u8 = if (g.boxed(t, p) and g.s.hollow(p) != null) g.fmt("&N{d}", .{@intFromEnum(p)}) else "0";
                                g.put(&fs, "{{0, offsetof({s}, u.v{d}.p{d}), {}, {s}, {s}}}, ", .{ c, i, j, g.boxed(t, p), g.desc(p), hollow });
                            }
                            g.put(&g.descs, "static const SqField F{d}_{d}[] = {{{s}}};\n", .{ id, i, fs.items });
                            g.put(&vs, "{{\"{s}\", {d}, F{d}_{d}}}, ", .{ v.name, ps.len, id, i });
                        } else g.put(&vs, "{{\"{s}\", 0, 0}}, ", .{v.name});
                    }
                    if (d.variants.len > 0) g.put(&g.descs, "static const SqVariant V{d}[] = {{{s}}};\n", .{ id, vs.items });
                    g.put(&b, ".kind = SQ_ENUM, .n = {d}", .{d.variants.len});
                    if (d.variants.len > 0) g.put(&b, ", .variants = V{d}", .{id});
                } else {
                    var fs: Buf = .empty;
                    for (g.fields(t), 0..) |f, i| g.put(&fs, "{{\"{s}\", offsetof({s}, f{d}), false, {s}, 0}}, ", .{ d.fields[i].name, c, i, g.desc(f) });
                    if (d.fields.len > 0) g.put(&g.descs, "static const SqField F{d}[] = {{{s}}};\n", .{ id, fs.items });
                    g.put(&b, ".kind = SQ_STRUCT, .n = {d}", .{d.fields.len});
                    if (d.fields.len > 0) g.put(&b, ", .fields = F{d}", .{id});
                    g.defaultsFn(t);
                    g.put(&b, ", .defaults = defaults_T{d}", .{id});
                }
            },
            else => unreachable,
        }
        g.put(&g.descs, "static const SqType D{d} = {{ .size = sizeof({s}), .name = \"{s}\", {s} }};\n", .{ id, c, shown, b.items });
        return name;
    }

    /// What the runtime may do with a struct, an enum or an array.
    fn inlineDesc(g: *Gen, t: Type, b: *Buf) void {
        const id = @intFromEnum(t);
        if (g.managed(t)) {
            g.counting(t);
            g.put(b, ".retain = retain_T{d}, .drop = drop_T{d}, ", .{ id, id });
        }
        if (g.s.satisfies(t, sema.bound_eq)) {
            g.eqFn(t);
            g.put(b, ".eq = eq_T{d}, ", .{id});
        }
        if (g.s.satisfies(t, sema.bound_hash)) {
            g.hashFn(t);
            g.put(b, ".hash = hash_T{d}, ", .{id});
        }
    }

    /// Fills in what a decoder did not find.
    fn defaultsFn(g: *Gen, t: Type) void {
        const id = @intFromEnum(t);
        const a = g.s.adtOf(t).?;
        const d = g.s.adts.items[a.id];
        g.put(&g.protos, "static bool defaults_T{d}(void *, const uint64_t *, int32_t *);\n", .{id});
        var f: Fun = .{ .g = g, .body = undefined, .ret = .bool_, .at = d.decl.name.span };
        f.pushFrame();
        f.line("{s} *x = p;", .{g.cType(t)});
        f.line("(void)x; (void)given; (void)lack;", .{});
        for (g.fields(t), 0..) |ty, i| {
            f.line("if (!(given[{d}] >> {d} & 1)) {{", .{ i / 64, i % 64 });
            f.pushFrame();
            if (d.fields[i].default) |e| {
                const value = check.defaultValue(g.s, a.id, a.args, e, ty);
                f.setBody(value);
                f.line("x->f{d} = {s};", .{ i, f.take(f.expr(value.body)) });
            } else if (g.s.adtOf(ty) != null and g.s.adtOf(ty).?.id == g.s.option) {
                f.line("x->f{d} = ({s}){{ .tag = {d} }};", .{ i, g.cType(ty), g.s.adts.items[g.s.option].variant("none").? });
            } else {
                f.line("*lack = {d};", .{i});
                f.line("return false;", .{});
            }
            f.popFrame(true);
            f.line("}}", .{});
        }
        f.line("return true;", .{});
        g.put(&g.bodies, "static bool defaults_T{d}(void *p, const uint64_t *given, int32_t *lack) {{\n{s}}}\n{s}", .{ id, f.w.items, g.noLine() });
    }

    fn eqText(g: *Gen, t: Type, a: []const u8, b: []const u8) []const u8 {
        return switch (g.s.types.kind(t)) {
            .simple => switch (t) {
                .str => g.fmt("sq_str_eq({s}, {s})", .{ a, b }),
                .unit => "true",
                else => g.fmt("({s} == {s})", .{ a, b }),
            },
            .vec => |e| g.fmt("sq_vec_eq({s}, {s}, {s})", .{ a, b, g.desc(e) }),
            .map => |m| g.fmt("sq_map_eq({s}, {s}, {s}, {s})", .{ a, b, g.desc(m.key), g.desc(m.value) }),
            .adt, .array => blk: {
                g.eqFn(t);
                break :blk g.fmt("eq_T{d}(&{s}, &{s})", .{ @intFromEnum(t), a, b });
            },
            else => "false",
        };
    }

    fn eqFn(g: *Gen, t: Type) void {
        const id = @intFromEnum(t);
        if (!g.once(g.fmt("eq{d}", .{id}))) return;
        const c = g.cType(t);
        g.put(&g.protos, "static bool eq_T{d}(const void *, const void *);\n", .{id});
        var b: Buf = .empty;
        g.put(&b, "static bool eq_T{d}(const void *p, const void *q) {{\n    const {s} *a = p, *b = q;\n", .{ id, c });
        if (g.s.types.kind(t) == .array) {
            const x = g.s.types.kind(t).array;
            if (x.elem.isInt() and x.len > 0) g.put(&b, "    return sq_same(a, b, sizeof({s}));\n}}\n", .{c}) else {
                g.put(&b, "    (void)a; (void)b;\n", .{});
                if (x.len > 0) g.put(&b, "    for (int64_t i = 0; i < {d}; i++) if (!{s}) return false;\n", .{ x.len, g.eqText(x.elem, "a->a[i]", "b->a[i]") });
                g.put(&b, "    return true;\n}}\n", .{});
            }
        } else if (g.isEnum(t)) {
            g.put(&b, "    if (a->tag != b->tag) return false;\n    switch (a->tag) {{\n", .{});
            for (0..g.s.adts.items[g.s.adtOf(t).?.id].variants.len) |v| {
                const ps = g.payload(t, v);
                if (ps.len == 0) continue;
                g.put(&b, "    case {d}: return true", .{v});
                for (ps, 0..) |p, i| {
                    g.put(&b, " && {s}", .{g.eqText(p, g.unbox(t, p, g.fmt("a->u.v{d}.p{d}", .{ v, i })), g.unbox(t, p, g.fmt("b->u.v{d}.p{d}", .{ v, i })))});
                }
                g.put(&b, ";\n", .{});
            }
            g.put(&b, "    }}\n    return true;\n}}\n", .{});
        } else {
            g.put(&b, "    (void)a; (void)b;\n    return true", .{});
            for (g.fields(t), 0..) |f, i| g.put(&b, " && {s}", .{g.eqText(f, g.fmt("a->f{d}", .{i}), g.fmt("b->f{d}", .{i}))});
            g.put(&b, ";\n}}\n", .{});
        }
        g.bodies.appendSlice(g.a, b.items) catch oom();
    }

    fn hashText(g: *Gen, t: Type, a: []const u8) []const u8 {
        return switch (g.s.types.kind(t)) {
            .simple => switch (t) {
                .str => g.fmt("sq_hash_bytes({s}.ptr, (size_t){s}.len, h)", .{ a, a }),
                .unit => "h",
                else => g.fmt("sq_hash_u64((uint64_t){s}, h)", .{a}),
            },
            .vec => |e| g.fmt("sq_vec_hash({s}, {s}, h)", .{ a, g.desc(e) }),
            .adt, .array => blk: {
                g.hashFn(t);
                break :blk g.fmt("hash_T{d}(&{s}, h)", .{ @intFromEnum(t), a });
            },
            else => "h",
        };
    }

    fn hashFn(g: *Gen, t: Type) void {
        const id = @intFromEnum(t);
        if (!g.once(g.fmt("hash{d}", .{id}))) return;
        const c = g.cType(t);
        g.put(&g.protos, "static uint64_t hash_T{d}(const void *, uint64_t);\n", .{id});
        var b: Buf = .empty;
        g.put(&b, "static uint64_t hash_T{d}(const void *p, uint64_t h) {{\n    const {s} *a = p;\n    (void)a;\n", .{ id, c });
        if (g.s.types.kind(t) == .array) {
            const x = g.s.types.kind(t).array;
            if (x.elem.isInt() and x.len > 0) g.put(&b, "    h = sq_hash_bytes(a, sizeof({s}), h);\n", .{c}) else if (x.len > 0) g.put(&b, "    for (int64_t i = 0; i < {d}; i++) h = {s};\n", .{ x.len, g.hashText(x.elem, "a->a[i]") });
        } else if (g.isEnum(t)) {
            g.put(&b, "    h = sq_hash_u64((uint64_t)a->tag, h);\n    switch (a->tag) {{\n", .{});
            for (0..g.s.adts.items[g.s.adtOf(t).?.id].variants.len) |v| {
                const ps = g.payload(t, v);
                if (ps.len == 0) continue;
                g.put(&b, "    case {d}:", .{v});
                for (ps, 0..) |p, i| g.put(&b, " h = {s};", .{g.hashText(p, g.unbox(t, p, g.fmt("a->u.v{d}.p{d}", .{ v, i })))});
                g.put(&b, " break;\n", .{});
            }
            g.put(&b, "    }}\n", .{});
        } else for (g.fields(t), 0..) |f, i| g.put(&b, "    h = {s};\n", .{g.hashText(f, g.fmt("a->f{d}", .{i}))});
        g.put(&b, "    return h;\n}}\n", .{});
        g.bodies.appendSlice(g.a, b.items) catch oom();
    }

    // ---- text

    fn cString(g: *Gen, s: []const u8) []const u8 {
        var out: Buf = .empty;
        out.append(g.a, '"') catch oom();
        for (s) |c| switch (c) {
            '"' => out.appendSlice(g.a, "\\\"") catch oom(),
            '\\' => out.appendSlice(g.a, "\\\\") catch oom(),
            '\n' => out.appendSlice(g.a, "\\n") catch oom(),
            '?' => out.appendSlice(g.a, "\\?") catch oom(),
            32...33, 35...62, 64...91, 93...126 => out.append(g.a, c) catch oom(),
            else => g.put(&out, "\\{o:0>3}", .{c}),
        };
        out.append(g.a, '"') catch oom();
        return out.items;
    }

    fn strLit(g: *Gen, s: []const u8) []const u8 {
        if (s.len == 0) return "((SqStr){0, \"\", 0})";
        return g.fmt("((SqStr){{0, {s}, {d}}})", .{ g.cString(s), s.len });
    }

    fn intLit(g: *Gen, v: u64, t: Type) []const u8 {
        if (t.isSigned()) {
            const x: i64 = @bitCast(v);
            if (x == std.math.minInt(i64)) return "INT64_MIN";
            return if (x < 0) g.fmt("(({s})-{d}LL)", .{ g.cType(t), -x }) else g.fmt("(({s}){d})", .{ g.cType(t), x });
        }
        return g.fmt("(({s}){d}ULL)", .{ g.cType(t), v });
    }

    fn site(g: *Gen, span: ast.Span, fn_name: []const u8) []const u8 {
        const p = g.s.diags.pos(span.file, span.start);
        const name = g.fmt("&S{d}", .{g.n_sites});
        g.put(&g.sites, "static const SqSite S{d} SQ_NAMELESS(\"S{d}\") = {{{s}, {s}}};\n", .{ g.n_sites, g.n_sites, g.cString(g.fmt("{s}:{d}:{d}", .{ g.s.diags.files.items[span.file].path, p.line, p.col })), g.cString(fn_name) });
        g.n_sites += 1;
        return name;
    }

    // ---- functions

    fn retType(g: *Gen, t: Type) []const u8 {
        return if (t == .unit or t == .never) "void" else g.cType(t);
    }

    fn symbol(g: *Gen, id: u32) []const u8 {
        const f = g.s.fns.items[g.s.insts.items[id].fn_];
        const clean = g.a.dupe(u8, f.full_name) catch oom();
        for (clean) |*c| if (!std.ascii.isAlphanumeric(c.*)) {
            c.* = '_';
        };
        return g.fmt("f{d}_{s}", .{ id, clean });
    }

    /// The C name of an instance, whose code is written later if it is not there yet.
    fn function(g: *Gen, id: u32) []const u8 {
        const name = g.symbol(id);
        if ((g.fns.getOrPut(g.a, id) catch oom()).found_existing) return name;
        check.ensure(g.s, id);
        g.queue.append(g.a, id) catch oom();
        const in = g.s.insts.items[id];
        const f = g.s.fns.items[in.fn_];
        var ps: Buf = .empty;
        var by_value = false;
        for (f.params, 0..) |p, i| {
            if (i > 0) g.put(&ps, ", ", .{});
            const c = g.paramType(g.s.types.subst(p.ty, in.args), p.is_mut);
            g.put(&ps, "{s}", .{c});
            if (isStruct(c)) by_value = true;
        }
        g.put(&g.protos, "static {s}{s}{s} {s}({s});\n", .{ if (by_value) "SQ_BY_VALUE " else "", if (f.ret == .never) "_Noreturn " else "", g.retType(g.s.types.subst(f.ret, in.args)), name, if (ps.items.len == 0) "void" else ps.items });
        return name;
    }

    /// The same function, callable as a value: with an environment it ignores.
    fn thunk(g: *Gen, id: u32) []const u8 {
        const name = g.fmt("k{d}", .{id});
        if ((g.thunks.getOrPut(g.a, id) catch oom()).found_existing) return name;
        const target = g.function(id);
        const in = g.s.insts.items[id];
        const f = g.s.fns.items[in.fn_];
        var ps: Buf = .empty;
        var as: Buf = .empty;
        for (f.params, 0..) |p, i| {
            g.put(&ps, ", {s} a{d}", .{ g.paramType(g.s.types.subst(p.ty, in.args), p.is_mut), i });
            g.put(&as, "{s}a{d}", .{ if (i > 0) ", " else "", i });
        }
        const ret = g.retType(g.s.types.subst(f.ret, in.args));
        g.put(&g.protos, "static {s} {s}(SqEnv *{s});\n", .{ ret, name, ps.items });
        g.put(&g.bodies, "static {s} {s}(SqEnv *e SQ_UNUSED{s}) {{ {s}{s}({s}); }}\n", .{ ret, name, ps.items, if (std.mem.eql(u8, ret, "void")) "" else "return ", target, as.items });
        return name;
    }

    fn body(g: *Gen, b: *const tir.Body, header: []const u8, prologue: []const u8, panic_above: bool) void {
        var f: Fun = .{ .g = g, .body = b, .ret = b.ret, .at = b.body.span };
        f.setBody(b);
        if (g.lines or g.s.target == .native) g.note(b, header, panic_above);
        f.w.appendSlice(g.a, prologue) catch oom();
        for (b.params) |p| {
            const l = b.locals[p];
            f.text[p] = if (l.kind == .param_mut or g.byPointer(l.ty)) g.fmt("(*{s})", .{f.cName(p)}) else f.cName(p);
            f.line("(void){s};", .{f.cName(p)});
        }
        for (b.captures) |k| f.text[k.inner] = g.fmt("env->c{d}", .{k.inner});
        f.pushFrame();
        // Snapshots outlive the normal unwind, including deferred actions.
        for (b.snapshots) |k| {
            const ty = b.locals[k.inner].ty;
            const name = f.text[k.inner];
            const from = if (k.value) |n| f.expr(n).code else f.text[k.outer];
            f.line("{s} {s} SQ_UNUSED = {s};", .{ g.cType(ty), name, from });
            if (g.managed(ty)) f.line("{s}", .{g.retainText(ty, name)});
        }
        for (b.requires) |r| f.contract(r, "a `requires` contract is broken");
        const v = f.expr(b.body);
        if (b.body.ty != .never) f.ret_(if (b.ret == .unit or b.ret == .never) null else f.takeLeaving(b.body, v, 0));
        f.popFrame(false);
        if (g.lines) g.put(&g.bodies, "{s}", .{g.lineMark(b.body.span)});
        g.put(&g.bodies, "{s} {{\n{s}}}\n{s}\n", .{ header, f.w.items, g.noLine() });
    }

    /// What follows is in no file of the program.
    fn noLine(g: *Gen) []const u8 {
        return if (g.lines) "#line 1 \"-\"\n" else "";
    }

    fn lineMark(g: *Gen, at: ast.Span) []const u8 {
        return g.fmt("#line {d} {s}\n", .{ g.s.diags.pos(at.file, at.start).line, g.cString(g.s.diags.files.items[at.file].path) });
    }

    fn mine(g: *Gen, b: *const tir.Body) []const u8 {
        const std_ = std.mem.startsWith(u8, g.s.diags.files.items[b.body.span.file].path, "std/");
        return if (g.s.target == .native and !std_) "SQ_MINE " else "";
    }

    /// Notes what the C function that starts with `header` is in the program.
    fn note(g: *Gen, b: *const tir.Body, header: []const u8, panic_above: bool) void {
        const end = std.mem.indexOfScalar(u8, header, '(').?;
        const start = if (std.mem.lastIndexOfAny(u8, header[0..end], " *")) |i| i + 1 else 0;
        const text = if (header[start] == 'l') g.fmt("closure in {s}", .{b.name}) else b.name;
        if (!panic_above) g.put(&g.trace_names, "    {{{s}, {s}}},\n", .{ g.cString(header[start..end]), g.cString(text) });
        if (!g.lines) return;
        const at = b.body.span;
        const path = g.s.diags.files.items[at.file].path;
        g.names.put(g.a, header[start..end], .{ .name = text, .path = path, .line = g.s.diags.pos(at.file, at.start).line, .std_ = std.mem.startsWith(u8, path, "std/") }) catch oom();
    }

    fn dotted(g: *Gen, path: []const u32) []const u8 {
        var out: Buf = .empty;
        for (path) |i| g.put(&out, ".f{d}", .{i});
        return out.items;
    }

    /// Whether a value of this type can keep something open: a file, a connection, or a function that holds one.
    fn keeps(g: *Gen, t: Type, seen: *std.ArrayList(Type)) bool {
        switch (g.s.types.kind(t)) {
            .simple => return t == .handle,
            .fn_ => return true,
            .param => return false,
            .vec => |e| return g.keeps(e, seen),
            .map => |m| return g.keeps(m.key, seen) or g.keeps(m.value, seen),
            .array => |a| return g.keeps(a.elem, seen),
            .adt => {
                if (std.mem.indexOfScalar(Type, seen.items, t) != null) return false;
                seen.append(g.a, t) catch oom();
                for (g.fields(t)) |f| if (g.keeps(f, seen)) return true;
                for (0..g.s.adts.items[g.s.adtOf(t).?.id].variants.len) |v| for (g.payload(t, v)) |p| if (g.keeps(p, seen)) return true;
                return false;
            },
        }
    }

    /// Adds what is not asked for but can keep something open, which would else be closed sooner than without this.
    fn keepOpen(g: *Gen, t: Type, path: []const u32, out: *std.ArrayList(Piece)) void {
        for (g.fields(t), 0..) |ty, i| {
            const at = std.mem.concat(g.a, u32, &.{ path, &.{@intCast(i)} }) catch oom();
            var seen: std.ArrayList(Type) = .empty;
            if (Piece.has(out.items, at) or !g.keeps(ty, &seen)) continue;
            if (g.s.adtOf(ty) != null and !g.isEnum(ty)) g.keepOpen(ty, at, out) else out.append(g.a, .{ .path = at, .ty = ty }) catch oom();
        }
    }

    /// What a closure holds of a variable, null for all of it. It looks the same either way, but whoever changes another part then need not copy
    /// what the closure does not ask for.
    fn held(g: *Gen, b: *const tir.Body, id: u32) ?[]const Piece {
        const ty = b.locals[id].ty;
        if (!g.managed(ty) or g.s.adtOf(ty) == null or g.isEnum(ty)) return null;
        var all: Pieces = .{ .a = g.a, .id = id };
        tir.walk(b.body, &all);
        if (all.whole) return null;
        std.mem.sort(Piece, all.list.items, {}, Piece.goesFirst);
        var out: std.ArrayList(Piece) = .empty;
        for (all.list.items) |x| if (!Piece.has(out.items, x.path)) out.append(g.a, x) catch oom();
        g.keepOpen(ty, &.{}, &out);
        std.mem.sort(Piece, out.items, {}, Piece.goesFirst);
        return out.items;
    }

    /// The members of a struct that has only these parts, each where the whole one has it.
    fn members(g: *Gen, name: []const u8, parts: []const Piece, depth: usize) []const u8 {
        var out: Buf = .empty;
        for (parts, 0..) |x, n| {
            const i = x.path[depth];
            const done = for (parts[0..n]) |y| {
                if (y.path[depth] == i) break true;
            } else false;
            if (done) continue;
            if (x.path.len == depth + 1) {
                g.put(&out, " {s} f{d};", .{ g.cType(x.ty), i });
                continue;
            }
            var some: std.ArrayList(Piece) = .empty;
            for (parts) |y| if (y.path[depth] == i) some.append(g.a, y) catch oom();
            const sub = g.fmt("{s}_{d}", .{ name, i });
            const inner = g.members(sub, some.items, depth + 1);
            g.put(&g.decls, "struct {s} {{{s} }};\n", .{ sub, inner });
            g.put(&out, " struct {s} f{d};", .{ sub, i });
        }
        return out.items;
    }

    fn paramList(g: *Gen, b: *const tir.Body, first: []const u8) []const u8 {
        var ps: Buf = .empty;
        ps.appendSlice(g.a, first) catch oom();
        for (b.params) |p| {
            const l = b.locals[p];
            if (ps.items.len > 0) g.put(&ps, ", ", .{});
            g.put(&ps, "{s} {s}_{d}", .{ g.paramType(l.ty, l.kind == .param_mut), cleanName(g.a, l.name), p });
        }
        return if (ps.items.len == 0) "void" else ps.items;
    }

    fn constant(g: *Gen, id: u32) []const u8 {
        const name = g.fmt("c{d}", .{id});
        if ((g.consts.getOrPut(g.a, id) catch oom()).found_existing) return name;
        const k = g.s.consts.items[id];
        g.put(&g.decls, "static {s} c{d} SQ_WHOLE; // {s}\n", .{ g.cType(k.ty), id, k.name });
        return name;
    }

    /// Constants in an order where each comes after those it needs.
    fn order(g: *Gen, id: u32, seen: *std.AutoHashMapUnmanaged(u32, void)) void {
        if ((seen.getOrPut(g.a, id) catch oom()).found_existing) return;
        _ = g.constant(id);
        for (constants.needs(g.s, id)) |n| g.order(n, seen);
        g.const_order.append(g.a, id) catch oom();
    }

    fn drain(g: *Gen) void {
        while (g.queue.pop()) |id| {
            const in = g.s.insts.items[id];
            const b = in.body orelse continue;
            const f = g.s.fns.items[in.fn_];
            if (f.f.trusted and f.module != 0 and !std.mem.startsWith(u8, g.s.modules[f.module].name, "std/")) g.believed = true;
            // Keep the Squid entry point visible even when everything else inlines.
            const apart = if (g.s.target != .native) "" else if (g.s.main == in.fn_) "SQ_ENTRY " else g.mine(b);
            // Core's assert, unwrap and expect already blame their caller via sq_site.
            const panic_above = f.module == 0 and f.effects & types.effect("panic").? != 0;
            g.body(b, g.fmt("SQ_DEF {s}{s}{s} {s}({s})", .{ apart, if (f.ret == .never) "_Noreturn " else "", g.retType(b.ret), g.symbol(id), g.paramList(b, "") }), "", panic_above);
        }
    }

    /// `m` becomes the text of the error in `r`, a `Result`.
    fn errorText(g: *Gen, result: Type) []const u8 {
        const t = g.s.adtOf(result).?.args[1];
        return g.fmt("SqStr m = {{0}}; sq_show(&m, &{s}, {s}, false);", .{ g.unbox(result, t, "r.u.v1.p0"), g.desc(t) });
    }

    fn program(g: *Gen, o: Options) void {
        const s = g.s;
        g.types_out.appendSlice(g.a, "") catch oom();
        var main: Buf = .empty;
        if (o.tests) {
            var table: Buf = .empty;
            for (s.tests.items, 0..) |t, i| {
                if (s.modules[t.module].package != s.modules[s.root].package) continue;
                if (o.filter) |x| if (std.mem.indexOf(u8, t.title, x) == null and std.mem.indexOf(u8, s.modules[t.module].name, x) == null) continue;
                const b = t.body orelse continue;
                const ret = g.cType(b.ret);
                g.put(&g.protos, "static {s} test_{d}(void);\nstatic void run_{d}(void);\n", .{ ret, i, i });
                // The body gives nothing; `?` gives the error.
                var f: Fun = .{ .g = g, .body = b, .ret = b.ret, .is_test = true };
                f.setBody(b);
                f.pushFrame();
                for (b.params) |id| {
                    const l = b.locals[id];
                    const ct = g.cType(l.ty);
                    const desc_ = g.desc(l.ty);
                    if (!(g.draws.getOrPut(g.a, l.ty) catch oom()).found_existing)
                        g.put(&g.bodies, "static void draw_{d}({s} *out) {{ sq_draw(out, {s}, 0); }}\n", .{ @intFromEnum(l.ty), ct, desc_ });
                    f.line("{s} {s} = {{0}};", .{ ct, f.text[id] });
                    f.line("draw_{d}(&{s});", .{ @intFromEnum(l.ty), f.text[id] });
                    f.own(f.text[id], l.ty);
                    f.line("sq_input({s}, &{s}, {s});", .{ g.cString(l.name), f.text[id], desc_ });
                }
                if (b.params.len != 0) f.line("sq_record();", .{});
                for (b.requires) |r| {
                    f.pushFrame();
                    const v = f.expr(r);
                    f.line("if (!{s}) {{", .{v.code});
                    f.line("sq_rejected = true;", .{});
                    f.ret_(g.fmt("(({s}){{ .tag = 0 }})", .{ret}));
                    f.line("}}", .{});
                    f.popFrame(true);
                }
                _ = f.expr(b.body);
                if (b.body.ty != .never) f.ret_(g.fmt("(({s}){{ .tag = 0 }})", .{ret}));
                f.popFrame(false);
                g.put(&g.bodies, "static {s} test_{d}(void) {{\n{s}}}\n", .{ ret, i, f.w.items });
                g.put(&g.bodies, "static void run_{d}(void) {{\n    {s} r = test_{d}();\n    if (r.tag != 0) {{ {s} sq_test_fail(m); sq_str_drop(m); {s} }}\n}}\n", .{ i, ret, i, g.errorText(b.ret), g.dropText(b.ret, "r") });
                const p = s.diags.pos(t.decl.span.file, t.decl.span.start);
                const src = s.diags.files.items[t.decl.span.file].source[t.decl.span.start..t.decl.span.end];
                g.put(&table, "    {{{s}, {s}, run_{d}, {s}}},\n", .{ g.cString(t.title), g.cString(g.fmt("{s}:{d}", .{ s.diags.files.items[t.decl.span.file].path, p.line })), i, if (b.params.len == 0) "0" else g.cString(src) });
            }
            g.put(&main, "static const SqTest tests[] = {{\n{s}    {{0, 0, 0}},\n}};\n\nint main(int argc, char **argv) {{\n    sq_start(argc, argv);\n    sq_init_constants();\n    return sq_run_tests(tests, (int)(sizeof tests / sizeof *tests) - 1);\n}}\n", .{table.items});
        } else if (o.target == .web) {
            g.webProgram(&main);
        } else {
            const id = s.inst(s.main.?, &.{});
            const name = g.function(id);
            const ret = s.fns.items[s.main.?].ret;
            g.put(&main, "int main(int argc, char **argv) {{\n{s}    sq_start(argc, argv);\n    sq_init_constants();\n    sq_leaks_from_here();\n", .{if (o.target == .native) "    sq_confine();\n" else ""});
            if (ret == .i64) {
                g.put(&main, "    int64_t r = {s}();\n    return sq_finish(r >= 0 && r <= 255 ? (int)r : 255);\n", .{name});
            } else if (s.adtOf(ret)) |a| {
                g.put(&main, "    {s} r = {s}();\n    if (r.tag != 0) {{ {s} fflush(stdout); fprintf(stderr, \"error: %.*s\\n\", (int)m.len, m.ptr); sq_str_drop(m); {s} return sq_finish(1); }}\n", .{ g.cType(ret), name, g.errorText(ret), g.dropText(ret, "r") });
                if (a.args[0] == .i64) g.put(&main, "    return sq_finish(r.u.v0.p0 >= 0 && r.u.v0.p0 <= 255 ? (int)r.u.v0.p0 : 255);\n", .{}) else g.put(&main, "    return sq_finish(0);\n", .{});
            } else g.put(&main, "    {s}();\n    return sq_finish(0);\n", .{name});
            g.put(&main, "}}\n", .{});
        }
        g.drain();
        // Constants may need functions, which may need constants.
        var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
        var init: Buf = .empty;
        var i: usize = 0;
        var k: usize = 0;
        while (k < g.consts.count()) : (k += 1) {
            g.order(g.consts.keys()[k], &seen);
            while (i < g.const_order.items.len) : (i += 1) {
                const id = g.const_order.items[i];
                const b = s.consts.items[id].body.?;
                var f: Fun = .{ .g = g, .body = b, .ret = b.ret, .at = b.body.span };
                f.setBody(b);
                f.pushFrame();
                f.line("c{d} = {s};", .{ id, f.take(f.expr(b.body)) });
                f.popFrame(true);
                g.put(&g.protos, "static void init_c{d}(void);\n", .{id});
                g.put(&g.bodies, "static void init_c{d}(void) {{\n{s}}}\n{s}", .{ id, f.w.items, g.noLine() });
                g.put(&init, "    init_c{d}();\n", .{id});
            }
            g.drain();
        }
        g.put(&g.protos, "static void sq_init_constants(void);\n", .{});
        g.put(&g.bodies, "static void sq_init_constants(void) {{\n{s}}}\n\n{s}", .{ init.items, main.items });
    }

    /// What the kernel lets the program do, for runtime/confine.c: what `main` says. `!proc` also stands for signals and for leaving early,
    /// so whether it can start programs follows from what is in it.
    fn may(g: *Gen, tests: bool) u32 {
        const everything = 1 | 2 | 4 | 8 | 16 | 32;
        const m = g.s.main orelse return everything;
        if (tests) return everything;
        const e = g.s.fns.items[m].effects;
        const has = struct {
            fn has(all: types.Effects, name: []const u8) bool {
                return all & types.effect(name).? != 0;
            }
        }.has;
        const net = has(e, "net");
        const proc = has(e, "proc");
        const c = g.foreign or g.believed or g.libs.count() > 0 or g.uses(&.{ "std/http", "std/ws", "std/sqlite", "std/postgres", "std/gzip" });
        const local = net and (g.foreign or g.uses(&.{"std/postgres"}));
        const limits = g.s.packages[1].limits;
        return @as(u32, @intFromBool(has(e, "fs") or has(e, "db"))) | @as(u32, @intFromBool(net)) << 1 | @as(u32, @intFromBool(proc and g.spawns)) << 2 |
            @as(u32, @intFromBool(local)) << 3 | @as(u32, @intFromBool(proc)) << 4 | @as(u32, @intFromBool(c)) << 5 |
            @as(u32, @intFromBool(limits.files)) << 6 | @as(u32, @intFromBool(limits.network)) << 7 | @as(u32, @intFromBool(limits.graphics)) << 10 | g.narrows;
    }

    fn uses(g: *Gen, names: []const []const u8) bool {
        for (g.s.modules) |m| for (names) |n| if (std.mem.eql(u8, m.name, n)) return true;
        return false;
    }

    fn webProgram(g: *Gen, out: *Buf) void {
        const s = g.s;
        out.appendSlice(g.a,
            \\static struct {
            \\    int32_t tag;
            \\    uint32_t ptr;
            \\    uint32_t len;
            \\    int64_t i;
            \\    double f;
            \\    SqStr own_str;
            \\    SqVec *own_vec;
            \\} sq_web_ret;
            \\
            \\__attribute__((export_name("sq_web_init"))) void sq_web_init(void) {
            \\    setvbuf(stdout, 0, _IOLBF, 1024); // It is no terminal, but its lines are wanted as they come.
            \\    sq_start(0, 0);
            \\    sq_init_constants();
            \\}
            \\__attribute__((export_name("sq_web_alloc"))) uint32_t sq_web_alloc(uint32_t n) {
            \\    return (uint32_t)(uintptr_t)sq_alloc(n ? n : 1);
            \\}
            \\__attribute__((export_name("sq_web_free"))) void sq_web_free(uint32_t p) {
            \\    free((void *)(uintptr_t)p);
            \\}
            \\__attribute__((export_name("sq_web_clear"))) void sq_web_clear(void) {
            \\    sq_str_drop(sq_web_ret.own_str);
            \\    sq_vec_drop(sq_web_ret.own_vec, &sq_t_u8);
            \\    memset(&sq_web_ret, 0, sizeof sq_web_ret);
            \\}
            \\__attribute__((export_name("sq_web_tag"))) int32_t sq_web_tag(void) { return sq_web_ret.tag; }
            \\__attribute__((export_name("sq_web_ptr"))) uint32_t sq_web_ptr(void) { return sq_web_ret.ptr; }
            \\__attribute__((export_name("sq_web_len"))) uint32_t sq_web_len(void) { return sq_web_ret.len; }
            \\__attribute__((export_name("sq_web_i64"))) int64_t sq_web_i64(void) { return sq_web_ret.i; }
            \\__attribute__((export_name("sq_web_f64"))) double sq_web_f64(void) { return sq_web_ret.f; }
            \\static SqStr sq_web_take_str(uint32_t p, uint32_t n) {
            \\    if (!n) return SQ_LIT("");
            \\    SqStr s = sq_str_new((const char *)(uintptr_t)p, n);
            \\    free((void *)(uintptr_t)p);
            \\    return s;
            \\}
            \\static SqVec *sq_web_take_bytes(uint32_t p, uint32_t n) {
            \\    if (!n) return 0;
            \\    SqVec *v = sq_bytes_new((const void *)(uintptr_t)p, n);
            \\    free((void *)(uintptr_t)p);
            \\    return v;
            \\}
            \\
        ) catch oom();

        for (web.collect(s)) |ex| {
            const inst_id = s.inst(ex.fn_id, &.{});
            const target = g.function(inst_id);
            const fn_ret_ty = s.fns.items[ex.fn_id].ret;
            const c_ret: []const u8 = if (ex.ret.direct()) ex.ret.base.wasmCType() else if (ex.ret.wrap == .plain) "void" else "int32_t";
            var ps: Buf = .empty;
            for (ex.params, 0..) |p, i| {
                if (i > 0) g.put(&ps, ", ", .{});
                if (p.base.isBuf()) g.put(&ps, "uint32_t p{d}, uint32_t n{d}", .{ i, i }) else g.put(&ps, "{s} a{d}", .{ p.base.wasmCType(), i });
            }
            g.put(out, "__attribute__((export_name(\"sqw_{s}\"))) {s} sqw_{s}({s}) {{\n", .{ ex.name, c_ret, ex.name, if (ps.items.len == 0) "void" else ps.items });
            if (!ex.ret.direct()) g.put(out, "    sq_web_clear();\n", .{});
            var call_args: Buf = .empty;
            for (ex.params, 0..) |p, i| {
                if (i > 0) g.put(&call_args, ", ", .{});
                switch (p.base) {
                    .str => {
                        g.put(out, "    SqStr s{d} = sq_web_take_str(p{d}, n{d});\n", .{ i, i, i });
                        g.put(&call_args, "s{d}", .{i});
                    },
                    .bytes => {
                        g.put(out, "    SqVec *v{d} = sq_web_take_bytes(p{d}, n{d});\n", .{ i, i, i });
                        g.put(&call_args, "v{d}", .{i});
                    },
                    .bool_ => g.put(&call_args, "(bool)a{d}", .{i}),
                    .i64, .f64 => g.put(&call_args, "a{d}", .{i}),
                    else => g.put(&call_args, "({s})a{d}", .{ p.base.cType(), i }),
                }
            }
            if (fn_ret_ty == .unit or fn_ret_ty == .never) {
                g.put(out, "    {s}({s});\n", .{ target, call_args.items });
            } else {
                g.put(out, "    {s} r = {s}({s});\n", .{ g.cType(fn_ret_ty), target, call_args.items });
            }
            for (ex.params, 0..) |p, i| {
                if (p.base == .str) g.put(out, "    sq_str_drop(s{d});\n", .{i});
                if (p.base == .bytes) g.put(out, "    sq_vec_drop(v{d}, &sq_t_u8);\n", .{i});
            }
            g.put(out, "    fflush(stdout);\n", .{});
            switch (ex.ret.wrap) {
                .plain => switch (ex.ret.base) {
                    .unit => {},
                    .bool_ => g.put(out, "    return r ? 1 : 0;\n", .{}),
                    .i8, .i16, .i32, .u8, .u16, .u32 => g.put(out, "    return (int32_t)r;\n", .{}),
                    .i64, .f64 => g.put(out, "    return r;\n", .{}),
                    .u64 => g.put(out, "    return (int64_t)r;\n", .{}),
                    .str => g.put(out, "    sq_web_ret.own_str = r; sq_web_ret.ptr = (uint32_t)(uintptr_t)r.ptr; sq_web_ret.len = (uint32_t)r.len;\n", .{}),
                    .bytes => g.put(out, "    sq_web_ret.own_vec = r; sq_web_ret.ptr = r ? (uint32_t)(uintptr_t)r->data : 0; sq_web_ret.len = (uint32_t)sq_vec_len(r);\n", .{}),
                },
                .option => {
                    g.put(out, "    if (r.tag != 0) {{ sq_web_ret.tag = 2; return 2; }}\n", .{});
                    g.webStoreVal(out, ex.ret.base, "r.u.v0.p0");
                    g.put(out, "    return 0;\n", .{});
                },
                .result => {
                    g.put(out, "    if (r.tag != 0) {{ SqStr m = {{0}}; sq_show(&m, &{s}, {s}, false); {s} sq_web_ret.tag = 1; sq_web_ret.own_str = m; sq_web_ret.ptr = (uint32_t)(uintptr_t)m.ptr; sq_web_ret.len = (uint32_t)m.len; return 1; }}\n", .{ g.unbox(fn_ret_ty, ex.ret.err_ty, "r.u.v1.p0"), g.desc(ex.ret.err_ty), g.dropText(fn_ret_ty, "r") });
                    g.webStoreVal(out, ex.ret.base, "r.u.v0.p0");
                    g.put(out, "    return 0;\n", .{});
                },
            }
            g.put(out, "}}\n", .{});
        }

        if (s.main) |m| {
            const id = s.inst(m, &.{});
            const name = g.function(id);
            const ret = s.fns.items[m].ret;
            out.appendSlice(g.a,
                \\static void sq_web_argv_free(void) {
                \\    for (int i = 0; i < sq_argc; i++) free(sq_argv[i]);
                \\    free(sq_argv);
                \\    sq_argv = 0;
                \\    sq_argc = 0;
                \\}
                \\__attribute__((export_name("sq_web_arg_init"))) void sq_web_arg_init(int32_t n) {
                \\    sq_web_argv_free();
                \\    sq_argc = n;
                \\    sq_argv = sq_alloc((size_t)(n + 1) * sizeof(char *));
                \\    memset(sq_argv, 0, (size_t)(n + 1) * sizeof(char *));
                \\}
                \\__attribute__((export_name("sq_web_arg_set"))) void sq_web_arg_set(int32_t i, uint32_t p, uint32_t n) {
                \\    char *s = sq_alloc((size_t)n + 1);
                \\    if (n) { memcpy(s, (const void *)(uintptr_t)p, n); free((void *)(uintptr_t)p); }
                \\    s[n] = 0;
                \\    sq_argv[i] = s;
                \\}
                \\__attribute__((export_name("sqw_main"))) int32_t sqw_main(void) {
                \\    int32_t code = 0;
                \\
            ) catch oom();
            if (ret == .i64) {
                g.put(out, "    int64_t r = {s}();\n    code = r >= 0 && r <= 255 ? (int32_t)r : 255;\n", .{name});
            } else if (s.adtOf(ret)) |a| {
                g.put(out, "    {s} r = {s}();\n    if (r.tag != 0) {{ {s} fflush(stdout); fprintf(stderr, \"error: %.*s\\n\", (int)m.len, m.ptr); sq_str_drop(m); {s} code = 1; }}\n", .{ g.cType(ret), name, g.errorText(ret), g.dropText(ret, "r") });
                if (a.args[0] == .i64) g.put(out, "    else code = r.u.v0.p0 >= 0 && r.u.v0.p0 <= 255 ? (int32_t)r.u.v0.p0 : 255;\n", .{});
            } else {
                g.put(out, "    {s}();\n", .{name});
            }
            g.put(out, "    fflush(stdout);\n    sq_web_argv_free();\n    return code;\n}}\n", .{});
        }
    }

    fn webStoreVal(g: *Gen, out: *Buf, base: web.Base, expr: []const u8) void {
        switch (base) {
            .unit => {},
            .bool_ => g.put(out, "    sq_web_ret.i = {s} ? 1 : 0;\n", .{expr}),
            .i8, .i16, .i32, .i64, .u8, .u16, .u32, .u64 => g.put(out, "    sq_web_ret.i = (int64_t){s};\n", .{expr}),
            .f64 => g.put(out, "    sq_web_ret.f = {s};\n", .{expr}),
            .str => g.put(out, "    sq_web_ret.own_str = {s}; sq_web_ret.ptr = (uint32_t)(uintptr_t){s}.ptr; sq_web_ret.len = (uint32_t){s}.len;\n", .{ expr, expr, expr }),
            .bytes => g.put(out, "    sq_web_ret.own_vec = {s}; sq_web_ret.ptr = {s} ? (uint32_t)(uintptr_t){s}->data : 0; sq_web_ret.len = (uint32_t)sq_vec_len({s});\n", .{ expr, expr, expr, expr }),
        }
    }
};

fn cleanName(a: std.mem.Allocator, name: []const u8) []const u8 {
    _ = a;
    return name;
}

// ---- looking through the tree

const walk = tir.walk;

fn root(n: *const Node) ?u32 {
    return switch (n.kind) {
        .local => |i| i,
        .field => |f| root(f.obj),
        .index => |x| root(x.obj),
        .entry => |x| root(x.obj),
        .try_ => |t| root(t.value),
        else => null,
    };
}

/// Whether anything in there can change the variable. Without references, only an assignment to it
/// or a `mut` argument rooted in it can.
const Mutates = struct {
    id: u32,
    found: bool = false,

    fn check_(n: *const Node, id: u32) bool {
        var m: Mutates = .{ .id = id };
        walk(n, &m);
        return m.found;
    }

    pub fn visit(m: *Mutates, n: *const Node) bool {
        switch (n.kind) {
            .call => |c| m.args(c.args),
            .call_value => |c| m.args(c.args),
            // Taking its address may add to the map.
            .entry => |x| if (root(x.obj) == m.id) {
                m.found = true;
            },
            // Closures hold copies.
            .lambda => return false,
            else => {},
        }
        return !m.found;
    }

    fn args(m: *Mutates, list: []const tir.Arg) void {
        for (list) |a| if (a.is_mut and root(a.node) == m.id) {
            m.found = true;
        };
    }

    pub fn assigned(m: *Mutates, target: *const Node) void {
        if (root(target) == m.id) m.found = true;
    }
};

/// Whether it is only reading and arithmetic, so that it can run late.
const Quiet = struct {
    loud: bool = false,

    fn check_(n: *const Node) bool {
        var q: Quiet = .{};
        walk(n, &q);
        return !q.loud;
    }

    pub fn visit(q: *Quiet, n: *const Node) bool {
        switch (n.kind) {
            .bad, .unit, .int, .float, .bool_, .str, .local, .const_, .fn_ref, .field, .index, .neg, .not, .bit_not, .binary, .and_, .or_, .convert, .cell => {},
            else => q.loud = true,
        }
        return !q.loud;
    }
};

/// Whether evaluating it may stop the program. C leaves open which of two arguments comes first.
const Stops = struct {
    found: bool = false,

    fn check_(n: *const Node) bool {
        var q: Stops = .{};
        walk(n, &q);
        return q.found;
    }

    fn any(ns: []const *const Node) bool {
        for (ns) |n| if (check_(n)) return true;
        return false;
    }

    pub fn visit(q: *Stops, n: *const Node) bool {
        q.found = q.found or switch (n.kind) {
            .index => true,
            .neg => n.ty.isInt(),
            .binary => |b| n.ty.isInt() and switch (b.op) {
                .add, .sub, .mul, .div, .rem, .shl, .shr => true,
                else => false,
            },
            .convert => |c| c.node.ty != n.ty and n.ty != .f64 and (!c.wrap or c.node.ty == .f64),
            .bad, .unit, .int, .float, .bool_, .str, .local, .const_, .fn_ref, .field, .not, .bit_not, .and_, .or_, .cell => false,
            else => true,
        };
        return !q.found;
    }
};

/// A part of a variable that a closure mentions: `{1, 3}` is the field 3 of its field 1.
const Piece = struct {
    path: []const u32,
    ty: Type,

    /// By the first field that differs, and a whole before its parts.
    fn goesFirst(_: void, x: Piece, y: Piece) bool {
        return std.mem.lessThan(u32, x.path, y.path);
    }

    /// Whether one of them is the part at `path`, or has it inside.
    fn has(parts: []const Piece, path: []const u32) bool {
        for (parts) |p| if (std.mem.startsWith(u32, path, p.path)) return true;
        return false;
    }
};

/// Collects the parts of local `id` that a closure mentions, or finds that it needs all of it.
const Pieces = struct {
    a: std.mem.Allocator,
    id: u32,
    list: std.ArrayList(Piece) = .empty,
    whole: bool = false,

    pub fn visit(c: *Pieces, n: *const Node) bool {
        if (c.whole) return false;
        switch (n.kind) {
            .local => |i| if (i == c.id) {
                c.whole = true;
            },
            .lambda => |b| {
                for (b.captures) |k| if (k.outer == c.id) {
                    const mine = c.id;
                    c.id = k.inner;
                    tir.walk(b.body, c);
                    c.id = mine;
                };
                return false;
            },
            .field => {
                var path: std.ArrayList(u32) = .empty;
                var at = n;
                while (at.kind == .field) : (at = at.kind.field.obj) path.append(c.a, at.kind.field.index) catch oom();
                if (at.kind != .local) {
                    tir.walk(at, c);
                } else if (at.kind.local == c.id) {
                    std.mem.reverse(u32, path.items);
                    c.list.append(c.a, .{ .path = path.items, .ty = n.ty }) catch oom();
                }
                return false;
            },
            else => {},
        }
        return true;
    }
};

const Count = struct {
    id: u32,
    n: u32 = 0,
    in_lambda: bool = false,

    pub fn visit(c: *Count, n: *const Node) bool {
        switch (n.kind) {
            .local => |i| if (i == c.id) {
                c.n += 1;
            },
            .lambda => |b| {
                for (b.captures) |k| if (k.outer == c.id) {
                    c.n += 1;
                };
                return false;
            },
            else => {},
        }
        return true;
    }
};

/// Whether it only says where something lies.
fn isPlace(n: *const Node) bool {
    return switch (n.kind) {
        .local => true,
        .field => |x| isPlace(x.obj),
        .index => |x| isPlace(x.obj),
        else => false,
    };
}

/// A variable, or fields of one.
fn isPath(n: *const Node) bool {
    var x = n;
    while (x.kind == .field) x = x.kind.field.obj;
    return x.kind == .local;
}

fn samePath(a: *const Node, b: *const Node) bool {
    if (a.kind == .local) return b.kind == .local and a.kind.local == b.kind.local;
    return b.kind == .field and a.kind.field.index == b.kind.field.index and samePath(a.kind.field.obj, b.kind.field.obj);
}

/// The first parameter, if the function starts with `let m = acc` and never says `acc` again: it can have it for good.
fn takesFirst(b: *const tir.Body) ?u32 {
    if (b.body.kind != .block or b.params.len == 0) return null;
    const stmts = b.body.kind.block.stmts;
    const id = b.params[0];
    if (stmts.len == 0 or stmts[0] != .let_) return null;
    const v = stmts[0].let_.value;
    if (v.kind != .local or v.kind.local != id) return null;
    var c: Count = .{ .id = id };
    walk(b.body, &c);
    return if (c.n == 1) id else null;
}

/// The elements of `[a, b, c]`.
fn smallList(n: *const Node) ?[]const *const Node {
    if (n.kind != .vec_new) return null;
    const xs = n.kind.vec_new;
    if (xs.len == 0 or xs.len > 16) return null;
    for (xs) |x| if (x.ty == .never) return null;
    return xs;
}

fn sameKey(a: *const Node, b: *const Node) bool {
    return switch (a.kind) {
        .int => |x| b.kind == .int and b.kind.int == x,
        .str => |x| b.kind == .str and std.mem.eql(u8, b.kind.str, x),
        else => isPath(a) and isPath(b) and samePath(a, b),
    };
}

/// What a loop does with variables and their fields.
const Uses = struct {
    g: *Gen,
    list: std.ArrayList(Use) = .empty,
    /// The same for lists that are elements: `rows[at][i]`.
    rows: std.ArrayList(RowUse) = .empty,
    /// Variables that begin inside.
    inside: std.ArrayList(u32) = .empty,

    /// `read` and `write` go through an index into a `Vec`; `value` may share it, `change` gives it another length.
    const How = enum { read, write, len, value, change };
    /// Without a path it is the whole variable.
    const Use = struct { id: u32, path: ?*const Node, how: How };
    const RowUse = struct { row: *const Node, how: How };

    fn add(u: *Uses, n: *const Node, how: How) void {
        u.list.append(u.g.a, .{ .id = root(n).?, .path = n, .how = how }) catch oom();
    }

    fn byIndex(u: *Uses, n: *const Node) bool {
        return n.kind == .index and isPath(n.kind.index.obj) and u.g.s.types.kind(n.kind.index.obj.ty) == .vec;
    }

    /// Whether it is a list in a list that has a path.
    fn isRow(u: *Uses, n: *const Node) bool {
        return u.byIndex(n) and u.g.s.types.kind(n.ty) == .vec;
    }

    fn addRow(u: *Uses, n: *const Node, how: How) void {
        if (u.isRow(n)) u.rows.append(u.g.a, .{ .row = n, .how = how }) catch oom();
    }

    /// `rows[at]` where only its length or an element of it is wanted.
    fn throughRow(u: *Uses, n: *const Node) void {
        const x = n.kind.index;
        u.add(x.obj, .read);
        u.addRow(n, .read);
        walk(x.index, u);
    }

    /// Whether the loop leaves the variable alone that is the index of `row`.
    fn still(u: *Uses, row: *const Node) bool {
        const at = row.kind.index.index;
        if (at.kind == .int) return true;
        if (!isPath(at)) return false;
        const id = root(at).?;
        if (std.mem.indexOfScalar(u32, u.inside.items, id) != null) return false;
        for (u.list.items) |y| if (y.how == .change and covers(y, id, at)) return false;
        return true;
    }

    pub fn visit(u: *Uses, n: *const Node) bool {
        switch (n.kind) {
            .local, .field => if (isPath(n)) {
                u.add(n, .value);
                return false;
            },
            .index => |x| if (u.isRow(x.obj)) {
                const r = root(x.obj).?;
                if (Mutates.check_(x.index, r) or Mutates.check_(x.obj.kind.index.index, r)) return true;
                u.throughRow(x.obj);
                walk(x.index, u);
                return false;
            } else if (u.byIndex(n)) {
                u.add(x.obj, .read);
                u.addRow(n, .value);
                // The list as it was before the index was worked out: that is a copy.
                if (Mutates.check_(x.index, root(x.obj).?)) u.add(x.obj, .value);
                walk(x.index, u);
                return false;
            },
            .call => |c| {
                if (u.g.isLen(c.inst) and isPath(c.args[0].node)) {
                    u.add(c.args[0].node, .len);
                    return false;
                }
                if (u.g.isLen(c.inst) and u.isRow(c.args[0].node) and !Mutates.check_(c.args[0].node.kind.index.index, root(c.args[0].node).?)) {
                    u.throughRow(c.args[0].node);
                    return false;
                }
                u.places(c.args);
            },
            .call_value => |c| u.places(c.args),
            .lambda => |b| {
                for (b.captures) |k| u.list.append(u.g.a, .{ .id = k.outer, .path = null, .how = .value }) catch oom();
                return false;
            },
            else => {},
        }
        return true;
    }

    fn places(u: *Uses, args: []const tir.Arg) void {
        for (args) |a| if (a.is_mut) u.assigned(a.node);
    }

    pub fn assigned(u: *Uses, target: *const Node) void {
        var n = target;
        while (true) {
            if (isPath(n)) return u.add(n, .change);
            if (u.byIndex(n)) {
                u.addRow(n, .change);
                return u.add(n.kind.index.obj, .write);
            }
            if (n.kind == .index and u.isRow(n.kind.index.obj)) {
                u.addRow(n.kind.index.obj, .write);
                return u.add(n.kind.index.obj.kind.index.obj, .write);
            }
            n = switch (n.kind) {
                .field => |x| x.obj,
                .index => |x| x.obj,
                .entry => |x| x.obj,
                else => return,
            };
        }
    }

    pub fn declares(u: *Uses, id: u32) void {
        u.inside.append(u.g.a, id) catch oom();
    }

    /// Whether `x` is all of `path` or something it is a part of.
    fn covers(x: Use, id: u32, path: *const Node) bool {
        if (x.id != id) return false;
        const whole = x.path orelse return true;
        var n = path;
        while (!samePath(whole, n)) {
            if (n.kind != .field) return false;
            n = n.kind.field.obj;
        }
        return true;
    }
};

/// A list whose length a loop does not change: C variables with its length, the address of its elements, and whether
/// the loop has made them its own; empty if it only reads. `depth` is how many frames there were before the body.
const Seen = struct { path: *const Node, len: []const u8, data: []const u8, mine: []const u8, depth: usize, row: ?Row = null };

/// For a list that is an element, `rows[at]`: C variables with `at` and with what is known about `rows`.
const Row = struct { at: []const u8, len: []const u8, data: []const u8 };

const Entry = struct { map: *const Node, key: *const Node, number: []const u8 };

// ---- one function

const Val = struct {
    code: []const u8,
    ty: Type,
    /// A C variable listed in a frame.
    owned: bool = false,
    /// Reading it again gives the same without work: a variable or a literal.
    cheap: bool = false,
};

const Cleanup = union(enum) { drop: struct { name: []const u8, ty: Type }, defer_: *const Node };

const Fun = struct {
    g: *Gen,
    body: *const tir.Body,
    ret: Type,
    w: Buf = .empty,
    frames: std.ArrayList(std.ArrayList(Cleanup)) = .empty,
    /// How many frames were there when the loop's body began.
    loops: std.ArrayList(usize) = .empty,
    seen: std.ArrayList(Seen) = .empty,
    /// The entry of a map that has just been looked up, while nothing can change the map.
    entry: ?Entry = null,
    words: enum { plain, guarded, unique, fallback } = .plain,
    /// How each variable is read in C.
    text: [][]const u8 = &.{},
    /// The variables that a `let` looks into instead of having a copy, see `viewed`.
    views: std.AutoHashMapUnmanaged(u32, []const u32) = .empty,
    n: u32 = 0,
    is_test: bool = false,
    /// What the code written now is for.
    at: ast.Span = .{},
    in_defer: u32 = 0,

    fn setBody(f: *Fun, b: *const tir.Body) void {
        f.body = b;
        f.text = f.g.a.alloc([]const u8, b.locals.len) catch oom();
        for (0..b.locals.len) |i| f.text[i] = f.cName(@intCast(i));
    }

    fn cName(f: *Fun, id: u32) []const u8 {
        return f.g.fmt("{s}_{d}", .{ f.body.locals[id].name, id });
    }

    fn line(f: *Fun, comptime fm: []const u8, args: anytype) void {
        if (f.g.lines) f.w.appendSlice(f.g.a, f.g.lineMark(f.at)) catch oom();
        for (0..f.frames.items.len) |_| f.w.appendSlice(f.g.a, "    ") catch oom();
        if (f.frames.items.len == 0) f.w.appendSlice(f.g.a, "    ") catch oom();
        f.g.put(&f.w, fm ++ "\n", args);
    }

    fn temp(f: *Fun) []const u8 {
        f.n += 1;
        return f.g.fmt("t{d}", .{f.n});
    }

    fn site(f: *Fun, span: ast.Span) []const u8 {
        return f.g.site(span, f.body.name);
    }

    // ---- frames

    fn pushFrame(f: *Fun) void {
        f.frames.append(f.g.a, .empty) catch oom();
    }

    fn popFrame(f: *Fun, reached: bool) void {
        if (reached) f.unwind(f.frames.items.len - 1);
        _ = f.frames.pop();
    }

    /// Code that leaves every frame from the innermost down to `depth`.
    fn unwind(f: *Fun, depth: usize) void {
        // On the way out in the middle of `m[k] = …`: what is left to do may change `m`.
        const entry = f.entry;
        f.entry = null;
        defer f.entry = entry;
        var i = f.frames.items.len;
        while (i > depth) {
            i -= 1;
            var j = f.frames.items[i].items.len;
            while (j > 0) {
                j -= 1;
                switch (f.frames.items[i].items[j]) {
                    .drop => |d| f.line("{s}", .{f.g.dropText(d.ty, d.name)}),
                    .defer_ => |n| {
                        // From before a loop: it may do what the loop does not.
                        const seen = f.seen;
                        f.seen = .empty;
                        for (seen.items) |x| if (x.depth <= i) f.seen.append(f.g.a, x) catch oom();
                        f.line("{{ // defer", .{});
                        f.pushFrame();
                        _ = f.expr(n);
                        f.popFrame(true);
                        f.line("}}", .{});
                        f.seen = seen;
                    },
                }
            }
        }
    }

    fn own(f: *Fun, name: []const u8, ty: Type) void {
        if (!f.g.managed(ty)) return;
        f.frames.items[f.frames.items.len - 1].append(f.g.a, .{ .drop = .{ .name = name, .ty = ty } }) catch oom();
    }

    fn disown(f: *Fun, name: []const u8) void {
        var i = f.frames.items.len;
        while (i > 0) {
            i -= 1;
            const items = &f.frames.items[i];
            var j = items.items.len;
            while (j > 0) {
                j -= 1;
                if (items.items[j] == .drop and std.mem.eql(u8, items.items[j].drop.name, name)) {
                    _ = items.orderedRemove(j);
                    return;
                }
            }
        }
    }

    // ---- values

    /// A new variable that owns the value given.
    fn owned(f: *Fun, ty: Type, code: []const u8) Val {
        const t = f.temp();
        f.line("{s} {s} = {s};", .{ f.g.cType(ty), t, code });
        f.own(t, ty);
        return .{ .code = t, .ty = ty, .owned = f.g.managed(ty), .cheap = true };
    }

    /// C text whose count the caller now holds and must store at once.
    fn take(f: *Fun, v: Val) []const u8 {
        if (v.owned) {
            f.disown(v.code);
            return v.code;
        }
        if (!f.g.managed(v.ty)) return v.code;
        const t = f.temp();
        f.line("{s} {s} = {s};", .{ f.g.cType(v.ty), t, v.code });
        f.line("{s}", .{f.g.retainText(v.ty, t)});
        return t;
    }

    /// The same, for a value that leaves the frames from `depth` on: a variable that goes away with
    /// them is moved.
    fn takeLeaving(f: *Fun, n: *const Node, v: Val, depth: usize) []const u8 {
        if (v.owned or !f.g.managed(v.ty) or !f.movable(n, depth)) return f.take(v);
        const t = f.temp();
        f.line("{s} {s} = {s};", .{ f.g.cType(v.ty), t, v.code });
        f.line("memset(&{s}, 0, sizeof {s});", .{ v.code, v.code });
        return t;
    }

    fn movable(f: *Fun, n: *const Node, depth: usize) bool {
        if (n.kind != .local or f.body.locals[n.kind.local].kind != .let_) return false;
        const name = f.text[n.kind.local];
        var found = false;
        for (f.frames.items[depth..]) |fr| for (fr.items) |c| switch (c) {
            .defer_ => return false, // It may still read the variable.
            .drop => |d| if (std.mem.eql(u8, d.name, name)) {
                found = true;
            },
        };
        return found;
    }

    /// The value in a variable of its own, listed in the current frame.
    fn keep(f: *Fun, v: Val) Val {
        if (v.owned) return v;
        const code = f.take(v);
        if (!f.g.managed(v.ty)) return f.owned(v.ty, code);
        f.own(code, v.ty);
        return .{ .code = code, .ty = v.ty, .owned = true, .cheap = true };
    }

    /// Makes sure the value read here is still the same after `later` has run.
    fn steady(f: *Fun, n: *const Node, v: Val, later: []const *const Node) Val {
        if (v.owned) return v;
        const loud = for (later) |x| {
            if (!Quiet.check_(x)) break true;
        } else false;
        if (!loud and !(Stops.any(later) and Stops.check_(n))) return v;
        const wide = f.g.wide(v.ty);
        if (!f.g.managed(v.ty) and !wide) {
            return switch (n.kind) {
                .int, .float, .bool_, .str, .unit => v,
                else => f.owned(v.ty, v.code),
            };
        }
        if (n.kind == .str or n.kind == .const_) return v;
        // An array that nobody counts and that has just been made lies in a variable of its own.
        const r = f.g.holder(n) orelse return if (v.cheap and !f.g.managed(v.ty)) v else f.keep(v);
        for (later) |x| if (Mutates.check_(x, r)) return f.keep(v);
        // An index out of range has to stop the program now, not after what comes later.
        if (isPath(n)) return v;
        return if (wide) f.pointer(v) else f.alias(v);
    }

    /// The same value where it is, without looking for it again.
    fn pointer(f: *Fun, v: Val) Val {
        const t = f.temp();
        f.line("const {s} *{s} = &{s};", .{ f.g.cType(v.ty), t, v.code });
        return .{ .code = f.g.fmt("(*{s})", .{t}), .ty = v.ty, .cheap = true };
    }

    // ---- lists in loops

    fn seenAs(f: *Fun, n: *const Node) ?Seen {
        if (isPath(n)) {
            for (f.seen.items) |x| if (x.row == null and samePath(x.path, n)) return x;
        } else if (n.kind == .index and isPath(n.kind.index.obj)) {
            for (f.seen.items) |x| if (x.row != null and samePath(x.path.kind.index.obj, n.kind.index.obj) and sameKey(x.path.kind.index.index, n.kind.index.index)) return x;
        }
        return null;
    }

    /// Before a loop: takes the length and the address out of lists that the loop only reads or writes by index.
    /// Gives how many there were before, for the end of the loop.
    fn look(f: *Fun, names: []const ?u32, conds: []const tir.Cond, invariants: []const *const Node, body: *const Node) usize {
        const before = f.seen.items.len;
        var u: Uses = .{ .g = f.g };
        for (names) |x| if (x) |id| u.declares(id);
        tir.walkConds(conds, &u);
        for (invariants) |x| walk(x, &u);
        walk(body, &u);
        for (u.list.items) |x| {
            if (x.how != .read and x.how != .write) continue;
            const path = x.path.?;
            if (f.seenAs(path) != null or std.mem.indexOfScalar(u32, u.inside.items, x.id) != null) continue;
            var how: std.EnumSet(Uses.How) = .initEmpty();
            for (u.list.items) |y| if (Uses.covers(y, x.id, path)) how.insert(y.how);
            if (how.contains(.change) or how.contains(.write) and how.contains(.value)) continue;
            const list = f.expr(path).code;
            const len = f.temp();
            const data = f.temp();
            f.line("int64_t {s} = sq_vec_len({s});", .{ len, list });
            f.line("void *{s} = sq_vec_data({s});", .{ data, list });
            var mine: []const u8 = "";
            if (how.contains(.write)) {
                mine = f.temp();
                f.line("bool {s} = false;", .{mine});
            }
            f.seen.append(f.g.a, .{ .path = path, .len = len, .data = data, .mine = mine, .depth = f.frames.items.len }) catch oom();
        }
        for (u.rows.items) |x| {
            if (x.how != .read and x.how != .write or f.seenAs(x.row) != null or !u.still(x.row)) continue;
            const of = f.seenAs(x.row.kind.index.obj) orelse continue;
            var written = false;
            var shared = false;
            var changed = false;
            for (u.rows.items) |y| if (samePath(y.row.kind.index.obj, x.row.kind.index.obj)) switch (y.how) {
                .write => {
                    written = true;
                    // It could be this row under another name.
                    if (!u.still(y.row)) changed = true;
                },
                .value => shared = true,
                .change => changed = true,
                else => {},
            };
            if (changed or written and shared) continue;
            const at = f.temp();
            const row = f.temp();
            const len = f.temp();
            const data = f.temp();
            f.line("int64_t {s} = {s};", .{ at, f.expr(x.row.kind.index.index).code });
            f.line("SqVec *{s} = sq_row({s}, {s}, {s});", .{ row, of.data, of.len, at });
            f.line("int64_t {s} = sq_vec_len({s});", .{ len, row });
            f.line("void *{s} = sq_vec_data({s});", .{ data, row });
            var mine: []const u8 = "";
            if (written) {
                mine = f.temp();
                f.line("bool {s} = false;", .{mine});
            }
            f.seen.append(f.g.a, .{ .path = x.row, .len = len, .data = data, .mine = mine, .depth = f.frames.items.len, .row = .{ .at = at, .len = of.len, .data = of.data } }) catch oom();
        }
        return before;
    }

    fn contract(f: *Fun, n: *const Node, what: []const u8) void {
        f.line("{{", .{});
        f.pushFrame();
        const v = f.expr(n);
        f.line("if (SQ_UNLIKELY(!{s})) sq_trap({s}, \"{s}\");", .{ v.code, f.site(n.span), what });
        f.popFrame(true);
        f.line("}}", .{});
    }

    /// Leaves the function. `code` is owned.
    fn ret_(f: *Fun, code: ?[]const u8) void {
        var name: []const u8 = "";
        if (code) |c| {
            name = f.temp();
            f.line("{s} {s} = {s};", .{ f.g.cType(f.ret), name, c });
        }
        f.unwind(0);
        if (f.body.ensures.len > 0) {
            if (f.body.result_local) |r| f.text[r] = name;
            const saved = f.frames;
            const seen = f.seen;
            const entry = f.entry;
            f.frames = .empty;
            f.seen = .empty;
            f.entry = null;
            f.pushFrame();
            for (f.body.ensures) |e| f.contract(e, "an `ensures` contract is broken");
            for (f.body.snapshots) |k| {
                const ty = f.body.locals[k.inner].ty;
                if (f.g.managed(ty)) f.line("{s}", .{f.g.dropText(ty, f.text[k.inner])});
            }
            f.frames = saved;
            f.seen = seen;
            f.entry = entry;
        }
        if (code != null) f.line("return {s};", .{name}) else f.line("return;", .{});
    }

    // ---- places

    /// A place with its indexes worked out, waiting for its address.
    const Place = union(enum) {
        local: u32,
        field: struct { obj: *const Place, index: u32 },
        elem: struct { obj: *const Place, index: Val, elem: Type, span: ast.Span, seen: ?Seen },
        entry: struct { obj: *const Place, key: Val, k: Type, v: Type, span: ast.Span },
        /// `m.entry(key, start)` or `m.entry_with(key, make)`: the entry is made when the address is taken.
        made: struct { obj: *const Place, key: Val, start: Val, k: Type, v: Type, lazy: bool },
        /// An element of an array. `at` checks the index.
        slot: struct { obj: *const Place, at: []const u8, array: Type },
        cell: []const u8,
    };

    fn prepare(f: *Fun, n: *const Node, later: []const *const Node) *const Place {
        const p = f.g.a.create(Place) catch oom();
        p.* = switch (n.kind) {
            .local => |i| .{ .local = i },
            .field => |x| .{ .field = .{ .obj = f.prepare(x.obj, later), .index = x.index } },
            .index => |x| blk: {
                const obj = f.prepare(x.obj, later);
                if (f.g.s.types.kind(x.obj.ty) == .array) {
                    const known = constants.number(f.g.s, x.index) != null;
                    const at = if (known) f.expr(x.index) else f.owned(.i64, f.expr(x.index).code);
                    break :blk .{ .slot = .{ .obj = obj, .at = f.checked(x.obj.ty, x.index, at.code, n.span), .array = x.obj.ty } };
                }
                const i = f.expr(x.index);
                switch (f.g.s.types.kind(x.obj.ty)) {
                    .vec => |e| break :blk .{ .elem = .{ .obj = obj, .index = if (x.index.kind == .int) i else f.owned(.i64, i.code), .elem = e, .span = n.span, .seen = f.seenAs(x.obj) } },
                    .map => |m| {
                        // The key may sit in the map that is about to be written.
                        const own_key = if (x.index.kind == .str) f.owned(m.key, i.code) else f.keep(i);
                        break :blk .{ .entry = .{ .obj = obj, .key = own_key, .k = m.key, .v = m.value, .span = n.span } };
                    },
                    else => unreachable,
                }
            },
            .entry => |x| blk: {
                const obj = f.prepare(x.obj, later);
                const m = f.g.s.types.kind(x.obj.ty).map;
                const k = f.expr(x.key);
                const own_key = if (x.key.kind == .str) f.owned(m.key, k.code) else f.keep(k);
                break :blk .{ .made = .{ .obj = obj, .key = own_key, .start = f.keep(f.expr(x.start)), .k = m.key, .v = m.value, .lazy = x.lazy } };
            },
            .cell => |x| .{ .cell = f.expr(x).code },
            else => unreachable,
        };
        return p;
    }

    /// The index into an array, checked if the compiler did not do that.
    fn checked(f: *Fun, ty: Type, index: *const Node, code: []const u8, span: ast.Span) []const u8 {
        if (constants.number(f.g.s, index)) |v| return f.g.fmt("{d}", .{v});
        return f.g.fmt("sq_at({s}, {d}, {s})", .{ code, f.g.s.types.kind(ty).array.len, f.site(span) });
    }

    /// A C pointer to the place, all of whose buffers now have one holder.
    fn address(f: *Fun, p: *const Place, ty: Type) []const u8 {
        switch (p.*) {
            .local => |i| return f.g.fmt("(&{s})", .{f.text[i]}),
            .cell => |h| return f.g.fmt("(({s} *)((SqMutex *){s}.f0)->value)", .{ f.g.cType(ty), h }),
            .field => |x| return f.g.fmt("(&{s}->f{d})", .{ f.address(x.obj, .unit), x.index }),
            .elem => |x| {
                if (x.seen) |l| if (l.row) |r| {
                    f.line("if (SQ_UNLIKELY(!{s})) {{", .{l.mine});
                    const v = f.address(x.obj, .unit);
                    f.line("    sq_vec_own({s}, 0, {s});", .{ v, f.g.desc(x.elem) });
                    f.line("    {s} = sq_vec_data(*{s});", .{ l.data, v });
                    f.line("    {s} = true;", .{l.mine});
                    // Another row that is known may be this one.
                    for (f.seen.items) |y| if (y.row) |o| if (!std.mem.eql(u8, y.data, l.data) and std.mem.eql(u8, o.data, r.data)) f.line("    {s} = sq_vec_data(sq_row({s}, {s}, {s}));", .{ y.data, o.data, o.len, o.at });
                    f.line("}}", .{});
                    const t = f.temp();
                    f.line("{s} *{s} = sq_seen_at({s}, {s}, {s}, sizeof({s}), {s});", .{ f.g.cType(x.elem), t, l.data, l.len, x.index.code, f.g.cType(x.elem), f.site(x.span) });
                    return t;
                };
                const v = f.address(x.obj, .unit);
                const t = f.temp();
                if (x.seen) |l| f.line("{s} *{s} = sq_seen_mut({s}, &{s}, &{s}, {s}, {s}, {s}, {s}, sizeof({s}));", .{ f.g.cType(x.elem), t, v, l.data, l.mine, l.len, x.index.code, f.g.desc(x.elem), f.site(x.span), f.g.cType(x.elem) }) else f.line("{s} *{s} = sq_vec_mut({s}, {s}, {s}, {s});", .{ f.g.cType(x.elem), t, v, x.index.code, f.g.desc(x.elem), f.site(x.span) });
                return t;
            },
            .entry => |x| {
                const v = f.address(x.obj, .unit);
                const t = f.temp();
                f.line("{s} *{s} = sq_map_mut({s}, &{s}, {s}, {s}, {s});", .{ f.g.cType(x.v), t, v, x.key.code, f.g.desc(x.k), f.g.desc(x.v), f.site(x.span) });
                return t;
            },
            .made => |x| {
                const v = f.address(x.obj, .unit);
                const kd = f.g.desc(x.k);
                const vd = f.g.desc(x.v);
                if (!x.lazy) {
                    const t = f.temp();
                    // The map takes `start` over, or drops it.
                    f.line("{s} *{s} = sq_map_mut_or({s}, &{s}, &{s}, {s}, {s});", .{ f.g.cType(x.v), t, v, x.key.code, f.take(x.start), kd, vd });
                    return t;
                }
                const idx = f.temp();
                const t = f.temp();
                const vc = f.g.cType(x.v);
                f.line("int64_t {s} = sq_map_find(*{s}, &{s}, {s});", .{ idx, v, x.key.code, kd });
                f.line("{s} *{s};", .{ vc, t });
                f.line("if ({s} >= 0) {{", .{idx});
                f.line("    sq_map_own({s}, {s}, {s});", .{ v, kd, vd });
                f.line("    {s} = sq_map_value(*{s}, {s});", .{ t, v, idx });
                f.line("}} else {{", .{});
                const val = f.temp();
                if (x.v == .unit or x.v == .never) {
                    f.line("    ((void (*)(SqEnv *)){s}.fn)({s}.env);", .{ x.start.code, x.start.code });
                    f.line("    SqUnit {s} = 0;", .{val});
                } else {
                    f.line("    {s} {s} = (({s} (*)(SqEnv *)){s}.fn)({s}.env);", .{ vc, val, f.g.retType(x.v), x.start.code, x.start.code });
                }
                f.line("    {s} = sq_map_mut_or({s}, &{s}, &{s}, {s}, {s});", .{ t, v, x.key.code, val, kd, vd });
                f.line("}}", .{});
                return t;
            },
            .slot => |x| {
                const cells = f.g.cells(x.array, f.g.fmt("(*{s})", .{f.address(x.obj, x.array)}));
                const t = f.temp();
                f.line("{s} *{s} = &{s}[{s}];", .{ f.g.cType(f.g.s.types.kind(x.array).array.elem), t, cells, x.at });
                return t;
            },
        }
    }

    // ---- statements

    // One local vector, one base (null for absolute offsets). A failed
    // guard must execute the original operations, including earlier stores.
    const Words = struct {
        vec: u32 = 0,
        base: ?u32 = null,
        end: u64 = 0,
        count: usize = 0,

        fn add(w: *Words, g: *Gen, n: *const Node) bool {
            switch (n.kind) {
                .local, .int => return n.ty.isInt(),
                .binary => |b| return n.ty.isInt() and w.add(g, b.lhs) and w.add(g, b.rhs),
                .call => |c| {
                    const info = g.s.fns.items[g.s.insts.items[c.inst].fn_];
                    if (!info.is_extern) return false;
                    if (info.module == 0 and n.ty.isInt() and std.mem.indexOf(u8, info.full_name, ".wrapping_") != null) {
                        for (c.args) |a| if (a.is_mut or !w.add(g, a.node)) return false;
                        return true;
                    }
                    if (!std.mem.eql(u8, g.s.modules[info.module].name, "std/bytes")) return false;
                    const name = info.full_name;
                    const width: u64 = if (std.mem.eql(u8, name, "u16_le") or std.mem.eql(u8, name, "set_u16_le")) 2 else
                        if (std.mem.eql(u8, name, "u32_le") or std.mem.eql(u8, name, "set_u32_le")) 4 else
                        if (std.mem.eql(u8, name, "u64_le") or std.mem.eql(u8, name, "set_u64_le")) 8 else return false;
                    if (c.args[0].node.kind != .local) return false;
                    const vec = c.args[0].node.kind.local;
                    const at = c.args[1].node;
                    var base: ?u32 = null;
                    var offset: u64 = 0;
                    switch (at.kind) {
                        .int => |k| offset = k,
                        .local => |id| base = id,
                        .binary => |b| {
                            if (b.op != .add or b.lhs.kind != .local or b.rhs.kind != .int) return false;
                            base = b.lhs.kind.local;
                            offset = b.rhs.kind.int;
                        },
                        else => return false,
                    }
                    if (offset > std.math.maxInt(i64) - width) return false;
                    if (w.count != 0 and (vec != w.vec or base != w.base)) return false;
                    w.vec = vec;
                    w.base = base;
                    w.end = @max(w.end, offset + width);
                    w.count += 1;
                    return c.args.len == 2 or w.add(g, c.args[2].node);
                },
                else => return false,
            }
        }
    };

    fn wordRun(f: *Fun, stmts: []const tir.Stmt) usize {
        var words: Words = .{};
        var size: usize = 0;
        for (stmts) |s| {
            const n = switch (s) {
                .expr => |e| e,
                .let_ => |l| if (l.value.ty.isInt()) l.value else break,
                .assign => |a| if (size == 0 and a.target.kind == .local and a.target.ty.isInt()) a.value else break,
                else => break,
            };
            var next = words;
            if (!next.add(f.g, n) or next.count == words.count) break;
            words = next;
            size += 1;
            if (s == .assign) break;
        }
        if (words.count < 2) return 0;
        const base = if (words.base) |id| f.text[id] else "0";
        f.at = switch (stmts[0]) {
            .expr => |e| e.span,
            .let_ => |l| l.value.span,
            .assign => |a| a.span,
            else => unreachable,
        };
        // Integer bindings must remain visible after both branches.
        for (stmts[0..size]) |s| if (s == .let_) {
            f.line("{s} {s};", .{ f.g.cType(f.body.locals[s.let_.local].ty), f.cName(s.let_.local) });
        };
        f.line("if (sq_bytes_fit({s}, {s}, ((int64_t){d}))) {{", .{ f.text[words.vec], base, words.end });
        f.words = .guarded;
        for (stmts[0..size]) |s| f.statement(s, null);
        f.words = .fallback;
        f.line("}} else {{", .{});
        for (stmts[0..size]) |s| f.statement(s, null);
        f.line("}}", .{});
        f.words = .plain;
        return size;
    }

    // Only shorten the lifetime of an owned, direct alias with no open resources.
    // The whole last statement (including its branches and loop) must finish first.
    // Earlier exits still emit the ordinary frame cleanup. Escapes own their counts.
    const AliasEnd = struct { id: u32, after: usize };

    /// Records the last statement index where each local is referenced, or -1 if pinned by `defer` or block tail.
    const LastUses = struct {
        a: std.mem.Allocator,
        last: *std.AutoHashMapUnmanaged(u32, i64),
        at: i64,

        fn mark(u: *LastUses, id: u32) void {
            const gop = u.last.getOrPut(u.a, id) catch oom();
            if (!gop.found_existing) {
                gop.value_ptr.* = u.at;
            } else if (gop.value_ptr.* != -1) {
                if (u.at < 0 or u.at > gop.value_ptr.*) gop.value_ptr.* = u.at;
            }
        }

        pub fn visit(u: *LastUses, n: *const Node) bool {
            switch (n.kind) {
                .local => |id| u.mark(id),
                .lambda => |b| {
                    for (b.captures) |k| u.mark(k.outer);
                    return false;
                },
                else => {},
            }
            return true;
        }
    };

    fn isAliasCandidate(f: *Fun, s: tir.Stmt) bool {
        if (s != .let_) return false;
        const l = s.let_;
        if (l.value.kind != .local) return false;
        const local = f.body.locals[l.local];
        if (local.kind != .let_ or !f.g.managed(local.ty)) return false;
        var seen: std.ArrayList(Type) = .empty;
        return !f.g.keeps(local.ty, &seen);
    }

    fn aliasEnds(f: *Fun, block: *const Node) std.AutoHashMapUnmanaged(usize, AliasEnd) {
        const g = f.g;
        const b = block.kind.block;
        var out: std.AutoHashMapUnmanaged(usize, AliasEnd) = .empty;
        const any = for (b.stmts) |s| {
            if (f.isAliasCandidate(s)) break true;
        } else false;
        if (!any) return out;
        var last: std.AutoHashMapUnmanaged(u32, i64) = .empty;
        for (b.stmts, 0..) |s, i| {
            var u: LastUses = .{ .a = g.a, .last = &last, .at = if (s == .defer_) -1 else @intCast(i) };
            tir.walkStmt(s, &u);
        }
        if (b.value) |v| {
            var u: LastUses = .{ .a = g.a, .last = &last, .at = -1 };
            walk(v, &u);
        }
        for (b.stmts, 0..) |s, start| {
            if (!f.isAliasCandidate(s)) continue;
            const id = s.let_.local;
            const at = last.get(id) orelse @as(i64, @intCast(start));
            if (at < 0) continue;
            const after: usize = @intCast(at + 1);
            if (after == b.stmts.len and b.value == null) continue;
            out.put(g.a, start, .{ .id = id, .after = after }) catch oom();
        }
        return out;
    }

    fn finishAliases(f: *Fun, pending: *std.ArrayList(AliasEnd), done: usize) void {
        var i = pending.items.len;
        while (i > 0) {
            i -= 1;
            if (pending.items[i].after > done) continue;
            const id = pending.orderedRemove(i).id;
            const name = f.cName(id);
            f.line("{s}", .{f.g.dropText(f.body.locals[id].ty, name)});
            f.disown(name);
        }
    }

    // A named list used only by a loop in this block can stream too.
    // Evaluate and own both arguments here, even if the loop is much later.
    fn statements(f: *Fun, block: *const Node) void {
        const g = f.g;
        const stmts = block.kind.block.stmts;
        var streams: std.AutoHashMapUnmanaged(usize, []const u8) = .empty;
        const ends = f.aliasEnds(block);
        var pending: std.ArrayList(AliasEnd) = .empty;
        var until: usize = 0;
        outer: for (stmts, 0..) |s, i| {
            if (i < until) continue;
            f.finishAliases(&pending, i);
            if (ends.get(i)) |end| {
                pending.append(g.a, end) catch oom();
            }
            until = i + f.wordRun(stmts[i..]);
            if (until > i) continue;
            if (s == .let_) if (g.pieces(s.let_.value)) |next| {
                const l = s.let_;
                for (stmts[i + 1 ..], i + 1..) |later, j| {
                    if (later != .for_each or later.for_each.iter.kind != .local or later.for_each.iter.kind.local != l.local) continue;
                    var uses: Count = .{ .id = l.local };
                    walk(block, &uses);
                    if (uses.n != 1) break;
                    f.at = l.value.span;
                    var prefix = g.fmt("{s}(", .{next});
                    for (l.value.kind.call.args) |arg| {
                        const t = f.temp();
                        f.line("SqStr {s}; {{", .{t});
                        f.pushFrame();
                        const v = f.expr(arg.node);
                        f.line("{s} = {s};", .{ t, f.take(v) });
                        f.popFrame(true);
                        f.line("}}", .{});
                        f.own(t, .str);
                        prefix = g.fmt("{s}{s}, ", .{ prefix, t });
                    }
                    streams.put(g.a, j, prefix) catch oom();
                    continue :outer;
                }
            };
            if (s == .let_) if (f.viewed(block, i)) |v| {
                extendAliases(&pending, v, stmts.len, block.kind.block.value != null);
                f.view(s.let_.local, s.let_.value, v.roots);
                continue;
            };
            f.statement(s, streams.get(i));
        }
        f.finishAliases(&pending, stmts.len);
    }

    const View = struct { roots: []const u32, last: usize, in_tail: bool };

    fn extendAliases(pending: *std.ArrayList(AliasEnd), v: View, stmts_len: usize, has_value: bool) void {
        const hold = v.in_tail or (v.last + 1 >= stmts_len and !has_value);
        for (v.roots) |r| {
            var k = pending.items.len;
            while (k > 0) {
                k -= 1;
                if (pending.items[k].id != r) continue;
                if (hold) {
                    _ = pending.orderedRemove(k);
                } else if (v.last + 1 > pending.items[k].after) {
                    pending.items[k].after = v.last + 1;
                }
            }
        }
    }

    /// The variables that hold the value of the `let` at `i`, if it can stay where it is: nobody changes the name or what it was taken from until the
    /// last statement that reads it, or until the end of the block if it can keep something open. Else null, and it gets a copy.
    fn viewed(f: *Fun, block: *const Node, i: usize) ?View {
        const g = f.g;
        const stmts = block.kind.block.stmts;
        const id = stmts[i].let_.local;
        const value = stmts[i].let_.value;
        const local = f.body.locals[id];
        if (local.kind != .let_ or !(g.managed(local.ty) or g.byPointer(local.ty))) return null;
        var place = value;
        while (g.sliced(place)) |x| place = x;
        if (value.kind == .local or !isPlace(place)) return null;
        const r = root(place) orelse return null;
        var roots: std.ArrayList(u32) = .empty;
        roots.appendSlice(g.a, f.views.get(r) orelse &.{}) catch oom();
        roots.append(g.a, r) catch oom();
        var last = i;
        for (stmts[i + 1 ..], i + 1..) |s, j| {
            var uses: Count = .{ .id = id };
            tir.walkStmt(s, &uses);
            if (uses.n == 0) continue;
            last = j;
            // That runs at the end.
            if (s == .defer_) return null;
        }
        var open: std.ArrayList(Type) = .empty;
        var uses: Count = .{ .id = id };
        if (block.kind.block.value) |v| walk(v, &uses);
        const in_tail = g.keeps(local.ty, &open) or uses.n > 0;
        if (in_tail) last = stmts.len - 1;
        const fixed = std.mem.concat(g.a, u32, &.{ roots.items, &.{id} }) catch oom();
        for (fixed) |x| {
            // What is given away is somebody else's from then on.
            if (f.body.given == x or Mutates.check_(value, x)) return null;
            for (stmts[i + 1 .. last + 1]) |s| {
                var m: Mutates = .{ .id = x };
                tir.walkStmt(s, &m);
                if (m.found) return null;
            }
            if (in_tail) if (block.kind.block.value) |v| if (Mutates.check_(v, x)) return null;
        }
        return .{ .roots = roots.items, .last = last, .in_tail = in_tail };
    }

    /// A `let` without a copy: large values by where they are, small ones by their bits.
    fn view(f: *Fun, id: u32, value: *const Node, roots: []const u32) void {
        const g = f.g;
        f.at = value.span;
        const ty = f.body.locals[id].ty;
        const name = f.cName(id);
        const c = g.cType(ty);
        const far = g.byPointer(ty) and isPlace(value);
        if (far) f.line("const {s} *{s};", .{ c, name }) else f.line("{s} {s};", .{ c, name });
        f.line("{{", .{});
        f.pushFrame();
        const v = f.expr(value);
        std.debug.assert(!v.owned);
        f.line("{s} = {s}{s};", .{ name, if (far) "&" else "", v.code });
        f.popFrame(true);
        f.line("}}", .{});
        f.line("(void){s};", .{name});
        if (far) f.text[id] = g.fmt("(*{s})", .{name});
        f.views.put(g.a, id, roots) catch oom();
    }

    // The only write consumes the current element after its last read. No
    // future element can change, so the iterator needs no owning snapshot.
    fn replacesCurrent(g: *Gen, iter: *const Node, first: ?u32, body: *const Node) bool {
        const id = first orelse return false;
        if (iter.kind != .local or body.kind != .block) return false;
        const b = body.kind.block;
        if (b.value != null or b.stmts.len != 1 or b.stmts[0] != .assign) return false;
        const a = b.stmts[0].assign;
        if (a.op != null or a.target.kind != .index) return false;
        const at = a.target.kind.index;
        if (at.obj.kind != .local or at.obj.kind.local != iter.kind.local or
            at.index.kind != .local or at.index.kind.local != id) return false;
        const k = g.s.types.kind(iter.ty);
        if (k != .vec or g.managed(k.vec)) return false;
        var uses: Count = .{ .id = iter.kind.local };
        walk(a.value, &uses);
        return uses.n == 0;
    }

    fn statement(f: *Fun, s: tir.Stmt, stream: ?[]const u8) void {
        const g = f.g;
        f.at = switch (s) {
            .let_ => |l| l.value.span,
            .let_pattern => |l| l.value.span,
            .assign => |a| a.span,
            .expr, .defer_ => |e| e.span,
            .while_ => |w| if (w.conds.len > 0) w.conds[0].node.span else w.body.span,
            .for_range => |r| r.from.span,
            .for_each => |e| e.iter.span,
        };
        switch (s) {
            .let_ => |l| {
                const local = f.body.locals[l.local];
                const name = f.cName(l.local);
                if (f.words == .plain) f.line("{s} {s};", .{ g.cType(local.ty), name });
                f.line("{{", .{});
                f.pushFrame();
                const given = l.value.kind == .local and f.body.given == l.value.kind.local;
                const v = f.expr(l.value);
                if (l.value.ty != .never) f.line("{s} = {s};", .{ name, if (given) v.code else f.take(v) });
                f.popFrame(l.value.ty != .never);
                f.line("}}", .{});
                if (l.value.ty == .never) return;
                f.line("(void){s};", .{name});
                f.own(name, local.ty);
            },
            .let_pattern => |l| {
                // What it was taken from stays until the names have their own copies.
                var names: std.ArrayList(u32) = .empty;
                f.binds(l.pattern, &names);
                for (names.items) |b| f.line("{s} {s};", .{ g.cType(f.body.locals[b].ty), f.cName(b) });
                f.line("{{", .{});
                f.pushFrame();
                const v = f.subject(l.value, &.{});
                if (l.else_) |e| {
                    f.line("if (!({s})) {{", .{f.matches(l.pattern, v.code)});
                    f.pushFrame();
                    _ = f.expr(e);
                    f.popFrame(false);
                    f.line("}}", .{});
                }
                f.bind(l.pattern, v.code);
                for (names.items) |b| {
                    const from = f.text[b];
                    const name = f.cName(b);
                    f.line("{s} = {s};", .{ name, from });
                    f.line("{s}", .{g.retainText(f.body.locals[b].ty, name)});
                    f.text[b] = name;
                }
                f.popFrame(true);
                f.line("}}", .{});
                for (names.items) |b| {
                    f.line("(void){s};", .{f.cName(b)});
                    f.own(f.cName(b), f.body.locals[b].ty);
                }
            },
            .assign => |a| {
                f.line("{{", .{});
                f.pushFrame();
                const place = f.prepare(a.target, &.{a.value});
                const ty = a.target.ty;
                if (a.op != null and ty == .str and a.value.kind == .interp and root(a.target) != null) {
                    // The parts go straight to the end of it, unless one of them is made of it.
                    var used: Count = .{ .id = root(a.target).? };
                    walk(a.value, &used);
                    if (used.n == 0) {
                        const parts = a.value.kind.interp;
                        const vals = f.partValues(parts, a.target);
                        const to = f.temp();
                        f.line("SqStr *{s} = {s};", .{ to, f.address(place, ty) });
                        f.append(to, parts, vals);
                        f.popFrame(true);
                        f.line("}}", .{});
                        return;
                    }
                }
                var v = f.expr(a.value);
                if (a.value.ty == .never) {
                    f.popFrame(false);
                    f.line("}}", .{});
                    return;
                }
                if (a.op) |op| {
                    if (ty == .str) {
                        v = f.steady(a.value, v, &.{a.target});
                        // `s += s[1..3]`: the text added may live in the buffer that grows.
                        if (!v.owned and a.value.kind != .str and g.holder(a.value) != null and g.holder(a.value) == root(a.target)) v = f.keep(v);
                        f.line("sq_str_append({s}, {s});", .{ f.address(place, ty), v.code });
                    } else {
                        const x = f.owned(ty, v.code);
                        const p = f.address(place, ty);
                        if (ty == .f64) f.line("*{s} = *{s} {s} {s};", .{ p, p, opText(op), x.code }) else f.line("*{s} = sq_{s}_{s}(*{s}, {s}, {s});", .{ p, @tagName(op), @tagName(ty), p, x.code, f.site(a.span) });
                    }
                } else if (g.managed(ty)) {
                    const code = f.take(v);
                    const p = f.address(place, ty);
                    const old = f.temp();
                    f.line("{s} {s} = *{s};", .{ g.cType(ty), old, p });
                    f.line("*{s} = {s};", .{ p, code });
                    f.line("{s}", .{g.dropText(ty, old)});
                } else {
                    const fresh = g.wide(ty) and v.cheap and root(a.value) == null;
                    const x = if (fresh or Quiet.check_(a.value) and place.* == .local) v else f.owned(ty, v.code);
                    f.line("*{s} = {s};", .{ f.address(place, ty), x.code });
                }
                f.popFrame(true);
                f.line("}}", .{});
            },
            .expr => |n| {
                f.line("{{", .{});
                f.pushFrame();
                const v = f.expr(n);
                if (!v.owned and v.code.len > 0 and n.ty != .unit and n.ty != .never) f.line("(void){s};", .{v.code});
                f.popFrame(n.ty != .never);
                f.line("}}", .{});
            },
            .while_ => |w| {
                f.line("{{", .{});
                f.pushFrame();
                const seen = f.look(&.{}, w.conds, w.invariants, w.body);
                f.line("for (;;) {{", .{});
                f.loops.append(g.a, f.frames.items.len) catch oom();
                const go = f.temp();
                f.pushFrame();
                f.line("bool {s} = false;", .{go});
                for (w.invariants) |v| f.contract(v, "an `invariant` is broken");
                f.conditions(w.conds, 0, go, w.body, null);
                f.line("if (!{s}) break;", .{go});
                f.popFrame(true);
                _ = f.loops.pop();
                f.line("}}", .{});
                f.seen.shrinkRetainingCapacity(seen);
                f.popFrame(true);
                f.line("}}", .{});
            },
            .for_range => |r| {
                f.line("{{", .{});
                f.pushFrame();
                const from = f.steady(r.from, f.expr(r.from), &.{r.to});
                const to = f.owned(r.from.ty, f.expr(r.to).code);
                const i = f.cName(r.local);
                const seen = f.look(&.{r.local}, &.{}, r.invariants, r.body);
                f.line("for ({s} {s} = {s}; {s} < {s}; {s}++) {{", .{ g.cType(r.from.ty), i, from.code, i, to.code, i });
                f.loops.append(g.a, f.frames.items.len) catch oom();
                f.pushFrame();
                for (r.invariants) |v| f.contract(v, "an `invariant` is broken");
                _ = f.expr(r.body);
                f.popFrame(r.body.ty != .never);
                _ = f.loops.pop();
                f.line("}}", .{});
                f.seen.shrinkRetainingCapacity(seen);
                f.popFrame(true);
                f.line("}}", .{});
            },
            .for_each => |r| {
                f.line("{{", .{});
                f.pushFrame();
                const i = if (r.first != null and g.s.types.kind(r.iter.ty) != .map) f.cName(r.first.?) else f.temp();
                var more: []const u8 = undefined;
                var prefix = stream;
                var refresh: ?[]const u8 = null;
                if (g.pieces(r.iter)) |next| {
                    const args = r.iter.kind.call.args;
                    var from: []const u8 = "";
                    for (args, 0..) |x, j| {
                        const later: []const *const Node = if (j + 1 < args.len) &.{ args[j + 1].node, r.body } else &.{r.body};
                        var v = f.steady(x.node, f.expr(x.node), later);
                        if (!v.cheap) v = f.alias(v);
                        from = g.fmt("{s}{s}, ", .{ from, v.code });
                    }
                    prefix = g.fmt("{s}({s}", .{ next, from });
                }
                if (prefix) |call_prefix| {
                    // A piece is borrowed from the text, as an element is from its list.
                    const at = f.temp();
                    const piece = f.temp();
                    f.line("int64_t {s} = 0;", .{at});
                    f.line("SqStr {s};", .{piece});
                    if (r.second) |x| f.text[x] = piece;
                    more = g.fmt("{s}&{s}, &{s})", .{ call_prefix, at, piece });
                } else if (smallList(r.iter)) |xs| {
                    // The list has no name, so nobody can keep or change it: its elements lie on the stack.
                    const c = g.cType(g.s.types.kind(r.iter.ty).vec);
                    var all: []const u8 = "";
                    for (xs) |x| {
                        const t = f.temp();
                        f.line("{s} {s};", .{ c, t });
                        f.line("{{", .{});
                        f.pushFrame();
                        f.line("{s} = {s};", .{ t, f.take(f.expr(x)) });
                        f.popFrame(true);
                        f.line("}}", .{});
                        f.own(t, x.ty);
                        all = g.fmt("{s}{s}, ", .{ all, t });
                    }
                    if (r.second) |x| {
                        const data = f.temp();
                        f.line("{s} {s}[] = {{{s}}};", .{ c, data, all });
                        f.text[x] = g.fmt("{s}[{s}]", .{ data, i });
                    }
                    more = g.fmt("{s} < {d}", .{ i, xs.len });
                } else if (g.s.types.kind(r.iter.ty) == .array) {
                    const it = f.subject(r.iter, &.{r.body});
                    if (r.second) |x| f.text[x] = g.fmt("{s}[{s}]", .{ g.cells(r.iter.ty, it.code), i });
                    more = g.fmt("{s} < {d}", .{ i, g.s.types.kind(r.iter.ty).array.len });
                } else {
                    const replace = r.invariants.len == 0 and replacesCurrent(g, r.iter, r.first, r.body);
                    const ev = f.expr(r.iter);
                    var it = if (replace) ev else f.steady(r.iter, ev, &.{r.body});
                    if (!it.cheap) it = f.alias(it);
                    // The length of the iteration is fixed.
                    const len = f.temp();
                    f.line("int64_t {s} = {s}({s});", .{ len, if (g.s.types.kind(r.iter.ty) == .vec) "sq_vec_len" else "sq_map_len", it.code });
                    switch (g.s.types.kind(r.iter.ty)) {
                        .vec => |e| if (r.second) |x| {
                            const data = f.temp();
                            // An external snapshot can make the first store detach.
                            const read = g.fmt("{s} *{s} = sq_vec_data({s});", .{ g.cType(e), data, it.code });
                            if (replace) refresh = read else f.line("{s}", .{read});
                            f.text[x] = g.fmt("{s}[{s}]", .{ data, i });
                        },
                        .map => |m| {
                            if (r.first) |x| f.text[x] = g.fmt("(*({s} *)sq_map_key({s}, {s}))", .{ g.cType(m.key), it.code, i });
                            if (r.second) |x| f.text[x] = g.fmt("(*({s} *)sq_map_value({s}, {s}))", .{ g.cType(m.value), it.code, i });
                        },
                        else => unreachable,
                    }
                    more = g.fmt("{s} < {s}", .{ i, len });
                }
                const seen = f.look(&.{ r.first, r.second }, &.{}, r.invariants, r.body);
                if (r.invariants.len == 0) {
                    f.line("for (int64_t {s} = 0; {s}; {s}++) {{", .{ i, more, i });
                } else {
                    f.line("for (int64_t {s} = 0;; {s}++) {{", .{ i, i });
                    for (r.invariants) |v| f.contract(v, "an `invariant` is broken");
                    f.line("if (!({s})) break;", .{more});
                }
                if (refresh) |read| f.line("{s}", .{read});
                f.loops.append(g.a, f.frames.items.len) catch oom();
                f.pushFrame();
                _ = f.expr(r.body);
                f.popFrame(r.body.ty != .never);
                _ = f.loops.pop();
                f.line("}}", .{});
                f.seen.shrinkRetainingCapacity(seen);
                f.popFrame(true);
                f.line("}}", .{});
            },
            .defer_ => |n| f.frames.items[f.frames.items.len - 1].append(g.a, .{ .defer_ = n }) catch oom(),
        }
    }

    /// The value read once; still borrowed.
    fn alias(f: *Fun, v: Val) Val {
        const t = f.temp();
        f.line("{s} {s} = {s};", .{ f.g.cType(v.ty), t, v.code });
        return .{ .code = t, .ty = v.ty, .cheap = true };
    }

    /// What a pattern looks into: an owned variable, or a pointer to where it is.
    fn subject(f: *Fun, n: *const Node, later: []const *const Node) Val {
        const v = f.steady(n, f.expr(n), later);
        if (v.owned or v.cheap) return v;
        if (root(n) != null and n.kind != .local) return f.pointer(v);
        if (n.kind == .local) return v;
        return f.alias(v);
    }

    /// Nested `if`s for the conditions, with the body inside, where what they bound is still there.
    fn conditions(f: *Fun, conds: []const tir.Cond, i: usize, go: []const u8, then: *const Node, out: ?[]const u8) void {
        if (i == conds.len) {
            f.line("{s} = true;", .{go});
            f.into(then, out);
            return;
        }
        const c = conds[i];
        f.line("{{", .{});
        f.pushFrame();
        if (c.pattern) |p| {
            // Everything after it can see the names, so it may not change under them.
            var later: std.ArrayList(*const Node) = .empty;
            for (conds[i + 1 ..]) |x| later.append(f.g.a, x.node) catch oom();
            later.append(f.g.a, then) catch oom();
            const v = f.subject(c.node, later.items);
            f.line("if ({s}) {{", .{f.matches(p, v.code)});
            f.bind(p, v.code);
        } else f.line("if ({s}) {{", .{f.expr(c.node).code});
        f.pushFrame();
        f.conditions(conds, i + 1, go, then, out);
        f.popFrame(then.ty != .never);
        f.line("}}", .{});
        f.popFrame(true);
        f.line("}}", .{});
    }

    /// Runs `n` and stores its value, owned, in `out`.
    fn into(f: *Fun, n: *const Node, out: ?[]const u8) void {
        const v = f.expr(n);
        if (n.ty == .never) return;
        if (out) |r| f.line("{s} = {s};", .{ r, f.take(v) });
    }

    // ---- patterns

    fn matches(f: *Fun, p: *const tir.Pattern, at: []const u8) []const u8 {
        const g = f.g;
        switch (p.kind) {
            .wildcard, .bind => return "true",
            .int => |v| return g.fmt("{s} == {s}", .{ at, g.intLit(v, p.ty) }),
            .bool_ => |b| return if (b) at else g.fmt("!{s}", .{at}),
            .str => |s| return g.fmt("sq_str_eq({s}, {s})", .{ at, g.strLit(s) }),
            .or_ => |alts| {
                var out: Buf = .empty;
                for (alts, 0..) |a, i| g.put(&out, "{s}({s})", .{ if (i > 0) " || " else "", f.matches(a, at) });
                return g.fmt("({s})", .{out.items});
            },
            .variant => |v| {
                var out: Buf = .empty;
                g.put(&out, "{s}.tag == {d}", .{ at, v.index });
                for (v.args, 0..) |a, i| {
                    const m = f.matches(a, f.payloadAt(p.ty, v.index, i, at));
                    if (!std.mem.eql(u8, m, "true")) g.put(&out, " && {s}", .{m});
                }
                return out.items;
            },
            .list => |l| {
                var out: Buf = .empty;
                if (g.s.types.kind(p.ty) == .array) {
                    // The compiler has counted.
                    g.put(&out, "true", .{});
                } else g.put(&out, "sq_vec_len({s}) {s} {d}", .{ at, if (l.rest) ">=" else "==", l.front.len + l.back.len });
                for ([_][]const *const tir.Pattern{ l.front, l.back }, 0..) |part, k| for (part, 0..) |x, i| {
                    const m = f.matches(x, f.elementAt(p.ty, at, i, if (k == 0) 0 else l.back.len));
                    if (!std.mem.eql(u8, m, "true")) g.put(&out, " && {s}", .{m});
                };
                return out.items;
            },
            .struct_ => |fs| {
                var out: Buf = .empty;
                for (fs) |x| {
                    const m = f.matches(x.pattern, g.fmt("{s}.f{d}", .{ at, x.index }));
                    if (!std.mem.eql(u8, m, "true")) g.put(&out, "{s}{s}", .{ if (out.items.len > 0) " && " else "", m });
                }
                return if (out.items.len == 0) "true" else out.items;
            },
        }
    }

    /// Whether the pattern fits whatever it is held against.
    fn always(p: *const tir.Pattern) bool {
        switch (p.kind) {
            .wildcard, .bind => return true,
            .struct_ => |fs| {
                for (fs) |x| if (!always(x.pattern)) return false;
                return true;
            },
            else => return false,
        }
    }

    /// What a `switch` goes by to find this arm: the numbers of its variants, or its whole numbers. False if the pattern asks for more than that.
    fn cases(f: *Fun, p: *const tir.Pattern, out: *std.ArrayList([]const u8)) bool {
        switch (p.kind) {
            .int => |v| {
                if (p.ty.bits() > 64) return false;
                out.append(f.g.a, f.g.intLit(v, p.ty)) catch oom();
            },
            .variant => |v| {
                for (v.args) |a| if (!always(a)) return false;
                out.append(f.g.a, f.g.fmt("{d}", .{v.index})) catch oom();
            },
            .or_ => |alts| for (alts) |a| if (!f.cases(a, out)) return false,
            else => return false,
        }
        return true;
    }

    /// Goes to the label of the arm that fits, by a `switch`, if there are four or more and all but the last say just which variant or which number. Clang makes
    /// a table of comparisons too, but of 64 at most, and it does not know that there are no other variants. The labels, one for each arm, or none if it is not so.
    fn jumps(f: *Fun, arms: []const tir.Arm, at: []const u8) []const []const u8 {
        const g = f.g;
        if (arms.len < 4) return &.{};
        var all: std.ArrayList([]const []const u8) = .empty;
        for (arms[0 .. arms.len - 1]) |a| {
            var some: std.ArrayList([]const u8) = .empty;
            if (!f.cases(a.pattern, &some)) return &.{};
            all.append(g.a, some.items) catch oom();
        }
        const labels = g.a.alloc([]const u8, arms.len) catch oom();
        for (labels) |*l| l.* = f.temp();
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        const of = g.s.adtOf(arms[0].pattern.ty);
        f.line("switch ({s}{s}) {{", .{ at, if (of != null) ".tag" else "" });
        for (all.items, labels[0..all.items.len]) |some, l| {
            var out: Buf = .empty;
            for (some) |x| if (!(seen.getOrPut(g.a, x) catch oom()).found_existing) g.put(&out, "case {s}: ", .{x});
            if (out.items.len > 0) f.line("{s}goto {s};", .{ out.items, l });
        }
        var rest: Buf = .empty;
        if (of) |e| for (0..g.s.adts.items[e.id].variants.len) |v| {
            const x = g.fmt("{d}", .{v});
            if (!seen.contains(x)) g.put(&rest, "case {s}: ", .{x});
        };
        if (rest.items.len > 0) {
            f.line("{s}goto {s};", .{ rest.items, labels[labels.len - 1] });
            f.line("default: __builtin_unreachable();", .{});
        } else f.line("default: goto {s};", .{labels[labels.len - 1]});
        f.line("}}", .{});
        return labels;
    }

    fn payloadAt(f: *Fun, enum_: Type, variant: usize, i: usize, at: []const u8) []const u8 {
        const p = f.g.payload(enum_, variant)[i];
        _ = f.g.cType(enum_);
        return f.g.unbox(enum_, p, f.g.fmt("{s}.u.v{d}.p{d}", .{ at, variant, i }));
    }

    /// Element `i` of a list, or of its last `back` elements.
    fn elementAt(f: *Fun, list: Type, at: []const u8, i: usize, back: usize) []const u8 {
        const g = f.g;
        if (g.s.types.kind(list) == .array) return g.fmt("{s}[{d}]", .{ g.cells(list, at), if (back == 0) i else g.s.types.kind(list).array.len - back + i });
        const t = g.cType(g.s.types.kind(list).vec);
        if (back == 0) return g.fmt("(({s} *){s}->data)[{d}]", .{ t, at, i });
        return g.fmt("(({s} *){s}->data)[{s}->len - {d}]", .{ t, at, at, back - i });
    }

    fn bind(f: *Fun, p: *const tir.Pattern, at: []const u8) void {
        switch (p.kind) {
            .bind => |id| f.text[id] = at,
            .list => |l| {
                for (l.front, 0..) |x, i| f.bind(x, f.elementAt(p.ty, at, i, 0));
                for (l.back, 0..) |x, i| f.bind(x, f.elementAt(p.ty, at, i, l.back.len));
            },
            .variant => |v| for (v.args, 0..) |a, i| f.bind(a, f.payloadAt(p.ty, v.index, i, at)),
            .struct_ => |fs| for (fs) |x| f.bind(x.pattern, f.g.fmt("{s}.f{d}", .{ at, x.index })),
            else => {},
        }
    }

    fn binds(f: *Fun, p: *const tir.Pattern, out: *std.ArrayList(u32)) void {
        switch (p.kind) {
            .bind => |id| out.append(f.g.a, id) catch oom(),
            .list => |l| for ([_][]const *const tir.Pattern{ l.front, l.back }) |part| for (part) |x| f.binds(x, out),
            .variant => |v| for (v.args) |a| f.binds(a, out),
            .struct_ => |fs| for (fs) |x| f.binds(x.pattern, out),
            else => {},
        }
    }

    // ---- expressions

    fn plain(ty: Type, code: []const u8) Val {
        return .{ .code = code, .ty = ty };
    }

    fn expr(f: *Fun, n: *const Node) Val {
        const v = f.exprOf(n);
        if (n.ty != .unit or n.kind != .index and n.kind != .field) return v;
        // Nobody takes a value that is nothing, but looking for it may stop the program.
        f.line("(void){s};", .{v.code});
        return .{ .code = "0", .ty = .unit, .cheap = true };
    }

    fn exprOf(f: *Fun, n: *const Node) Val {
        const g = f.g;
        const at = f.at;
        f.at = n.span;
        defer f.at = at;
        const s = g.s;
        switch (n.kind) {
            .bad => return plain(n.ty, "0"),
            .unit => return .{ .code = "0", .ty = .unit, .cheap = true },
            .int => |v| return .{ .code = g.intLit(v, n.ty), .ty = n.ty, .cheap = true },
            .float => |v| return .{ .code = if (std.math.isFinite(v)) g.fmt("({x})", .{v}) else "NAN", .ty = .f64, .cheap = true },
            .bool_ => |v| return .{ .code = if (v) "true" else "false", .ty = .bool_, .cheap = true },
            .str => |v| return .{ .code = g.strLit(v), .ty = .str },
            .local => |id| return .{ .code = f.text[id], .ty = n.ty, .cheap = true },
            // C compilers see through a number, and not through a variable that is filled in at the start.
            .const_ => |id| return .{ .code = if (constants.known(s, id)) |x| g.intLit(@bitCast(x.value), x.ty) else g.constant(id), .ty = n.ty, .cheap = true },
            .field => |x| {
                const o = f.expr(x.obj);
                return plain(n.ty, g.fmt("{s}.f{d}", .{ o.code, x.index }));
            },
            .cell => |x| return plain(n.ty, g.fmt("(*({s} *)((SqMutex *){s}.f0)->value)", .{ g.cType(n.ty), f.expr(x).code })),
            // The checker makes it only where something is changed, and that goes by `prepare`. Read, it is what lies there.
            .entry => return plain(n.ty, g.fmt("(*{s})", .{f.address(f.prepare(n, &.{}), n.ty)})),
            .index => |x| {
                if (f.seenAs(x.obj)) |l| if (l.row) |r| {
                    const outer = f.site(x.obj.span);
                    if (!Quiet.check_(x.index) or Stops.check_(x.index)) f.line("(void)sq_row_len({s}, {s}, {s}, {s});", .{ l.len, r.at, r.len, outer });
                    const i = f.expr(x.index);
                    const c = g.cType(n.ty);
                    return plain(n.ty, g.fmt("(*({s} *)sq_row_at({s}, {s}, {s}, sizeof({s}), {s}, {s}, {s}, {s}))", .{ c, l.data, l.len, i.code, c, f.site(n.span), r.at, r.len, outer }));
                };
                const o = f.steady(x.obj, f.expr(x.obj), &.{x.index});
                const i = f.expr(x.index);
                switch (s.types.kind(x.obj.ty)) {
                    .array => return plain(n.ty, g.fmt("{s}[{s}]", .{ g.cells(x.obj.ty, o.code), f.checked(x.obj.ty, x.index, i.code, n.span) })),
                    .vec => |e| {
                        const c = g.cType(e);
                        if (f.seenAs(x.obj)) |l| return plain(n.ty, g.fmt("(*({s} *)sq_seen_at({s}, {s}, {s}, sizeof({s}), {s}))", .{ c, l.data, l.len, i.code, c, f.site(n.span) }));
                        return plain(n.ty, g.fmt("(*({s} *)sq_vec_at({s}, {s}, sizeof({s}), {s}))", .{ c, o.code, i.code, c, f.site(n.span) }));
                    },
                    .map => |m| {
                        const k = if (i.cheap and x.index.kind == .local) i else if (i.owned) i else f.alias(i);
                        return plain(n.ty, g.fmt("(*({s} *)sq_map_at({s}, &{s}, {s}, {s}))", .{ g.cType(m.value), o.code, k.code, g.desc(m.key), f.site(n.span) }));
                    },
                    else => unreachable,
                }
            },
            .call => |c| return f.call(n, c.inst, c.args),
            .call_value => |c| {
                // The function itself is the first argument.
                var later: std.ArrayList(*const Node) = .empty;
                for (c.args) |a| later.append(g.a, a.node) catch oom();
                var callee = f.steady(c.callee, f.expr(c.callee), later.items);
                if (!callee.owned) {
                    const r = root(c.callee);
                    const hit = for (c.args) |a| {
                        if (a.is_mut and r != null and root(a.node) == r) break true;
                    } else false;
                    callee = if (hit) f.keep(callee) else f.alias(callee);
                }
                const args = f.arguments(c.args);
                var ps: Buf = .empty;
                var as: Buf = .empty;
                for (c.args, args) |a, code| {
                    g.put(&ps, ", {s}", .{g.paramType(a.node.ty, a.is_mut)});
                    g.put(&as, ", {s}", .{code});
                }
                return f.result(n, g.fmt("(({s} (*)(SqEnv *{s})){s}.fn)({s}.env{s})", .{ g.retType(n.ty), ps.items, callee.code, callee.code, as.items }));
            },
            .fn_ref => |id| return plain(n.ty, g.fmt("((SqFn){{(void (*)(void)){s}, 0}})", .{g.thunk(id)})),
            .lambda => |b| return f.lambda(n, b),
            .struct_new => |fs| {
                const c = g.cType(n.ty);
                const vals = g.a.alloc(Val, fs.len) catch oom();
                for (fs, vals, 0..) |x, *v, i| {
                    const later = g.a.alloc(*const Node, fs.len - i - 1) catch oom();
                    for (fs[i + 1 ..], later) |y, *o| o.* = y.node;
                    v.* = f.steady(x.node, f.expr(x.node), later);
                }
                var out: Buf = .empty;
                for (fs, vals) |x, v| g.put(&out, "{s}.f{d} = {s}", .{ if (out.items.len > 0) ", " else "", x.index, f.take(v) });
                if (fs.len == 0) g.put(&out, "0", .{});
                return f.owned(n.ty, g.fmt("({s}){{ {s} }}", .{ c, out.items }));
            },
            .enum_new => |e| {
                const c = g.cType(n.ty);
                if (e.args.len == 0) return .{ .code = g.fmt("(({s}){{ .tag = {d} }})", .{ c, e.variant }), .ty = n.ty };
                const vals = g.a.alloc(Val, e.args.len) catch oom();
                for (e.args, vals, 0..) |x, *v, i| v.* = f.steady(x, f.expr(x), e.args[i + 1 ..]);
                var out: Buf = .empty;
                const ps = g.payload(n.ty, e.variant);
                for (vals, ps, 0..) |v, p, i| {
                    var code = f.take(v);
                    if (g.boxed(n.ty, p)) {
                        const b = f.temp();
                        f.line("struct B{d} *{s} = to_B{d}({s});", .{ @intFromEnum(p), b, @intFromEnum(p), code });
                        code = b;
                    }
                    g.put(&out, ", .u.v{d}.p{d} = {s}", .{ e.variant, i, code });
                }
                return f.owned(n.ty, g.fmt("({s}){{ .tag = {d}{s} }}", .{ c, e.variant, out.items }));
            },
            .vec_new => |xs| if (s.types.kind(n.ty) == .array) {
                const t = f.array(n.ty, xs.len == 0);
                for (xs, 0..) |x, i| {
                    f.line("{{", .{});
                    f.pushFrame();
                    f.line("{s}.a[{d}] = {s};", .{ t, i, f.take(f.expr(x)) });
                    f.popFrame(true);
                    f.line("}}", .{});
                }
                return .{ .code = t, .ty = n.ty, .owned = g.managed(n.ty), .cheap = true };
            } else {
                if (xs.len == 0) return .{ .code = "((SqVec *)0)", .ty = n.ty, .cheap = true };
                const e = s.types.kind(n.ty).vec;
                const v = f.owned(n.ty, g.fmt("sq_vec_with({d}, {s})", .{ xs.len, g.desc(e) }));
                for (xs, 0..) |x, i| {
                    f.line("{{", .{});
                    f.pushFrame();
                    const code = f.take(f.expr(x));
                    f.line("(({s} *){s}->data)[{d}] = {s};", .{ g.cType(e), v.code, i, code });
                    f.line("{s}->len = {d};", .{ v.code, i + 1 });
                    f.popFrame(true);
                    f.line("}}", .{});
                }
                return v;
            },
            .repeat => |x| {
                const len = s.types.kind(n.ty).array.len;
                var v = f.expr(x);
                const zero = switch (x.kind) {
                    .int => |k| k == 0,
                    .bool_ => |k| !k,
                    .float => |k| k == 0 and !std.math.signbit(k),
                    else => false,
                };
                if (!v.cheap) v = f.alias(v);
                const t = f.array(n.ty, zero or len == 0);
                if (!zero and len > 0) {
                    const i = f.temp();
                    f.line("for (int64_t {s} = 0; {s} < {d}; {s}++) {{ {s}.a[{s}] = {s}; {s} }}", .{ i, i, len, i, t, i, v.code, g.retainText(x.ty, v.code) });
                }
                return .{ .code = t, .ty = n.ty, .owned = g.managed(n.ty), .cheap = true };
            },
            .neg => |x| {
                const v = f.expr(x);
                if (n.ty == .f64) return plain(.f64, g.fmt("(-{s})", .{v.code}));
                return plain(n.ty, g.fmt("sq_neg_{s}({s}, {s})", .{ @tagName(n.ty), v.code, f.site(n.span) }));
            },
            .not => |x| return plain(.bool_, g.fmt("(!{s})", .{f.expr(x).code})),
            .bit_not => |x| return plain(n.ty, g.fmt("(({s})~{s})", .{ g.cType(n.ty), f.expr(x).code })),
            .binary => |b| return f.binary(n, b.op, b.lhs, b.rhs),
            .and_, .or_ => |b| {
                const is_and = n.kind == .and_;
                const l = f.expr(b.lhs);
                const before = f.w.items.len;
                f.pushFrame();
                const r = f.expr(b.rhs);
                if (f.w.items.len == before) {
                    f.popFrame(false);
                    return plain(.bool_, g.fmt("({s} {s} {s})", .{ l.code, if (is_and) "&&" else "||", r.code }));
                }
                // The right side needs statements of its own. They may only run when the left side says so.
                const t = f.temp();
                f.w.insertSlice(g.a, before, g.fmt("bool {s} = {s};\nif ({s}{s}) {{\n", .{ t, l.code, if (is_and) "" else "!", t })) catch oom();
                if (b.rhs.ty != .never) f.line("{s} = {s};", .{ t, r.code });
                f.popFrame(b.rhs.ty != .never);
                f.line("}}", .{});
                return .{ .code = t, .ty = .bool_, .cheap = true };
            },
            .coalesce => |c| {
                const t = f.temp();
                f.line("{s} {s};", .{ g.cType(n.ty), t });
                f.line("{{", .{});
                f.pushFrame();
                const v = f.subject(c.value, &.{});
                // `a ?? b` where `b` may be empty too gives the whole of `a`.
                const whole = c.value.ty == n.ty;
                f.line("if ({s}.tag == 0) {{", .{v.code});
                f.pushFrame();
                const inner = if (whole) v.code else f.payloadAt(c.value.ty, 0, 0, v.code);
                f.line("{s} = {s};", .{ t, inner });
                f.line("{s}", .{g.retainText(n.ty, t)});
                f.popFrame(true);
                f.line("}} else {{", .{});
                f.pushFrame();
                f.into(c.other, t);
                f.popFrame(c.other.ty != .never);
                f.line("}}", .{});
                f.popFrame(true);
                f.line("}}", .{});
                f.own(t, n.ty);
                return .{ .code = t, .ty = n.ty, .owned = g.managed(n.ty), .cheap = true };
            },
            .convert => |c| {
                const v = f.expr(c.node);
                const from = c.node.ty;
                if (n.ty == from) return v;
                if (n.ty == .f64) return plain(.f64, g.fmt("((double){s})", .{v.code}));
                if (c.wrap and from != .f64) return plain(n.ty, g.fmt("(({s}){s})", .{ g.cType(n.ty), v.code }));
                const suffix: []const u8 = if (from == .f64) "f" else if (from.isSigned()) "s" else "u";
                // No check where every value fits.
                if (from != .f64 and (n.ty.bits() > from.bits() and (n.ty.isSigned() or !from.isSigned()))) return plain(n.ty, g.fmt("(({s}){s})", .{ g.cType(n.ty), v.code }));
                return plain(n.ty, g.fmt("sq_to_{s}_{s}({s}, {s})", .{ @tagName(n.ty), suffix, v.code, f.site(n.span) }));
            },
            .interp => |parts| {
                const vals = f.partValues(parts, null);
                const t = f.temp();
                var room: usize = 0;
                var more: Buf = .empty;
                for (parts, vals) |p, v| switch (p) {
                    .text => |x| room += x.len,
                    .node => |x| if (x.ty == .str) g.put(&more, " + ({s}).len", .{v.code}) else {
                        room += 12;
                    },
                };
                f.line("SqStr {s} = sq_str_room({d}{s});", .{ t, room, more.items });
                f.append(g.fmt("&{s}", .{t}), parts, vals);
                f.own(t, .str);
                return .{ .code = t, .ty = .str, .owned = true, .cheap = true };
            },
            .try_ => |t| return f.try_(n, t.value, t.convert),
            .block => |b| {
                if (b.value == null) {
                    f.pushFrame();
                    f.statements(n);
                    f.popFrame(n.ty != .never);
                    return .{ .code = "0", .ty = .unit, .cheap = true };
                }
                const t = f.temp();
                f.line("{s} {s};", .{ g.cType(n.ty), t });
                f.line("{{", .{});
                f.pushFrame();
                f.statements(n);
                const v = f.expr(b.value.?);
                f.line("{s} = {s};", .{ t, f.takeLeaving(b.value.?, v, f.frames.items.len - 1) });
                f.popFrame(true);
                f.line("}}", .{});
                f.own(t, n.ty);
                return .{ .code = t, .ty = n.ty, .owned = g.managed(n.ty), .cheap = true };
            },
            .if_ => |x| {
                const has = n.ty != .unit and n.ty != .never;
                const t: ?[]const u8 = if (has) f.temp() else null;
                if (t) |r| f.line("{s} {s};", .{ g.cType(n.ty), r });
                if (x.conds.len == 1 and x.conds[0].pattern == null and Quiet.check_(x.conds[0].node)) {
                    f.line("if ({s}) {{", .{f.expr(x.conds[0].node).code});
                    f.pushFrame();
                    f.into(x.then, t);
                    f.popFrame(x.then.ty != .never);
                    if (x.else_) |e| {
                        f.line("}} else {{", .{});
                        f.pushFrame();
                        f.into(e, t);
                        f.popFrame(e.ty != .never);
                    }
                    f.line("}}", .{});
                } else {
                    const go = f.temp();
                    f.line("bool {s} = false;", .{go});
                    f.conditions(x.conds, 0, go, x.then, t);
                    if (x.else_) |e| {
                        f.line("if (!{s}) {{", .{go});
                        f.pushFrame();
                        f.into(e, t);
                        f.popFrame(e.ty != .never);
                        f.line("}}", .{});
                    } else f.line("(void){s};", .{go});
                }
                if (n.ty == .never) f.line("__builtin_unreachable();", .{});
                if (!has) return .{ .code = "0", .ty = .unit, .cheap = true };
                f.own(t.?, n.ty);
                return .{ .code = t.?, .ty = n.ty, .owned = g.managed(n.ty), .cheap = true };
            },
            .match_ => |m| {
                const has = n.ty != .unit and n.ty != .never;
                const t: ?[]const u8 = if (has) f.temp() else null;
                if (t) |r| f.line("{s} {s};", .{ g.cType(n.ty), r });
                f.line("{{", .{});
                f.pushFrame();
                var later: std.ArrayList(*const Node) = .empty;
                for (m.arms) |a| {
                    if (a.guard) |x| later.append(g.a, x) catch oom();
                    later.append(g.a, a.body) catch oom();
                }
                const v = f.subject(m.subject, later.items);
                const end = f.temp();
                const unguarded = for (m.arms) |a| {
                    if (a.guard != null) break false;
                } else true;
                const labels: []const []const u8 = if (unguarded) f.jumps(m.arms, v.code) else &.{};
                const chain = unguarded and labels.len == 0;
                for (m.arms, 0..) |a, i| {
                    const last = i + 1 == m.arms.len;
                    if (labels.len > 0) f.line("{{ {s}:;", .{labels[i]}) else f.line("{s}if ({s}) {{", .{ if (chain and i > 0) "else " else "", if (last and chain) "true" else f.matches(a.pattern, v.code) });
                    f.bind(a.pattern, v.code);
                    f.pushFrame();
                    if (a.guard) |x| {
                        f.line("if ({s}) {{", .{f.expr(x).code});
                        f.pushFrame();
                        f.into(a.body, t);
                        f.popFrame(a.body.ty != .never);
                        if (a.body.ty != .never) {
                            f.unwind(f.frames.items.len - 1);
                            f.line("goto {s};", .{end});
                        }
                        f.line("}}", .{});
                        f.popFrame(true);
                    } else {
                        f.into(a.body, t);
                        f.popFrame(a.body.ty != .never);
                        if (!chain and a.body.ty != .never) f.line("goto {s};", .{end});
                    }
                    f.line("}}", .{});
                }
                if (!chain) {
                    f.line("__builtin_unreachable();", .{});
                    f.line("{s}:;", .{end});
                }
                f.popFrame(n.ty != .never);
                f.line("}}", .{});
                if (n.ty == .never) f.line("__builtin_unreachable();", .{});
                if (!has) return .{ .code = "0", .ty = .unit, .cheap = true };
                f.own(t.?, n.ty);
                return .{ .code = t.?, .ty = n.ty, .owned = g.managed(n.ty), .cheap = true };
            },
            .return_ => |r| {
                if (r) |x| {
                    const v = f.expr(x);
                    if (x.ty == .never) return plain(.never, "0");
                    f.ret_(if (f.ret == .unit or f.ret == .never) null else f.takeLeaving(x, v, 0));
                } else if (f.g.s.adtOf(f.ret) != null) {
                    f.ret_(g.fmt("(({s}){{ .tag = 0 }})", .{g.cType(f.ret)})); // A test.
                } else f.ret_(null);
                return plain(.never, "0");
            },
            .break_ => {
                f.unwind(f.loops.items[f.loops.items.len - 1]);
                f.line("break;", .{});
                return plain(.never, "0");
            },
            .continue_ => {
                f.unwind(f.loops.items[f.loops.items.len - 1]);
                f.line("continue;", .{});
                return plain(.never, "0");
            },
        }
    }

    /// A new variable for an array. While it is filled, what is not there yet is empty.
    fn array(f: *Fun, ty: Type, zero: bool) []const u8 {
        const t = f.temp();
        f.line("{s} {s};", .{ f.g.cType(ty), t });
        if (zero or f.g.managed(ty)) f.line("memset(&{s}, 0, sizeof {s});", .{ t, t });
        f.own(t, ty);
        return t;
    }

    fn partValues(f: *Fun, parts: []const tir.Part, last: ?*const Node) []const Val {
        const g = f.g;
        const vals = g.a.alloc(Val, parts.len) catch oom();
        for (parts, vals, 0..) |p, *v, i| if (p == .node) {
            var later: std.ArrayList(*const Node) = .empty;
            for (parts[i + 1 ..]) |q| if (q == .node) later.append(g.a, q.node) catch oom();
            if (last) |x| later.append(g.a, x) catch oom();
            v.* = f.steady(p.node, f.expr(p.node), later.items);
        };
        return vals;
    }

    /// Adds the parts of a string to the one that `to` points at.
    fn append(f: *Fun, to: []const u8, parts: []const tir.Part, vals: []const Val) void {
        for (parts, vals) |p, v| switch (p) {
            .text => |x| f.line("sq_str_append({s}, {s});", .{ to, f.g.strLit(x) }),
            .node => |x| f.showInto(to, x.ty, v),
        };
    }

    fn showInto(f: *Fun, t: []const u8, ty: Type, v: Val) void {
        const g = f.g;
        if (ty == .str) return f.line("sq_str_append({s}, {s});", .{ t, v.code });
        if (ty.isInt()) return f.line("sq_show_{s}64({s}, {s});", .{ if (ty.isSigned()) "i" else "u", t, v.code });
        if (ty == .f64) return f.line("sq_show_f64({s}, {s});", .{ t, v.code });
        const a = if (g.wide(ty) or v.owned or v.cheap and ty != .unit and ty != .bool_ and v.code[0] != '(') v else f.alias(v);
        f.line("sq_show({s}, &{s}, {s}, false);", .{ t, a.code, g.desc(ty) });
    }

    fn opText(op: tir.BinOp) []const u8 {
        return switch (op) {
            .add => "+",
            .sub => "-",
            .mul => "*",
            .div => "/",
            .rem => "%",
            .bit_and => "&",
            .bit_or => "|",
            .bit_xor => "^",
            .shl => "<<",
            .shr => ">>",
            .eq => "==",
            .ne => "!=",
            .lt => "<",
            .le => "<=",
            .gt => ">",
            .ge => ">=",
        };
    }

    /// `a + b + c`, in one step instead of one for each `+`.
    fn sum(f: *Fun, n: *const Node) Val {
        const g = f.g;
        var parts: std.ArrayList(*const Node) = .empty;
        var x = n;
        while (x.kind == .binary) : (x = x.kind.binary.lhs) parts.append(g.a, x.kind.binary.rhs) catch oom();
        parts.append(g.a, x) catch oom();
        std.mem.reverse(*const Node, parts.items);
        var code: Buf = .empty;
        for (parts.items, 0..) |part, i| {
            const v = f.steady(part, f.expr(part), parts.items[i + 1 ..]);
            code.appendSlice(g.a, g.fmt("{s}{s}", .{ if (i == 0) "" else ", ", v.code })) catch oom();
        }
        return f.owned(.str, g.fmt("sq_str_concat_all({d}, (SqStr[]){{{s}}})", .{ parts.items.len, code.items }));
    }

    fn binary(f: *Fun, n: *const Node, op: tir.BinOp, l: *const Node, r: *const Node) Val {
        const g = f.g;
        if (op == .add and n.ty == .str and l.kind == .binary) return f.sum(n);
        const a = f.steady(l, f.expr(l), &.{r});
        const b = f.expr(r);
        const ty = l.ty;
        switch (op) {
            .eq, .ne => {
                const inside = g.s.adtOf(ty) != null or g.s.types.kind(ty) == .array;
                const x = if (inside) (if (a.owned or a.cheap) a else f.pointed(l, a)) else a;
                const y = if (inside) (if (b.owned or b.cheap) b else f.pointed(r, b)) else b;
                return plain(.bool_, g.fmt("({s}{s})", .{ if (op == .ne) "!" else "", g.eqText(ty, x.code, y.code) }));
            },
            .lt, .le, .gt, .ge => {
                if (ty == .str) return plain(.bool_, g.fmt("(sq_str_cmp({s}, {s}) {s} 0)", .{ a.code, b.code, opText(op) }));
                return plain(.bool_, g.fmt("({s} {s} {s})", .{ a.code, opText(op), b.code }));
            },
            .bit_and, .bit_or, .bit_xor => return plain(n.ty, g.fmt("(({s})({s} {s} {s}))", .{ g.cType(n.ty), a.code, opText(op), b.code })),
            .add => if (ty == .str) return f.owned(.str, g.fmt("sq_str_concat({s}, {s})", .{ a.code, b.code })),
            else => {},
        }
        if (ty == .f64) return plain(.f64, g.fmt("({s} {s} {s})", .{ a.code, opText(op), b.code }));
        if (op == .shl or op == .shr) return plain(n.ty, g.fmt("sq_{s}_{s}({s}, (uint64_t){s}, {s})", .{ @tagName(op), @tagName(ty), a.code, b.code, f.site(n.span) }));
        return plain(n.ty, g.fmt("sq_{s}_{s}({s}, {s}, {s})", .{ @tagName(op), @tagName(ty), a.code, b.code, f.site(n.span) }));
    }

    /// Something whose address can be taken.
    fn pointed(f: *Fun, n: *const Node, v: Val) Val {
        return if (root(n) != null) v else f.alias(v);
    }

    fn try_(f: *Fun, n: *const Node, x: *const Node, convert: tir.Convert) Val {
        const g = f.g;
        const s = g.s;
        const v = f.subject(x, &.{});
        const ret = g.cType(f.ret);
        f.line("if (SQ_UNLIKELY({s}.tag != 0)) {{", .{v.code});
        f.pushFrame();
        if (f.is_test) f.line("sq_failed_at = {s};", .{f.site(n.span)});
        switch (convert) {
            .option => f.ret_(g.fmt("(({s}){{ .tag = {d} }})", .{ ret, s.adts.items[s.option].variant("none").? })),
            else => {
                const from = s.adtOf(x.ty).?.args[1];
                const e = f.payloadAt(x.ty, 1, 0, v.code);
                const to = s.adtOf(f.ret).?.args[1];
                var code: []const u8 = undefined;
                switch (convert) {
                    .none => {
                        code = f.temp();
                        f.line("{s} {s} = {s};", .{ g.cType(from), code, e });
                        f.line("{s}", .{g.retainText(from, code)});
                    },
                    .wrap => |i| {
                        const t = f.temp();
                        f.line("{s} {s} = {s};", .{ g.cType(from), t, e });
                        f.line("{s}", .{g.retainText(from, t)});
                        const c = g.cType(to);
                        var inner = t;
                        if (g.boxed(to, from)) {
                            inner = f.temp();
                            f.line("struct B{d} *{s} = to_B{d}({s});", .{ @intFromEnum(from), inner, @intFromEnum(from), t });
                        }
                        code = f.temp();
                        f.line("{s} {s} = ({s}){{ .tag = {d}, .u.v{d}.p0 = {s} }};", .{ c, code, c, i, i, inner });
                    },
                    .show => {
                        const t = f.temp();
                        f.line("SqStr {s} = {{0}};", .{t});
                        f.line("sq_show(&{s}, &{s}, {s}, false);", .{ t, e, g.desc(from) });
                        code = f.temp();
                        f.line("{s} {s} = ({s}){{ .f0 = {s} }};", .{ g.cType(to), code, g.cType(to), t });
                    },
                    .option => unreachable,
                }
                if (g.boxed(f.ret, to)) code = g.fmt("to_B{d}({s})", .{ @intFromEnum(to), code });
                f.ret_(g.fmt("({s}){{ .tag = 1, .u.v1.p0 = {s} }}", .{ ret, code }));
            },
        }
        f.popFrame(false);
        f.line("}}", .{});
        const inner = f.payloadAt(x.ty, 0, 0, v.code);
        if (n.ty == .unit) return .{ .code = "0", .ty = .unit, .cheap = true };
        // Others may hold the block it lies in.
        if (v.owned and g.boxed(x.ty, n.ty)) return f.keep(plain(n.ty, inner));
        if (v.owned) {
            // The value moves out of the result, which is then empty.
            f.disown(v.code);
            return f.owned(n.ty, inner);
        }
        return plain(n.ty, inner);
    }

    fn result(f: *Fun, n: *const Node, code: []const u8) Val {
        if (n.ty == .unit) {
            f.line("{s};", .{code});
            return .{ .code = "0", .ty = .unit, .cheap = true };
        }
        if (n.ty == .never) {
            f.line("{s};", .{code});
            f.line("__builtin_unreachable();", .{});
            return plain(.never, "0");
        }
        return f.owned(n.ty, code);
    }

    /// Works out the arguments left to right, then the addresses of the `mut` ones.
    fn arguments(f: *Fun, args: []const tir.Arg) []const []const u8 {
        const g = f.g;
        const places = g.a.alloc(?*const Place, args.len) catch oom();
        const out = g.a.alloc([]const u8, args.len) catch oom();
        for (args, places, out, 0..) |a, *p, *o, i| {
            p.* = null;
            const later = g.after(args, i);
            if (a.is_mut) {
                p.* = f.prepare(a.node, later);
                continue;
            }
            var v = f.steady(a.node, f.expr(a.node), later);
            // Read from a variable that the call itself changes.
            if (!v.owned and a.node.kind != .str) if (g.holder(a.node)) |r| for (args) |x| {
                if (x.is_mut and root(x.node) == r) {
                    v = f.keep(v);
                    break;
                }
            };
            o.* = if (g.byPointer(a.node.ty)) g.fmt("&{s}", .{(if (v.owned or v.cheap) v else f.pointed(a.node, v)).code}) else v.code;
        }
        for (args, places, out) |a, p, *o| if (p) |x| {
            o.* = f.address(x, a.node.ty);
        };
        return out;
    }

    fn call(f: *Fun, n: *const Node, id: u32, args: []const tir.Arg) Val {
        const g = f.g;
        const in = g.s.insts.items[id];
        const info = g.s.fns.items[in.fn_];
        if (g.isLen(id)) if (f.seenAs(args[0].node)) |l| {
            if (l.row) |r| return f.owned(n.ty, g.fmt("sq_row_len({s}, {s}, {s}, {s})", .{ l.len, r.at, r.len, f.site(args[0].node.span) }));
            return .{ .code = l.len, .ty = n.ty, .cheap = true };
        };
        if (f.entry) |e| if (g.isGet(id) and samePath(e.map, args[0].node) and sameKey(e.key, args[1].node)) {
            const t = f.temp();
            const map = f.expr(args[0].node);
            f.line("{s} {s} = {{ .tag = 1 }};", .{ g.cType(n.ty), t });
            f.line("if ({s} >= 0) {{", .{e.number});
            f.line("    {s}.tag = 0; {s}.u.v0.p0 = *({s} *)sq_map_value({s}, {s});", .{ t, t, g.cType(in.args[1]), map.code, e.number });
            f.line("    {s}", .{g.retainText(n.ty, t)});
            f.line("}}", .{});
            f.own(t, n.ty);
            return .{ .code = t, .ty = n.ty, .owned = g.managed(n.ty), .cheap = true };
        };
        if (info.module == 0 and std.mem.eql(u8, info.full_name, "print") and args[0].node.kind == .interp) direct: {
            const parts = args[0].node.kind.interp;
            for (parts) |p| if (p == .node) {
                const ty = p.node.ty;
                if (!ty.isInt() and ty != .str and ty != .bool_ and ty != .f64) break :direct;
            };
            // Force even deferred checked expressions before taking stdout's lock.
            const vals = f.partValues(parts, null);
            var lines: Buf = .empty;
            const b = f.temp();
            for (parts, vals) |p, v| switch (p) {
                .text => |x| g.put(&lines, "sqx_line_str(&{s}, {s}); ", .{ b, g.strLit(x) }),
                .node => |x| {
                    const kind = if (x.ty == .str) "str" else if (x.ty == .bool_) "bool" else if (x.ty == .f64) "f64" else if (x.ty.isSigned()) "i64" else "u64";
                    g.put(&lines, "sqx_line_{s}(&{s}, {s}); ", .{ kind, b, f.alias(v).code });
                },
            };
            f.line("SqLine {s}; {s}.len = 0; {s}.locked = false;", .{ b, b, b });
            f.line("{s}sqx_line_end(&{s});", .{ lines.items, b });
            return .{ .code = "0", .ty = .unit, .cheap = true };
        }
        if (info.is_extern) return f.externCall(n, in, info, args);
        if (info.module == 0 and std.mem.eql(u8, info.full_name, "Vec.fold") and args[2].node.kind == .lambda and g.managed(n.ty)) fold: {
            const b = args[2].node.kind.lambda;
            const total = takesFirst(b) orelse break :fold;
            // The total is the closure's own, so a map or a list grows in place.
            var xs = f.steady(args[0].node, f.expr(args[0].node), &.{ args[1].node, args[2].node });
            if (!xs.cheap) xs = f.alias(xs);
            const all = f.temp();
            const c = g.cType(n.ty);
            f.line("{s} {s};", .{ c, all });
            f.line("{{", .{});
            f.pushFrame();
            f.line("{s} = {s};", .{ all, f.take(f.expr(args[1].node)) });
            f.popFrame(true);
            f.line("}}", .{});
            const owner = g.a.create(tir.Body) catch oom();
            owner.* = b.*;
            owner.given = total;
            const step = f.alias(f.lambda(args[2].node, owner));
            const e = g.cType(in.args[0]);
            const len = f.temp();
            const data = f.temp();
            const i = f.temp();
            f.line("int64_t {s} = sq_vec_len({s});", .{ len, xs.code });
            f.line("{s} *{s} = sq_vec_data({s});", .{ e, data, xs.code });
            // Large ones go by address, and the closure takes the total out of its place.
            const pt = g.paramType(n.ty, false);
            const pe = g.paramType(in.args[0], false);
            const at = if (g.byPointer(n.ty)) "&" else "";
            const of = if (g.byPointer(in.args[0])) "&" else "";
            f.line("for (int64_t {s} = 0; {s} < {s}; {s}++) {s} = (({s} (*)(SqEnv *, {s}, {s})){s}.fn)({s}.env, {s}{s}, {s}{s}[{s}]);", .{ i, i, len, i, all, c, pt, pe, step.code, step.code, at, all, of, data, i });
            f.own(all, n.ty);
            return .{ .code = all, .ty = n.ty, .owned = true, .cheap = true };
        }
        const list = f.arguments(args);
        const name = g.function(id);
        // `unwrap` and `assert` report the line that called them.
        // Without threads, so do channels that would wait for ever.
        const alone = g.s.target != .native and std.mem.eql(u8, g.s.modules[info.module].name, "std/task") and
            !std.mem.startsWith(u8, g.s.diags.files.items[n.span.file].path, "std/");
        if (alone or info.effects & types.effect("panic").? != 0 and info.module == 0) f.line("sq_site = {s};", .{f.site(n.span)});
        return f.result(n, g.fmt("{s}({s})", .{ name, std.mem.join(g.a, ", ", list) catch oom() }));
    }

    fn externCall(f: *Fun, n: *const Node, in: sema.Inst, info: sema.Fn, args: []const tir.Arg) Val {
        const g = f.g;
        const lib = info.f.extern_lib.?.text;
        var out: Buf = .empty;
        if (!std.mem.eql(u8, lib, "squid") and !std.mem.startsWith(u8, lib, "squid:")) {
            // Plain C: text and lists go as a pointer and a length.
            g.foreign = true;
            if (info.effects & types.effect("proc").? != 0) g.spawns = true;
            if (!std.mem.eql(u8, lib, "c") and lib.len > 0) g.libs.put(g.a, lib, {}) catch oom();
            const list = f.arguments(args);
            var ps: Buf = .empty;
            for (args, list, 0..) |a, code, i| {
                if (i > 0) {
                    g.put(&ps, ", ", .{});
                    g.put(&out, ", ", .{});
                }
                if (a.node.ty == .str) {
                    const v = f.alias(plain(.str, code));
                    g.put(&ps, "const char *, int64_t", .{});
                    g.put(&out, "{s}.ptr, {s}.len", .{ v.code, v.code });
                } else if (g.s.types.kind(a.node.ty) == .vec) {
                    const v = f.alias(plain(a.node.ty, code));
                    g.put(&ps, "const {s} *, int64_t", .{g.cType(g.s.types.kind(a.node.ty).vec)});
                    g.put(&out, "sq_vec_data({s}), sq_vec_len({s})", .{ v.code, v.code });
                } else {
                    g.put(&ps, "{s}", .{g.cType(a.node.ty)});
                    g.put(&out, "{s}{s}", .{ if (g.byPointer(a.node.ty)) "*" else "", code });
                }
            }
            const name = g.foreignName(if (info.f.symbol) |x| x.text else info.name, g.retType(n.ty), if (ps.items.len == 0) "void" else ps.items);
            return f.result(n, g.fmt("{s}({s})", .{ name, out.items }));
        }
        if (std.mem.indexOf(u8, lib, ":spawn") != null) g.spawns = true;
        if (std.mem.eql(u8, lib, "squid:files")) g.narrows |= 256;
        if (std.mem.eql(u8, lib, "squid:network")) g.narrows |= 512;
        if (std.mem.eql(u8, lib, "squid:tls")) g.libs.put(g.a, "curl", {}) catch oom();
        if (std.mem.eql(u8, lib, "squid:ssl")) g.libs.put(g.a, "ssl", {}) catch oom();
        // Which of two sorts to take is known here, and the C compiler leaves out the other.
        if (info.module == 0 and std.mem.eql(u8, info.full_name, "_plain")) return f.result(n, if (g.managed(in.args[0])) "false" else g.fmt("(sizeof({s}) <= 64)", .{g.cType(in.args[0])}));
        // The runtime: a value of type `T` goes as a pointer, and types follow the arguments.
        const moves = std.mem.indexOf(u8, lib, ":move") != null;
        const site_ = std.mem.indexOf(u8, lib, ":site") != null;
        if (f.partOf(info, args)) |part| {
            // `xs.extend(ys[a..b])` copies straight from `ys`, which may be `xs`.
            const slice = part.kind.call;
            const of = g.s.fns.items[g.s.insts.items[slice.inst].fn_];
            const all = std.mem.concat(g.a, tir.Arg, &.{ args[0..1], slice.args }) catch oom();
            const params = std.mem.concat(g.a, sema.Param, &.{ info.params[0..1], of.params }) catch oom();
            const v = f.externArgs(all, params, false, true);
            const to = if (part.open_end) g.fmt("sq_vec_len({s})", .{v[1]}) else v[3];
            return f.result(n, g.fmt("sq_vec_extend_part({s}, {s}, {s}, {s}, {s}, {s})", .{ v[0], v[1], v[2], to, g.desc(in.args[0]), f.site(part.span) }));
        }
        if (f.readsEntry(info, args)) {
            // `m[k] = (m.get(k) ?? 0) + 1` looks for `k` once.
            const map = f.expr(args[0].node);
            const key = f.alias(f.expr(args[1].node));
            const k = g.desc(in.args[0]);
            const v = g.desc(in.args[1]);
            const at = f.temp();
            f.line("const int64_t {s} = sq_map_find({s}, &{s}, {s});", .{ at, map.code, key.code, k });
            const before = f.entry;
            f.entry = .{ .map = args[0].node, .key = args[1].node, .number = at };
            const value = f.take(f.keep(f.expr(args[2].node)));
            f.entry = before;
            const to = f.address(f.prepare(args[0].node, &.{}), args[0].node.ty);
            f.line("if ({s} >= 0) sq_map_set({s}, {s}, &{s}, {s}, {s});", .{ at, to, at, value, k, v });
            f.line("else {{", .{});
            const own_key = f.take(plain(key.ty, key.code));
            f.line("sqx_HashMap_insert({s}, &{s}, &{s}, {s}, {s});", .{ to, own_key, value, k, v });
            f.line("}}", .{});
            return .{ .code = "0", .ty = .unit, .cheap = true };
        }
        const vals = f.externArgs(args, info.params, moves, false);
        if ((f.words == .guarded or f.words == .unique) and std.mem.eql(u8, g.s.modules[info.module].name, "std/bytes")) {
            if (args.len == 2) return f.result(n, g.fmt("sq_bytes_{s}({s}, {s})", .{ info.full_name, vals[0], vals[1] }));
            const first = f.words == .guarded;
            f.words = .unique;
            return f.result(n, g.fmt("sq_bytes_{s}({s}, {s}, {s}, {})", .{ info.full_name, vals[0], vals[1], vals[2], first }));
        }
        if (g.sliced(n)) |text| if (g.holder(text)) |r| if (!Mutates.check_(args[1].node, r) and !Mutates.check_(args[2].node, r)) {
            // Borrowed from the text, as an element is from its list.
            const to = if (n.open_end) g.fmt("sqx_str_len({s})", .{vals[0]}) else vals[2];
            const t = f.temp();
            f.line("SqStr {s} = sqx_str_part({s}, {s}, {s}, {s});", .{ t, vals[0], vals[1], to, f.site(n.span) });
            return .{ .code = t, .ty = .str, .cheap = true };
        };
        const generic_ret = g.s.types.kind(info.ret) == .param;
        for (vals, 0..) |code, i| {
            const value = if (n.open_end and i == 2) g.fmt("{s}({s})", .{ if (n.ty == .str) "sqx_str_len" else "sq_vec_len", vals[0] }) else code;
            g.put(&out, "{s}{s}", .{ if (out.items.len > 0) ", " else "", value });
        }
        for (in.args) |t| g.put(&out, "{s}{s}", .{ if (out.items.len > 0) ", " else "", g.desc(t) });
        if (site_) g.put(&out, "{s}{s}", .{ if (out.items.len > 0) ", " else "", f.site(n.span) });
        const name = g.a.dupe(u8, info.full_name) catch oom();
        for (name) |*c| if (c.* == '.') {
            c.* = '_';
        };
        const mod = g.s.modules[info.module].name;
        const prefix = if (std.mem.startsWith(u8, mod, "std/") and info.module != 0) g.fmt("{s}_", .{mod[4..]}) else "";
        if (generic_ret) {
            const t = f.temp();
            f.line("{s} {s};", .{ g.cType(n.ty), t });
            f.line("sqx_{s}{s}(&{s}{s}{s});", .{ prefix, name, t, if (out.items.len > 0) ", " else "", out.items });
            f.own(t, n.ty);
            return .{ .code = t, .ty = n.ty, .owned = g.managed(n.ty), .cheap = true };
        }
        return f.result(n, g.fmt("sqx_{s}{s}({s})", .{ prefix, name, out.items }));
    }

    /// Whether it is `m[k] = …` with an `m.get(k)` in the new value, and nothing in there changes `m` or `k`.
    fn readsEntry(f: *Fun, info: sema.Fn, args: []const tir.Arg) bool {
        if (info.module != 0 or !std.mem.eql(u8, info.full_name, "HashMap.insert")) return false;
        const value = args[2].node;
        if (value.ty == .never or !isPath(args[0].node) or !sameKey(args[1].node, args[1].node) or !f.gets(value, args)) return false;
        for (args[0..2]) |a| if (root(a.node)) |r| if (Mutates.check_(value, r)) return false;
        return true;
    }

    fn gets(f: *Fun, n: *const Node, args: []const tir.Arg) bool {
        return switch (n.kind) {
            .call => |c| if (f.g.isGet(c.inst)) samePath(args[0].node, c.args[0].node) and sameKey(args[1].node, c.args[1].node) else for (c.args) |a| {
                if (f.gets(a.node, args)) break true;
            } else false,
            .coalesce => |c| f.gets(c.value, args),
            .binary => |b| f.gets(b.lhs, args) or f.gets(b.rhs, args),
            .convert => |c| f.gets(c.node, args),
            else => false,
        };
    }

    /// The slice in `xs.extend(ys[a..b])`, where nothing can stop the program between the slice and `xs`.
    fn partOf(f: *Fun, info: sema.Fn, args: []const tir.Arg) ?*const Node {
        const s = f.g.s;
        if (info.module != 0 or !std.mem.eql(u8, info.full_name, "Vec.extend") or args[1].node.kind != .call) return null;
        const of = s.fns.items[s.insts.items[args[1].node.kind.call.inst].fn_];
        if (of.module != 0 or !std.mem.eql(u8, of.full_name, "Vec.slice")) return null;
        var at = args[0].node;
        while (at.kind == .field) at = at.kind.field.obj;
        return if (at.kind == .local) args[1].node else null;
    }

    /// `copes`: the function copes with an argument that is also the one it changes.
    fn externArgs(f: *Fun, args: []const tir.Arg, params: []const sema.Param, moves: bool, copes: bool) []const []const u8 {
        const g = f.g;
        const out = g.a.alloc([]const u8, args.len) catch oom();
        const places = g.a.alloc(?*const Place, args.len) catch oom();
        const given = g.a.alloc(Val, args.len) catch oom();
        for (args, 0..) |a, i| {
            places[i] = null;
            const later = g.after(args, i);
            if (a.is_mut) {
                places[i] = f.prepare(a.node, later);
                continue;
            }
            var v = f.steady(a.node, f.expr(a.node), later);
            const generic = g.s.types.kind(params[i].ty) == .param;
            if (generic and moves) {
                if (!(g.wide(v.ty) and v.cheap and g.holder(a.node) == null)) v = f.keep(v);
            } else if (!v.owned and !copes and a.node.kind != .str) if (g.holder(a.node)) |r| for (args) |x| {
                if (x.is_mut and root(x.node) == r) {
                    v = f.keep(v);
                    break;
                }
            };
            given[i] = v;
        }
        for (args, 0..) |a, i| if (places[i]) |p| {
            out[i] = f.address(p, a.node.ty);
        };
        for (args, 0..) |a, i| {
            if (places[i] != null) continue;
            if (g.s.types.kind(params[i].ty) != .param) {
                out[i] = given[i].code;
                continue;
            }
            const v = given[i];
            if (moves) {
                out[i] = g.fmt("&{s}", .{f.take(v)});
                continue;
            }
            const lies = v.owned or v.cheap and a.node.kind == .local or g.wide(v.ty) and (v.cheap or root(a.node) != null);
            out[i] = g.fmt("&{s}", .{if (lies) v.code else f.alias(v).code});
        }
        return out;
    }

    fn lambda(f: *Fun, n: *const Node, b: *const tir.Body) Val {
        const g = f.g;
        const id = g.n_lambdas;
        g.n_lambdas += 1;
        const ps = g.paramList(b, "SqEnv *e");
        const ret = g.retType(b.ret);
        var by_value = false;
        for (b.params) |p| if (isStruct(g.paramType(b.locals[p].ty, b.locals[p].kind == .param_mut))) {
            by_value = true;
        };
        g.put(&g.protos, "static {s}{s} l{d}({s});\n", .{ if (by_value) "SQ_BY_VALUE " else "", ret, id, ps });
        const header = g.fmt("SQ_DEF {s}{s} l{d}({s})", .{ g.mine(b), ret, id, ps });
        const named = g.a.create(tir.Body) catch oom();
        named.* = b.*;
        named.name = f.body.name;
        if (b.captures.len == 0) {
            g.body(named, header, "    (void)e;\n", false);
            return plain(n.ty, g.fmt("((SqFn){{(void (*)(void))l{d}, 0}})", .{id}));
        }
        var fs: Buf = .empty;
        var drops: Buf = .empty;
        const held = g.a.alloc(?[]const Piece, b.captures.len) catch oom();
        for (b.captures, held) |k, *h| {
            const ty = b.locals[k.inner].ty;
            h.* = g.held(b, k.inner);
            if (h.* == null) {
                g.put(&fs, " {s} c{d};", .{ g.cType(ty), k.inner });
            } else if (h.*.?.len > 0) {
                const name = g.fmt("L{d}_{d}", .{ id, k.inner });
                const inner = g.members(name, h.*.?, 0);
                g.put(&g.decls, "struct {s} {{{s} }};\n", .{ name, inner });
                g.put(&fs, " struct {s} c{d};", .{ name, k.inner });
            }
            for (h.* orelse &[_]Piece{.{ .path = &.{}, .ty = ty }}) |x| g.put(&drops, " {s}", .{g.dropText(x.ty, g.fmt("env->c{d}{s}", .{ k.inner, g.dotted(x.path) }))});
        }
        g.put(&g.decls, "struct L{d} {{ SqEnv e;{s} }};\n", .{ id, fs.items });
        g.put(&g.protos, "static void drop_L{d}(void *, const SqType *);\n", .{id});
        g.put(&g.bodies, "static void drop_L{d}(void *p, const SqType *t SQ_UNUSED) {{ struct L{d} *env = p;{s} sq_block_free(env, sizeof *env); }}\n", .{ id, id, drops.items });
        g.body(named, header, g.fmt("    struct L{d} *env = (struct L{d} *)e;\n    (void)env;\n", .{ id, id }), false);
        const env = f.temp();
        f.line("struct L{d} *{s} = sq_block(sizeof *{s});", .{ id, env, env });
        f.line("{s}->e.h.rc = 1; {s}->e.drop = drop_L{d};", .{ env, env, id });
        for (b.captures, held) |k, h| {
            for (h orelse &[_]Piece{.{ .path = &.{}, .ty = b.locals[k.inner].ty }}) |x| {
                const at = g.fmt("{s}->c{d}{s}", .{ env, k.inner, g.dotted(x.path) });
                f.line("{s} = {s}{s};", .{ at, f.text[k.outer], g.dotted(x.path) });
                f.line("{s}", .{g.retainText(x.ty, at)});
            }
        }
        return f.owned(n.ty, g.fmt("(SqFn){{(void (*)(void))l{d}, (SqEnv *){s}}}", .{ id, env }));
    }
};
