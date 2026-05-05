const std = @import("std");

const Io = std.Io;
const Allocator = std.mem.Allocator;

const runs_per_binary = 5;

const Lang = enum { squid, c, rust, zig };

const Benchmark = struct {
    name: []const u8,
    stem: []const u8,
};

const benchmarks = [_]Benchmark{
    .{ .name = "fib", .stem = "fib" },
    .{ .name = "sum", .stem = "sum" },
    .{ .name = "matchopt", .stem = "matchopt" },
    .{ .name = "wordcount", .stem = "wordcount" },
    .{ .name = "scan", .stem = "scan" },
    .{ .name = "wordfreq", .stem = "wordfreq" },
    .{ .name = "lambda_pipeline", .stem = "lambda_pipeline" },
    .{ .name = "fnv1a", .stem = "fnv1a" },
    .{ .name = "fileroundtrip", .stem = "fileroundtrip" },
    .{ .name = "utf8_count", .stem = "utf8_count" },
    .{ .name = "dedup_traits", .stem = "dedup_traits" },
};

const RunResult = struct {
    stdout: []u8,
    stderr: []u8,
    exit: u8,
    elapsed_ns: u64,
    max_rss: usize,

    fn deinit(self: *RunResult, allocator: Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
};

const ResultRow = struct {
    benchmark: []const u8,
    lang: Lang,
    elapsed_ns: u64,
    max_rss: usize,
};

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const root = init.environ_map.get("SQUID_ROOT") orelse ".";
    const squidc = init.environ_map.get("SQUIDC_BIN") orelse "zig-out/bin/squidc";
    const clang = try clangPath(allocator, init.environ_map);
    defer allocator.free(clang);

    try Io.Dir.cwd().createDirPath(io, ".zig-cache/bench");

    var rows: std.ArrayList(ResultRow) = .empty;
    defer rows.deinit(allocator);

    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_writer.interface;
    try stdout.writeAll("| benchmark | impl | min time (ns) | peak RSS (KiB) |\n");
    try stdout.writeAll("|---|---:|---:|---:|\n");

    for (benchmarks) |bench| {
        var expected_stdout: ?[]u8 = null;
        defer if (expected_stdout) |bytes| allocator.free(bytes);

        inline for (.{ Lang.squid, Lang.c, Lang.rust, Lang.zig }) |lang| {
            const binary = try compileOne(allocator, io, root, squidc, clang, bench, lang);
            defer allocator.free(binary);

            var best: ?RunResult = null;
            for (0..runs_per_binary) |_| {
                var result = try runTimed(allocator, io, &.{binary}, .{ .path = root });
                if (result.exit != 0) {
                    std.debug.print("{s}/{s} failed: stderr={s}\n", .{ bench.name, @tagName(lang), result.stderr });
                    return error.BenchmarkFailed;
                }
                if (expected_stdout) |want| {
                    if (!std.mem.eql(u8, want, result.stdout)) {
                        std.debug.print("stdout mismatch for {s}/{s}\nwant: {s}\ngot: {s}\n", .{
                            bench.name,
                            @tagName(lang),
                            want,
                            result.stdout,
                        });
                        return error.StdoutMismatch;
                    }
                } else {
                    expected_stdout = try allocator.dupe(u8, result.stdout);
                }

                if (best == null or result.elapsed_ns < best.?.elapsed_ns) {
                    if (best) |*old| old.deinit(allocator);
                    best = result;
                } else {
                    result.deinit(allocator);
                }
            }

            const picked = best.?;
            try rows.append(allocator, .{
                .benchmark = bench.name,
                .lang = lang,
                .elapsed_ns = picked.elapsed_ns,
                .max_rss = picked.max_rss,
            });
            try stdout.print("| {s} | {s} | {d} | {d} |\n", .{
                bench.name,
                @tagName(lang),
                picked.elapsed_ns,
                picked.max_rss / 1024,
            });
            var picked_mut = picked;
            picked_mut.deinit(allocator);
        }
    }
    try stdout.flush();

    var tsv: Io.Writer.Allocating = .init(allocator);
    defer tsv.deinit();
    try tsv.writer.writeAll("benchmark\timpl\tmin_time_ns\tpeak_rss_bytes\n");
    for (rows.items) |row| {
        try tsv.writer.print("{s}\t{s}\t{d}\t{d}\n", .{
            row.benchmark,
            @tagName(row.lang),
            row.elapsed_ns,
            row.max_rss,
        });
    }
    const bytes = try tsv.toOwnedSlice();
    defer allocator.free(bytes);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = "bench/results.tsv", .data = bytes });
}

fn clangPath(allocator: Allocator, env: *const std.process.Environ.Map) ![]u8 {
    if (env.get("LLVM_BINDIR")) |bindir| {
        return std.fs.path.join(allocator, &.{ bindir, "clang" });
    }
    return allocator.dupe(u8, "clang");
}

fn compileOne(
    allocator: Allocator,
    io: Io,
    root: []const u8,
    squidc: []const u8,
    clang: []const u8,
    bench: Benchmark,
    lang: Lang,
) ![]u8 {
    const out_dir = try std.fs.path.join(allocator, &.{ ".zig-cache", "bench", bench.name });
    defer allocator.free(out_dir);
    try Io.Dir.cwd().createDirPath(io, out_dir);

    const binary_name = try std.fmt.allocPrint(allocator, "{s}-{s}", .{ bench.stem, @tagName(lang) });
    defer allocator.free(binary_name);
    const binary = try std.fs.path.join(allocator, &.{ root, out_dir, binary_name });

    const source = try sourcePath(allocator, root, bench, lang);
    defer allocator.free(source);

    switch (lang) {
        .squid => {
            const ll = try std.fs.path.join(allocator, &.{ root, out_dir, "out.ll" });
            defer allocator.free(ll);
            try runChecked(allocator, io, &.{ squidc, "compile", source, "-o", ll }, .{ .path = root });
            const runtime = try std.fs.path.join(allocator, &.{ root, "runtime", "squid_runtime.c" });
            defer allocator.free(runtime);
            try runChecked(allocator, io, &.{ clang, "-O2", ll, runtime, "-o", binary }, .{ .path = root });
        },
        .c => try runChecked(allocator, io, &.{ "cc", "-O2", source, "-o", binary }, .{ .path = root }),
        .rust => try runChecked(allocator, io, &.{ "rustc", "-O", source, "-o", binary }, .{ .path = root }),
        .zig => {
            const emit_arg = try std.fmt.allocPrint(allocator, "-femit-bin={s}", .{binary});
            defer allocator.free(emit_arg);
            try runChecked(allocator, io, &.{ "zig", "build-exe", "-O", "ReleaseFast", source, emit_arg }, .{ .path = root });
        },
    }

    return binary;
}

fn sourcePath(allocator: Allocator, root: []const u8, bench: Benchmark, lang: Lang) ![]u8 {
    const ext = switch (lang) {
        .squid => "sq",
        .c => "c",
        .rust => "rs",
        .zig => "zig",
    };
    const file = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ bench.stem, ext });
    defer allocator.free(file);
    return std.fs.path.join(allocator, &.{ root, "bench", bench.name, file });
}

fn runChecked(allocator: Allocator, io: Io, argv: []const []const u8, cwd: std.process.Child.Cwd) !void {
    var result = try runTimed(allocator, io, argv, cwd);
    defer result.deinit(allocator);
    if (result.exit != 0) {
        std.debug.print("command failed:", .{});
        for (argv) |arg| std.debug.print(" {s}", .{arg});
        std.debug.print("\nstderr={s}\n", .{result.stderr});
        return error.CommandFailed;
    }
}

fn runTimed(allocator: Allocator, io: Io, argv: []const []const u8, cwd: std.process.Child.Cwd) !RunResult {
    const start = Io.Timestamp.now(io, .awake).nanoseconds;
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .cwd = cwd,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
        .request_resource_usage_statistics = true,
    });
    defer child.kill(io);

    var multi_reader_buffer: Io.File.MultiReader.Buffer(2) = undefined;
    var multi_reader: Io.File.MultiReader = undefined;
    multi_reader.init(allocator, io, multi_reader_buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer multi_reader.deinit();

    const stdout_reader = multi_reader.reader(0);
    const stderr_reader = multi_reader.reader(1);

    while (multi_reader.fill(64, .none)) |_| {
        if (stdout_reader.buffered().len > 1024 * 1024) return error.StreamTooLong;
        if (stderr_reader.buffered().len > 1024 * 1024) return error.StreamTooLong;
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => |e| return e,
    }
    try multi_reader.checkAnyError();

    const term = try child.wait(io);
    const end = Io.Timestamp.now(io, .awake).nanoseconds;
    const elapsed: u64 = @intCast(if (end >= start) end - start else 0);

    const stdout_slice = try multi_reader.toOwnedSlice(0);
    errdefer allocator.free(stdout_slice);
    const stderr_slice = try multi_reader.toOwnedSlice(1);
    errdefer allocator.free(stderr_slice);

    return .{
        .stdout = stdout_slice,
        .stderr = stderr_slice,
        .exit = switch (term) {
            .exited => |c| c,
            else => 255,
        },
        .elapsed_ns = elapsed,
        .max_rss = child.resource_usage_statistics.getMaxRss() orelse 0,
    };
}
