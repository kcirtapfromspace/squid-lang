const std = @import("std");
const testing = std.testing;
const build_options = @import("build_options");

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

fn runtimeIncludeArg(allocator: std.mem.Allocator) ![]const u8 {
    const runtime = try std.fs.path.join(allocator, &.{ squidRoot(), "runtime" });
    defer allocator.free(runtime);
    return std.fmt.allocPrint(allocator, "-I{s}", .{runtime});
}

fn fixturePath(allocator: std.mem.Allocator, name: []const u8) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "examples", "markdown", "fixtures", name });
}

fn sourcePath(allocator: std.mem.Allocator) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "examples", "markdown", "main.sq" });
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
        .cwd = .{ .path = squidRoot() },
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
    const bytes = std.Io.Dir.cwd().readFileAlloc(testing.io, sidecar, allocator, .limited(64 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(bytes);
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        if (line.len != 0) try argv.append(allocator, try allocator.dupe(u8, line));
    }
}

fn deleteActuals(allocator: std.mem.Allocator) !void {
    inline for (.{ "hello.actual.html", "full.actual.html", "edge.actual.html" }) |name| {
        const path = try fixturePath(allocator, name);
        defer allocator.free(path);
        std.Io.Dir.cwd().deleteFile(testing.io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }
}

fn readFixture(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    const path = try fixturePath(allocator, name);
    defer allocator.free(path);
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, allocator, .limited(256 * 1024));
}

fn printDiff(allocator: std.mem.Allocator, expected_name: []const u8, actual_name: []const u8) void {
    const expected = fixturePath(allocator, expected_name) catch return;
    defer allocator.free(expected);
    const actual = fixturePath(allocator, actual_name) catch return;
    defer allocator.free(actual);
    var diff = runArgv(allocator, &.{ "diff", "-u", expected, actual }) catch return;
    defer diff.deinit(allocator);
    if (diff.stdout.len != 0) std.debug.print("{s}", .{diff.stdout});
    if (diff.stderr.len != 0) std.debug.print("{s}", .{diff.stderr});
}

fn expectFixtureEqual(allocator: std.mem.Allocator, expected_name: []const u8, actual_name: []const u8) !void {
    const expected = try readFixture(allocator, expected_name);
    defer allocator.free(expected);
    const actual = try readFixture(allocator, actual_name);
    defer allocator.free(actual);
    testing.expectEqualStrings(expected, actual) catch |err| {
        printDiff(allocator, expected_name, actual_name);
        return err;
    };
}

fn runInterpreter(allocator: std.mem.Allocator) !void {
    const src = try sourcePath(allocator);
    defer allocator.free(src);
    var outcome = try runArgv(allocator, &.{ squidcBinary(), "run", src });
    defer outcome.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), outcome.exit);
    try testing.expectEqualStrings("0\n", outcome.stdout);
    try testing.expectEqualStrings("", outcome.stderr);
}

fn runEmitC(allocator: std.mem.Allocator, tmp: *std.testing.TmpDir) !void {
    const src = try sourcePath(allocator);
    defer allocator.free(src);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.c", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.bin", .data = "" });
    var c_buf: [1024]u8 = undefined;
    var bin_buf: [1024]u8 = undefined;
    const c_path = c_buf[0..try tmp.dir.realPathFile(testing.io, "out.c", &c_buf)];
    const bin_path = bin_buf[0..try tmp.dir.realPathFile(testing.io, "out.bin", &bin_buf)];

    var emit = try runArgv(allocator, &.{ squidcBinary(), "emit-c", src, "-o", c_path });
    defer emit.deinit(allocator);
    if (emit.exit != 0) {
        std.debug.print("squidc emit-c failed:\n{s}", .{emit.stderr});
        return error.EmitCFailed;
    }

    const clang = try clangPath(allocator);
    defer allocator.free(clang);
    var probe = runArgv(allocator, &.{ clang, "--version" }) catch |err| {
        std.debug.print("skipping markdown C parity: clang not found ({t})\n", .{err});
        return error.SkipZigTest;
    };
    defer probe.deinit(allocator);
    if (probe.exit != 0) {
        std.debug.print("skipping markdown C parity: clang probe failed\n", .{});
        return error.SkipZigTest;
    }

    const runtime = try runtimePath(allocator);
    defer allocator.free(runtime);
    const ffi_helpers = try ffiHelpersPath(allocator);
    defer allocator.free(ffi_helpers);
    const include = try runtimeIncludeArg(allocator);
    defer allocator.free(include);

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.appendSlice(allocator, &.{ clang, c_path, runtime, ffi_helpers, include, "-o", bin_path });
    const owned_arg_start = argv.items.len;
    try appendSidecarArgs(allocator, &argv, c_path);
    defer for (argv.items[owned_arg_start..]) |arg| allocator.free(arg);

    var link = try runArgv(allocator, argv.items);
    defer link.deinit(allocator);
    if (link.exit != 0) {
        std.debug.print("clang failed:\n{s}", .{link.stderr});
        return error.ClangFailed;
    }

    var native = try runArgv(allocator, &.{bin_path});
    defer native.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), native.exit);
    try testing.expectEqualStrings("0\n", native.stdout);
    try testing.expectEqualStrings("", native.stderr);
}

fn runLlvm(allocator: std.mem.Allocator, tmp: *std.testing.TmpDir) !void {
    if (!build_options.with_llvm) {
        std.debug.print("skipping markdown LLVM parity: squidc was built without LLVM; rerun with -Dwith-llvm=true when llvm-config is available\n", .{});
        return;
    }

    const src = try sourcePath(allocator);
    defer allocator.free(src);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.ll", .data = "" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "out.bin", .data = "" });
    var ll_buf: [1024]u8 = undefined;
    var bin_buf: [1024]u8 = undefined;
    const ll_path = ll_buf[0..try tmp.dir.realPathFile(testing.io, "out.ll", &ll_buf)];
    const bin_path = bin_buf[0..try tmp.dir.realPathFile(testing.io, "out.bin", &bin_buf)];

    var compile = try runArgv(allocator, &.{ squidcBinary(), "compile", src, "-o", ll_path });
    defer compile.deinit(allocator);
    if (compile.exit != 0) {
        std.debug.print("squidc compile failed:\n{s}", .{compile.stderr});
        return error.CompileFailed;
    }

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

    var link = try runArgv(allocator, argv.items);
    defer link.deinit(allocator);
    if (link.exit != 0) {
        std.debug.print("clang failed:\n{s}", .{link.stderr});
        return error.LinkFailed;
    }

    var native = try runArgv(allocator, &.{bin_path});
    defer native.deinit(allocator);
    try testing.expectEqual(@as(u8, 0), native.exit);
    try testing.expectEqualStrings("0\n", native.stdout);
    try testing.expectEqualStrings("", native.stderr);
}

test "markdown exemplar: fixtures and backend parity" {
    const allocator = testing.allocator;

    try deleteActuals(allocator);
    try runInterpreter(allocator);
    try expectFixtureEqual(allocator, "hello.html", "hello.actual.html");
    try expectFixtureEqual(allocator, "full.html", "full.actual.html");
    try expectFixtureEqual(allocator, "edge.html", "edge.actual.html");
    const interp_hello = try readFixture(allocator, "hello.actual.html");
    defer allocator.free(interp_hello);
    const interp_full = try readFixture(allocator, "full.actual.html");
    defer allocator.free(interp_full);
    const interp_edge = try readFixture(allocator, "edge.actual.html");
    defer allocator.free(interp_edge);

    var c_tmp = std.testing.tmpDir(.{});
    defer c_tmp.cleanup();
    try deleteActuals(allocator);
    try runEmitC(allocator, &c_tmp);
    const c_hello = try readFixture(allocator, "hello.actual.html");
    defer allocator.free(c_hello);
    const c_full = try readFixture(allocator, "full.actual.html");
    defer allocator.free(c_full);
    const c_edge = try readFixture(allocator, "edge.actual.html");
    defer allocator.free(c_edge);
    try testing.expectEqualStrings(interp_hello, c_hello);
    try testing.expectEqualStrings(interp_full, c_full);
    try testing.expectEqualStrings(interp_edge, c_edge);

    var llvm_tmp = std.testing.tmpDir(.{});
    defer llvm_tmp.cleanup();
    if (build_options.with_llvm) {
        try deleteActuals(allocator);
        try runLlvm(allocator, &llvm_tmp);
        const llvm_hello = try readFixture(allocator, "hello.actual.html");
        defer allocator.free(llvm_hello);
        const llvm_full = try readFixture(allocator, "full.actual.html");
        defer allocator.free(llvm_full);
        const llvm_edge = try readFixture(allocator, "edge.actual.html");
        defer allocator.free(llvm_edge);
        try testing.expectEqualStrings(interp_hello, llvm_hello);
        try testing.expectEqualStrings(interp_full, llvm_full);
        try testing.expectEqualStrings(interp_edge, llvm_edge);
    } else {
        try runLlvm(allocator, &llvm_tmp);
    }
}
