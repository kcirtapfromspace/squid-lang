const std = @import("std");

pub fn run(init: std.process.Init, comptime solve: anytype) !void {
    const alloc = init.arena.allocator();
    var ib: [16384]u8 = undefined;
    var ob: [16384]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(init.io, &ib);
    var output = std.Io.File.stdout().writerStreaming(init.io, &ob);
    const data = try input.interface.allocRemaining(alloc, .unlimited);
    try solve(data, alloc, &output.interface);
    try output.interface.flush();
}
