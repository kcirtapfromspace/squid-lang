const std = @import("std");
const run_outcome = @import("../run_outcome.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const JsonValue = std.json.Value;

pub const CaseKind = enum {
    compile_only,
    behavioral,
};

pub const Baseline = union(enum) {
    synthetic,
    run_path: []const u8,
};

pub const CaseScore = struct {
    id: []const u8,
    model: []const u8,
    kind: CaseKind,
    passed: bool,

    pub fn deinit(self: *CaseScore, alloc: Allocator) void {
        alloc.free(self.id);
        alloc.free(self.model);
        self.* = undefined;
    }
};

pub const CorpusScore = struct {
    cases: []CaseScore,
    passed: usize,
    total: usize,
    score: f64,

    pub fn deinit(self: *CorpusScore, alloc: Allocator) void {
        for (self.cases) |*case| case.deinit(alloc);
        alloc.free(self.cases);
        self.* = undefined;
    }
};

pub fn scoreCorpus(alloc: Allocator, io: Io, corpus_root: []const u8, baseline: Baseline) !CorpusScore {
    const cases_root = try std.fs.path.join(alloc, &.{ corpus_root, "drr", "cases" });
    defer alloc.free(cases_root);

    var dir = try Io.Dir.cwd().openDir(io, cases_root, .{ .iterate = true });
    defer dir.close(io);

    var names: std.ArrayList([]u8) = .empty;
    defer {
        for (names.items) |name| alloc.free(name);
        names.deinit(alloc);
    }

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        try names.append(alloc, try alloc.dupe(u8, entry.name));
    }
    std.mem.sort([]u8, names.items, {}, stringLessThan);

    var rows: std.ArrayList(CaseScore) = .empty;
    errdefer {
        for (rows.items) |*row| row.deinit(alloc);
        rows.deinit(alloc);
    }

    var passed: usize = 0;
    for (names.items) |name| {
        const case_dir = try std.fs.path.join(alloc, &.{ cases_root, name });
        defer alloc.free(case_dir);
        const case_id = try std.fmt.allocPrint(alloc, "drr/{s}", .{name});
        defer alloc.free(case_id);
        const response_path = try responsePathForCase(alloc, io, corpus_root, baseline, case_dir, case_id);
        defer alloc.free(response_path);

        const row = try scoreCase(alloc, io, case_id, case_dir, response_path);
        if (row.passed) passed += 1;
        try rows.append(alloc, row);
    }

    const owned = try rows.toOwnedSlice(alloc);
    return .{
        .cases = owned,
        .passed = passed,
        .total = owned.len,
        .score = if (owned.len == 0) 0 else @as(f64, @floatFromInt(passed)) / @as(f64, @floatFromInt(owned.len)),
    };
}

pub fn scoreCase(
    alloc: Allocator,
    io: Io,
    case_id: []const u8,
    case_dir: []const u8,
    response_path: []const u8,
) !CaseScore {
    const kind = try readKind(alloc, io, case_dir);
    var response = try readResponse(alloc, io, case_dir, response_path);
    defer response.deinit(alloc);

    var passed = false;
    switch (kind) {
        .compile_only => {
            var got = try run_outcome.runSquidCheckSubprocess(alloc, io, response.source);
            defer got.deinit(alloc);
            passed = got.exit == 0 and got.stdout.len == 0 and got.stderr.len == 0;
        },
        .behavioral => {
            const oracle_path = try std.fs.path.join(alloc, &.{ case_dir, "oracle.sq" });
            defer alloc.free(oracle_path);
            const oracle = try Io.Dir.cwd().readFileAlloc(io, oracle_path, alloc, .limited(std.math.maxInt(u32)));
            defer alloc.free(oracle);

            var got = try run_outcome.runSquidSubprocess(alloc, io, response.source);
            defer got.deinit(alloc);
            var want = try run_outcome.runSquidSubprocess(alloc, io, oracle);
            defer want.deinit(alloc);
            passed = got.exit == want.exit and
                std.mem.eql(u8, got.stdout, want.stdout) and
                std.mem.eql(u8, got.stderr, want.stderr);
        },
    }

    return .{
        .id = try alloc.dupe(u8, case_id),
        .model = try alloc.dupe(u8, response.model),
        .kind = kind,
        .passed = passed,
    };
}

const Response = struct {
    model: []u8,
    source: []u8,

    fn deinit(self: *Response, alloc: Allocator) void {
        alloc.free(self.model);
        alloc.free(self.source);
        self.* = undefined;
    }
};

fn responsePathForCase(
    alloc: Allocator,
    io: Io,
    corpus_root: []const u8,
    baseline: Baseline,
    case_dir: []const u8,
    case_id: []const u8,
) ![]u8 {
    return switch (baseline) {
        .synthetic => std.fs.path.join(alloc, &.{ case_dir, "synthetic_fix.sq" }),
        .run_path => |run_path| responsePathFromRun(alloc, io, corpus_root, run_path, case_id),
    };
}

fn responsePathFromRun(alloc: Allocator, io: Io, corpus_root: []const u8, run_path: []const u8, case_id: []const u8) ![]u8 {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, run_path, alloc, .limited(std.math.maxInt(u32)));
    defer alloc.free(bytes);
    var parsed = try std.json.parseFromSlice(JsonValue, alloc, bytes, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidRunJson,
    };
    const results = switch (root.get("results") orelse return error.InvalidRunJson) {
        .array => |array| array,
        else => return error.InvalidRunJson,
    };
    for (results.items) |item| {
        const obj = switch (item) {
            .object => |object| object,
            else => continue,
        };
        const item_id = stringField(obj, "case_id") orelse continue;
        if (!std.mem.eql(u8, item_id, case_id)) continue;
        const rel = stringField(obj, "response_path") orelse return error.InvalidRunJson;
        const path = if (std.fs.path.isAbsolute(rel))
            try alloc.dupe(u8, rel)
        else
            try std.fs.path.join(alloc, &.{ corpus_root, rel });
        // Validate response_sha256 if present (Codex Round 3 Important #3 —
        // run-file replay must fail on response drift, otherwise runs/*.json
        // is not a stable replay artifact).
        if (stringField(obj, "response_sha256")) |expected_hex| {
            const file_bytes = try Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(std.math.maxInt(u32)));
            defer alloc.free(file_bytes);
            var hasher = std.crypto.hash.sha2.Sha256.init(.{});
            hasher.update(file_bytes);
            var digest: [32]u8 = undefined;
            hasher.final(&digest);
            var actual_hex_buf: [64]u8 = undefined;
            const actual_hex = std.fmt.bufPrint(&actual_hex_buf, "{x}", .{digest}) catch return error.InvalidRunJson;
            if (!std.mem.eql(u8, actual_hex, expected_hex)) {
                alloc.free(path);
                return error.ResponseHashMismatch;
            }
        }
        return path;
    }
    return error.RunMissingCase;
}

fn readResponse(alloc: Allocator, io: Io, case_dir: []const u8, response_path: []const u8) !Response {
    if (!std.mem.endsWith(u8, response_path, ".json")) {
        return .{
            .model = try alloc.dupe(u8, "synthetic_baseline"),
            .source = try Io.Dir.cwd().readFileAlloc(io, response_path, alloc, .limited(std.math.maxInt(u32))),
        };
    }

    const bytes = try Io.Dir.cwd().readFileAlloc(io, response_path, alloc, .limited(std.math.maxInt(u32)));
    defer alloc.free(bytes);
    var parsed = try std.json.parseFromSlice(JsonValue, alloc, bytes, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidResponseJson,
    };
    const model = stringField(root, "model_id") orelse return error.InvalidResponseJson;
    if (stringField(root, "patched_source")) |source| {
        return .{
            .model = try alloc.dupe(u8, model),
            .source = try alloc.dupe(u8, source),
        };
    }
    const rel = stringField(root, "patched_source_path") orelse return error.InvalidResponseJson;
    const path = if (std.fs.path.isAbsolute(rel))
        try alloc.dupe(u8, rel)
    else
        try std.fs.path.join(alloc, &.{ case_dir, rel });
    defer alloc.free(path);
    return .{
        .model = try alloc.dupe(u8, model),
        .source = try Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(std.math.maxInt(u32))),
    };
}

fn readKind(alloc: Allocator, io: Io, case_dir: []const u8) !CaseKind {
    const path = try std.fs.path.join(alloc, &.{ case_dir, "kind" });
    defer alloc.free(path);
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(64));
    defer alloc.free(bytes);
    const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
    if (std.mem.eql(u8, trimmed, "compile_only")) return .compile_only;
    if (std.mem.eql(u8, trimmed, "behavioral")) return .behavioral;
    return error.InvalidCaseKind;
}

fn stringField(obj: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    const field = obj.get(name) orelse return null;
    return switch (field) {
        .string => |s| s,
        else => null,
    };
}

fn stringLessThan(_: void, a: []u8, b: []u8) bool {
    return std.mem.lessThan(u8, a, b);
}

test "drr scorer dispatches compile-only and behavioral cases" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(std.testing.io, "case");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/src.sq", .data = "fn main() -> i64 { return missing }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/synthetic_fix.sq", .data = "fn main() -> i64 { return 1 }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/oracle.sq", .data = "fn main() -> i64 { return 1 }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/kind", .data = "behavioral\n" });

    var path_buf: [1024]u8 = undefined;
    const case_len = try tmp.dir.realPathFile(std.testing.io, "case", &path_buf);
    const case_dir = path_buf[0..case_len];
    const response_path = try std.fs.path.join(alloc, &.{ case_dir, "synthetic_fix.sq" });
    defer alloc.free(response_path);

    var score = try scoreCase(alloc, std.testing.io, "case", case_dir, response_path);
    defer score.deinit(alloc);
    try std.testing.expect(score.passed);
    try std.testing.expectEqual(CaseKind.behavioral, score.kind);
}

test "drr synthetic corpus enumerates thirty cases" {
    var score = try scoreCorpus(std.testing.allocator, std.testing.io, "bench/llm", .synthetic);
    defer score.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 30), score.total);
    try std.testing.expectEqual(@as(usize, 30), score.passed);
    try std.testing.expectEqual(@as(f64, 1.0), score.score);
}
