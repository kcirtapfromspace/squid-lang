const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Header = struct {
    level: u8,
    body: []const u8,
};

pub const Block = union(enum) {
    header: Header,
    paragraph: []const u8,
    code: []const u8,
    list: [][]const u8,
};

fn tokenAt(tokens: []const []const u8, i: usize) []const u8 {
    if (i >= tokens.len) return "";
    return tokens[i];
}

fn headerLevel(line: []const u8) u8 {
    var n: usize = 0;
    while (n < line.len) {
        if (line[n] == '#') {
            n += 1;
        } else {
            if (n > 0 and n <= 6 and line[n] == ' ') return @intCast(n);
            return 0;
        }
    }
    return 0;
}

fn headerBody(line: []const u8, level: u8) []const u8 {
    const start: usize = @as(usize, level) + 1;
    var end = line.len;
    while (end > start) {
        const b = line[end - 1];
        if (b == ' ' or b == '\t') {
            end -= 1;
        } else {
            return line[start..end];
        }
    }
    return line[start..end];
}

fn pushParagraph(blocks: *std.ArrayList(Block), allocator: Allocator, in_para: *bool, text: []const u8) !void {
    if (in_para.*) try blocks.append(allocator, .{ .paragraph = text });
    in_para.* = false;
}

fn pushList(
    blocks: *std.ArrayList(Block),
    allocator: Allocator,
    items: *std.ArrayList([]const u8),
    in_list: *bool,
) !void {
    if (in_list.*) {
        try blocks.append(allocator, .{ .list = try items.toOwnedSlice(allocator) });
        items.* = .empty;
    }
    in_list.* = false;
}

fn joinParagraph(allocator: Allocator, left: []const u8, right: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();

    try out.writer.writeAll(left);
    try out.writer.writeAll(" ");
    try out.writer.writeAll(right);
    return out.toOwnedSlice();
}

fn parseFence(
    allocator: Allocator,
    tokens: []const []const u8,
    blocks: *std.ArrayList(Block),
    i: usize,
) !usize {
    var code: std.Io.Writer.Allocating = .init(allocator);
    defer code.deinit();

    var j = i + 1;
    while (j < tokens.len) : (j += 1) {
        const line = tokenAt(tokens, j);
        if (std.mem.eql(u8, line, "```")) {
            try blocks.append(allocator, .{ .code = try code.toOwnedSlice() });
            return j;
        }
        try code.writer.writeAll(line);
        try code.writer.writeAll("\n");
    }

    try blocks.append(allocator, .{ .code = try code.toOwnedSlice() });
    return tokens.len;
}

pub fn parseTokens(allocator: Allocator, tokens: []const []const u8) ![]Block {
    var blocks: std.ArrayList(Block) = .empty;
    errdefer blocks.deinit(allocator);

    var para: []const u8 = "";
    var in_para = false;
    var items: std.ArrayList([]const u8) = .empty;
    var in_list = false;

    var i: usize = 0;
    while (i < tokens.len) : (i += 1) {
        const line = tokenAt(tokens, i);
        if (line.len == 0) {
            try pushParagraph(&blocks, allocator, &in_para, para);
            para = "";
            try pushList(&blocks, allocator, &items, &in_list);
            items = .empty;
            continue;
        }

        if (std.mem.eql(u8, line, "```")) {
            try pushParagraph(&blocks, allocator, &in_para, para);
            para = "";
            try pushList(&blocks, allocator, &items, &in_list);
            items = .empty;
            i = try parseFence(allocator, tokens, &blocks, i);
            continue;
        }

        const level = headerLevel(line);
        if (level != 0) {
            try pushParagraph(&blocks, allocator, &in_para, para);
            para = "";
            try pushList(&blocks, allocator, &items, &in_list);
            items = .empty;
            try blocks.append(allocator, .{ .header = .{ .level = level, .body = headerBody(line, level) } });
            continue;
        }

        if (std.mem.startsWith(u8, line, "- ")) {
            try pushParagraph(&blocks, allocator, &in_para, para);
            para = "";
            if (!in_list) in_list = true;
            try items.append(allocator, line[2..]);
            continue;
        }

        try pushList(&blocks, allocator, &items, &in_list);
        items = .empty;
        if (in_para) {
            para = try joinParagraph(allocator, para, line);
        } else {
            para = line;
            in_para = true;
        }
    }

    try pushParagraph(&blocks, allocator, &in_para, para);
    if (in_list) try blocks.append(allocator, .{ .list = try items.toOwnedSlice(allocator) });

    return blocks.toOwnedSlice(allocator);
}
