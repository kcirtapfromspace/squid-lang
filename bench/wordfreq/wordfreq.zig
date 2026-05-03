const std = @import("std");

fn parseI64Token(s: []const u8) bool {
    if (s.len == 0) return false;
    var i: usize = 0;
    if (s[0] == '-' or s[0] == '+') {
        i = 1;
        if (i == s.len) return false;
    }
    while (i < s.len) : (i += 1) {
        if (s[i] < '0' or s[i] > '9') return false;
    }
    return true;
}

fn bump(map: *std.StringHashMap(i64), key: []const u8) !void {
    const gop = try map.getOrPut(key);
    if (gop.found_existing) {
        gop.value_ptr.* += 1;
    } else {
        gop.value_ptr.* = 1;
    }
}

fn countToken(map: *std.StringHashMap(i64), token: []const u8) !void {
    if (token.len == 0) return;
    const key = if (std.mem.endsWith(u8, token, ":")) token[0 .. token.len - 1] else token;
    if (parseI64Token(key)) {
        try bump(map, "INTEGER");
    } else {
        try bump(map, key);
    }
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const source = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/wordfreq/input.txt", allocator, .limited(std.math.maxInt(usize)));
    defer allocator.free(source);

    var map = std.StringHashMap(i64).init(allocator);
    defer map.deinit();

    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "//")) continue;
        _ = std.mem.indexOfScalar(u8, line, ' ');
        var tokens = std.mem.splitScalar(u8, line, ' ');
        while (tokens.next()) |token| try countToken(&map, token);
    }

    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{map.get("INTEGER") orelse 0});
    try stdout.flush();
}
