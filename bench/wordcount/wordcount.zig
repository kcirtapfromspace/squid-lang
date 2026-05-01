const std = @import("std");

fn isSep(b: u8) bool {
    return b == ' ' or b == '\n';
}

pub fn main(init: std.process.Init) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, "bench/wordcount/fixture.txt", std.heap.page_allocator, .limited(std.math.maxInt(usize)));
    defer std.heap.page_allocator.free(bytes);

    var count: i64 = 0;
    var in_word = false;
    for (bytes) |b| {
        if (isSep(b)) {
            if (in_word) {
                count += 1;
                in_word = false;
            }
        } else if (!in_word) {
            in_word = true;
        }
    }
    if (in_word) count += 1;

    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{count});
    try stdout.flush();
}
