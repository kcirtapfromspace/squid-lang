//! Diagnostics: one list for the whole compile, printed as text or as one JSON object a line.
const std = @import("std");
const ast = @import("ast.zig");
const Span = ast.Span;
const Allocator = std.mem.Allocator;

pub const Severity = enum { @"error", warning };

/// Text to put in place of `span`, which makes the diagnostic go away.
pub const Fix = struct { span: Span, text: []const u8 };

pub const Note = struct { span: ?Span = null, text: []const u8 };

pub const Diag = struct {
    severity: Severity,
    code: []const u8,
    span: Span,
    message: []const u8,
    notes: []const Note = &.{},
    fix: ?Fix = null,
};

pub const File = struct {
    /// As shown to people.
    path: []const u8,
    source: []const u8,
    line_starts: []const u32,
};

pub const Pos = struct { line: u32, col: u32 };

pub fn lineStarts(arena: Allocator, source: []const u8) ![]const u32 {
    var starts: std.ArrayList(u32) = .empty;
    try starts.append(arena, 0);
    for (source, 0..) |c, i| if (c == '\n') try starts.append(arena, @intCast(i + 1));
    return starts.items;
}

pub const Diags = struct {
    arena: Allocator,
    list: std.ArrayList(Diag) = .empty,
    files: std.ArrayList(File) = .empty,
    errors: u32 = 0,

    pub fn pos(d: *const Diags, file: u32, offset: u32) Pos {
        const starts = d.files.items[file].line_starts;
        var lo: usize = 0;
        var hi: usize = starts.len;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (starts[mid] <= offset) lo = mid else hi = mid;
        }
        return .{ .line = @intCast(lo + 1), .col = offset - starts[lo] + 1 };
    }

    pub fn add(d: *Diags, diag: Diag) void {
        // The same place is reported once: generic functions are checked once for each use.
        for (d.list.items) |old| {
            if (std.meta.eql(old.span, diag.span) and std.mem.eql(u8, old.code, diag.code)) return;
        }
        // Nobody reads the five-hundredth mistake. Warnings count apart, or they would push out an error.
        const listed = @min(d.errors, 500);
        if ((if (diag.severity == .@"error") listed else d.list.items.len - listed) >= 500) {
            if (diag.severity == .@"error") d.errors += 1;
            return;
        }
        if (diag.severity == .@"error") d.errors += 1;
        d.list.append(d.arena, diag) catch @panic("out of memory");
    }

    pub fn err(d: *Diags, code: []const u8, span: Span, comptime fmt: []const u8, args: anytype) void {
        d.add(.{ .severity = .@"error", .code = code, .span = span, .message = d.print(fmt, args) });
    }

    pub fn print(d: *Diags, comptime fmt: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(d.arena, fmt, args) catch @panic("out of memory");
    }

    fn lessThan(_: void, a: Diag, b: Diag) bool {
        if (a.span.file != b.span.file) return a.span.file < b.span.file;
        return a.span.start < b.span.start;
    }

    pub fn sort(d: *Diags) void {
        std.mem.sort(Diag, d.list.items, {}, lessThan);
    }

    fn lineText(d: *const Diags, file: u32, line: u32) []const u8 {
        const f = d.files.items[file];
        const start = f.line_starts[line - 1];
        const rest = f.source[start..];
        return rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len];
    }

    fn snippet(d: *const Diags, w: *std.Io.Writer, span: Span) !void {
        const p = d.pos(span.file, span.start);
        const e = d.pos(span.file, span.end);
        // Of a very long line, only the part around the place.
        const whole = d.lineText(span.file, p.line);
        const from = if (whole.len > 200) @min(p.col - 1, whole.len) -| 60 else 0;
        const line = whole[from..@min(whole.len, from + 200)];
        try w.print("{d: >5} | {s}\n      | ", .{ p.line, line });
        for (0..p.col - 1 - from) |i| try w.writeByte(if (i < line.len and line[i] == '\t') '\t' else ' ');
        const width = if (e.line == p.line) @max(1, e.col - p.col) else @max(1, whole.len + 1 - @min(whole.len, p.col));
        for (0..@min(width, 200 -| (p.col - 1 - from))) |_| try w.writeByte('^');
        try w.writeByte('\n');
    }

    pub fn text(d: *const Diags, w: *std.Io.Writer) !void {
        for (d.list.items) |x| {
            const p = d.pos(x.span.file, x.span.start);
            try w.print("{s}:{d}:{d}: {s}: {s} [{s}]\n", .{ d.files.items[x.span.file].path, p.line, p.col, @tagName(x.severity), x.message, x.code });
            try d.snippet(w, x.span);
            for (x.notes) |n| {
                if (n.span) |s| {
                    const q = d.pos(s.file, s.start);
                    try w.print("      = {s} ({s}:{d}:{d})\n", .{ n.text, d.files.items[s.file].path, q.line, q.col });
                } else try w.print("      = {s}\n", .{n.text});
            }
            if (x.fix) |f| {
                if (f.text.len > 0) try w.print("      = `squidc fix` writes: {s}\n", .{std.mem.trim(u8, f.text, " \n")}) else try w.writeAll("      = `squidc fix` removes this\n");
            }
        }
    }

    fn jsonSpan(d: *const Diags, js: *std.json.Stringify, s: Span) !void {
        const a = d.pos(s.file, s.start);
        const b = d.pos(s.file, s.end);
        try js.beginObject();
        try js.objectField("file");
        try js.write(d.files.items[s.file].path);
        inline for (.{ .{ "line", a.line }, .{ "col", a.col }, .{ "end_line", b.line }, .{ "end_col", b.col }, .{ "start", s.start }, .{ "end", s.end } }) |f| {
            try js.objectField(f[0]);
            try js.write(f[1]);
        }
        try js.endObject();
    }

    pub fn json(d: *const Diags, w: *std.Io.Writer) !void {
        for (d.list.items) |x| {
            var js: std.json.Stringify = .{ .writer = w };
            try js.beginObject();
            try js.objectField("version");
            try js.write(1);
            try js.objectField("severity");
            try js.write(@tagName(x.severity));
            try js.objectField("code");
            try js.write(x.code);
            try js.objectField("message");
            try js.write(x.message);
            try js.objectField("span");
            try d.jsonSpan(&js, x.span);
            try js.objectField("notes");
            try js.beginArray();
            for (x.notes) |n| {
                try js.beginObject();
                try js.objectField("text");
                try js.write(n.text);
                if (n.span) |s| {
                    try js.objectField("span");
                    try d.jsonSpan(&js, s);
                }
                try js.endObject();
            }
            try js.endArray();
            if (x.fix) |f| {
                try js.objectField("fix");
                try js.beginObject();
                try js.objectField("span");
                try d.jsonSpan(&js, f.span);
                try js.objectField("text");
                try js.write(f.text);
                try js.endObject();
            }
            try js.endObject();
            try w.writeByte('\n');
        }
    }
};
