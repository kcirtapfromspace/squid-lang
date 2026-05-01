const std = @import("std");

pub fn main(init: std.process.Init) !void {
    var sum: i64 = 0;
    var i: i64 = 1;
    while (i <= 1_000_000) : (i += 1) {
        sum += i;
    }
    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{sum});
    try stdout.flush();
}
