const std = @import("std");
const testing = std.testing;
const build_options = @import("build_options");

const Outcome = struct {
    stdout: []u8,
    stderr: []u8,
    exit: u8,

    fn deinit(self: *Outcome, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
};

fn squidcBinary() []const u8 {
    return testing.environ.getPosix("SQUIDC_BIN") orelse "zig-out/bin/squidc";
}

fn runArgv(allocator: std.mem.Allocator, argv: []const []const u8) !Outcome {
    const result = try std.process.run(allocator, testing.io, .{
        .argv = argv,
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

fn writeTempSource(tmp: *std.testing.TmpDir, source: []const u8, path_buf: []u8) ![]const u8 {
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "source.sq", .data = source });
    const len = try tmp.dir.realPathFile(testing.io, "source.sq", path_buf);
    return path_buf[0..len];
}

fn expectBadJson(outcome: Outcome, code: []const u8) !void {
    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, code) != null);
}

test "cli surface: lex good and bad" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;
    const good = try writeTempSource(&tmp, "fn main() -> i64 { return 0 }\n", &path_buf);
    var ok = try runArgv(testing.allocator, &.{ squidcBinary(), "lex", good });
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), ok.exit);
    try testing.expect(std.mem.indexOf(u8, ok.stdout, "kw_fn") != null);

    const bad = try writeTempSource(&tmp, "fn main() -> i64 { return @ }\n", &path_buf);
    var err = try runArgv(testing.allocator, &.{ squidcBinary(), "lex", bad });
    defer err.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 1), err.exit);
    try testing.expect(std.mem.indexOf(u8, err.stderr, "lex error: invalid_char") != null);
}

test "cli surface: parse good and bad" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;
    const good = try writeTempSource(&tmp, "fn main() -> i64 { return 0 }\n", &path_buf);
    var ok = try runArgv(testing.allocator, &.{ squidcBinary(), "parse", good });
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), ok.exit);
    try testing.expect(std.mem.indexOf(u8, ok.stdout, "(module") != null);

    const bad = try writeTempSource(&tmp, "fn () -> i64 { return 0 }\n", &path_buf);
    var err = try runArgv(testing.allocator, &.{ squidcBinary(), "parse", bad });
    defer err.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 1), err.exit);
    try testing.expect(std.mem.indexOf(u8, err.stderr, "parse error:") != null);
}

test "cli surface: check good and bad JSON" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;
    const good = try writeTempSource(&tmp, "fn main() -> i64 { return 0 }\n", &path_buf);
    var ok = try runArgv(testing.allocator, &.{ squidcBinary(), "check", "--format=json", good });
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), ok.exit);
    try testing.expectEqualStrings("", ok.stdout);
    try testing.expectEqualStrings("", ok.stderr);

    const bad = try writeTempSource(&tmp, "fn main() -> i64 { return true }\n", &path_buf);
    var err = try runArgv(testing.allocator, &.{ squidcBinary(), "check", "--format=json", bad });
    defer err.deinit(testing.allocator);
    try expectBadJson(err, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"");
}

test "cli surface: fmt good and bad" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;
    const good = try writeTempSource(&tmp, "fn main()->i64{return 0}\n", &path_buf);
    var ok = try runArgv(testing.allocator, &.{ squidcBinary(), "fmt", good });
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), ok.exit);
    try testing.expect(std.mem.indexOf(u8, ok.stdout, "fn main() -> i64") != null);

    const bad = try writeTempSource(&tmp, "fn () -> i64 { return 0 }\n", &path_buf);
    var err = try runArgv(testing.allocator, &.{ squidcBinary(), "fmt", bad });
    defer err.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 1), err.exit);
    try testing.expectEqualStrings("", err.stdout);
    try testing.expect(std.mem.indexOf(u8, err.stderr, "cannot format file with parse errors") != null);
}

test "cli surface: compile good or build-gated and bad" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;
    const good = try writeTempSource(&tmp, "fn main() -> i64 { return 0 }\n", &path_buf);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.ll", .data = "" });
    var out_buf: [1024]u8 = undefined;
    const out_len = try tmp.dir.realPathFile(testing.io, "out.ll", &out_buf);
    var ok = try runArgv(testing.allocator, &.{ squidcBinary(), "compile", "--format=json", good, "-o", out_buf[0..out_len] });
    defer ok.deinit(testing.allocator);
    if (build_options.with_llvm) {
        try testing.expectEqual(@as(u8, 0), ok.exit);
        try testing.expectEqualStrings("", ok.stderr);
    } else {
        try expectBadJson(ok, "\"code\":\"CGN_BACKEND_DISABLED\"");
    }

    const bad = try writeTempSource(&tmp, "fn main() -> i64 { return true }\n", &path_buf);
    var err = try runArgv(testing.allocator, &.{ squidcBinary(), "compile", "--format=json", bad, "-o", out_buf[0..out_len] });
    defer err.deinit(testing.allocator);
    try expectBadJson(err, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"");
}

test "cli surface: emit-c good and bad" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;
    const good = try writeTempSource(&tmp, "fn main() -> i64 { return 0 }\n", &path_buf);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.c", .data = "" });
    var out_buf: [1024]u8 = undefined;
    const out_len = try tmp.dir.realPathFile(testing.io, "out.c", &out_buf);
    var ok = try runArgv(testing.allocator, &.{ squidcBinary(), "emit-c", "--format=json", good, "-o", out_buf[0..out_len] });
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), ok.exit);
    try testing.expectEqualStrings("", ok.stderr);

    const bad = try writeTempSource(&tmp, "fn main() -> i64 { return true }\n", &path_buf);
    var err = try runArgv(testing.allocator, &.{ squidcBinary(), "emit-c", "--format=json", bad, "-o", out_buf[0..out_len] });
    defer err.deinit(testing.allocator);
    try expectBadJson(err, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"");
}

test "cli surface: run good and bad" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;
    const good = try writeTempSource(&tmp, "fn main() -> i64 { return 42 }\n", &path_buf);
    var ok = try runArgv(testing.allocator, &.{ squidcBinary(), "run", good });
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), ok.exit);
    try testing.expectEqualStrings("42\n", ok.stdout);

    const bad = try writeTempSource(&tmp, "fn main() -> i64 { let x = 1 / 0\nreturn x }\n", &path_buf);
    var err = try runArgv(testing.allocator, &.{ squidcBinary(), "run", bad });
    defer err.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 1), err.exit);
    try testing.expect(std.mem.indexOf(u8, err.stderr, "runtime error: divide_by_zero") != null);
}

fn framed(allocator: std.mem.Allocator, body: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "Content-Length: {d}\r\n\r\n{s}", .{ body.len, body });
}

fn runLspScript(allocator: std.mem.Allocator, script: []const u8) !Outcome {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "in", .data = script });
    var input = try tmp.dir.openFile(testing.io, "in", .{ .mode = .read_only });
    defer input.close(testing.io);
    var child = try std.process.spawn(testing.io, .{
        .argv = &.{ squidcBinary(), "lsp" },
        .stdin = .{ .file = input },
        .stdout = .pipe,
        .stderr = .pipe,
    });
    var stdout_buf: [4096]u8 = undefined;
    var stderr_buf: [4096]u8 = undefined;
    var stdout_reader = child.stdout.?.reader(testing.io, &stdout_buf);
    var stderr_reader = child.stderr.?.reader(testing.io, &stderr_buf);
    const stdout = try stdout_reader.interface.allocRemaining(allocator, .limited(256 * 1024));
    errdefer allocator.free(stdout);
    const stderr = try stderr_reader.interface.allocRemaining(allocator, .limited(256 * 1024));
    errdefer allocator.free(stderr);
    const term = try child.wait(testing.io);
    return .{ .stdout = stdout, .stderr = stderr, .exit = switch (term) { .exited => |code| code, else => 255 } };
}

test "cli surface: lsp good and bad lifecycle" {
    const init = try framed(testing.allocator, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}");
    defer testing.allocator.free(init);
    const shutdown = try framed(testing.allocator, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"shutdown\"}");
    defer testing.allocator.free(shutdown);
    const exit = try framed(testing.allocator, "{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}");
    defer testing.allocator.free(exit);
    const good_script = try std.mem.concat(testing.allocator, u8, &.{ init, shutdown, exit });
    defer testing.allocator.free(good_script);
    var ok = try runLspScript(testing.allocator, good_script);
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), ok.exit);
    try testing.expect(std.mem.indexOf(u8, ok.stdout, "\"id\":1") != null);

    var bad = try runLspScript(testing.allocator, init);
    defer bad.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 1), bad.exit);
}

test "cli surface: llm-bench good and bad" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;
    const good = try writeTempSource(&tmp, "fn main() -> i64 { return 0 }\n", &path_buf);
    var ok = try runArgv(testing.allocator, &.{ squidcBinary(), "llm-bench", "--metric=ssc", good });
    defer ok.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 0), ok.exit);
    try testing.expect(std.mem.indexOf(u8, ok.stdout, "metric\tlang\titem\tscore") != null);
    try testing.expect(std.mem.indexOf(u8, ok.stderr, "experimental") != null);

    var err = try runArgv(testing.allocator, &.{ squidcBinary(), "llm-bench", "--metric=nope", good });
    defer err.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 2), err.exit);
    try testing.expect(std.mem.indexOf(u8, err.stderr, "usage: squidc llm-bench") != null);
}
