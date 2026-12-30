const std = @import("std");

fn rows(buf: []u8, start: usize, n: usize) void {
    const size: f64 = @floatFromInt(n);
    for (buf, 0..) |*byte, i| {
        const y = start + i / (n / 8);
        const ci = 2 * @as(f64, @floatFromInt(y)) / size - 1;
        byte.* = 0;
        pixel: for (0..8) |k| {
            const x = i * 8 % n + k;
            const cr = 2 * @as(f64, @floatFromInt(x)) / size - 1.5;
            var a: f64 = 0;
            var b: f64 = 0;
            for (0..50) |_| {
                const next = a * a - b * b + cr;
                b = 2 * a * b + ci;
                a = next;
                if (a * a + b * b > 4) continue :pixel;
            }
            byte.* |= @as(u8, 128) >> @intCast(k);
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    const n = try std.fmt.parseInt(usize, args[1], 10);
    const buf = try alloc.alloc(u8, n * n / 8);
    if (args.len > 2) {
        var threads: [4]std.Thread = undefined;
        for (&threads, 0..) |*t, i| {
            t.* = try std.Thread.spawn(.{}, rows, .{ buf[i * buf.len / 4 .. (i + 1) * buf.len / 4], i * n / 4, n });
        }
        for (threads) |t| t.join();
    } else rows(buf, 0, n);
    var ob: [8192]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &ob);
    try out.interface.print("P4\n{d} {d}\n", .{ n, n });
    try out.interface.writeAll(buf);
    try out.interface.flush();
}
