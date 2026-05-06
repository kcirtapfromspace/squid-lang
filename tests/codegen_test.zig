//! Phase 5 codegen test harness — gated behind `-Dwith-llvm=true`.
//!
//! For each fixture: invoke `squidc compile <fixture> -o tmp.ll`, link the
//! produced LLVM IR text with `runtime/squid_runtime.c` via clang, run the
//! resulting native binary, and compare its observable behavior (stdout,
//! stderr, exit code) byte-for-byte against `squidc run <fixture>`. The
//! interpreter is the executable spec; the LLVM backend must match it.
//!
//! For codegen-error fixtures (recursive enums and generic lowering failures), the
//! harness asserts `squidc compile` exits 1 with the expected `CGN_*` JSON
//! diagnostic — clang is never invoked.
//!
//! Build wiring (see `build.zig`): the harness receives three env vars —
//!  - SQUIDC_BIN: absolute path to the installed squidc binary
//!  - SQUID_ROOT: repo root (used to locate the runtime C file + fixtures)
//!  - LLVM_BINDIR: directory holding clang next to llvm-config (preferred
//!    over PATH so we link against the same LLVM the codegen was built for)

const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

fn squidcBinary() []const u8 {
    if (testing.environ.getPosix("SQUIDC_BIN")) |p| return p;
    return "zig-out/bin/squidc";
}

fn squidRoot() []const u8 {
    if (testing.environ.getPosix("SQUID_ROOT")) |p| return p;
    return ".";
}

/// Resolves clang. Prefers `${LLVM_BINDIR}/clang` so we link against the
/// same LLVM the codegen module was built against. Falls back to `clang`
/// on PATH.
fn clangPath(allocator: std.mem.Allocator) ![]const u8 {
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

/// Pipeline: squidc compile → clang link → execute. Returns the binary's
/// observable Outcome. Caller frees.
fn compileLinkRun(allocator: std.mem.Allocator, fixture_subpath: []const u8, tmp_dir: *std.testing.TmpDir) !Outcome {
    const fixture_abs = try fixturePath(allocator, fixture_subpath);
    defer allocator.free(fixture_abs);

    var ll_path_buf: [1024]u8 = undefined;
    var bin_path_buf: [1024]u8 = undefined;

    // Write empty placeholder files so realPathFile can resolve absolute paths.
    try tmp_dir.dir.writeFile(testing.io, .{ .sub_path = "out.ll", .data = "" });
    try tmp_dir.dir.writeFile(testing.io, .{ .sub_path = "out.bin", .data = "" });
    const ll_len = try tmp_dir.dir.realPathFile(testing.io, "out.ll", &ll_path_buf);
    const bin_len = try tmp_dir.dir.realPathFile(testing.io, "out.bin", &bin_path_buf);
    const ll_path = ll_path_buf[0..ll_len];
    const bin_path = bin_path_buf[0..bin_len];

    // 1. squidc compile
    var compile_outcome = try runArgv(allocator, &.{
        squidcBinary(), "compile", fixture_abs, "-o", ll_path,
    });
    defer compile_outcome.deinit(allocator);
    if (compile_outcome.exit != 0) {
        std.debug.print(
            "squidc compile failed for {s}: exit={d}\nstderr={s}\n",
            .{ fixture_subpath, compile_outcome.exit, compile_outcome.stderr },
        );
        return error.CompileFailed;
    }

    // 2. clang link
    const clang = try clangPath(allocator);
    defer allocator.free(clang);
    const runtime = try runtimePath(allocator);
    defer allocator.free(runtime);
    const ffi_helpers = try ffiHelpersPath(allocator);
    defer allocator.free(ffi_helpers);

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.appendSlice(allocator, &.{ clang, ll_path, runtime, ffi_helpers, "-o", bin_path });
    const owned_arg_start = argv.items.len;
    try appendSidecarArgs(allocator, &argv, ll_path);
    defer for (argv.items[owned_arg_start..]) |arg| allocator.free(arg);

    var link_outcome = try runArgv(allocator, argv.items);
    defer link_outcome.deinit(allocator);
    if (link_outcome.exit != 0) {
        std.debug.print(
            "clang link failed for {s}: exit={d}\nstderr={s}\n",
            .{ fixture_subpath, link_outcome.exit, link_outcome.stderr },
        );
        return error.LinkFailed;
    }

    // 3. run binary
    return runArgv(allocator, &.{bin_path});
}

/// Pipeline: squidc run. Returns the interpreter's observable Outcome.
fn runInterpreter(allocator: std.mem.Allocator, fixture_subpath: []const u8) !Outcome {
    const fixture_abs = try fixturePath(allocator, fixture_subpath);
    defer allocator.free(fixture_abs);
    return runArgv(allocator, &.{ squidcBinary(), "run", fixture_abs });
}

/// Pipeline: squidc compile (no link). For codegen-error fixtures.
fn compileOnly(allocator: std.mem.Allocator, fixture_subpath: []const u8, tmp_dir: *std.testing.TmpDir) !Outcome {
    const fixture_abs = try fixturePath(allocator, fixture_subpath);
    defer allocator.free(fixture_abs);

    try tmp_dir.dir.writeFile(testing.io, .{ .sub_path = "out.ll", .data = "" });
    var ll_path_buf: [1024]u8 = undefined;
    const ll_len = try tmp_dir.dir.realPathFile(testing.io, "out.ll", &ll_path_buf);
    const ll_path = ll_path_buf[0..ll_len];

    return runArgv(allocator, &.{
        squidcBinary(), "compile", fixture_abs, "-o", ll_path,
    });
}

fn countLlvmDefinitions(ir: []const u8, symbol: []const u8) usize {
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, ir, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "define ") and std.mem.indexOf(u8, line, symbol) != null) {
            count += 1;
        }
    }
    return count;
}

fn assertParity(allocator: std.mem.Allocator, fixture_subpath: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var native = try compileLinkRun(allocator, fixture_subpath, &tmp);
    defer native.deinit(allocator);
    var interp = try runInterpreter(allocator, fixture_subpath);
    defer interp.deinit(allocator);

    // Stdout must match byte-for-byte.
    testing.expectEqualStrings(interp.stdout, native.stdout) catch |err| {
        std.debug.print(
            "stdout parity failed for {s}\n  interp: {s}\n  native: {s}\n",
            .{ fixture_subpath, interp.stdout, native.stdout },
        );
        return err;
    };
    // Stderr must match byte-for-byte (runtime error messages live here).
    testing.expectEqualStrings(interp.stderr, native.stderr) catch |err| {
        std.debug.print(
            "stderr parity failed for {s}\n  interp: {s}\n  native: {s}\n",
            .{ fixture_subpath, interp.stderr, native.stderr },
        );
        return err;
    };
    try testing.expectEqual(interp.exit, native.exit);
}

fn assertParityWithStdout(
    allocator: std.mem.Allocator,
    fixture_subpath: []const u8,
    expected_stdout: []const u8,
) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var native = try compileLinkRun(allocator, fixture_subpath, &tmp);
    defer native.deinit(allocator);
    var interp = try runInterpreter(allocator, fixture_subpath);
    defer interp.deinit(allocator);

    testing.expectEqualStrings(interp.stdout, native.stdout) catch |err| {
        std.debug.print(
            "stdout parity failed for {s}\n  interp: {s}\n  native: {s}\n",
            .{ fixture_subpath, interp.stdout, native.stdout },
        );
        return err;
    };
    testing.expectEqualStrings(interp.stderr, native.stderr) catch |err| {
        std.debug.print(
            "stderr parity failed for {s}\n  interp: {s}\n  native: {s}\n",
            .{ fixture_subpath, interp.stderr, native.stderr },
        );
        return err;
    };
    try testing.expectEqual(interp.exit, native.exit);
    try testing.expectEqualStrings(expected_stdout, native.stdout);
}

fn assertNativeStdout(allocator: std.mem.Allocator, fixture_subpath: []const u8, expected_stdout: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var native = try compileLinkRun(allocator, fixture_subpath, &tmp);
    defer native.deinit(allocator);

    try testing.expectEqualStrings(expected_stdout, native.stdout);
    try testing.expectEqualStrings("", native.stderr);
    try testing.expectEqual(@as(u8, 0), native.exit);
}

fn assertLlvmLinkSidecar(allocator: std.mem.Allocator, fixture_subpath: []const u8, expected: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, fixture_subpath, &tmp);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);

    var ll_path_buf: [1024]u8 = undefined;
    const ll_len = try tmp.dir.realPathFile(testing.io, "out.ll", &ll_path_buf);
    const ll_path = ll_path_buf[0..ll_len];
    const sidecar = try std.fmt.allocPrint(allocator, "{s}.link.txt", .{ll_path});
    defer allocator.free(sidecar);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, sidecar, allocator, .limited(64 * 1024));
    defer allocator.free(bytes);
    try testing.expectEqualStrings(expected, bytes);
}

fn assertLlvmOutputContains(allocator: std.mem.Allocator, fixture_subpath: []const u8, needles: []const []const u8) !void {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, fixture_subpath, &tmp);
    defer outcome.deinit(allocator);
    if (outcome.exit != 0) {
        std.debug.print("squidc compile failed for {s}: exit={d}\nstderr={s}\n", .{ fixture_subpath, outcome.exit, outcome.stderr });
        return error.CompileFailed;
    }

    const ir = try tmp.dir.readFileAlloc(testing.io, "out.ll", allocator, .limited(1024 * 1024));
    defer allocator.free(ir);
    for (needles) |needle| {
        if (std.mem.indexOf(u8, ir, needle) == null) {
            std.debug.print("LLVM IR for {s} missing `{s}`\n", .{ fixture_subpath, needle });
            return error.MissingLlvmNeedle;
        }
    }
}

// ============================================================================
// Success / runtime-parity fixtures
// ============================================================================

test "codegen: examples/fib.sq parity with interpreter" {
    try assertParity(testing.allocator, "examples/fib.sq");
}

test "codegen: examples/option.sq parity with interpreter" {
    try assertParity(testing.allocator, "examples/option.sq");
}

test "codegen: examples/print_hello.sq parity with interpreter" {
    try assertParity(testing.allocator, "examples/print_hello.sq");
}

test "codegen: contract_violation requires parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/contract_violation_requires.sq");
}

test "codegen: contract_violation ensures parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/contract_violation_ensures.sq");
}

test "codegen: integer_overflow parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/integer_overflow.sq");
}

test "codegen: phase 13 arithmetic and bit ops parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/arith_phase13.sq", "168\n");
}

test "codegen: u64 arithmetic and logical shift parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/u64_ops.sq", "42\n");
}

test "codegen: u64 bit reinterpret conversions parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/u64_conversions.sq", "-1\n");
}

test "codegen: HashMap(u64, str) parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/u64_hashmap.sq", "42\n");
}

test "codegen: u64 logical right shift parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/u64_logical_shift.sq", "42\n");
}

test "codegen: u64 multiply overflow parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/u64_mul_overflow.sq");
}

test "codegen: u64 shift_out_of_range parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/u64_shift_out_of_range.sq");
}

test "codegen: divide_by_zero parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/divide_by_zero.sq");
}

test "codegen: division_overflow parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/division_overflow.sq");
}

test "codegen: shift_out_of_range parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/shift_out_of_range.sq");
}

test "codegen: divide_by_zero on rem parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/divide_by_zero_rem.sq");
}

test "codegen: division_overflow on rem parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/division_overflow_rem.sq");
}

test "codegen: shift_out_of_range negative count parity (stderr + exit 1)" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/shift_out_of_range_negative.sq");
}

test "codegen: builtin_shadowed.sq parity (user fn shadows builtin name)" {
    // Mirrors the type/effect-checker shadowing pin (`tests/effect_check_test.zig:226-236`)
    // and the interpreter pin (`tests/interpreter_test.zig:850-858`). Pin that the
    // codegen call-site lookup also resolves the user fn first, so the binary
    // returns 7 (the user `now()`), not whatever monotonic-ns the builtin would.
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/builtin_shadowed.sq");
}

test "codegen: str_concat stdlib parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/stdlib_str_concat.sq");
}

test "codegen: int_to_str stdlib parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/stdlib_int_to_str.sq");
}

test "codegen: str_starts_with parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/str_starts_with.sq", "42\n");
}

test "codegen: str_ends_with parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/str_ends_with.sq", "42\n");
}

test "codegen: str_index_of parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/str_index_of.sq", "42\n");
}

test "codegen: str_split parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/str_split.sq", "42\n");
}

test "codegen: str_to_int parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/str_to_int.sq", "42\n");
}

test "codegen: f64 operations and conversions parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/f64_ops.sq", "42\n");
}

test "codegen: extern strlen lowers str split and runs" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_strlen.sq", "4\n");
}

test "codegen: extern cos links libm and runs" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_cos.sq", "42\n");
}

test "codegen: extern sidecar dedupes and suppresses libc" {
    try assertLlvmLinkSidecar(testing.allocator, "tests/cases/codegen-parity-native/extern_link_sidecar.sq", "-lm\n");
}

test "codegen: extern sidecar includes unused mixed libraries" {
    try assertLlvmLinkSidecar(testing.allocator, "tests/cases/codegen-parity-native/extern_link_sidecar_multi.sq", "-lm\n-lpthread\n");
}

test "codegen: non-unit extern expression statement emits call and runs" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_expr_stmt_i64.sq", "1\n");
    try assertLlvmOutputContains(testing.allocator, "tests/cases/codegen-parity-native/extern_expr_stmt_i64.sq", &.{
        "call i64 @squid_test_tick()",
    });
}

test "codegen: extern bool boundary uses zext and truncation checks" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_bool_boundary.sq", "42\n");
    try assertLlvmOutputContains(testing.allocator, "tests/cases/codegen-parity-native/extern_bool_boundary.sq", &.{
        "declare i8 @squid_test_is_set(i8)",
        "zext i1",
        "icmp ne i8",
    });
}

test "codegen: extern ptr parameter uses opaque pointer ABI" {
    try assertNativeStdout(testing.allocator, "tests/cases/codegen-parity-native/extern_ptr_passthrough.sq", "42\n");
    try assertLlvmOutputContains(testing.allocator, "tests/cases/codegen-parity-native/extern_ptr_passthrough.sq", &.{
        "declare i64 @squid_test_use_ptr(ptr)",
    });
}

test "codegen: str_to_float parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/f64_str_to_float.sq", "42\n");
}

test "codegen: UTF-8 str_codepoint_at parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/utf8_codepoint_at.sq", "42\n");
}

test "codegen: UTF-8 str_codepoint_byte_count parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/utf8_codepoint_byte_count.sq", "42\n");
}

test "codegen: UTF-8 str_is_valid_utf8 parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/utf8_is_valid.sq", "42\n");
}

test "codegen: UTF-8 str_codepoint_count parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/utf8_codepoint_count.sq", "42\n");
}

test "codegen: read_file success parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/read_file_success.sq");
}

test "codegen: read_file missing-file fail-fast parity" {
    // Paranoia: another test (or stale state from a prior run) could have created this
    // path. assertParity only checks interpreter==native, so a coexisting file would
    // silently degrade the test from a fail-fast pin into a happy-path comparison.
    std.Io.Dir.cwd().deleteFile(testing.io, "/tmp/squid-codegen-missing-file.txt") catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/read_file_missing.sq");
}

test "codegen: read_file on a directory (EISDIR) parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/read_file_isdir.sq");
}

test "codegen: write_file success parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/write_file_success.sq", "42\n");
}

test "codegen: write_file missing-parent parity" {
    try std.Io.Dir.cwd().deleteTree(testing.io, ".zig-cache/squid-codegen-missing-parent-phase14");
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/write_file_missing_parent.sq", "42\n");
}

test "codegen: spawn_process exit-code parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/spawn_process_exit.sq", "42\n");
}

test "codegen: spawn_process empty-argv trap parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/spawn_process_empty.sq");
}

test "codegen: result_basic.sq parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/result_basic.sq", "33\n");
}

test "codegen: result_err_match.sq parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/result_err_match.sq", "5\n");
}

test "codegen: nested_match_fserror.sq parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/nested_match_fserror.sq", "9\n");
}

test "codegen: match_arm_block_basic.sq parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/match_arm_block_basic.sq", "9\n");
}

test "codegen: match_arm_block_with_defer.sq parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/match_arm_block_with_defer.sq", "18\n");
}

test "codegen: str_at OOB fail-fast parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/str_at_oob.sq");
}

test "codegen: str_slice OOB fail-fast parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/str_slice_oob.sq");
}

test "codegen: allocator pass-through across user fn parity" {
    try assertParity(testing.allocator, "tests/cases/codegen-parity-all/allocator_passthrough.sq");
}

test "codegen: Phase 16 closures and stdlib helpers parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/lambda_phase16.sq", "42\n");
}

test "codegen: Phase 17 vec_each effect-polymorphic callback parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/phase17_vec_each.sq", "1\n2\n3\n0\n");
}

test "codegen: scan benchmark parity" {
    try assertParity(testing.allocator, "bench/scan/scan.sq");
}

test "codegen: defer_basic.sq parity and stdout" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/defer_basic.sq", "hi\n0\n");
}

test "codegen: defer_lifo.sq parity and stdout" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/defer_lifo.sq", "second\nfirst\n0\n");
}

test "codegen: defer_early_return_cross_scope.sq parity and stdout" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/defer_early_return_cross_scope.sq", "inner\nouter\n7\n");
}

test "codegen: defer_while_iteration.sq parity and stdout" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/defer_while_iteration.sq", "tick\ntick\ntick\n0\n");
}

test "codegen: defer_after_ensures.sq parity and stdout" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/defer_after_ensures.sq", "after-ensures\n0\n");
}

test "codegen: defer_eval_time.sq parity and stdout" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/defer_eval_time.sq", "second\n0\n");
}

test "codegen: defer_shadow.sq parity and stdout" {
    // Regression for Phase 7 Round 3 critical: outer-scope defer must not
    // resolve to an inner-scope `let` shadow when firing on early return.
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/defer_shadow.sq", "outer\n0\n");
}

test "codegen: generic id monomorphizes i64 and str" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try assertParityWithStdout(allocator, "tests/cases/codegen-parity-all/generic_id_i64_str.sq", "42\n");

    const fixture_abs = try fixturePath(allocator, "tests/cases/codegen-parity-all/generic_id_i64_str.sq");
    defer allocator.free(fixture_abs);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.ll", .data = "" });
    var ll_path_buf: [1024]u8 = undefined;
    const ll_len = try tmp.dir.realPathFile(testing.io, "out.ll", &ll_path_buf);
    const ll_path = ll_path_buf[0..ll_len];
    var outcome = try runArgv(allocator, &.{ squidcBinary(), "compile", fixture_abs, "-o", ll_path });
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const ir = try tmp.dir.readFileAlloc(testing.io, "out.ll", allocator, .limited(1024 * 1024));
    defer allocator.free(ir);
    try testing.expect(std.mem.indexOf(u8, ir, "@sq_2_id_3_i64") != null);
    try testing.expect(std.mem.indexOf(u8, ir, "@sq_2_id_3_str") != null);
}

test "codegen: stdlib option_unwrap_or parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/stdlib_option_unwrap_or.sq", "42\n");
}

test "codegen: stdlib option_is_some parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/stdlib_option_is_some.sq", "42\n");
}

test "codegen: stdlib option_is_none parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/stdlib_option_is_none.sq", "42\n");
}

test "codegen: stdlib result_unwrap_or parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/stdlib_result_unwrap_or.sq", "42\n");
}

test "codegen: stdlib result_is_ok parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/stdlib_result_is_ok.sq", "42\n");
}

test "codegen: stdlib result_is_err parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/stdlib_result_is_err.sq", "42\n");
}

test "codegen: generic mangling avoids delimiter collision" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/generic_mangling_collision.sq", "42\n");
}

test "codegen: generic mangling emits distinct length-prefixed symbols" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, "tests/cases/codegen-parity-all/generic_mangling_collision.sq", &tmp);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);

    const ll_bytes = try tmp.dir.readFileAlloc(testing.io, "out.ll", allocator, .limited(1 << 20));
    defer allocator.free(ll_bytes);

    // Both the generic instantiation and the user fn must emit distinct
    // length-prefixed symbols. A collision (regression of the Phase 9 lock)
    // would either produce one symbol shadowing the other or fail to link.
    try testing.expect(std.mem.indexOf(u8, ll_bytes, "@sq_9_unwrap_or_3_i64") != null);
    try testing.expect(std.mem.indexOf(u8, ll_bytes, "@sq_13_unwrap_or_i64") != null);
    try testing.expect(std.mem.indexOf(u8, ll_bytes, "@sq_main") != null);
}

test "codegen: multi-file program lowers to one LLVM IR file" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, "tests/cases/imports/cross_fn_main.sq", &tmp);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);

    const ll_bytes = try tmp.dir.readFileAlloc(testing.io, "out.ll", allocator, .limited(1 << 20));
    defer allocator.free(ll_bytes);
    try testing.expect(std.mem.indexOf(u8, ll_bytes, "@sq_main") != null);
    try testing.expect(std.mem.indexOf(u8, ll_bytes, "@sq_6_answer") != null);
}

test "codegen: cross-file generic mangling keeps length-prefix symbols" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, "tests/cases/imports/cross_file_generic_symbols.sq", &tmp);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);

    const ll_bytes = try tmp.dir.readFileAlloc(testing.io, "out.ll", allocator, .limited(1 << 20));
    defer allocator.free(ll_bytes);
    try testing.expect(std.mem.indexOf(u8, ll_bytes, "@sq_5_carry_3_i64") != null);
    try testing.expect(std.mem.indexOf(u8, ll_bytes, "@sq_5_carry_3_str") != null);
}

test "codegen: cross-file generic instantiation emits one specialization per type tuple" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try assertParityWithStdout(allocator, "tests/cases/imports/cross_file_generic_symbols.sq", "42\n");
    var outcome = try compileOnly(allocator, "tests/cases/imports/cross_file_generic_symbols.sq", &tmp);
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);

    const ll_bytes = try tmp.dir.readFileAlloc(testing.io, "out.ll", allocator, .limited(1 << 20));
    defer allocator.free(ll_bytes);
    try testing.expectEqual(@as(usize, 1), countLlvmDefinitions(ll_bytes, "@sq_5_carry_3_i64"));
    try testing.expectEqual(@as(usize, 1), countLlvmDefinitions(ll_bytes, "@sq_5_carry_3_str"));
    try testing.expectEqual(@as(usize, 0), countLlvmDefinitions(ll_bytes, "@sq_5_carry("));
}

test "codegen: generic let binding substitutes annotation" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/generic_let_binding.sq", "42\n");
}

test "codegen: vec i64 roundtrip parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/collection_vec_i64.sq", "9\n");
}

test "codegen: vec str roundtrip parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/collection_vec_str.sq", "2\n");
}

test "codegen: vec_get out of bounds returns none parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/collection_vec_get_oob.sq", "42\n");
}

test "codegen: zero-sized Vec(unit) length parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/collection_vec_unit_len.sq", "1\n");
}

test "codegen: hashmap i64 to i64 roundtrip parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/collection_hashmap_i64_i64.sq", "9\n");
}

test "codegen: hashmap str to i64 roundtrip parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/collection_hashmap_str_i64.sq", "42\n");
}

test "codegen: hashmap overwrite and len parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/collection_hashmap_overwrite_len.sq", "5\n");
}

test "codegen: trait generic dispatch parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/traits_generic_dispatch.sq", "42\n");
}

test "codegen: trait str hash parity" {
    try assertParityWithStdout(testing.allocator, "tests/cases/codegen-parity-all/traits_str_hash.sq", "42\n");
}

// ============================================================================
// Codegen-error fixtures (no clang invocation; assert CGN_* JSON)
// ============================================================================

test "codegen: recursive enum rejects with CGN_RECURSIVE_ENUM" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, "tests/cases/codegen-error/recursive_enum_rejected.sq", &tmp);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"codegen\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"CGN_RECURSIVE_ENUM\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"enum_name\":\"Tree\"") != null);
}

test "codegen: infinite generic instantiation rejects with CGN_INFINITE_INSTANTIATION" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, "tests/cases/codegen-error/generic_infinite_instantiation.sq", &tmp);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"codegen\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"CGN_INFINITE_INSTANTIATION\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"depth\":64") != null);
}

test "codegen: generic equality rejects unsupported instantiation" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, "tests/cases/codegen-error/generic_eq_unsupported.sq", &tmp);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"codegen\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"CGN_EQ_UNSUPPORTED_AT_INSTANTIATION\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"fn_name\":\"same\"") != null);
    // Pin the instantiated-type and type-args fields so a regression that
    // mis-labels the unsupported type or the bound type args is caught.
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"instantiated_type\":\"unit\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"type_args\":[\"unit\"]") != null);
}

test "codegen: cross-file generic equality JSON carries imported file annotation" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var outcome = try compileOnly(allocator, "tests/cases/imports/cross_file_codegen_eq_unsupported.sq", &tmp);
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"CGN_EQ_UNSUPPORTED_AT_INSTANTIATION\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"fn_name\":\"same\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"primary\":{\"start\":") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"file\":1") != null);
}

// ============================================================================
// Frontend-error fixtures via `squidc compile` (parity with `squidc check`)
// ============================================================================

test "codegen: type-check error in compile pipeline mirrors check" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "bad.sq", .data = "fn main() -> i64 { return true }\n" });
    var fixture_buf: [1024]u8 = undefined;
    const fixture_len = try tmp.dir.realPathFile(testing.io, "bad.sq", &fixture_buf);
    const fixture = fixture_buf[0..fixture_len];

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.ll", .data = "" });
    var ll_buf: [1024]u8 = undefined;
    const ll_len = try tmp.dir.realPathFile(testing.io, "out.ll", &ll_buf);
    const ll_path = ll_buf[0..ll_len];

    var outcome = try runArgv(allocator, &.{
        squidcBinary(), "compile", fixture, "-o", ll_path,
    });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"phase\":\"type\"") != null);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"") != null);
}
