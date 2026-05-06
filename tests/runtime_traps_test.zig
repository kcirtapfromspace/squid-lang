const std = @import("std");
const testing = std.testing;

const TrapCase = struct {
    rel: []const u8,
    stderr: []const u8,
    c_parity: bool = true,
};

const trap_cases = [_]TrapCase{
    .{ .rel = "tests/cases/runtime-traps/str_at_oob.sq", .stderr = "runtime error: str_at oob: index 9 len 3\n" },
    .{ .rel = "tests/cases/runtime-traps/str_slice_oob.sq", .stderr = "runtime error: str_slice oob: start 2 end 5 len 3\n" },
    .{ .rel = "tests/cases/runtime-traps/divide_by_zero.sq", .stderr = "runtime error: divide_by_zero at 31..36\n" },
    .{ .rel = "tests/cases/runtime-traps/division_overflow.sq", .stderr = "runtime error: division_overflow at 70..78\n" },
    .{ .rel = "tests/cases/runtime-traps/integer_overflow.sq", .stderr = "runtime error: integer_overflow at 31..54\n" },
    .{ .rel = "tests/cases/runtime-traps/shift_out_of_range.sq", .stderr = "runtime error: shift_out_of_range at 31..38\n" },
    .{ .rel = "tests/cases/runtime-traps/contract_violation_requires.sq", .stderr = "runtime error: contract_violation requires at 35..41\n" },
    .{ .rel = "tests/cases/runtime-traps/contract_violation_ensures.sq", .stderr = "runtime error: contract_violation ensures at 28..39\n" },
    .{ .rel = "tests/cases/runtime-traps/str_split_empty_sep.sq", .stderr = "runtime error: str_split_empty_sep at 42..75\n" },
    .{ .rel = "tests/cases/runtime-traps/spawn_process_empty_argv.sq", .stderr = "runtime error: spawn_process_empty_argv at 105..127\n" },
    .{ .rel = "tests/cases/runtime-traps/spawn_process_failed.sq", .stderr = "runtime error: spawn_process_failed at 159..181\n" },
    .{ .rel = "tests/cases/runtime-traps/ffi_not_supported_in_interpreter.sq", .stderr = "runtime error: ffi_not_supported_in_interpreter at 93..117\n", .c_parity = false },
};

fn squidcBinary() []const u8 {
    return testing.environ.getPosix("SQUIDC_BIN") orelse "zig-out/bin/squidc";
}

fn squidRoot() []const u8 {
    return testing.environ.getPosix("SQUID_ROOT") orelse ".";
}

fn fixturePath(allocator: std.mem.Allocator, rel: []const u8) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), rel });
}

fn runtimePath(allocator: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "runtime", "squid_runtime.c" });
}

fn runtimeIncludePath(allocator: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "runtime" });
}

fn ffiHelpersPath(allocator: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "tests", "ffi_helpers.c" });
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
            .exited => |code| code,
            else => 255,
        },
    };
}

fn clangPath(allocator: std.mem.Allocator) ![]const u8 {
    if (testing.environ.getPosix("CLANG_PATH")) |path| return try allocator.dupe(u8, path);
    return try allocator.dupe(u8, "clang");
}

fn requireClang(allocator: std.mem.Allocator) ![]const u8 {
    const clang = try clangPath(allocator);
    var probe = runArgv(allocator, &.{ clang, "--version" }) catch |err| {
        std.debug.print("skipping runtime trap C parity: clang not found ({t})\n", .{err});
        allocator.free(clang);
        return error.SkipZigTest;
    };
    defer probe.deinit(allocator);
    if (probe.exit != 0) {
        std.debug.print("skipping runtime trap C parity: clang probe failed\n", .{});
        allocator.free(clang);
        return error.SkipZigTest;
    }
    return clang;
}

fn emitCCompileRun(allocator: std.mem.Allocator, rel: []const u8, tmp: *std.testing.TmpDir) !Outcome {
    const fixture_abs = try fixturePath(allocator, rel);
    defer allocator.free(fixture_abs);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.c", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.bin", .data = "" });
    var c_buf: [1024]u8 = undefined;
    var bin_buf: [1024]u8 = undefined;
    const c_len = try tmp.dir.realPathFile(testing.io, "out.c", &c_buf);
    const bin_len = try tmp.dir.realPathFile(testing.io, "out.bin", &bin_buf);
    const c_path = c_buf[0..c_len];
    const bin_path = bin_buf[0..bin_len];

    var emit = try runArgv(allocator, &.{ squidcBinary(), "emit-c", fixture_abs, "-o", c_path });
    defer emit.deinit(allocator);
    if (emit.exit != 0) {
        std.debug.print("emit-c failed for {s}: {s}\n", .{ rel, emit.stderr });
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
    const ffi_helpers = try ffiHelpersPath(allocator);
    defer allocator.free(ffi_helpers);

    var link = try runArgv(allocator, &.{ clang, c_path, runtime, ffi_helpers, include_arg, "-o", bin_path });
    defer link.deinit(allocator);
    if (link.exit != 0) {
        std.debug.print("clang failed for {s}: {s}\n", .{ rel, link.stderr });
        return error.ClangFailed;
    }

    return runArgv(allocator, &.{bin_path});
}

test "runtime trap fixtures have exact interpreter stderr and exit code" {
    for (trap_cases) |case| {
        const path = try fixturePath(testing.allocator, case.rel);
        defer testing.allocator.free(path);
        var outcome = try runArgv(testing.allocator, &.{ squidcBinary(), "run", path });
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(@as(u8, 1), outcome.exit);
        try testing.expectEqualStrings("", outcome.stdout);
        testing.expectEqualStrings(case.stderr, outcome.stderr) catch |err| {
            std.debug.print("runtime trap stderr mismatch for {s}\n", .{case.rel});
            return err;
        };
    }
}

test "runtime trap fixtures with shared runtime hooks match C emitter stderr" {
    for (trap_cases) |case| {
        if (!case.c_parity) continue;
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var outcome = try emitCCompileRun(testing.allocator, case.rel, &tmp);
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(@as(u8, 1), outcome.exit);
        try testing.expectEqualStrings("", outcome.stdout);
        testing.expectEqualStrings(case.stderr, outcome.stderr) catch |err| {
            std.debug.print("C runtime trap stderr mismatch for {s}\n", .{case.rel});
            return err;
        };
    }
}
