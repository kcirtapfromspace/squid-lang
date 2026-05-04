const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/fnv1a/input.txt", allocator, .limited(std.math.maxInt(usize)));
    defer allocator.free(bytes);

    var h: u32 = 2166136261;
    for (bytes) |b| {
        h ^= @as(u32, b);
        h *%= 16777619;
    }

    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{h});
    try stdout.flush();
}
