const std = @import("std");

const OptionI64 = union(enum) {
    some: i64,
    none,
};

fn add(opt: OptionI64, acc: i64) i64 {
    return switch (opt) {
        .some => |n| acc + n,
        .none => acc,
    };
}

pub fn main(init: std.process.Init) !void {
    var acc: i64 = 0;
    var take = true;
    var i: i64 = 0;
    while (i <= 1_000_000) : (i += 1) {
        if (take) {
            acc = add(.{ .some = i }, acc);
            take = false;
        } else {
            acc = add(.none, acc);
            take = true;
        }
    }
    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{acc});
    try stdout.flush();
}
