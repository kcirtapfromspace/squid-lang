const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

const Fixture = struct {
    path: []const u8,
    source: []const u8,
};

fn writeFixtures(
    tmp: *std.testing.TmpDir,
    fixtures: []const Fixture,
    root_path: []const u8,
    path_buf: []u8,
) ![]const u8 {
    for (fixtures) |fixture| {
        if (std.fs.path.dirname(fixture.path)) |dir| {
            try tmp.dir.createDirPath(testing.io, dir);
        }
        try tmp.dir.writeFile(testing.io, .{ .sub_path = fixture.path, .data = fixture.source });
    }
    const len = try tmp.dir.realPathFile(testing.io, root_path, path_buf);
    return path_buf[0..len];
}

fn parseFixtureGraph(
    allocator: std.mem.Allocator,
    tmp: *std.testing.TmpDir,
    fixtures: []const Fixture,
    root_path: []const u8,
    path_buf: []u8,
) !squid.GraphParseResult {
    const root = try writeFixtures(tmp, fixtures, root_path, path_buf);
    return squid.parseGraph(testing.io, allocator, root);
}

fn parseRepoGraph(allocator: std.mem.Allocator, root_path: []const u8) !squid.GraphParseResult {
    return squid.parseGraph(testing.io, allocator, root_path);
}

fn expectNoFrontendErrors(graph: squid.GraphParseResult) !void {
    try testing.expectEqual(@as(usize, 0), graph.import_errors.len);
    for (graph.files) |file| {
        try testing.expectEqual(@as(usize, 0), file.lex_result.errors.len);
        if (file.parse_result) |parse_result| {
            try testing.expectEqual(@as(usize, 0), parse_result.errors.len);
        }
    }
}

fn checkGraph(
    allocator: std.mem.Allocator,
    graph: *squid.GraphParseResult,
) !struct {
    merged: squid.MergeResult,
    check_result: squid.StaticCheckResult,

    fn deinit(self: *@This()) void {
        self.check_result.deinit();
    }
} {
    const merged = try squid.mergeModules(graph.arena.allocator(), graph.files, graph.topo_order);
    var check_result = try squid.checkGraph(allocator, &merged.module, &merged.graph);
    errdefer check_result.deinit();
    return .{ .merged = merged, .check_result = check_result };
}

fn expectTypeClean(allocator: std.mem.Allocator, graph: *squid.GraphParseResult) !void {
    try expectNoFrontendErrors(graph.*);
    var checked = try checkGraph(allocator, graph);
    defer checked.deinit();
    if (checked.check_result.type_errors.len != 0) {
        for (checked.check_result.type_errors) |err| std.debug.print("unexpected type error: {s}\n", .{@tagName(err)});
        return error.UnexpectedTypeErrors;
    }
    if (checked.check_result.import_errors.len != 0) {
        for (checked.check_result.import_errors) |err| std.debug.print("unexpected import error: {s}\n", .{@tagName(err)});
        return error.UnexpectedImportErrors;
    }
}

fn expectTypeError(
    allocator: std.mem.Allocator,
    graph: *squid.GraphParseResult,
    expected: squid.TypeErrorKind,
) !void {
    try expectNoFrontendErrors(graph.*);
    var checked = try checkGraph(allocator, graph);
    defer checked.deinit();
    for (checked.check_result.type_errors) |err| {
        const kind: squid.TypeErrorKind = err;
        if (kind == expected) return;
    }
    return error.MissingExpectedTypeError;
}

fn expectImportError(
    allocator: std.mem.Allocator,
    graph: *squid.GraphParseResult,
    expected: squid.ImportErrorKind,
) !void {
    try expectNoFrontendErrors(graph.*);
    var checked = try checkGraph(allocator, graph);
    defer checked.deinit();
    for (checked.check_result.import_errors) |err| {
        const kind: squid.ImportErrorKind = err;
        if (kind == expected) return;
    }
    return error.MissingExpectedImportError;
}

fn expectHashMapUnsupportedFiles(
    allocator: std.mem.Allocator,
    root_path: []const u8,
    primary_file: squid.FileId,
    site_file: squid.FileId,
) !void {
    var graph = try parseRepoGraph(allocator, root_path);
    defer graph.deinit();
    try expectNoFrontendErrors(graph);

    var checked = try checkGraph(allocator, &graph);
    defer checked.deinit();

    var found = false;
    for (checked.check_result.type_errors) |err| {
        switch (err) {
            .hashmap_unsupported_key => |x| {
                const site_span = x.site_span orelse continue;
                if (x.span.file == primary_file and site_span.file == site_file) {
                    found = true;
                    break;
                }
            },
            else => {},
        }
    }
    try testing.expect(found);
}

test "parseGraph single-file root has one file" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "fn main() -> i64 { return 0 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectNoFrontendErrors(graph);
    try testing.expectEqual(@as(usize, 1), graph.files.len);
}

test "imported function is visible to root" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return answer() }\n" },
        .{ .path = "lib.sq", .source = "fn answer() -> i64 { return 42 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectTypeClean(allocator, &graph);
}

test "import path auto-appends sq extension" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return answer() }\n" },
        .{ .path = "lib.sq", .source = "fn answer() -> i64 { return 1 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectNoFrontendErrors(graph);
    try testing.expectEqual(@as(usize, 2), graph.files.len);
}

test "import path may include explicit sq extension" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib.sq\"\nfn main() -> i64 { return answer() }\n" },
        .{ .path = "lib.sq", .source = "fn answer() -> i64 { return 1 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectNoFrontendErrors(graph);
    try testing.expectEqual(@as(usize, 2), graph.files.len);
}

test "bare import path is rejected as not_found" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"lib\"\nfn main() -> i64 { return 0 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try testing.expectEqual(@as(usize, 1), graph.import_errors.len);
    const kind: squid.ImportErrorKind = graph.import_errors[0];
    try testing.expectEqual(squid.ImportErrorKind.not_found, kind);
}

test "missing relative import is not_found" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./missing\"\nfn main() -> i64 { return 0 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try testing.expectEqual(@as(usize, 1), graph.import_errors.len);
    const kind: squid.ImportErrorKind = graph.import_errors[0];
    try testing.expectEqual(squid.ImportErrorKind.not_found, kind);
}

test "import escaping root subtree is rejected" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    try tmp.dir.createDirPath(testing.io, "root");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "outside.sq", .data = "fn outside() -> i64 { return 1 }\n" });
    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "root/main.sq", .source = "import \"../outside\"\nfn main() -> i64 { return 0 }\n" },
    }, "root/main.sq", &path_buf);
    defer graph.deinit();

    try testing.expectEqual(@as(usize, 1), graph.import_errors.len);
    const kind: squid.ImportErrorKind = graph.import_errors[0];
    try testing.expectEqual(squid.ImportErrorKind.path_escapes_root, kind);
}

test "active load stack detects circular import" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "a.sq", .source = "import \"./b\"\nfn main() -> i64 { return 0 }\n" },
        .{ .path = "b.sq", .source = "import \"./a\"\nfn b() -> i64 { return 1 }\n" },
    }, "a.sq", &path_buf);
    defer graph.deinit();

    try testing.expectEqual(@as(usize, 1), graph.import_errors.len);
    const kind: squid.ImportErrorKind = graph.import_errors[0];
    try testing.expectEqual(squid.ImportErrorKind.circular, kind);
}

test "diamond import deduplicates shared file" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./a\"\nimport \"./b\"\nfn main() -> i64 { return from_a() + from_b() }\n" },
        .{ .path = "a.sq", .source = "import \"./c\"\nfn from_a() -> i64 { return shared() }\n" },
        .{ .path = "b.sq", .source = "import \"./c\"\nfn from_b() -> i64 { return shared() }\n" },
        .{ .path = "c.sq", .source = "fn shared() -> i64 { return 1 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectTypeClean(allocator, &graph);
    try testing.expectEqual(@as(usize, 4), graph.files.len);
}

test "visibility is direct imports only" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./a\"\nfn main() -> i64 { return shared() }\n" },
        .{ .path = "a.sq", .source = "import \"./c\"\nfn from_a() -> i64 { return shared() }\n" },
        .{ .path = "c.sq", .source = "fn shared() -> i64 { return 1 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectTypeError(allocator, &graph, .undefined_function);
}

test "imported enum payload typechecks" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 {\n    let _: Box = Box.some(3)\n    return 0\n}\n" },
        .{ .path = "lib.sq", .source = "enum Box { some(i64), none }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectTypeClean(allocator, &graph);
}

test "cross-file HashMap unsupported key reports imported lift and root enum site" {
    try expectHashMapUnsupportedFiles(
        testing.allocator,
        "tests/cases/imports/cross_file_hashmap_unsupported.sq",
        1,
        0,
    );
}

test "cross-file fn-call HashMap unsupported key reports imported lift and root call site" {
    try expectHashMapUnsupportedFiles(
        testing.allocator,
        "tests/cases/imports/cross_file_fn_call_hashmap_terminal.sq",
        1,
        0,
    );
}

test "imported main without root main emits only non-root main" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "root.sq", .source = "import \"./lib\"\nfn entry() -> i64 { return 0 }\n" },
        .{ .path = "lib.sq", .source = "fn main() -> i64 { return 1 }\n" },
    }, "root.sq", &path_buf);
    defer graph.deinit();

    try expectTypeError(allocator, &graph, .main_in_non_root_file);
}

test "imported main with root main still emits non-root main" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "root.sq", .source = "import \"./lib\"\nfn main() -> i64 { return 0 }\n" },
        .{ .path = "lib.sq", .source = "fn main() -> i64 { return 1 }\n" },
    }, "root.sq", &path_buf);
    defer graph.deinit();

    try expectTypeError(allocator, &graph, .main_in_non_root_file);
}

test "multi-file program runs through imported function" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return answer() }\n" },
        .{ .path = "lib.sq", .source = "fn answer() -> i64 { return 42 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    var checked = try checkGraph(allocator, &graph);
    defer checked.deinit();
    try testing.expectEqual(@as(usize, 0), checked.check_result.type_errors.len);
    try testing.expectEqual(@as(usize, 0), checked.check_result.effect_errors.len);
    const result = try squid.runWithIo(.failing, allocator, &checked.merged.module, &checked.check_result);
    switch (result) {
        .ok => |value| try testing.expectEqual(@as(i64, 42), value),
        .runtime_error => return error.UnexpectedRuntimeError,
    }
}

test "runtime error in imported function carries imported FileId" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return boom() }\n" },
        .{ .path = "lib.sq", .source = "fn boom() -> i64 { return str_at(\"x\", 2) }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    var checked = try checkGraph(allocator, &graph);
    defer checked.deinit();
    try testing.expectEqual(@as(usize, 0), checked.check_result.type_errors.len);
    try testing.expectEqual(@as(usize, 0), checked.check_result.effect_errors.len);
    const result = try squid.runWithIo(.failing, allocator, &checked.merged.module, &checked.check_result);
    switch (result) {
        .runtime_error => |err| try testing.expectEqual(@as(squid.FileId, 1), err.span.file),
        .ok => return error.ExpectedRuntimeError,
    }
}

test "synthetic stdlib declarations are visible in imported files" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return pick() }\n" },
        .{ .path = "lib.sq", .source = "fn pick() -> i64 {\n    let x: Option(i64) = Option.none\n    return option_unwrap_or(x, 7)\n}\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectTypeClean(allocator, &graph);
}

test "unused direct import emits IMP_UNUSED_IMPORT" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return 0 }\n" },
        .{ .path = "lib.sq", .source = "fn helper() -> i64 { return 1 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectImportError(allocator, &graph, .unused_import);
}

test "used direct import does not emit unused import" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return helper() }\n" },
        .{ .path = "lib.sq", .source = "fn helper() -> i64 { return 1 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectTypeClean(allocator, &graph);
}

test "unused import is checked per imported file" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./a\"\nfn main() -> i64 { return from_a() }\n" },
        .{ .path = "a.sq", .source = "import \"./b\"\nfn from_a() -> i64 { return 1 }\n" },
        .{ .path = "b.sq", .source = "fn from_b() -> i64 { return 2 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectImportError(allocator, &graph, .unused_import);
}

test "deep import chain resolves through five levels and runs" {
    const allocator = testing.allocator;
    var graph = try parseRepoGraph(allocator, "tests/cases/imports/deep_chain_main.sq");
    defer graph.deinit();

    try expectTypeClean(allocator, &graph);

    var checked = try checkGraph(allocator, &graph);
    defer checked.deinit();
    const result = try squid.runWithIo(.failing, allocator, &checked.merged.module, &checked.check_result);
    switch (result) {
        .ok => |value| try testing.expectEqual(@as(i64, 42), value),
        .runtime_error => return error.UnexpectedRuntimeError,
    }
}
