const std = @import("std");
pub fn main(init: std.process.Init) !void {
    try @import("stream.zig").run(init, solve);
}
fn solve(data: []const u8, _: std.mem.Allocator, out: *std.Io.Writer) !void {
    var table: [256]u8 = @splat(0);
    for ("ACGTUMRWSYKVHDBN", "TGCAAKYWSRMBDHVN") |a, b| {
        table[a] = b;
        table[std.ascii.toLower(a)] = b;
    }
    var records = std.mem.tokenizeScalar(u8, data, '>');
    while (records.next()) |record| {
        const start = std.mem.indexOfScalar(u8, record, 10).?;
        try out.print(">{s}\n", .{record[0..start]});
        var i = record.len;
        var n: usize = 0;
        while (i > start + 1) {
            i -= 1;
            if (record[i] == 10) continue;
            try out.writeByte(table[record[i]]);
            n += 1;
            if (n % 60 == 0) try out.writeByte(10);
        }
        if (n % 60 != 0) try out.writeByte(10);
    }
}
