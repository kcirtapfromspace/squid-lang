const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const values = [_]i64{ 1, 2, 2, 3, 1, 4, 4, 5 };
    var seen: [8]i64 = undefined;
    var seen_len: usize = 0;
    for (values) |value| {
        var found = false;
        for (seen[0..seen_len]) |existing| {
            if (existing == value) {
                found = true;
                break;
            }
        }
        if (!found) {
            seen[seen_len] = value;
            seen_len += 1;
        }
    }

    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{seen_len});
    try stdout.flush();
}
