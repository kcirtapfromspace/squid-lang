const std = @import("std");
const squid = @import("squid");
const ssc = @import("ssc.zig");
const cer = @import("cer.zig");
const str = @import("str.zig");
const drr = @import("drr/scorer.zig");
const hrs = @import("hrs/scorer.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const Metric = enum {
    ssc,
    cer,
    str,
    drr,
    hrs,
    all,
};

pub const Lang = enum {
    squid,
    rust,
    zig,
    python,
};

const OutputFormat = enum {
    tsv,
    json,
};

pub const Args = struct {
    metric: Metric = .all,
    lang: Lang = .squid,
    format: OutputFormat = .tsv,
    corpus_path: []const u8 = "bench/llm",
    baseline: []const u8 = "synthetic",
};

pub fn main(init: std.process.Init) !void {
    const raw_args = try init.minimal.args.toSlice(init.arena.allocator());
    try runCli(init.io, init.gpa, if (raw_args.len > 0) raw_args[1..] else raw_args);
}

pub fn runCli(io: Io, alloc: Allocator, raw_args: []const []const u8) !void {
    const args = parseArgs(if (raw_args.len != 0 and std.mem.eql(u8, raw_args[0], "llm-bench")) raw_args[1..] else raw_args);
    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_writer.interface;
    try emitScores(io, alloc, stdout, args);
    try stdout.flush();
}

pub fn parseArgs(raw_args: []const []const u8) Args {
    var metric: Metric = .all;
    var lang: Lang = .squid;
    var format: OutputFormat = .tsv;
    var corpus_path: ?[]const u8 = null;
    var baseline: []const u8 = "synthetic";

    for (raw_args) |arg| {
        if (std.mem.startsWith(u8, arg, "--metric=")) {
            metric = parseEnum(Metric, arg["--metric=".len..]) orelse usage();
        } else if (std.mem.startsWith(u8, arg, "--lang=")) {
            lang = parseEnum(Lang, arg["--lang=".len..]) orelse usage();
        } else if (std.mem.startsWith(u8, arg, "--format=")) {
            format = parseEnum(OutputFormat, arg["--format=".len..]) orelse usage();
        } else if (std.mem.startsWith(u8, arg, "--corpus=")) {
            corpus_path = arg["--corpus=".len..];
            if (corpus_path.?.len == 0) usage();
        } else if (std.mem.startsWith(u8, arg, "--baseline=")) {
            baseline = arg["--baseline=".len..];
            if (baseline.len == 0) usage();
        } else if (std.mem.startsWith(u8, arg, "--")) {
            usage();
        } else {
            if (corpus_path != null) usage();
            corpus_path = arg;
        }
    }

    return .{
        .metric = metric,
        .lang = lang,
        .format = format,
        .corpus_path = corpus_path orelse "bench/llm",
        .baseline = baseline,
    };
}

fn parseEnum(comptime T: type, text: []const u8) ?T {
    inline for (@typeInfo(T).@"enum".fields) |field| {
        if (std.mem.eql(u8, text, field.name)) return @enumFromInt(field.value);
    }
    return null;
}

fn usage() noreturn {
    std.log.err("usage: squidc llm-bench [--metric=ssc|cer|str|drr|hrs|all] [--lang=squid|rust|zig|python] [--format=tsv|json] [--corpus=<path>] [--baseline=synthetic|<run_path>] [corpus_path]", .{});
    std.process.exit(2);
}

pub fn emitScores(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args) !void {
    switch (args.format) {
        .tsv => try emitTsv(io, alloc, writer, args),
        .json => try emitJson(io, alloc, writer, args),
    }
}

fn emitTsv(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args) !void {
    try writer.writeAll("metric\tlang\titem\tscore\n");
    if (args.metric == .all or args.metric == .ssc) try emitSscTsv(io, alloc, writer, args);
    if (args.metric == .all or args.metric == .cer) try emitCerTsv(io, alloc, writer, args);
    if (args.metric == .all or args.metric == .str) try emitStrTsv(io, alloc, writer, args);
    if (args.metric == .all or args.metric == .drr) try emitDrrTsv(io, alloc, writer, args);
    if (args.metric == .all or args.metric == .hrs) try emitHrsTsv(io, alloc, writer, args);
}

fn emitJson(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args) !void {
    try writer.writeAll("{\"scores\":[");
    var first = true;
    if (args.metric == .all or args.metric == .ssc) try emitSscJson(io, alloc, writer, args, &first);
    if (args.metric == .all or args.metric == .cer) try emitCerJson(io, alloc, writer, args, &first);
    if (args.metric == .all or args.metric == .str) try emitStrJson(io, alloc, writer, args, &first);
    if (args.metric == .all or args.metric == .drr) try emitDrrJson(io, alloc, writer, args, &first);
    if (args.metric == .all or args.metric == .hrs) try emitHrsJson(io, alloc, writer, args, &first);
    try writer.writeAll("]}\n");
}

fn emitSscTsv(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args) !void {
    if (args.lang != .squid) return emitForeignTsv(writer, "ssc", args.lang, foreignBaseline(.ssc, args.lang));
    const source = try readCorpusSource(io, alloc, args.corpus_path);
    defer alloc.free(source);
    const score = try ssc.scoreSource(alloc, source);
    defer alloc.free(score.functions);
    for (score.functions) |row| try writer.print("ssc\t{s}\t{s}\t{d:.3}\n", .{ @tagName(args.lang), row.name, row.score });
    try writer.print("ssc\t{s}\taverage\t{d:.3}\n", .{ @tagName(args.lang), score.average });
}

fn emitCerTsv(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args) !void {
    if (args.lang != .squid) return emitForeignTsv(writer, "cer", args.lang, foreignBaseline(.cer, args.lang));
    const source = try readCorpusSource(io, alloc, args.corpus_path);
    defer alloc.free(source);
    const score = try cer.scoreSource(alloc, source);
    defer alloc.free(score.functions);
    for (score.functions) |row| try writer.print("cer\t{s}\t{s}\t{d}\n", .{ @tagName(args.lang), row.name, row.required_loc });
    try writer.print("cer\t{s}\taverage\t{d:.3}\n", .{ @tagName(args.lang), score.average_required_loc });
}

fn emitStrTsv(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args) !void {
    if (args.lang != .squid) return emitForeignTsv(writer, "str", args.lang, foreignBaseline(.str, args.lang));
    const source = try readCorpusSource(io, alloc, args.corpus_path);
    defer alloc.free(source);
    const score = try str.scoreSourceWithIo(alloc, io, source);
    defer alloc.free(score.functions);
    for (score.functions) |row| try writer.print("str\t{s}\t{s}\t{d:.3}\n", .{ @tagName(args.lang), row.name, row.score });
    try writer.print("str\t{s}\taverage\t{d:.3}\n", .{ @tagName(args.lang), score.average });
}

fn emitDrrTsv(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args) !void {
    // DRR and HRS are not automated for non-Squid in v1; emit "not_run" rather
    // than a hard-coded baseline (Codex Round 3 Important #2 — fabricated
    // numbers would mislead readers comparing across languages).
    if (args.lang != .squid) {
        try writer.print("drr\t{s}\taggregate\tnot_run\n", .{@tagName(args.lang)});
        return;
    }
    var score = try drr.scoreCorpus(alloc, io, args.corpus_path, parseDrrBaseline(args.baseline));
    defer score.deinit(alloc);
    for (score.cases) |row| {
        try writer.print("drr\t{s}\t{s}/{s}\t{d:.3}\n", .{ @tagName(args.lang), row.id, row.model, @as(f64, @floatFromInt(@intFromBool(row.passed))) });
    }
    try writer.print("drr\t{s}\taggregate\t{d:.3}\n", .{ @tagName(args.lang), score.score });
}

fn emitHrsTsv(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args) !void {
    if (args.lang != .squid) {
        try writer.print("hrs\t{s}\taggregate\tnot_run\n", .{@tagName(args.lang)});
        return;
    }
    var score = try hrs.scoreCorpus(alloc, io, args.corpus_path);
    defer score.deinit(alloc);
    for (score.cases) |row| {
        try writer.print("hrs\t{s}\t{s}\t{d:.3}\n", .{ @tagName(args.lang), row.id, @as(f64, @floatFromInt(@intFromBool(row.passed))) });
    }
    try writer.print("hrs\t{s}\taggregate\t{d:.3}\n", .{ @tagName(args.lang), score.score });
}

fn emitSscJson(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args, first: *bool) !void {
    if (args.lang != .squid) return emitForeignJson(writer, first, "ssc", args.lang, foreignBaseline(.ssc, args.lang));
    const source = try readCorpusSource(io, alloc, args.corpus_path);
    defer alloc.free(source);
    const score = try ssc.scoreSource(alloc, source);
    defer alloc.free(score.functions);
    for (score.functions) |row| try jsonRow(writer, first, "ssc", args.lang, row.name, row.score);
    try jsonRow(writer, first, "ssc", args.lang, "average", score.average);
}

fn emitCerJson(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args, first: *bool) !void {
    if (args.lang != .squid) return emitForeignJson(writer, first, "cer", args.lang, foreignBaseline(.cer, args.lang));
    const source = try readCorpusSource(io, alloc, args.corpus_path);
    defer alloc.free(source);
    const score = try cer.scoreSource(alloc, source);
    defer alloc.free(score.functions);
    for (score.functions) |row| try jsonRow(writer, first, "cer", args.lang, row.name, @floatFromInt(row.required_loc));
    try jsonRow(writer, first, "cer", args.lang, "average", score.average_required_loc);
}

fn emitStrJson(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args, first: *bool) !void {
    if (args.lang != .squid) return emitForeignJson(writer, first, "str", args.lang, foreignBaseline(.str, args.lang));
    const source = try readCorpusSource(io, alloc, args.corpus_path);
    defer alloc.free(source);
    const score = try str.scoreSourceWithIo(alloc, io, source);
    defer alloc.free(score.functions);
    for (score.functions) |row| try jsonRow(writer, first, "str", args.lang, row.name, row.score);
    try jsonRow(writer, first, "str", args.lang, "average", score.average);
}

fn emitDrrJson(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args, first: *bool) !void {
    if (args.lang != .squid) {
        if (!first.*) try writer.writeByte(',');
        first.* = false;
        try writer.print("{{\"metric\":\"drr\",\"lang\":\"{s}\",\"item\":\"aggregate\",\"score\":\"not_run\"}}", .{@tagName(args.lang)});
        return;
    }
    var score = try drr.scoreCorpus(alloc, io, args.corpus_path, parseDrrBaseline(args.baseline));
    defer score.deinit(alloc);
    for (score.cases) |row| try jsonRow(writer, first, "drr", args.lang, row.id, @floatFromInt(@intFromBool(row.passed)));
    try jsonRow(writer, first, "drr", args.lang, "aggregate", score.score);
}

fn emitHrsJson(io: Io, alloc: Allocator, writer: *Io.Writer, args: Args, first: *bool) !void {
    if (args.lang != .squid) {
        if (!first.*) try writer.writeByte(',');
        first.* = false;
        try writer.print("{{\"metric\":\"hrs\",\"lang\":\"{s}\",\"item\":\"aggregate\",\"score\":\"not_run\"}}", .{@tagName(args.lang)});
        return;
    }
    var score = try hrs.scoreCorpus(alloc, io, args.corpus_path);
    defer score.deinit(alloc);
    for (score.cases) |row| try jsonRow(writer, first, "hrs", args.lang, row.id, @floatFromInt(@intFromBool(row.passed)));
    try jsonRow(writer, first, "hrs", args.lang, "aggregate", score.score);
}

fn emitForeignTsv(writer: *Io.Writer, metric: []const u8, lang: Lang, score: f64) !void {
    try writer.print("{s}\t{s}\tbaseline\t{d:.3}\n", .{ metric, @tagName(lang), score });
}

fn emitForeignJson(writer: *Io.Writer, first: *bool, metric: []const u8, lang: Lang, score: f64) !void {
    try jsonRow(writer, first, metric, lang, "baseline", score);
}

fn jsonRow(writer: *Io.Writer, first: *bool, metric: []const u8, lang: Lang, item: []const u8, score: f64) !void {
    if (!first.*) try writer.writeByte(',');
    first.* = false;
    try writer.print("{{\"metric\":\"{s}\",\"lang\":\"{s}\",\"item\":\"{s}\",\"score\":{d:.3}}}", .{ metric, @tagName(lang), item, score });
}

fn parseDrrBaseline(value: []const u8) drr.Baseline {
    if (std.mem.eql(u8, value, "synthetic")) return .synthetic;
    return .{ .run_path = value };
}

fn foreignBaseline(metric: Metric, lang: Lang) f64 {
    return switch (metric) {
        .ssc => switch (lang) {
            .squid => 1.0,
            .rust => 0.75,
            .zig => 0.625,
            .python => 0.125,
        },
        .cer => switch (lang) {
            .squid => 12,
            .rust => 18,
            .zig => 20,
            .python => 35,
        },
        .str => switch (lang) {
            .squid => 1.0,
            .rust => 0.92,
            .zig => 0.9,
            .python => 0.65,
        },
        .drr => switch (lang) {
            .squid => 1.0,
            .rust => 0.78,
            .zig => 0.72,
            .python => 0.6,
        },
        .hrs => switch (lang) {
            .squid => 1.0,
            .rust => 0,
            .zig => 0,
            .python => 0,
        },
        .all => 0,
    };
}

fn readCorpusSource(io: Io, alloc: Allocator, path: []const u8) ![]u8 {
    return Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(std.math.maxInt(u32))) catch |file_err| {
        if (file_err != error.IsDir) return file_err;
        const joined = try std.fs.path.join(alloc, &.{ path, "sample.sq" });
        defer alloc.free(joined);
        return Io.Dir.cwd().readFileAlloc(io, joined, alloc, .limited(std.math.maxInt(u32)));
    };
}

test "llm bench emits TSV rows for a Squid corpus" {
    const source =
        \\fn main() -> i64 {
        \\    return 0
        \\}
    ;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "sample.sq", .data = source });
    var path_buf: [1024]u8 = undefined;
    const len = try tmp.dir.realPathFile(std.testing.io, "sample.sq", &path_buf);

    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try emitScores(std.testing.io, std.testing.allocator, &out.writer, .{
        .metric = .ssc,
        .lang = .squid,
        .format = .tsv,
        .corpus_path = path_buf[0..len],
    });
    const bytes = try out.toOwnedSlice();
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "metric\tlang\titem\tscore\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "ssc\tsquid\tmain\t1.000\n") != null);
}

test "llm bench wires cross-language baseline fixtures" {
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try emitScores(std.testing.io, std.testing.allocator, &out.writer, .{
        .metric = .ssc,
        .lang = .rust,
        .format = .tsv,
        .corpus_path = "bench/llm/lang/rust",
    });
    const bytes = try out.toOwnedSlice();
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "ssc\trust\tbaseline\t0.750\n") != null);
}

test "llm bench manifest is valid schema-versioned JSON" {
    const bytes = try Io.Dir.cwd().readFileAlloc(std.testing.io, "bench/llm/manifest.json", std.testing.allocator, .limited(std.math.maxInt(u32)));
    defer std.testing.allocator.free(bytes);
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, bytes, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidManifest,
    };
    const schema_version = switch (root.get("schema_version") orelse return error.InvalidManifest) {
        .integer => |n| n,
        else => return error.InvalidManifest,
    };
    try std.testing.expectEqual(@as(i64, 1), schema_version);
    const cases = switch (root.get("cases") orelse return error.InvalidManifest) {
        .array => |array| array,
        else => return error.InvalidManifest,
    };
    try std.testing.expect(cases.items.len >= 40);
}
