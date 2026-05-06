const std = @import("std");

fn inc(n: i64) i64 {
    return n + 1;
}

pub fn main() void {
    std.debug.print("{}\n", .{inc(41)});
}
