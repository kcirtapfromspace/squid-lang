const std = @import("std");
const testing = std.testing;
const build_options = @import("build_options");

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

fn squidRoot() []const u8 {
    return testing.environ.getPosix("SQUID_ROOT") orelse ".";
}

fn expectedExternFixtureCode(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "empty_lib.sq")) return "PRS_EXPECTED_IMPORT_PATH";
    if (std.mem.eql(u8, name, "enum_with_ptr_no_eq.sq")) return "TYP_EQ_UNSUPPORTED_TYPE";
    if (std.mem.eql(u8, name, "generic_eq_ptr_contract.sq")) return "TYP_EQ_UNSUPPORTED_TYPE";
    if (std.mem.eql(u8, name, "generic_eq_ptr_inst.sq")) return "TYP_EQ_UNSUPPORTED_TYPE";
    if (std.mem.startsWith(u8, name, "marshal_reject_")) return "TYP_FFI_TYPE_NOT_MARSHALABLE";
    if (std.mem.eql(u8, name, "missing_ffi_caller.sq")) return "EFF_MISSING_EFFECT";
    if (std.mem.eql(u8, name, "missing_ffi_decl.sq")) return "EFF_MISSING_EFFECT";
    return null;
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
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

test "squidc llm-bench emits SSC TSV" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 {
        \\    return 0
        \\}
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "llm-bench", "--metric=ssc" }, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stdout, "metric\tlang\titem\tscore\n") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stdout, "ssc\tsquid\tmain\t1.000\n") != null);
    try testing.expectEqual(@as(usize, 0), outcome.stderr.len);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc check exercises every extern fixture" {
    const allocator = testing.allocator;
    const dir_path = try std.fs.path.join(allocator, &.{ squidRoot(), "tests", "cases", "extern" });
    defer allocator.free(dir_path);

    var dir = try std.Io.Dir.cwd().openDir(testing.io, dir_path, .{ .iterate = true });
    defer dir.close(testing.io);

    var seen: usize = 0;
    var iter = dir.iterate();
    while (try iter.next(testing.io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".sq")) continue;
        seen += 1;

        const fixture_path = try std.fs.path.join(allocator, &.{ dir_path, entry.name });
        defer allocator.free(fixture_path);

        var outcome = try runSquidc(allocator, &.{"check"}, fixture_path);
        defer outcome.deinit(allocator);

        if (expectedExternFixtureCode(entry.name)) |code| {
            if (outcome.exit == 0) {
                std.debug.print("extern fixture {s} unexpectedly passed\n", .{entry.name});
                return error.ExpectedExternFixtureFailure;
            }
            if (std.mem.indexOf(u8, outcome.stderr, code) == null) {
                std.debug.print("extern fixture {s} missing diagnostic code {s}; stderr={s}\n", .{ entry.name, code, outcome.stderr });
                return error.MissingExternFixtureDiagnostic;
            }
        } else {
            if (outcome.exit != 0) {
                std.debug.print("extern fixture {s} unexpectedly failed: stderr={s}\n", .{ entry.name, outcome.stderr });
                return error.UnexpectedExternFixtureFailure;
            }
            try testing.expectEqualStrings("", outcome.stderr);
        }
    }
    try testing.expect(seen >= 1);
}

test "squidc check loads direct import graph" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "lib.sq", .data = "fn answer() -> i64 { return 42 }\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.sq", .data = "import \"./lib\"\nfn main() -> i64 { return answer() }\n" });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "main.sq", &path_buf);
    const path = path_buf[0..path_len];

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc run loads direct import graph" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "lib.sq", .data = "fn answer() -> i64 { return 42 }\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.sq", .data = "import \"./lib\"\nfn main() -> i64 { return answer() }\n" });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "main.sq", &path_buf);
    const path = path_buf[0..path_len];

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("42\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc compile loads direct import graph before backend handoff" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "lib.sq", .data = "fn answer() -> i64 { return 42 }\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.sq", .data = "import \"./lib\"\nfn main() -> i64 { return answer() }\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.ll", .data = "" });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "main.sq", &path_buf);
    const path = path_buf[0..path_len];
    var out_buf: [1024]u8 = undefined;
    const out_len = try tmp.dir.realPathFile(testing.io, "out.ll", &out_buf);
    const out_path = out_buf[0..out_len];

    var outcome = try runSquidc(allocator, &.{ "compile", "-o", out_path }, path);
    defer outcome.deinit(allocator);

    if (build_options.with_llvm) {
        try testing.expectEqual(@as(u8, 0), outcome.exit);
        try testing.expectEqualStrings("", outcome.stdout);
        try testing.expectEqualStrings("", outcome.stderr);
        const ir = try tmp.dir.readFileAlloc(testing.io, "out.ll", allocator, .limited(1024 * 1024));
        defer allocator.free(ir);
        try testing.expect(std.mem.indexOf(u8, ir, "@sq_main") != null);
    } else {
        try testing.expectEqual(@as(u8, 1), outcome.exit);
        try testing.expectEqualStrings("", outcome.stdout);
        try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"CGN_BACKEND_DISABLED\"") != null);
    }
}

test "squidc emit-c writes default .c output path" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return 42 }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"emit-c"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);

    const out_path = try std.fmt.allocPrint(allocator, "{s}.c", .{path[0 .. path.len - 3]});
    defer allocator.free(out_path);
    try std.Io.Dir.accessAbsolute(testing.io, out_path, .{});
}

test "squidc emit-c honors -o output path" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return 42 }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "custom.c", .data = "" });
    var out_buf: [1024]u8 = undefined;
    const out_len = try tmp.dir.realPathFile(testing.io, "custom.c", &out_buf);
    const out_path = out_buf[0..out_len];

    var outcome = try runSquidc(allocator, &.{ "emit-c", "-o", out_path }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
    const c_source = try tmp.dir.readFileAlloc(testing.io, "custom.c", allocator, .limited(1024 * 1024));
    defer allocator.free(c_source);
    try testing.expect(std.mem.indexOf(u8, c_source, "int64_t sq_main(void)") != null);
}

test "squidc emit-c frontend JSON errors match check" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return true }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var check_outcome = try runSquidc(allocator, &.{"check"}, path);
    defer check_outcome.deinit(allocator);
    var emit_outcome = try runSquidc(allocator, &.{"emit-c"}, path);
    defer emit_outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), check_outcome.exit);
    try testing.expectEqual(@as(u8, 1), emit_outcome.exit);
    try testing.expectEqualStrings(check_outcome.stdout, emit_outcome.stdout);
    try testing.expectEqualStrings(check_outcome.stderr, emit_outcome.stderr);
}

test "squidc fmt keeps imports at top with blank line before fn" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "import\"./lib\"\nfn main()->i64{return 0}\n";
    const expected = "import \"./lib\"\n\nfn main() -> i64 {\n    return 0\n}\n";
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"fmt"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings(expected, outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc check JSON for cross-file TYP_DECL_REDECLARED carries both file ids" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.sq", .data = "fn dup() -> i64 { return 1 }\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "b.sq", .data = "fn dup() -> i64 { return 2 }\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.sq", .data = "import \"./a\"\nimport \"./b\"\nfn main() -> i64 { return dup() }\n" });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "main.sq", &path_buf);
    const path = path_buf[0..path_len];

    var outcome = try runSquidc(allocator, &.{ "check", "--format=json" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_DECL_REDECLARED\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"file\":1") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"file\":2") != null);
    try testing.expect(std.mem.count(u8, outcome.stderr, "\"file\":") >= 2);
}

test "squidc check emits IMP_NOT_FOUND JSON" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "main.sq", .data = "import \"./missing\"\nfn main() -> i64 { return 0 }\n" });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "main.sq", &path_buf);
    const path = path_buf[0..path_len];

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"import\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"IMP_NOT_FOUND\"") != null);
}

test "squidc check emits IMP_CIRCULAR JSON" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.sq", .data = "import \"./b\"\nfn main() -> i64 { return 0 }\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "b.sq", .data = "import \"./a\"\nfn b() -> i64 { return 1 }\n" });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "a.sq", &path_buf);
    const path = path_buf[0..path_len];

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"import\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"IMP_CIRCULAR\"") != null);
}

test "squidc check JSON for cross-file HashMap key includes site_span" {
    const allocator = testing.allocator;
    const fixture_path = try std.fs.path.join(
        allocator,
        &.{
            testing.environ.getPosix("SQUID_ROOT") orelse ".",
            "tests",
            "cases",
            "imports",
            "cross_file_fn_call_hashmap_terminal.sq",
        },
    );
    defer allocator.free(fixture_path);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=json" }, fixture_path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_HASHMAP_UNSUPPORTED_KEY\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"primary\":{\"start\":") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"file\":1,\"label\":\"`HashMap` key type") != null);
    const site_start = std.mem.indexOf(u8, outcome.stderr, "\"site_span\":{") orelse return error.MissingSiteSpan;
    const site_end = std.mem.indexOfPos(u8, outcome.stderr, site_start, "}") orelse return error.MissingSiteSpanEnd;
    try testing.expect(std.mem.indexOf(u8, outcome.stderr[site_start..site_end], "\"file\"") == null);
}

test "squidc check text prefixes imported-file type error" {
    const allocator = testing.allocator;
    const fixture_path = try std.fs.path.join(
        allocator,
        &.{
            testing.environ.getPosix("SQUID_ROOT") orelse ".",
            "tests",
            "cases",
            "imports",
            "cross_file_hashmap_unsupported.sq",
        },
    );
    defer allocator.free(fixture_path);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=text" }, fixture_path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.startsWith(u8, outcome.stderr, "cross_file_hashmap_unsupported_lib.sq: type error: hashmap_unsupported_key"));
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"parse\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"PRS_") != null);
}

test "squidc check JSON for parse error in imported file carries file id" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "main.sq",
        .data = "import \"./lib\"\nfn main() -> i64 { return 0 }\n",
    });
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "lib.sq",
        .data = "fn helper i64 { return 0 }\n",
    });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "main.sq", &path_buf);
    const path = path_buf[0..path_len];

    var outcome = try runSquidc(allocator, &.{ "check", "--format=json" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"parse\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"PRS_") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"primary\":{\"start\":") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"file\":1") != null);
}

test "squidc check JSON for missing generic type-param close" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn id<T(x: T) -> T { return x }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"parse\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"PRS_EXPECTED_RANGLE\"") != null);
}

test "squidc check JSON for uninferred fn type args" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn make_none<T>() -> Option(T) {
        \\    return Option.none
        \\}
        \\fn main() -> i64 {
        \\    let x = make_none()
        \\    return 0
        \\}
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"type\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_CANNOT_INFER_FN_TYPE_ARGS\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"callee\":\"make_none\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"unconstrained\":[\"T\"]") != null);
}

test "squidc check JSON for generic main signature reason" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main<T>() -> i64 {
        \\    return 0
        \\}
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_MAIN_SIGNATURE_INVALID\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"reason\":\"has_type_params\"") != null);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"lex\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"LEX_") != null);
}

test "squidc check JSON marks stdlib reserved redeclaration" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\enum Result(T, E) { ok(T), err(E) }
        \\fn main() -> i64 { return 0 }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_DECL_REDECLARED\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"reserved_by_stdlib\":true") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "first declared here") == null);
}

test "squidc parse: defer emits canonical S-expression" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 {
        \\    defer cleanup()
        \\    return 0
        \\}
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"parse"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stderr);
    try testing.expect(std.mem.indexOf(u8, outcome.stdout, "(defer (call cleanup))") != null);
}

test "squidc parse: synthetic stdlib decls are hidden" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, "", &path_buf);

    var outcome = try runSquidc(allocator, &.{"parse"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("(module)\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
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

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"PRS_INTEGER_TOO_LARGE\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"literal\":\"9223372036854775808\"") != null);
}

// ============================================================================
// Phase 4.5: `squidc fmt` subcommand
// ============================================================================

fn runSquidcStdin(
    allocator: std.mem.Allocator,
    extra_args: []const []const u8,
    stdin_data: []const u8,
) !Outcome {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "in.sq", .data = stdin_data });
    var input_file = try tmp.dir.openFile(testing.io, "in.sq", .{ .mode = .read_only });
    defer input_file.close(testing.io);

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.append(allocator, squidcBinary());
    try argv.appendSlice(allocator, extra_args);

    var child = try std.process.spawn(testing.io, .{
        .argv = argv.items,
        .stdin = .{ .file = input_file },
        .stdout = .pipe,
        .stderr = .pipe,
    });

    var stdout_buf: [4096]u8 = undefined;
    var stderr_buf: [4096]u8 = undefined;
    var stdout_reader = child.stdout.?.reader(testing.io, &stdout_buf);
    var stderr_reader = child.stderr.?.reader(testing.io, &stderr_buf);

    const stdout_data = try stdout_reader.interface.allocRemaining(allocator, .limited(256 * 1024));
    errdefer allocator.free(stdout_data);
    const stderr_data = try stderr_reader.interface.allocRemaining(allocator, .limited(256 * 1024));
    errdefer allocator.free(stderr_data);

    const term = try child.wait(testing.io);
    return .{
        .stdout = stdout_data,
        .stderr = stderr_data,
        .exit = switch (term) {
            .exited => |c| c,
            else => 255,
        },
    };
}

test "squidc fmt writes canonical output to stdout, exit 0" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "fn add(a:i64,b:i64)->i64{return a+b}\n";
    const expected = "fn add(a: i64, b: i64) -> i64 {\n    return a + b\n}\n";

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"fmt"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings(expected, outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc fmt --check on canonical input exits 0 silent" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "fn main() -> i64 {\n    return 0\n}\n";

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "fmt", "--check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc fmt --check on non-canonical input exits 1 silent" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "fn main()->i64{return 0}\n";

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "fmt", "--check" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc fmt --write overwrites file with canonical content" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "fn add(a:i64,b:i64)->i64{return a+b}\n";
    const expected = "fn add(a: i64, b: i64) -> i64 {\n    return a + b\n}\n";

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "fmt", "--write" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);

    // Read the file back; it must now contain the canonical form.
    const written = try tmp.dir.readFileAlloc(testing.io, "source.sq", allocator, .limited(64 * 1024));
    defer allocator.free(written);
    try testing.expectEqualStrings(expected, written);
}

test "squidc fmt --stdin reads stdin and writes canonical to stdout" {
    const allocator = testing.allocator;

    const source = "fn add(a:i64,b:i64)->i64{return a+b}\n";
    const expected = "fn add(a: i64, b: i64) -> i64 {\n    return a + b\n}\n";

    var outcome = try runSquidcStdin(allocator, &.{ "fmt", "--stdin" }, source);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings(expected, outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc fmt on file with parse error exits 1 with text diagnostic on stderr" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    // `fn` without name — guaranteed parse error.
    const source = "fn () -> i64 { return 0 }\n";

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"fmt"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    // Phase 4.5 contract: fmt's diagnostic is text-only, exactly one line.
    try testing.expectEqualStrings("cannot format file with parse errors\n", outcome.stderr);
}

test "squidc fmt rejects --check + --write mode conflict with usage exit 2" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "fn main() -> i64 { return 0 }\n";

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "fmt", "--check", "--write" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 2), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "usage:") != null);
}

test "squidc fmt rejects --stdin with path argument with usage exit 2" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "fn main() -> i64 { return 0 }\n";

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "fmt", "--stdin" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 2), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "usage:") != null);
}

// ============================================================================
// Phase 4.6 — contracts CLI integration
// ============================================================================

test "squidc check JSON for TYP_CONTRACT_NOT_BOOL carries clause_kind + actual" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn bad(n: i64) -> i64
        \\    requires n + 1
        \\{
        \\    return n
        \\}
        \\fn main() -> i64 { return bad(5) }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_CONTRACT_NOT_BOOL\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"clause_kind\":\"requires\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"actual\":\"i64\"") != null);
}

test "squidc check JSON for TYP_CONTRACT_HAS_EFFECTS carries clause_kind + effects" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    // Use a bool-returning helper with !io to isolate the effects diagnostic
    // from the not-bool diagnostic. `print(s)` directly would emit BOTH.
    const source =
        \\fn check(s: str) !io -> bool {
        \\    print(s)
        \\    return true
        \\}
        \\fn bad(s: str) -> i64
        \\    requires check(s)
        \\{
        \\    return 0
        \\}
        \\fn main() -> i64 { return bad("hi") }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_CONTRACT_HAS_EFFECTS\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"clause_kind\":\"requires\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"effects\":[\"io\"]") != null);
    // The not-bool diagnostic must NOT appear (the helper returns bool).
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_CONTRACT_NOT_BOOL\"") == null);
}

test "squidc check JSON for TYP_RESULT_OUTSIDE_ENSURES" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn bad() -> i64
        \\    requires result > 0
        \\{
        \\    return 0
        \\}
        \\fn main() -> i64 { return bad() }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_RESULT_OUTSIDE_ENSURES\"") != null);
}

test "squidc run: contract_violation requires reaches stderr text" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn pos(n: i64) -> i64
        \\    requires n >= 0
        \\{
        \\    return n
        \\}
        \\fn main() -> i64 { return pos(0 - 1) }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "contract_violation") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "requires") != null);
}

test "squidc run: contract_violation ensures reaches stderr text" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn neg() -> i64
        \\    ensures result >= 0
        \\{
        \\    return 0 - 1
        \\}
        \\fn main() -> i64 { return neg() }
        \\
    ;

    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "contract_violation") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "ensures") != null);
}

// ============================================================================
// Phase 5: `squidc compile` subcommand — frontend-error and usage paths
// (Codegen success / runtime parity is in tests/codegen_test.zig, gated
//  behind -Dwith-llvm=true.)
// ============================================================================

test "squidc compile: missing path argument exits 2 with usage" {
    const allocator = testing.allocator;
    const argv = [_][]const u8{ squidcBinary(), "compile" };
    const result = try std.process.run(allocator, testing.io, .{
        .argv = &argv,
        .stdout_limit = .limited(256 * 1024),
        .stderr_limit = .limited(256 * 1024),
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    const exit: u8 = switch (result.term) {
        .exited => |c| c,
        else => 255,
    };
    try testing.expectEqual(@as(u8, 2), exit);
    try testing.expectEqualStrings("", result.stdout);
    try testing.expect(std.mem.indexOf(u8, result.stderr, "usage:") != null);
    try testing.expect(std.mem.indexOf(u8, result.stderr, "squidc compile") != null);
}

test "squidc compile: --format= empty value rejected with usage" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "fn main() -> i64 { return 0 }\n";
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "compile", "--format=" }, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 2), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "usage:") != null);
}

test "squidc compile: -o without argument exits 2 with usage" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source = "fn main() -> i64 { return 0 }\n";
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    // -o is the last token: no following output path.
    const argv = [_][]const u8{ squidcBinary(), "compile", path, "-o" };
    const result = try std.process.run(allocator, testing.io, .{
        .argv = &argv,
        .stdout_limit = .limited(256 * 1024),
        .stderr_limit = .limited(256 * 1024),
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    const exit: u8 = switch (result.term) {
        .exited => |c| c,
        else => 255,
    };
    try testing.expectEqual(@as(u8, 2), exit);
    try testing.expect(std.mem.indexOf(u8, result.stderr, "usage:") != null);
}

test "squidc compile: type-check error emits same JSON as squidc check" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    // Same fixture as the "type_mismatch carries expected/actual fields" test
    // above, run through `compile` instead of `check`. Frontend errors must
    // surface identically before codegen ever runs.
    const source =
        \\fn main() -> i64 { return true }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"compile"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"type\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"expected\":\"i64\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"actual\":\"bool\"") != null);
}

test "squidc compile: parse error emits PRS_* JSON" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main i64 { return 0 }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"compile"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"parse\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"PRS_") != null);
}

test "squidc compile: effect error emits EFF_* JSON" {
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

    var outcome = try runSquidc(allocator, &.{"compile"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"EFF_MISSING_EFFECT\"") != null);
}

test "squidc compile: default build emits CGN_BACKEND_DISABLED on a clean module" {
    // When squidc is built without LLVM, `compile` rejects every program
    // (regardless of frontend correctness) with a single JSON diagnostic.
    // Round 4 fix-up — pins the locked behavior of `-Dwith-llvm=false`.
    if (build_options.with_llvm) return error.SkipZigTest;

    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return 0 }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"compile"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"codegen\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"CGN_BACKEND_DISABLED\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"primary\":null") != null);
}

test "squidc compile --format=text: default build CGN_BACKEND_DISABLED text rendering" {
    if (build_options.with_llvm) return error.SkipZigTest;

    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 { return 0 }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "compile", "--format=text" }, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings(
        "codegen error: backend_disabled: squidc was built without LLVM support; rebuild with -Dwith-llvm=true\n",
        outcome.stderr,
    );
}

test "squidc run: print_hello.sq prints to stdout" {
    // Pin interpreter-side `print` parity. examples/print_hello.sq runs under
    // both backends; the codegen parity is in tests/codegen_test.zig (gated),
    // so this test exists for the default build to catch a broken interpreter
    // print without depending on -Dwith-llvm=true.
    const allocator = testing.allocator;
    const fixture_path = std.fs.path.join(
        allocator,
        &.{ testing.environ.getPosix("SQUID_ROOT") orelse ".", "examples", "print_hello.sq" },
    ) catch unreachable;
    defer allocator.free(fixture_path);

    var outcome = try runSquidc(allocator, &.{"run"}, fixture_path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("hello, world\n0\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc run: defer fires before main result is printed" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() !io -> i64 {
        \\    defer print("cleanup")
        \\    return 0
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("cleanup\n0\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc run: trap before defer suppresses defer print" {
    // Phase 7 Round 3 lock-coverage: explicit `defer print("cleanup")` form
    // demanded by Important #2. A trap from the body must NOT print "cleanup".
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() !io -> i64 {
        \\    defer print("cleanup")
        \\    return str_at("ab", 9)
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stdout, "cleanup") == null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "str_at oob") != null);
}

test "squidc check: Phase 6 stdlib program is clean" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() !alloc -> i64 {
        \\    let a = c_allocator()
        \\    let s = str_concat(a, "ab", "cd")
        \\    let n = str_len(s)
        \\    str_free(a, s)
        \\    return n
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"check"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc run: Phase 6 string stdlib program prints main result" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() !alloc -> i64 {
        \\    let a = c_allocator()
        \\    let s = int_to_str(a, 12345)
        \\    let n = str_len(s)
        \\    str_free(a, s)
        \\    return n
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("5\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc run: read_file success returns byte count" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "fixture.txt", .data = "abcdef" });
    var fixture_buf: [1024]u8 = undefined;
    const fixture_len = try tmp.dir.realPathFile(testing.io, "fixture.txt", &fixture_buf);
    const fixture = fixture_buf[0..fixture_len];
    const source = try std.fmt.allocPrint(allocator,
        \\fn main() !fs !alloc -> i64 {{
        \\    let a = c_allocator()
        \\    let r = read_file(a, "{s}")
        \\    return match r {{
        \\        Result.ok(s) => {{
        \\            defer str_free(a, s)
        \\            str_len(s)
        \\        }},
        \\        Result.err(_) => 0 - 1,
        \\    }}
        \\}}
        \\
    , .{fixture});
    defer allocator.free(source);
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("6\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc run: read_file missing returns Result.err without stderr" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const missing = "/tmp/squid-cli-phase8-missing-file.txt";
    std.Io.Dir.cwd().deleteFile(testing.io, missing) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    const source = try std.fmt.allocPrint(allocator,
        \\fn main() !fs !alloc -> i64 {{
        \\    let r = read_file(c_allocator(), "{s}")
        \\    return match r {{
        \\        Result.ok(_) => 0,
        \\        Result.err(e) => match e {{
        \\            FsError.not_found => 1,
        \\            _ => 0,
        \\        }},
        \\    }}
        \\}}
        \\
    , .{missing});
    defer allocator.free(source);
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("1\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc run: spawn_process exit code is observable" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() !proc !alloc -> i64 {
        \\    let a = c_allocator()
        \\    let argv: Vec(str) = vec_new(a)
        \\    vec_push(argv, "false")
        \\    let code = spawn_process(a, argv)
        \\    vec_free(argv)
        \\    return code
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("1\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

test "squidc run: spawn_process empty argv prints default trap text" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() !proc !alloc -> i64 {
        \\    let a = c_allocator()
        \\    let argv: Vec(str) = vec_new(a)
        \\    return spawn_process(a, argv)
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    const call = "spawn_process(a, argv)";
    const start = std.mem.indexOf(u8, source, call) orelse return error.MissingCallSlice;
    const expected = try std.fmt.allocPrint(allocator, "runtime error: spawn_process_empty_argv at {d}..{d}\n", .{ start, start + call.len });
    defer allocator.free(expected);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings(expected, outcome.stderr);
}

test "squidc run: str_at OOB prints byte-locked runtime message" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() -> i64 {
        \\    return str_at("abc", 9)
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings("runtime error: str_at oob: index 9 len 3\n", outcome.stderr);
}

test "squidc run: str_split empty separator prints default trap text" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() !alloc -> i64 {
        \\    let _ = str_split(c_allocator(), "x", "")
        \\    return 0
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"run"}, path);
    defer outcome.deinit(allocator);

    const call = "str_split(c_allocator(), \"x\", \"\")";
    const start = std.mem.indexOf(u8, source, call) orelse return error.MissingCallSlice;
    const expected = try std.fmt.allocPrint(allocator, "runtime error: str_split_empty_sep at {d}..{d}\n", .{ start, start + call.len });
    defer allocator.free(expected);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expectEqualStrings(expected, outcome.stderr);
}

test "squidc run: phase 13 traps print default trap text" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const cases = [_]struct {
        source: []const u8,
        needle: []const u8,
        kind: []const u8,
    }{
        .{
            .source =
            \\fn main() -> i64 {
            \\    let _ = 1 / 0
            \\    return 0
            \\}
            \\
            ,
            .needle = "1 / 0",
            .kind = "divide_by_zero",
        },
        .{
            .source =
            \\fn main() -> i64 {
            \\    let min = -9223372036854775807 - 1
            \\    let _ = min / -1
            \\    return 0
            \\}
            \\
            ,
            .needle = "min / -1",
            .kind = "division_overflow",
        },
        .{
            .source =
            \\fn main() -> i64 {
            \\    let _ = 1 << 64
            \\    return 0
            \\}
            \\
            ,
            .needle = "1 << 64",
            .kind = "shift_out_of_range",
        },
    };

    for (cases) |case| {
        var path_buf: [1024]u8 = undefined;
        const path = try writeSourceAndPath(&tmp, case.source, &path_buf);

        var outcome = try runSquidc(allocator, &.{"run"}, path);
        defer outcome.deinit(allocator);

        const start = std.mem.indexOf(u8, case.source, case.needle) orelse return error.MissingTrapSlice;
        const expected = try std.fmt.allocPrint(allocator, "runtime error: {s} at {d}..{d}\n", .{
            case.kind,
            start,
            start + case.needle.len,
        });
        defer allocator.free(expected);

        try testing.expectEqual(@as(u8, 1), outcome.exit);
        try testing.expectEqualStrings("", outcome.stdout);
        try testing.expectEqualStrings(expected, outcome.stderr);
    }
}

test "squidc compile: get remains CGN_BUILTIN_NOT_SUPPORTED under LLVM" {
    if (!build_options.with_llvm) return error.SkipZigTest;

    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const source =
        \\fn main() !net -> i64 {
        \\    let _ = get("https://example.com")
        \\    return 0
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"compile"}, path);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"CGN_BUILTIN_NOT_SUPPORTED\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"name\":\"get\"") != null);
}

test "squidc parse renders collection type expressions" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\fn main() -> i64 {
        \\    let m: HashMap(str, Vec(i64)) = hashmap_new(c_allocator())
        \\    return 0
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"parse"}, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stdout, "HashMap(str, Vec(i64))") != null);
}

test "squidc parse renders lambda S-expression" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\fn main() -> i64 {
        \\    let f: fn(i64) -> i64 = |x: i64| x + 1
        \\    return f(41)
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"parse"}, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stdout, "(type fn(i64) -> i64)") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stdout, "(lambda (params (param x i64)) (body (+ x 1)))") != null);
}

test "squidc fmt renders lambda canonical form" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source = "fn main()->i64{let f:fn(i64)->i64=|x:i64|x+1\nreturn f(41)}\n";
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"fmt"}, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings(
        "fn main() -> i64 {\n    let f: fn(i64) -> i64 = |x: i64| x + 1\n    return f(41)\n}\n",
        outcome.stdout,
    );
}

test "squidc parse resolves Phase 12 string builtin calls" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\fn main() -> i64 {
        \\    let a = str_ends_with("abc", "c")
        \\    let b = str_index_of("abc", "b")
        \\    let c = str_split(c_allocator(), "a,b", ",")
        \\    let d = str_starts_with("abc", "a")
        \\    let e = str_to_int("42")
        \\    return 0
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{"parse"}, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);
    inline for (.{
        "(call str_ends_with",
        "(call str_index_of",
        "(call str_split",
        "(call str_starts_with",
        "(call str_to_int",
    }) |needle| {
        try testing.expect(std.mem.indexOf(u8, outcome.stdout, needle) != null);
    }
}

test "squidc check JSON for TYP_HASHMAP_UNSUPPORTED_KEY at decl site" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\fn f() -> HashMap(bool, i64) { return hashmap_new(c_allocator()) }
        \\fn main() -> i64 { return 0 }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=json" }, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_HASHMAP_UNSUPPORTED_KEY\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"key_type\":\"bool\"") != null);
}

test "squidc check JSON for TYP_HASHMAP_UNSUPPORTED_KEY at instantiation" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\fn use<K>(a: allocator, key: K) !alloc -> i64 {
        \\    let m: HashMap(K, i64) = hashmap_new(a)
        \\    hashmap_free(m)
        \\    return 0
        \\}
        \\fn main() !alloc -> i64 {
        \\    return use(c_allocator(), true)
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=json" }, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_HASHMAP_UNSUPPORTED_KEY\"") != null);
}

test "squidc check JSON for TYP_TRAIT_CONSTRAINT_NOT_SATISFIED" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\fn hash_one<T: Hash>(x: T) -> i64 {
        \\    return Hash::hash(x)
        \\}
        \\fn main() -> i64 {
        \\    return hash_one(true)
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=json" }, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_TRAIT_CONSTRAINT_NOT_SATISFIED\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"trait_name\":\"Hash\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"type_arg\":\"bool\"") != null);
}

test "squidc check JSON for TYP_TRAIT_METHOD_AMBIGUOUS" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\trait A {
        \\    fn go(self: Self) -> i64
        \\}
        \\trait B {
        \\    fn go(self: Self) -> i64
        \\}
        \\fn main() -> i64 {
        \\    return go(1)
        \\}
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=json" }, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_TRAIT_METHOD_AMBIGUOUS\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"method_name\":\"go\"") != null);
}

test "squidc check JSON for TYP_EQ_UNSUPPORTED_COLLECTION" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source =
        \\fn same(v: Vec(i64), w: Vec(i64)) -> bool { return v == w }
        \\fn main() -> i64 { return 0 }
        \\
    ;
    var path_buf: [1024]u8 = undefined;
    const path = try writeSourceAndPath(&tmp, source, &path_buf);

    var outcome = try runSquidc(allocator, &.{ "check", "--format=json" }, path);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_EQ_UNSUPPORTED_COLLECTION\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"operand_type\":\"Vec(i64)\"") != null);
}
