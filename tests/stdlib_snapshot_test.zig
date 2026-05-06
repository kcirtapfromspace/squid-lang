const std = @import("std");
const testing = std.testing;
const builtins = @import("builtins");

const start_marker = "<!-- BEGIN BUILTINS SNAPSHOT -->";
const end_marker = "<!-- END BUILTINS SNAPSHOT -->";

fn typeRefString(
    allocator: std.mem.Allocator,
    builtin: builtins.Builtin,
    ty: builtins.BuiltinTypeRef,
) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try writeTypeRef(&out.writer, builtin, ty);
    return out.toOwnedSlice();
}

fn writeTypeRef(w: *std.Io.Writer, builtin: builtins.Builtin, ty: builtins.BuiltinTypeRef) !void {
    switch (ty) {
        .i64_ => try w.writeAll("i64"),
        .u64_ => try w.writeAll("u64"),
        .f64_ => try w.writeAll("f64"),
        .bool_ => try w.writeAll("bool"),
        .str_ => try w.writeAll("str"),
        .ptr_ => try w.writeAll("ptr"),
        .allocator_ => try w.writeAll("allocator"),
        .unit_ => try w.writeAll("unit"),
        .type_param => |idx| try w.writeAll(builtin.type_params[idx]),
        .stdlib_enum => |enum_ref| {
            try w.writeAll(enum_ref.name);
            if (enum_ref.args.len != 0) {
                try w.writeByte('(');
                for (enum_ref.args, 0..) |arg, i| {
                    if (i != 0) try w.writeAll(", ");
                    try writeTypeRef(w, builtin, arg);
                }
                try w.writeByte(')');
            }
        },
        .vec_t => |vec_ref| {
            try w.writeAll("Vec(");
            try writeTypeRef(w, builtin, vec_ref.elem.*);
            try w.writeByte(')');
        },
        .hashmap_kv => |map_ref| {
            try w.writeAll("HashMap(");
            try writeTypeRef(w, builtin, map_ref.key.*);
            try w.writeAll(", ");
            try writeTypeRef(w, builtin, map_ref.value.*);
            try w.writeByte(')');
        },
        .fn_ => |fn_ref| {
            try w.writeAll("fn(");
            for (fn_ref.params, 0..) |param, i| {
                if (i != 0) try w.writeAll(", ");
                try writeTypeRef(w, builtin, param);
            }
            try w.writeAll(") -> ");
            try writeTypeRef(w, builtin, fn_ref.return_type.*);
            if (!fn_ref.effects.eql(.empty)) {
                try w.writeByte(' ');
                try writeEffects(w, fn_ref.effects);
            }
        },
    }
}

fn writeSignature(w: *std.Io.Writer, builtin: builtins.Builtin) !void {
    try w.writeAll(builtin.name);
    if (builtin.type_params.len != 0) {
        try w.writeByte('<');
        for (builtin.type_params, 0..) |param, i| {
            if (i != 0) try w.writeAll(", ");
            try w.writeAll(param);
            if (i < builtin.type_param_constraints.len) switch (builtin.type_param_constraints[i]) {
                .unconstrained => {},
                .fn_typed => try w.writeAll(": fn_typed"),
            };
        }
        try w.writeByte('>');
    }
    try w.writeByte('(');
    for (builtin.params, 0..) |param, i| {
        if (i != 0) try w.writeAll(", ");
        try writeTypeRef(w, builtin, param);
    }
    try w.writeAll(") -> ");
    try writeTypeRef(w, builtin, builtin.return_type);
}

fn writeEffects(w: *std.Io.Writer, effects: anytype) !void {
    if (effects.eql(.empty)) {
        try w.writeAll("none");
        return;
    }
    var first = true;
    var iter = effects.iterator();
    while (iter.next()) |effect| {
        if (!first) try w.writeByte(' ');
        first = false;
        try w.print("!{s}", .{@tagName(effect)});
    }
}

fn generatedSnapshot(allocator: std.mem.Allocator) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try out.writer.writeAll(start_marker ++ "\n");
    try out.writer.writeAll("| Name | Signature | Effects | Note |\n");
    try out.writer.writeAll("|---|---|---|---|\n");
    for (builtins.all) |builtin| {
        const note = builtins.docNote(builtin.name) orelse return error.MissingBuiltinDocNote;
        try out.writer.print("| `{s}` | `", .{builtin.name});
        try writeSignature(&out.writer, builtin);
        try out.writer.writeAll("` | ");
        try writeEffects(&out.writer, builtin.effects);
        try out.writer.print(" | {s} |\n", .{note});
    }
    try out.writer.writeAll(end_marker ++ "\n");
    return out.toOwnedSlice();
}

test "docs/stdlib builtin snapshot matches builtins.all" {
    try testing.expectEqual(builtins.all.len, builtins.doc_notes.len);

    var seen = std.StringHashMap(void).init(testing.allocator);
    defer seen.deinit();
    for (builtins.doc_notes) |entry| {
        try testing.expect(entry.note.len != 0);
        try testing.expect(!seen.contains(entry.name));
        try seen.put(entry.name, {});
        try testing.expect(builtins.lookup(entry.name) != null);
    }

    const docs = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/stdlib.md", testing.allocator, .limited(512 * 1024));
    defer testing.allocator.free(docs);
    const generated = try generatedSnapshot(testing.allocator);
    defer testing.allocator.free(generated);

    const start = std.mem.indexOf(u8, docs, start_marker) orelse return error.MissingBuiltinsSnapshotStart;
    const after_start = start + start_marker.len;
    const rel_end = std.mem.indexOf(u8, docs[after_start..], end_marker) orelse return error.MissingBuiltinsSnapshotEnd;
    const end = after_start + rel_end + end_marker.len;
    const actual = docs[start..@min(end + 1, docs.len)];
    try testing.expectEqualStrings(generated, actual);
}
