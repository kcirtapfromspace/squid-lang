const std = @import("std");
pub fn main(init: std.process.Init) !void {
    try @import("stream.zig").run(init, solve);
}
fn solve(data: []const u8, alloc: std.mem.Allocator, out: *std.Io.Writer) !void {
    const Row = struct {
        a: u32,
        b: u32,
        fn lt(_: void, x: @This(), y: @This()) bool {
            return if (x.a == y.a) x.b < y.b else x.a < y.a;
        }
    };
    var rows: std.ArrayList(Row) = .empty;
    var tokens = std.mem.tokenizeAny(u8, data, " \n");
    while (tokens.next()) |a| {
        try rows.append(alloc, .{ .a = try std.fmt.parseInt(u32, a, 10), .b = try std.fmt.parseInt(u32, tokens.next().?, 10) });
    }
    std.mem.sortUnstable(Row, rows.items, {}, Row.lt);
    for (rows.items) |r| try out.print("{d} {d}\n", .{ r.a, r.b });
}
