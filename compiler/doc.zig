//! Markdown from checked signatures and the comments above them.
const std = @import("std");
const sema = @import("sema.zig");
const Text = []const u8;
const Writer = std.Io.Writer;

fn matches(filter: ?Text, item: Text) bool {
    return item.len != 0 and item[0] != '_' and (filter == null or std.mem.eql(u8, filter.?, item));
}

// A blank line detaches these comments from the first declaration.
fn introduction(w: *Writer, source: Text) !void {
    var rest = source;
    while (std.mem.startsWith(u8, rest, "///") and !std.mem.startsWith(u8, rest, "////")) {
        const end = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
        rest = rest[@min(end + 1, rest.len)..];
    }
    const next = std.mem.trimStart(u8, rest, " \t\r");
    if (next.len != 0 and next[0] != '\n' and !std.mem.startsWith(u8, next, "import")) return;
    var docs = std.mem.tokenizeScalar(u8, source[0 .. source.len - rest.len], '\n');
    while (docs.next()) |line| {
        const body = if (std.mem.startsWith(u8, line, "/// ")) line[4..] else line[3..];
        try w.print("{s}\n", .{std.mem.trimEnd(u8, body, "\r")});
    }
    if (rest.len != source.len and next.len != 0) try w.writeByte('\n');
}

const Markdown = struct {
    w: *Writer,
    code: bool = false,
    found: bool = false,

    fn close(m: *Markdown) !void {
        if (m.code) try m.w.writeAll("```\n");
        m.code = false;
    }

    // Adjacent undocumented signatures share their fence.
    fn begin(m: *Markdown, doc: Text) !void {
        if (doc.len != 0) {
            try m.close();
            try m.w.print("{s}\n", .{doc});
        }
        if (!m.code) try m.w.writeAll("```squid\n");
        m.code = true;
        m.found = true;
    }

    fn function(m: *Markdown, s: *sema.Sema, f: *const sema.Fn) !void {
        try m.begin(f.decl.doc);
        try m.w.print("{s}\n", .{s.showSignature(f)});
        if (f.f.proved) try m.w.writeAll("    proved\n");
    }
};

fn memberDoc(w: *Writer, doc: Text) !void {
    if (doc.len == 0) return;
    var lines = std.mem.splitScalar(u8, doc, '\n');
    while (lines.next()) |line| try w.print("    /// {s}\n", .{line});
}

fn definition(w: *Writer, s: *sema.Sema, a: sema.Adt, source: Text) !void {
    try w.print("{s} {s}", .{ if (a.is_enum) "enum" else "struct", a.name });
    const params = if (a.is_enum) a.decl.kind.enum_.type_params else a.decl.kind.struct_.type_params;
    if (params.len != 0) {
        try w.writeByte('(');
        for (params, 0..) |p, i| {
            if (i != 0) try w.writeAll(", ");
            try w.writeAll(p.name.text);
            for (p.bounds, 0..) |b, j| try w.print("{s}{s}{s}{s}", .{ if (j == 0) ": " else " + ", if (b.module) |m| m.text else "", if (b.module != null) "." else "", b.name.text });
        }
        try w.writeByte(')');
    }
    try w.writeAll(" {\n");
    for (a.fields, 0..) |field, i| {
        if (!matches(null, field.name)) continue;
        try memberDoc(w, a.decl.kind.struct_.fields[i].doc);
        try w.print("    {s}: {s}", .{ field.name, s.showPlain(field.ty) });
        if (field.default) |d| try w.print(" = {s}", .{source[d.span.start..d.span.end]});
        try w.writeByte('\n');
    }
    for (a.variants, 0..) |v, i| {
        if (!matches(null, v.name)) continue;
        try memberDoc(w, a.decl.kind.enum_.variants[i].doc);
        try w.print("    {s}", .{v.name});
        for (v.payload, 0..) |ty, j| try w.print("{s}{s}", .{ if (j == 0) "(" else ", ", s.showPlain(ty) });
        if (v.payload.len != 0) try w.writeByte(')');
        try w.writeByte('\n');
    }
    try w.writeAll("}\n");
}

pub fn write(w: *std.Io.Writer, s: *sema.Sema, module: u32, name: ?[]const u8) !bool {
    const source = s.diags.files.items[s.modules[module].file].source;
    if (name == null) try introduction(w, source);
    var md = Markdown{ .w = w };
    const Group = struct { adt: ?sema.Adt = null, methods: std.ArrayList(*const sema.Fn) = .empty };
    var groups: std.StringArrayHashMapUnmanaged(Group) = .empty;
    for (s.adts.items) |a| if (a.module == module and a.decl.is_pub and matches(null, a.name)) {
        try groups.put(s.arena, a.name, .{ .adt = a });
    };
    for (s.fns.items) |*f| {
        if (f.module != module or !f.is_pub or f.self_type != .hole or !matches(null, f.name)) continue;
        const owner = (f.f.owner orelse continue).text;
        if (!groups.contains(owner)) {
            if (!s.core_methods.contains(f.full_name)) continue;
            try groups.put(s.arena, owner, .{});
        }
        try groups.getPtr(owner).?.methods.append(s.arena, f);
    }
    for (groups.keys(), groups.values()) |owner, g| {
        const whole = matches(name, owner);
        if (whole) {
            if (g.adt) |a| {
                try md.begin(a.decl.doc);
                try definition(w, s, a, source);
            } else {
                try md.close();
                try w.print("## {s}\n", .{owner});
            }
        }
        for (g.methods.items) |f| if (whole or matches(name, f.full_name)) try md.function(s, f);
    }
    if (module == 0 and name == null) {
        try md.close();
        try w.writeAll("## Functions\n");
    }
    for (s.fns.items) |*f| if (f.module == module and f.is_pub and f.f.owner == null and f.self_type == .hole and matches(name, f.name)) try md.function(s, f);
    for (s.consts.items) |c| if (c.module == module and c.decl.is_pub and matches(name, c.name)) {
        try md.begin(c.decl.doc);
        const v = c.decl.kind.const_.value.span;
        try w.print("const {s}: {s} = {s}\n", .{ c.name, s.showPlain(c.ty), source[v.start..v.end] });
    };
    for (s.traits.items) |t| if (t.module == module and t.decl.is_pub and matches(null, t.name)) {
        const whole = matches(name, t.name);
        if (whole) {
            try md.begin(t.decl.doc);
            try w.print("trait {s} {{\n", .{t.name});
        }
        for (t.methods) |*f| if (matches(null, f.name)) {
            if (whole) {
                try memberDoc(w, f.decl.doc);
                const sig = s.showSignature(f);
                try w.print("    fn {s}\n", .{sig["fn ".len + t.name.len + 1 ..]});
            } else if (matches(name, f.full_name)) try md.function(s, f);
        };
        if (whole) try w.writeAll("}\n");
    };
    try md.close();
    return md.found or name == null;
}

test "public API and item lookup" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var d = @import("diag.zig").Diags{ .arena = a };
    var p = try @import("project.zig").Project.init(a, std.testing.io, &d, "");
    const module = (try p.load("tests/fmt/api.sq", 0)).?;
    var s = try sema.Sema.init(a, &d, p.packages.items, p.modules.items, module);
    try s.run();
    try std.testing.expectEqual(0, d.errors);
    var out: Writer.Allocating = .init(a);
    try std.testing.expect(try write(&out.writer, &s, module, null));
    const expected = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "tests/fmt/api.md", a, .limited(4096));
    try std.testing.expectEqualStrings(expected, out.written());
    out.clearRetainingCapacity();
    try std.testing.expect(!try write(&out.writer, &s, module, "File.secret"));
    try std.testing.expect(try write(&out.writer, &s, module, "File.read"));
    try std.testing.expectEqualStrings("```squid\nfn File.read(self) -> i64\n```\n", out.written());
}
