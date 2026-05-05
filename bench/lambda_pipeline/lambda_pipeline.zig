const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const values = [_]i64{ 1, 2, 3, 4, 5, 6, 7, 8 };
    var total: i64 = 0;
    for (values) |x| {
        if (x > 4) total += x * 2;
    }

    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{total});
    try stdout.flush();
}
