// Zig's standard library. It has no regular expressions.
const std = @import("std");
const Io = std.Io;

fn trial(io: Io, gpa: std.mem.Allocator, out: *Io.Writer, args: []const [:0]const u8) !void {
    const what, const file = .{ args[1], args[2] };
    const eql = std.mem.eql;
    if (eql(u8, what, "serve")) return serve(io, gpa, try std.fmt.parseInt(u16, file, 10));
    var buffer: [65536]u8 = undefined;
    var f = try Io.Dir.cwd().openFile(io, file, .{});
    defer f.close(io);
    var reader = f.reader(io, &buffer);
    if (eql(u8, what, "json")) {
        _ = try std.json.parseFromSlice(std.json.Value, gpa, try reader.interface.allocRemaining(gpa, .unlimited), .{});
        try out.writeAll("taken\n");
    } else if (eql(u8, what, "gunzip")) {
        const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
        var gz: std.compress.flate.Decompress = .init(&reader.interface, .gzip, window);
        try out.print("{d} bytes\n", .{(try gz.reader.allocRemaining(gpa, .unlimited)).len});
    } else if (eql(u8, what, "unzip")) {
        try std.zip.extract(try Io.Dir.cwd().createDirPathOpen(io, args[3], .{}), &reader, .{});
        try out.writeAll("unpacked\n");
    } else if (eql(u8, what, "untar")) {
        try std.tar.extract(io, try Io.Dir.cwd().createDirPathOpen(io, args[3], .{}), &reader.interface, .{});
        try out.writeAll("unpacked\n");
    } else if (eql(u8, what, "keys")) {
        const b = try reader.interface.allocRemaining(gpa, .unlimited);
        const start = Io.Clock.Timestamp.now(io, .awake);
        var seen: std.StringHashMap(bool) = .init(gpa);
        var i: usize = 0;
        while (i + 16 <= b.len) : (i += 16) try seen.put(b[i..][0..16], true);
        const ns: f64 = @floatFromInt(start.untilNow(io).raw.nanoseconds);
        try out.print("{d} {d}\n", .{ seen.count(), ns / 1e9 });
    } else if (eql(u8, what, "collide")) {
        // The attacker's side: keys whose hashes agree in the low 16 bits. StringHashMap always starts from seed 0.
        var n: u64 = 0;
        var found: usize = 0;
        while (found < 20000) : (n += 1) {
            var key: [16]u8 = @splat('k');
            std.mem.writeInt(u64, key[8..], n, .little);
            if (std.hash.Wyhash.hash(0, &key) & 0xffff != 0) continue;
            try out.writeAll(&key);
            found += 1;
        }
    } else return error.UnknownTrial;
}

fn serve(io: Io, gpa: std.mem.Allocator, port: u16) !void {
    var address: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    var server = try address.listen(io, .{ .reuse_address = true });
    while (true) {
        const stream = try server.accept(io);
        defer stream.close(io);
        answer(io, gpa, stream) catch {};
    }
}

fn answer(io: Io, gpa: std.mem.Allocator, stream: Io.net.Stream) !void {
    var in: [16384]u8 = undefined;
    var o: [4096]u8 = undefined;
    var body: [4096]u8 = undefined;
    var r = stream.reader(io, &in);
    var w = stream.writer(io, &o);
    var http: std.http.Server = .init(&r.interface, &w.interface);
    while (true) {
        var request = http.receiveHead() catch |e| {
            if (e != error.HttpConnectionClosing) try w.interface.writeAll("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return w.interface.flush();
        };
        const path = try gpa.dupe(u8, request.head.target);
        const got = (try (try request.readerExpectContinue(&body)).allocRemaining(gpa, .unlimited)).len;
        try request.respond(try std.fmt.allocPrint(gpa, "path={s} body={d}\n", .{ path, got }), .{});
        if (!request.head.keep_alive) return;
    }
}

pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var w = Io.File.stdout().writer(init.io, &buffer);
    const gpa = init.arena.allocator();
    trial(init.io, gpa, &w.interface, try init.minimal.args.toSlice(gpa)) catch |e| {
        try w.interface.print("refused: {t}\n", .{e});
        try w.interface.flush();
        std.process.exit(3);
    };
    try w.interface.flush();
}
