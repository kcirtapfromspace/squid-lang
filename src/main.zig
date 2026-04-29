const std = @import("std");
const Io = std.Io;
const squid = @import("squid");

const fatal = std.process.fatal;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    if (args.len < 2) usageAndExit();

    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "lex")) {
        if (args.len < 3) usageAndExit();
        try cmdLex(io, init.gpa, args[2]);
        return;
    }
    usageAndExit();
}

fn usageAndExit() noreturn {
    std.log.err("usage: squidc lex <file.sq>", .{});
    std.process.exit(2);
}

fn cmdLex(io: Io, gpa: std.mem.Allocator, path: []const u8) !void {
    const source = Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(std.math.maxInt(u32))) catch |err|
        fatal("cannot read {s}: {t}", .{ path, err });
    defer gpa.free(source);

    var result = try squid.tokenize(gpa, source);
    defer result.deinit(gpa);

    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_writer.interface;

    for (result.tokens) |t| {
        const slice = source[t.span.start..t.span.end];
        try stdout.print("{s}\t{d}..{d}\t", .{ @tagName(t.kind), t.span.start, t.span.end });
        try writeEscaped(stdout, slice);
        try stdout.writeByte('\n');
    }
    try stdout.flush();

    if (result.errors.len > 0) {
        for (result.errors) |e| {
            std.log.err("{s} at {d}..{d}", .{ @tagName(e.kind), e.span.start, e.span.end });
        }
        std.process.exit(1);
    }
}

fn writeEscaped(w: *Io.Writer, slice: []const u8) !void {
    for (slice) |b| {
        switch (b) {
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => try w.writeByte(b),
        }
    }
}
