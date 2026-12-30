const std = @import("std");
pub fn main(init: std.process.Init) !void {
    try @import("stream.zig").run(init, solve);
}
fn solve(data: []const u8, alloc: std.mem.Allocator, out: *std.Io.Writer) !void {
    const value = try std.json.parseFromSliceLeaky(std.json.Value, alloc, data, .{});
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte(10);
}
