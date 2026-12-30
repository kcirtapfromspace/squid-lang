const std = @import("std");
const flate = std.compress.flate;

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    var ib: [16384]u8 = undefined;
    var ob: [16384]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(init.io, &ib);
    var output = std.Io.File.stdout().writerStreaming(init.io, &ob);
    var window: [flate.max_window_len]u8 = undefined;
    if (args[1][0] == 'c') {
        var enc = try flate.Compress.init(&output.interface, &window, .gzip, .default);
        _ = try input.interface.streamRemaining(&enc.writer);
        try enc.finish();
    } else {
        var dec = flate.Decompress.init(&input.interface, .gzip, &window);
        _ = try dec.reader.streamRemaining(&output.interface);
    }
    try output.interface.flush();
}
