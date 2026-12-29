const std = @import("std");
const lexer = @import("lexer.zig");
const parser = @import("parser.zig");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

fn writeEscapedByte(w: *Writer, b: u8, mode: u8) !void {
    if (b == '<') return w.writeAll("&lt;");
    if (b == '&') return w.writeAll("&amp;");
    if (mode != 2 and b == '>') return w.writeAll("&gt;");
    if (mode != 1 and b == '"') return w.writeAll("&quot;");
    if (mode == 0 and b == '\'') return w.writeAll("&#39;");
    try w.writeByte(b);
}

fn writeEscaped(w: *Writer, s: []const u8, mode: u8) !void {
    for (s) |b| try writeEscapedByte(w, b, mode);
}

fn findFrom(s: []const u8, start: usize, needle: []const u8) ?usize {
    if (start > s.len) return null;
    const rel = std.mem.indexOf(u8, s[start..], needle) orelse return null;
    return start + rel;
}

fn linkEnd(s: []const u8, i: usize) ?usize {
    const rb = findFrom(s, i + 1, "]") orelse return null;
    if (rb + 1 >= s.len or s[rb + 1] != '(') return null;
    const rp = findFrom(s, rb + 2, ")") orelse return null;
    return rp + 1;
}

fn renderLink(w: *Writer, s: []const u8, i: usize, end: usize) !void {
    const rb = findFrom(s, i + 1, "]") orelse unreachable;
    try w.writeAll("<a href=\"");
    try writeEscaped(w, s[rb + 2 .. end - 1], 2);
    try w.writeAll("\">");
    try writeEscaped(w, s[i + 1 .. rb], 0);
    try w.writeAll("</a>");
}

fn renderInline(w: *Writer, s: []const u8) !void {
    var i: usize = 0;
    while (i < s.len) {
        const b = s[i];

        if (b == '`') {
            if (findFrom(s, i + 1, "`")) |end| {
                try w.writeAll("<code>");
                try writeEscaped(w, s[i + 1 .. end], 1);
                try w.writeAll("</code>");
                i = end + 1;
                continue;
            }
        }

        if (b == '*' and i + 1 < s.len and s[i + 1] == '*') {
            if (findFrom(s, i + 2, "**")) |end| {
                try w.writeAll("<strong>");
                try writeEscaped(w, s[i + 2 .. end], 0);
                try w.writeAll("</strong>");
                i = end + 2;
                continue;
            }
        }

        if (b == '[') {
            if (linkEnd(s, i)) |next| {
                try renderLink(w, s, i, next);
                i = next;
                continue;
            }

            if (findFrom(s, i + 1, "]")) |rb| {
                try writeEscaped(w, s[i .. rb + 1], 0);
                i = rb + 1;
            } else {
                try writeEscaped(w, s[i..], 0);
                i = s.len;
            }
            continue;
        }

        try writeEscapedByte(w, b, 0);
        i += 1;
    }
}

fn renderHeader(w: *Writer, header: parser.Header) !void {
    try w.writeAll("<h");
    try w.writeByte('0' + header.level);
    try w.writeAll(">");
    try writeEscaped(w, header.body, 0);
    try w.writeAll("</h");
    try w.writeByte('0' + header.level);
    try w.writeAll(">");
}

fn renderList(w: *Writer, items: []const []const u8) !void {
    try w.writeAll("<ul>");
    for (items) |item| {
        try w.writeAll("\n<li>");
        try renderInline(w, item);
        try w.writeAll("</li>");
    }
    try w.writeAll("\n</ul>");
}

fn renderBlock(w: *Writer, block: parser.Block) !void {
    switch (block) {
        .header => |header| try renderHeader(w, header),
        .paragraph => |text| {
            try w.writeAll("<p>");
            try renderInline(w, text);
            try w.writeAll("</p>");
        },
        .code => |code| {
            try w.writeAll("<pre><code>");
            try writeEscaped(w, code, 1);
            try w.writeAll("</code></pre>");
        },
        .list => |items| try renderList(w, items),
    }
}

pub fn renderBlocks(allocator: Allocator, blocks: []const parser.Block) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();

    for (blocks, 0..) |block, i| {
        if (i != 0) try out.writer.writeAll("\n");
        try renderBlock(&out.writer, block);
    }
    if (blocks.len != 0) try out.writer.writeAll("\n");

    return out.toOwnedSlice();
}

pub fn convert(allocator: Allocator, src: []const u8) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const tokens = try lexer.lex(arena, src);
    const blocks = try parser.parseTokens(arena, tokens);
    return renderBlocks(allocator, blocks);
}
