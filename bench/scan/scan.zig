const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/scan/fixture.txt", std.heap.page_allocator, .limited(std.math.maxInt(usize)));
    defer std.heap.page_allocator.free(bytes);

    var sum: i64 = 0;
    var current: i64 = 0;
    var in_number = false;
    for (bytes) |b| {
        if (b >= '0' and b <= '9') {
            current = current * 10 + @as(i64, @intCast(b - '0'));
            in_number = true;
        } else if (in_number) {
            sum += current;
            current = 0;
            in_number = false;
        }
    }
    if (in_number) sum += current;

    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{sum});
    try stdout.flush();
}
