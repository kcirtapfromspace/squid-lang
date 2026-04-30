const std = @import("std");
const testing = std.testing;

// Each test writes its source via `tmp.dir.writeFile`, resolves the absolute path
// via `realPathFile`, then spawns the installed `squidc` binary (its absolute
// path provided via SQUIDC_BIN env var, set by build.zig). Stderr/stdout captures
// are asserted against the locked Phase 4 contract.

fn squidcBinary() []const u8 {
    if (testing.environ.getPosix("SQUIDC_BIN")) |p| return p;
    // Fallback for direct `zig test` invocations from repo root. The build.zig
    // path always sets SQUIDC_BIN, so this is for ad-hoc local runs only.
    return "zig-out/bin/squidc";
}

const Outcome = struct {
    stdout: []u8,
    stderr: []u8,
    exit: u8,

    fn deinit(self: *Outcome, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
};

fn writeSourceAndPath(
    tmp: *std.testing.TmpDir,
    source: []const u8,
    out_path_buf: []u8,
) ![]const u8 {
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "source.sq",
        .data = source,
    });
    // Resolve the canonical absolute path of the temp file so the test does
    // not depend on Zig's tmpDir layout or the CLI test runner's cwd.
    const len = try tmp.dir.realPathFile(testing.io, "source.sq", out_path_buf);
    return out_path_buf[0..len];
}

fn runSquidc(
    allocator: std.mem.Allocator,
    extra_args: []const []const u8,
    source_path: []const u8,
) !Outcome {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.append(allocator, squidcBinary());
    try argv.appendSlice(allocator, extra_args);
    try argv.append(allocator, source_path);

    const result = try std.process.run(allocator, testing.io, .{
        .argv = argv.items,
        .stdout_limit = .limited(256 * 1024),
        .stderr_limit = .limited(256 * 1024),
    });
    return .{
        .stdout = result.stdout,
        .stderr = result.stderr,
        .exit = switch (result.term) {
            .exited => |c| c,
            else => 255,
        },
    };
}

test "squidc check emits NDJSON on stderr by default for hello.sq effect error" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn fetch(url: str) !net -> str {
        \\    return get(url)
        \\}
        \\fn broken(a: i64) -> i64 {
        \\    let _ = get("https://example.com")
        \\    return a
        \\}
        \\fn main() -> i64 { return broken(1) }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);

    // One NDJSON line, terminated by \n.
    const lines = std.mem.count(u8, outcome.stderr, "\n");
    try testing.expectEqual(@as(usize, 1), lines);

    // Spot-check schema fields appear in locked order.
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"severity\":\"error\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"effect\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"EFF_MISSING_EFFECT\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"kind\":\"missing_effect\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"effect\":\"net\"") != null);
}

test "squidc check --format=text preserves Phase 3 text diagnostic on stderr" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn broken(a: i64) -> i64 {
        \\    let _ = get("https://example.com")
        \\    return a
        \\}
        \\fn main() -> i64 { return broken(1) }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=text" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);

    // Text format starts with the locked Phase 3 wording.
    try testing.expect(std.mem.startsWith(u8, outcome.stderr, "effect error: missing_effect !net in fn `broken`"));
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "  call site:") != null);
}

test "squidc check (default JSON) is silent on a clean module" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn add(a: i64, b: i64) -> i64 { return a + b }
        \\fn main() -> i64 { return add(1, 2) }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc check JSON for type_mismatch carries expected/actual fields" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return true }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"type\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"expected\":\"i64\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"actual\":\"bool\"") != null);
}

test "squidc check JSON emits one line per error, in checker order" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    // Two type errors: undefined_function, then return_type_mismatch (different fns).
    const source =
        \\fn one() -> i64 { return missing(1) }
        \\fn two() -> i64 { return true }
        \\fn main() -> i64 { return one() + two() }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    const lines = std.mem.count(u8, outcome.stderr, "\n");
    try testing.expect(lines >= 2);

    // First diagnostic in `one` is undefined_function, second in `two` is
    // return_type_mismatch. Both must appear in that order.
    const undef_idx = std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_UNDEFINED_FUNCTION\"") orelse return error.MissingUndefinedFunction;
    const ret_idx = std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"") orelse return error.MissingReturnTypeMismatch;
    try testing.expect(undef_idx < ret_idx);
}

test "squidc check JSON for non_exhaustive_match includes enum and missing_variant fields" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\enum Color { red, green, blue }
        \\fn main() -> i64 {
        \\    let c = Color.red
        \\    return match c { Color.red => 1 }
        \\}
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_NON_EXHAUSTIVE_MATCH\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"enum\":\"Color\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"missing_variant\":\"green\"") != null);
}

test "squidc check JSON for pattern_arity_mismatch carries enum and variant fields" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\enum Color { red, green, blue }
        \\fn pick(c: Color) -> i64 {
        \\    return match c {
        \\        Color.red(x) => 1,
        \\        Color.green => 2,
        \\        Color.blue => 3,
        \\    }
        \\}
        \\fn main() -> i64 { return pick(Color.red) }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_PATTERN_ARITY_MISMATCH\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"enum\":\"Color\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"variant\":\"red\"") != null);
}

test "squidc check JSON for parse error" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main i64 { return 0 }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"parse\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"PRS_") != null);
}

test "squidc check JSON for lex error (unterminated string)" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { let s = "hi
        \\    return 0
        \\}
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"lex\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"LEX_") != null);
}

test "squidc run rejects --format with usage exit 2" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return 0 }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "run", "--format=json" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 2), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "usage:") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "squidc check [--format=json|text] <file.sq>") != null);
}

test "squidc check --format= empty value rejected with usage" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return 0 }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 2), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "usage:") != null);
}

test "squidc check --format=xml rejected with usage" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return 0 }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=xml" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 2), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "usage:") != null);
}

test "squidc check JSON for unknown_effect carries effect field" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn helper() !nrt -> i64 { return 0 }
        \\fn main() -> i64 { return helper() }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"effect\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"EFF_UNKNOWN_EFFECT\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"effect\":\"nrt\"") != null);
}

test "squidc check JSON for duplicate_effect carries effect field" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn fetch(url: str) !net !net -> str { return get(url) }
        \\fn main() -> i64 { return 0 }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"EFF_DUPLICATE_EFFECT\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"effect\":\"net\"") != null);
}

test "squidc check JSON for invalid_escape carries escape field" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 {
        \\    let s = "bad\q"
        \\    return 0
        \\}
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"LEX_INVALID_ESCAPE\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"escape\":\"\\\\q\"") != null);
}

test "squidc check JSON for integer_too_large carries literal field" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return 9223372036854775808 }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"PRS_INTEGER_TOO_LARGE\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"literal\":\"9223372036854775808\"") != null);
}
