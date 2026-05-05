//! Phase 15 C emitter parity harness.
//!
//! For each fixture: invoke `squidc emit-c <fixture> -o tmp.c`, compile the
//! produced C source with `clang tmp.c runtime/squid_runtime.c -Iruntime`, run
//! the resulting binary, and compare stdout/stderr/exit byte-for-byte against
//! `squidc run <fixture>`.

const std = @import("std");
const testing = std.testing;

fn squidcBinary() []const u8 {
    if (testing.environ.getPosix("SQUIDC_BIN")) |p| return p;
    return "zig-out/bin/squidc";
}

fn squidRoot() []const u8 {
    if (testing.environ.getPosix("SQUID_ROOT")) |p| return p;
    return ".";
}

fn clangPath(allocator: std.mem.Allocator) ![]const u8 {
    if (testing.environ.getPosix("CLANG_PATH")) |p| return try allocator.dupe(u8, p);
    if (testing.environ.getPosix("LLVM_BINDIR")) |bindir| {
        const candidate = try std.fs.path.join(allocator, &.{ bindir, "clang" });
        std.Io.Dir.accessAbsolute(testing.io, candidate, .{}) catch {
            allocator.free(candidate);
            return try allocator.dupe(u8, "clang");
        };
        return candidate;
    }
    return try allocator.dupe(u8, "clang");
}

fn runtimePath(allocator: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "runtime", "squid_runtime.c" });
}

fn runtimeIncludePath(allocator: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "runtime" });
}

fn fixturePath(allocator: std.mem.Allocator, sub: []const u8) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), sub });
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
            .exited => |c| c,
            else => 255,
        },
    };
}

fn requireClang(allocator: std.mem.Allocator) ![]const u8 {
    const clang = try clangPath(allocator);
    var probe = runArgv(allocator, &.{ clang, "--version" }) catch |err| {
        std.debug.print("skipping C emitter parity tests: clang not found ({t})\n", .{err});
        allocator.free(clang);
        return error.SkipZigTest;
    };
    defer probe.deinit(allocator);
    if (probe.exit != 0) {
        std.debug.print("skipping C emitter parity tests: clang probe failed\n", .{});
        allocator.free(clang);
        return error.SkipZigTest;
    }
    return clang;
}

fn emitCCompileRun(allocator: std.mem.Allocator, fixture_subpath: []const u8, tmp_dir: *std.testing.TmpDir) !Outcome {
    const fixture_abs = try fixturePath(allocator, fixture_subpath);
    defer allocator.free(fixture_abs);

    var c_path_buf: [1024]u8 = undefined;
    var bin_path_buf: [1024]u8 = undefined;
    try tmp_dir.dir.writeFile(testing.io, .{ .sub_path = "out.c", .data = "" });
    try tmp_dir.dir.writeFile(testing.io, .{ .sub_path = "out.bin", .data = "" });
    const c_len = try tmp_dir.dir.realPathFile(testing.io, "out.c", &c_path_buf);
    const bin_len = try tmp_dir.dir.realPathFile(testing.io, "out.bin", &bin_path_buf);
    const c_path = c_path_buf[0..c_len];
    const bin_path = bin_path_buf[0..bin_len];

    var emit_outcome = try runArgv(allocator, &.{ squidcBinary(), "emit-c", fixture_abs, "-o", c_path });
    defer emit_outcome.deinit(allocator);
    if (emit_outcome.exit != 0) {
        std.debug.print("squidc emit-c failed for {s}: exit={d}\nstderr={s}\n", .{ fixture_subpath, emit_outcome.exit, emit_outcome.stderr });
        return error.EmitCFailed;
    }

    const clang = try requireClang(allocator);
    defer allocator.free(clang);
    const runtime = try runtimePath(allocator);
    defer allocator.free(runtime);
    const runtime_include = try runtimeIncludePath(allocator);
    defer allocator.free(runtime_include);
    const include_arg = try std.fmt.allocPrint(allocator, "-I{s}", .{runtime_include});
    defer allocator.free(include_arg);

    var link_outcome = try runArgv(allocator, &.{ clang, c_path, runtime, include_arg, "-o", bin_path });
    defer link_outcome.deinit(allocator);
    if (link_outcome.exit != 0) {
        std.debug.print("clang failed for {s}: exit={d}\nstderr={s}\n", .{ fixture_subpath, link_outcome.exit, link_outcome.stderr });
        return error.ClangFailed;
    }

    return runArgv(allocator, &.{bin_path});
}

fn runInterpreter(allocator: std.mem.Allocator, fixture_subpath: []const u8) !Outcome {
    const fixture_abs = try fixturePath(allocator, fixture_subpath);
    defer allocator.free(fixture_abs);
    return runArgv(allocator, &.{ squidcBinary(), "run", fixture_abs });
}

fn assertParity(allocator: std.mem.Allocator, fixture_subpath: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var native = try emitCCompileRun(allocator, fixture_subpath, &tmp);
    defer native.deinit(allocator);
    var interp = try runInterpreter(allocator, fixture_subpath);
    defer interp.deinit(allocator);

    testing.expectEqualStrings(interp.stdout, native.stdout) catch |err| {
        std.debug.print("stdout parity failed for {s}\n  interp: {s}\n  native: {s}\n", .{ fixture_subpath, interp.stdout, native.stdout });
        return err;
    };
    testing.expectEqualStrings(interp.stderr, native.stderr) catch |err| {
        std.debug.print("stderr parity failed for {s}\n  interp: {s}\n  native: {s}\n", .{ fixture_subpath, interp.stderr, native.stderr });
        return err;
    };
    try testing.expectEqual(interp.exit, native.exit);
}

test "codegen-c: fib parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/fib_emit_c.sq");
}

test "codegen-c: contracts parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/contracts_emit_c.sq");
}

test "codegen-c: cross-file generic symbols parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/cross_file_generic_symbols_emit_c.sq");
}

test "codegen-c: wordfreq parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/wordfreq_emit_c.sq");
}

test "codegen-c: phase 13 arithmetic divide_by_zero parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/arith_phase13_emit_c.sq");
}

test "codegen-c: u64 arithmetic and logical shift parity" {
    try assertParity(testing.allocator, "tests/cases/codegen/u64_ops.sq");
}

test "codegen-c: u64 bit reinterpret conversions parity" {
    try assertParity(testing.allocator, "tests/cases/codegen/u64_conversions.sq");
}

test "codegen-c: HashMap(u64, str) parity" {
    try assertParity(testing.allocator, "tests/cases/codegen/u64_hashmap.sq");
}

test "codegen-c: u64 multiply overflow parity" {
    try assertParity(testing.allocator, "tests/cases/codegen/u64_mul_overflow.sq");
}

test "codegen-c: f64 operations and conversions parity" {
    try assertParity(testing.allocator, "tests/cases/codegen/f64_ops.sq");
}

test "codegen-c: str_to_float parity" {
    try assertParity(testing.allocator, "tests/cases/codegen/f64_str_to_float.sq");
}

test "codegen-c: defer shadow binding_mark parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/defer_shadow_emit_c.sq");
}

test "codegen-c: defer eval-time value parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/defer_eval_time_emit_c.sq");
}

test "codegen-c: read_file missing parity" {
    std.Io.Dir.cwd().deleteFile(testing.io, "/tmp/squid-codegen-missing-file.txt") catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    try assertParity(testing.allocator, "tests/cases/codegen_c/read_file_missing_emit_c.sq");
}

test "codegen-c: Phase 16 closures and stdlib helpers parity" {
    try assertParity(testing.allocator, "tests/cases/codegen/lambda_phase16.sq");
}

test "codegen-c: Phase 17 vec_each effect-polymorphic callback parity" {
    try assertParity(testing.allocator, "tests/cases/codegen/phase17_vec_each.sq");
}

test "codegen-c: trait generic dispatch parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/traits_emit_c.sq");
}

test "codegen-c: trait str hash parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/traits_str_hash_emit_c.sq");
}

test "codegen-c: UTF-8 str_codepoint_at parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/utf8_codepoint_at_emit_c.sq");
}

test "codegen-c: UTF-8 str_codepoint_byte_count parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/utf8_codepoint_byte_count_emit_c.sq");
}

test "codegen-c: UTF-8 str_is_valid_utf8 parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/utf8_is_valid_emit_c.sq");
}

test "codegen-c: UTF-8 str_codepoint_count parity" {
    try assertParity(testing.allocator, "tests/cases/codegen_c/utf8_codepoint_count_emit_c.sq");
}
