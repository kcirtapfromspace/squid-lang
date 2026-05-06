const std = @import("std");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const RunOutcome = struct {
    stdout: []u8,
    stderr: []u8,
    exit: u8,

    pub fn deinit(self: *RunOutcome, alloc: Allocator) void {
        alloc.free(self.stdout);
        alloc.free(self.stderr);
        self.* = undefined;
    }
};

pub fn runSquidSubprocess(alloc: Allocator, io: Io, source: []const u8) !RunOutcome {
    return runSquidSourceSubprocess(alloc, io, "run", source);
}

pub fn runSquidCheckSubprocess(alloc: Allocator, io: Io, source: []const u8) !RunOutcome {
    return runSquidSourceSubprocess(alloc, io, "check", source);
}

fn runSquidSourceSubprocess(alloc: Allocator, io: Io, command: []const u8, source: []const u8) !RunOutcome {
    const tmp_path = try tempSourcePath(alloc, io);
    defer alloc.free(tmp_path);
    defer Io.Dir.cwd().deleteFile(io, tmp_path) catch {};

    try Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = source });
    return runSquidFileSubprocess(alloc, io, command, tmp_path);
}

fn runSquidFileSubprocess(alloc: Allocator, io: Io, command: []const u8, path: []const u8) !RunOutcome {
    const squidc = try squidcBinary(alloc);
    defer alloc.free(squidc);

    const result = try std.process.run(alloc, io, .{
        .argv = &.{ squidc, command, path },
        .stdout_limit = .limited(256 * 1024),
        .stderr_limit = .limited(256 * 1024),
    });
    return .{
        .stdout = result.stdout,
        .stderr = result.stderr,
        .exit = switch (result.term) {
            .exited => |code| code,
            else => 255,
        },
    };
}

fn squidcBinary(alloc: Allocator) ![]u8 {
    if (std.c.getenv("SQUIDC_BIN")) |path_z| return alloc.dupe(u8, std.mem.span(path_z));
    return alloc.dupe(u8, "zig-out/bin/squidc");
}

fn tempSourcePath(alloc: Allocator, io: Io) ![]u8 {
    const stamp = Io.Timestamp.now(io, .awake).nanoseconds;
    return std.fmt.allocPrint(alloc, "/tmp/squid-llm-{d}.sq", .{stamp});
}

test "run outcome captures stdout stderr and exit" {
    const source =
        \\fn main() !io -> i64 {
        \\    print("hello")
        \\    return 0
        \\}
    ;
    var outcome = try runSquidSubprocess(std.testing.allocator, std.testing.io, source);
    defer outcome.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u8, 0), outcome.exit);
    try std.testing.expectEqualStrings("hello\n0\n", outcome.stdout);
    try std.testing.expectEqualStrings("", outcome.stderr);
}

test "run outcome captures runtime stderr and nonzero exit" {
    const source =
        \\fn main() -> i64 {
        \\    return str_at("abc", 9)
        \\}
    ;
    var outcome = try runSquidSubprocess(std.testing.allocator, std.testing.io, source);
    defer outcome.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u8, 1), outcome.exit);
    try std.testing.expectEqualStrings("", outcome.stdout);
    try std.testing.expect(std.mem.indexOf(u8, outcome.stderr, "runtime error: str_at oob") != null);
}
