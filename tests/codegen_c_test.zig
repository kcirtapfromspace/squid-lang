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

fn ffiHelpersPath(allocator: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "tests", "ffi_helpers.c" });
}

fn runtimeIncludePath(allocator: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "runtime" });
}

fn fixturePath(allocator: std.mem.Allocator, sub: []const u8) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), sub });
}

fn forEachSqFile(
    allocator: std.mem.Allocator,
    rel_dir: []const u8,
    op: *const fn (std.mem.Allocator, []const u8) anyerror!void,
) !void {
    const dir_path = try fixturePath(allocator, rel_dir);
    defer allocator.free(dir_path);
    var dir = try std.Io.Dir.cwd().openDir(testing.io, dir_path, .{ .iterate = true });
    defer dir.close(testing.io);

    var iter = dir.iterate();
    while (try iter.next(testing.io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".sq")) continue;
        const rel = try std.fs.path.join(allocator, &.{ rel_dir, entry.name });
        defer allocator.free(rel);
        try op(allocator, rel);
    }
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

fn appendSidecarArgs(allocator: std.mem.Allocator, argv: *std.ArrayList([]const u8), output_path: []const u8) !void {
    const sidecar = try std.fmt.allocPrint(allocator, "{s}.link.txt", .{output_path});
    defer allocator.free(sidecar);
    const bytes = std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        sidecar,
        allocator,
        .limited(64 * 1024),
    ) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(bytes);

    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        try argv.append(allocator, try allocator.dupe(u8, line));
    }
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
    const ffi_helpers = try ffiHelpersPath(allocator);
    defer allocator.free(ffi_helpers);
    const runtime_include = try runtimeIncludePath(allocator);
    defer allocator.free(runtime_include);
    const include_arg = try std.fmt.allocPrint(allocator, "-I{s}", .{runtime_include});
    defer allocator.free(include_arg);

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.appendSlice(allocator, &.{ clang, c_path, runtime, ffi_helpers, include_arg, "-o", bin_path });
    const owned_arg_start = argv.items.len;
    try appendSidecarArgs(allocator, &argv, c_path);
    defer for (argv.items[owned_arg_start..]) |arg| allocator.free(arg);

    var link_outcome = try runArgv(allocator, argv.items);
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

const WrittenSnapshot = struct {
    bytes: ?[]u8 = null,

    fn deinit(self: *WrittenSnapshot, allocator: std.mem.Allocator) void {
        if (self.bytes) |bytes| allocator.free(bytes);
    }
};

fn clearKnownWrittenFiles() !void {
    try std.Io.Dir.cwd().deleteTree(testing.io, ".zig-cache/squid-codegen-missing-parent-phase14");
    std.Io.Dir.cwd().deleteFile(testing.io, ".zig-cache/squid-codegen-write-file.txt") catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}

fn readKnownWrittenSnapshot(allocator: std.mem.Allocator, fixture_subpath: []const u8) !WrittenSnapshot {
    if (!std.mem.endsWith(u8, fixture_subpath, "write_file_success.sq")) return .{};
    const bytes = std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        ".zig-cache/squid-codegen-write-file.txt",
        allocator,
        .limited(64 * 1024),
    ) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    return .{ .bytes = bytes };
}

fn assertParity(allocator: std.mem.Allocator, fixture_subpath: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try clearKnownWrittenFiles();
    var native = try emitCCompileRun(allocator, fixture_subpath, &tmp);
    defer native.deinit(allocator);
    var native_written = try readKnownWrittenSnapshot(allocator, fixture_subpath);
    defer native_written.deinit(allocator);

    try clearKnownWrittenFiles();
    var interp = try runInterpreter(allocator, fixture_subpath);
    defer interp.deinit(allocator);
    var interp_written = try readKnownWrittenSnapshot(allocator, fixture_subpath);
    defer interp_written.deinit(allocator);

    testing.expectEqualStrings(interp.stdout, native.stdout) catch |err| {
        std.debug.print("stdout parity failed for {s}\n  interp: {s}\n  native: {s}\n", .{ fixture_subpath, interp.stdout, native.stdout });
        return err;
    };
    testing.expectEqualStrings(interp.stderr, native.stderr) catch |err| {
        std.debug.print("stderr parity failed for {s}\n  interp: {s}\n  native: {s}\n", .{ fixture_subpath, interp.stderr, native.stderr });
        return err;
    };
    try testing.expectEqual(interp.exit, native.exit);
    if (interp_written.bytes) |interp_bytes| {
        const native_bytes = native_written.bytes orelse return error.MissingNativeWrittenFile;
        try testing.expectEqualStrings(interp_bytes, native_bytes);
    } else if (native_written.bytes != null) {
        return error.UnexpectedNativeWrittenFile;
    }
}

fn assertNativeStdout(allocator: std.mem.Allocator, fixture_subpath: []const u8, expected_stdout: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var native = try emitCCompileRun(allocator, fixture_subpath, &tmp);
    defer native.deinit(allocator);

    try testing.expectEqualStrings(expected_stdout, native.stdout);
    try testing.expectEqualStrings("", native.stderr);
    try testing.expectEqual(@as(u8, 0), native.exit);
}

fn assertCLinkSidecar(allocator: std.mem.Allocator, fixture_subpath: []const u8, expected: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const fixture_abs = try fixturePath(allocator, fixture_subpath);
    defer allocator.free(fixture_abs);

    var c_path_buf: [1024]u8 = undefined;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.c", .data = "" });
    const c_len = try tmp.dir.realPathFile(testing.io, "out.c", &c_path_buf);
    const c_path = c_path_buf[0..c_len];

    var emit_outcome = try runArgv(allocator, &.{ squidcBinary(), "emit-c", fixture_abs, "-o", c_path });
    defer emit_outcome.deinit(allocator);
    if (emit_outcome.exit != 0) {
        std.debug.print("squidc emit-c failed for {s}: exit={d}\nstderr={s}\n", .{ fixture_subpath, emit_outcome.exit, emit_outcome.stderr });
        return error.EmitCFailed;
    }

    const sidecar = try std.fmt.allocPrint(allocator, "{s}.link.txt", .{c_path});
    defer allocator.free(sidecar);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, sidecar, allocator, .limited(64 * 1024));
    defer allocator.free(bytes);
    try testing.expectEqualStrings(expected, bytes);
}

fn assertCOutputContains(allocator: std.mem.Allocator, fixture_subpath: []const u8, needles: []const []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const fixture_abs = try fixturePath(allocator, fixture_subpath);
    defer allocator.free(fixture_abs);

    var c_path_buf: [1024]u8 = undefined;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.c", .data = "" });
    const c_len = try tmp.dir.realPathFile(testing.io, "out.c", &c_path_buf);
    const c_path = c_path_buf[0..c_len];

    var emit_outcome = try runArgv(allocator, &.{ squidcBinary(), "emit-c", fixture_abs, "-o", c_path });
    defer emit_outcome.deinit(allocator);
    if (emit_outcome.exit != 0) {
        std.debug.print("squidc emit-c failed for {s}: exit={d}\nstderr={s}\n", .{ fixture_subpath, emit_outcome.exit, emit_outcome.stderr });
        return error.EmitCFailed;
    }

    const bytes = try tmp.dir.readFileAlloc(testing.io, "out.c", allocator, .limited(1024 * 1024));
    defer allocator.free(bytes);
    for (needles) |needle| {
        if (std.mem.indexOf(u8, bytes, needle) == null) {
            std.debug.print("C output for {s} missing `{s}`\n", .{ fixture_subpath, needle });
            return error.MissingCNeedle;
        }
    }
}

fn emitCOnly(allocator: std.mem.Allocator, fixture_subpath: []const u8, tmp_dir: *std.testing.TmpDir) !Outcome {
    const fixture_abs = try fixturePath(allocator, fixture_subpath);
    defer allocator.free(fixture_abs);

    var c_path_buf: [1024]u8 = undefined;
    try tmp_dir.dir.writeFile(testing.io, .{ .sub_path = "out.c", .data = "" });
    const c_len = try tmp_dir.dir.realPathFile(testing.io, "out.c", &c_path_buf);
    const c_path = c_path_buf[0..c_len];
    return runArgv(allocator, &.{ squidcBinary(), "emit-c", "--format=json", fixture_abs, "-o", c_path });
}

fn expectedCodegenError(fixture_subpath: []const u8) ?[]const u8 {
    if (std.mem.endsWith(u8, fixture_subpath, "recursive_enum_rejected.sq")) return "CGN_RECURSIVE_ENUM";
    if (std.mem.endsWith(u8, fixture_subpath, "generic_infinite_instantiation.sq")) return "CGN_INFINITE_INSTANTIATION";
    if (std.mem.endsWith(u8, fixture_subpath, "generic_eq_unsupported.sq")) return "CGN_EQ_UNSUPPORTED_AT_INSTANTIATION";
    return null;
}

fn assertEmitCCodegenError(allocator: std.mem.Allocator, fixture_subpath: []const u8) !void {
    const expected = expectedCodegenError(fixture_subpath) orelse return error.MissingExpectedCodegenError;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try emitCOnly(allocator, fixture_subpath, &tmp);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    if (std.mem.indexOf(u8, outcome.stderr, expected) == null) {
        std.debug.print("emit-c error fixture {s} missing {s}; stderr={s}\n", .{ fixture_subpath, expected, outcome.stderr });
        return error.MissingCodegenDiagnostic;
    }
}

fn assertCParityFile(allocator: std.mem.Allocator, fixture_subpath: []const u8) anyerror!void {
    try assertParity(allocator, fixture_subpath);
}

fn assertNativeFileRuns(allocator: std.mem.Allocator, fixture_subpath: []const u8) anyerror!void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var native = try emitCCompileRun(allocator, fixture_subpath, &tmp);
    defer native.deinit(allocator);
    if (native.exit != 0) {
        std.debug.print("native fixture {s} exited {d}; stdout={s} stderr={s}\n", .{ fixture_subpath, native.exit, native.stdout, native.stderr });
        return error.NativeFixtureFailed;
    }
}

fn assertEmitCErrorFile(allocator: std.mem.Allocator, fixture_subpath: []const u8) anyerror!void {
    try assertEmitCCodegenError(allocator, fixture_subpath);
}

test "codegen-c: every codegen-parity-all fixture matches interpreter" {
    try forEachSqFile(testing.allocator, "tests/cases/codegen-parity-all", &assertCParityFile);
}

test "codegen-c: every codegen-parity-native fixture links and runs" {
    try forEachSqFile(testing.allocator, "tests/cases/codegen-parity-native", &assertNativeFileRuns);
}

test "codegen-c: every codegen-error fixture emits expected CGN diagnostic" {
    try forEachSqFile(testing.allocator, "tests/cases/codegen-error", &assertEmitCErrorFile);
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
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/u64_ops.sq");
}

test "codegen-c: u64 bit reinterpret conversions parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/u64_conversions.sq");
}

test "codegen-c: HashMap(u64, str) parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/u64_hashmap.sq");
}

test "codegen-c: u64 multiply overflow parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/u64_mul_overflow.sq");
}

test "codegen-c: f64 operations and conversions parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/f64_ops.sq");
}

test "codegen-c: str_to_float parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/f64_str_to_float.sq");
}

test "codegen-c: extern strlen lowers str split and runs" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_strlen.sq", "4\n");
}

test "codegen-c: extern cos links libm and runs" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_cos.sq", "42\n");
}

test "codegen-c: extern sidecar dedupes and suppresses libc" {
    try assertCLinkSidecar(testing.allocator, "tests/cases/codegen-parity-native/extern_link_sidecar.sq", "-lm\n");
}

test "codegen-c: extern sidecar includes unused mixed libraries" {
    try assertCLinkSidecar(testing.allocator, "tests/cases/codegen-parity-native/extern_link_sidecar_multi.sq", "-lm\n-lpthread\n");
}

test "codegen-c: non-unit extern expression statement is emitted and runs" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_expr_stmt_i64.sq", "1\n");
    try assertCOutputContains(testing.allocator, "tests/cases/codegen-parity-native/extern_expr_stmt_i64.sq", &.{
        "(void)squid_test_tick();",
    });
}

test "codegen-c: extern bool boundary uses int8_t ABI" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_bool_boundary.sq", "42\n");
    try assertCOutputContains(testing.allocator, "tests/cases/codegen-parity-native/extern_bool_boundary.sq", &.{
        "extern int8_t squid_test_is_set(int8_t);",
        "__squid_ffi_bool",
    });
}

test "codegen-c: extern ptr parameter uses void pointer ABI" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_ptr_passthrough.sq", "42\n");
    try assertCOutputContains(testing.allocator, "tests/cases/codegen-parity-native/extern_ptr_passthrough.sq", &.{
        "extern int64_t squid_test_use_ptr(void*);",
    });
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
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/lambda_phase16.sq");
}

test "codegen-c: Phase 17 vec_each effect-polymorphic callback parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/phase17_vec_each.sq");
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
