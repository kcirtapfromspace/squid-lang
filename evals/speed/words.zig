const std = @import("std");
pub fn main(init: std.process.Init) !void {
    try @import("stream.zig").run(init, solve);
}
fn solve(data: []const u8, alloc: std.mem.Allocator, out: *std.Io.Writer) !void {
    var words = std.mem.tokenizeAny(u8, data, " \n");
    var counts: std.StringArrayHashMapUnmanaged(usize) = .empty;
    while (words.next()) |key| {
        const entry = try counts.getOrPut(alloc, key);
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += 1;
    }
    const keys = try alloc.dupe([]const u8, counts.keys());
    std.mem.sortUnstable([]const u8, keys, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    for (keys) |k| try out.print("{s} {d}\n", .{ k, counts.get(k).? });
}
