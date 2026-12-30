const std = @import("std");
pub fn main(init: std.process.Init) !void {
    try @import("stream.zig").run(init, solve);
}
fn solve(data: []const u8, _: std.mem.Allocator, out: *std.Io.Writer) !void {
    var result: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &result, .{});
    try out.print("{x}\n", .{&result});
}
