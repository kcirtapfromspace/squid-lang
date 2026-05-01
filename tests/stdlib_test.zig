const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

fn parseAndCheck(allocator: std.mem.Allocator, source: []const u8) !struct {
    parse_result: squid.ParseResult,
    check_result: squid.StaticCheckResult,

    fn deinit(self: *@This()) void {
        self.check_result.deinit();
        self.parse_result.deinit();
    }
} {
    var lex_result = try squid.tokenize(allocator, source);
    defer lex_result.deinit(allocator);
    try testing.expectEqual(@as(usize, 0), lex_result.errors.len);

    var parse_result = try squid.parse(allocator, source, lex_result.tokens);
    errdefer parse_result.deinit();
    try testing.expectEqual(@as(usize, 0), parse_result.errors.len);

    var check_result = try squid.check(allocator, &parse_result.module);
    errdefer check_result.deinit();
    return .{ .parse_result = parse_result, .check_result = check_result };
}

fn runSourceWithIo(io: std.Io, allocator: std.mem.Allocator, source: []const u8) !squid.RunResult {
    var parsed = try parseAndCheck(allocator, source);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 0), parsed.check_result.type_errors.len);
    try testing.expectEqual(@as(usize, 0), parsed.check_result.effect_errors.len);
    return squid.runWithIo(io, allocator, &parsed.parse_result.module);
}

fn expectOk(source: []const u8, expected: i64) !void {
    const result = try runSourceWithIo(.failing, testing.allocator, source);
    switch (result) {
        .ok => |v| try testing.expectEqual(expected, v),
        .runtime_error => return error.UnexpectedRuntimeError,
    }
}

test "stdlib builtin table has locked allocator signatures" {
    const c_allocator = squid.lookup("c_allocator") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), c_allocator.params.len);
    try testing.expectEqual(squid.BuiltinTypeRef.allocator_, c_allocator.return_type);

    const read_file = squid.lookup("read_file") orelse return error.MissingBuiltin;
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{ .allocator_, .str_ }, read_file.params);
    try testing.expectEqual(squid.BuiltinTypeRef.str_, read_file.return_type);
    try testing.expect(read_file.effects.contains(.fs));
    try testing.expect(read_file.effects.contains(.alloc));
}

test "allocator type formats as lowercase primitive" {
    const source =
        \\fn needs(a: allocator) -> i64 { return 0 }
        \\fn main() -> i64 { return needs(1) }
    ;
    var parsed = try parseAndCheck(testing.allocator, source);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 1), parsed.check_result.type_errors.len);
    const err = parsed.check_result.type_errors[0];
    switch (err) {
        .type_mismatch => |x| {
            var out: std.Io.Writer.Allocating = .init(testing.allocator);
            defer out.deinit();
            try squid.formatType(x.expected, &parsed.parse_result.module, &out.writer);
            const bytes = try out.toOwnedSlice();
            defer testing.allocator.free(bytes);
            try testing.expectEqualStrings("allocator", bytes);
        },
        else => return error.UnexpectedTypeError,
    }
}

test "pure string stdlib operations run without effects" {
    try expectOk(
        \\fn main() -> i64 {
        \\    return str_len("abc") + str_at("abc", 0)
        \\}
    , 100);
}

test "allocating string stdlib roundtrip frees explicitly" {
    try expectOk(
        \\fn main() !alloc -> i64 {
        \\    let a = c_allocator()
        \\    let left = int_to_str(a, 12)
        \\    let both = str_concat(a, left, "34")
        \\    let mid = str_slice(a, both, 1, 3)
        \\    let ok = mid == "23"
        \\    str_free(a, mid)
        \\    str_free(a, both)
        \\    str_free(a, left)
        \\    if ok { return 1 }
        \\    return 0
        \\}
    , 1);
}

test "read_file returns bytes allocated from passed allocator" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "fixture.txt", .data = "hello" });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "fixture.txt", &path_buf);
    const path = path_buf[0..path_len];
    const source = try std.fmt.allocPrint(testing.allocator,
        \\fn main() !fs !alloc -> i64 {{
        \\    let a = c_allocator()
        \\    let s = read_file(a, "{s}")
        \\    let n = str_at(s, 4)
        \\    str_free(a, s)
        \\    return n
        \\}}
        \\
    , .{path});
    defer testing.allocator.free(source);
    const result = try runSourceWithIo(testing.io, testing.allocator, source);
    switch (result) {
        .ok => |v| try testing.expectEqual(@as(i64, 111), v),
        .runtime_error => return error.UnexpectedRuntimeError,
    }
}

test "read_file missing path reports fs_error runtime kind" {
    const path = "/tmp/squid-stdlib-test-missing-file.txt";
    std.Io.Dir.cwd().deleteFile(testing.io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    const source = try std.fmt.allocPrint(testing.allocator,
        \\fn main() !fs !alloc -> i64 {{
        \\    let s = read_file(c_allocator(), "{s}")
        \\    return str_len(s)
        \\}}
        \\
    , .{path});
    defer testing.allocator.free(source);
    const result = try runSourceWithIo(testing.io, testing.allocator, source);
    switch (result) {
        .ok => return error.ExpectedRuntimeError,
        .runtime_error => |e| {
            try testing.expectEqual(squid.RuntimeErrorKind.fs_error, e.kind);
            try testing.expect(e.fs_error_message != null);
            try testing.expectEqualStrings("No such file or directory", e.fs_error_message.?);
        },
    }
}
