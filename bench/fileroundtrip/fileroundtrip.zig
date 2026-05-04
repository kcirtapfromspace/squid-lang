const std = @import("std");

fn fnv1a32(bytes: []const u8) u32 {
    var h: u32 = 2166136261;
    for (bytes) |b| {
        h ^= @as(u32, b);
        h *%= 16777619;
    }
    return h;
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const source = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/fileroundtrip/input.txt", allocator, .limited(std.math.maxInt(usize)));
    defer allocator.free(source);

    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = ".zig-cache/bench/fileroundtrip.tmp", .data = source });

    const roundtrip = try std.Io.Dir.cwd().readFileAlloc(init.io, ".zig-cache/bench/fileroundtrip.tmp", allocator, .limited(std.math.maxInt(usize)));
    defer allocator.free(roundtrip);

    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{fnv1a32(roundtrip)});
    try stdout.flush();
}
