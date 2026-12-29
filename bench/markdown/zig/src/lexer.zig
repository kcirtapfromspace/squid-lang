const std = @import("std");

const Allocator = std.mem.Allocator;

pub fn lex(allocator: Allocator, src: []const u8) ![][]const u8 {
    var tokens: std.ArrayList([]const u8) = .empty;
    errdefer tokens.deinit(allocator);

    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |raw| {
        const line = if (raw.len > 0 and raw[raw.len - 1] == '\r')
            raw[0 .. raw.len - 1]
        else
            raw;
        try tokens.append(allocator, line);
    }

    return tokens.toOwnedSlice(allocator);
}
