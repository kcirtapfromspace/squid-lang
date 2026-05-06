const std = @import("std");
const testing = std.testing;
const squid = @import("squid");
const diagnostics = @import("diagnostics");

const Outcome = struct {
    stdout: []u8,
    stderr: []u8,
    exit: u8,

    fn deinit(self: *Outcome, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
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

fn subcommandName(subcommand: diagnostics.DiagnosticSubcommand) []const u8 {
    return switch (subcommand) {
        .check => "check",
        .compile => "compile",
        .emit_c => "emit-c",
    };
}

fn runDiagnosticFixture(
    allocator: std.mem.Allocator,
    entry: diagnostics.DiagnosticRegistryEntry,
    fixture_abs: []const u8,
) !Outcome {
    const subcommand = entry.subcommand orelse return error.MissingSubcommand;
    switch (subcommand) {
        .check => return runArgv(allocator, &.{ squidcBinary(), subcommandName(subcommand), "--format=json", fixture_abs }),
        .compile, .emit_c => {
            var tmp = std.testing.tmpDir(.{});
            defer tmp.cleanup();
            const out_name = if (subcommand == .compile) "out.ll" else "out.c";
            try tmp.dir.writeFile(testing.io, .{ .sub_path = out_name, .data = "" });
            var out_buf: [1024]u8 = undefined;
            const out_len = try tmp.dir.realPathFile(testing.io, out_name, &out_buf);
            return runArgv(allocator, &.{
                squidcBinary(),
                subcommandName(subcommand),
                "--format=json",
                fixture_abs,
                "-o",
                out_buf[0..out_len],
            });
        },
    }
}

fn validateDiagnosticJsonShape(line: []const u8, expected_code: []const u8) !bool {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, line, .{});
    defer parsed.deinit();
    const obj = switch (parsed.value) {
        .object => |value| value,
        else => return error.InvalidDiagnosticJson,
    };

    const code = switch (obj.get("code") orelse return error.MissingCode) {
        .string => |value| value,
        else => return error.InvalidCode,
    };
    _ = switch (obj.get("severity") orelse return error.MissingSeverity) {
        .string => |value| value,
        else => return error.InvalidSeverity,
    };
    _ = switch (obj.get("message") orelse return error.MissingMessage) {
        .string => |value| value,
        else => return error.InvalidMessage,
    };
    _ = switch (obj.get("secondary") orelse return error.MissingSecondary) {
        .array => |value| value,
        else => return error.InvalidSecondary,
    };
    _ = switch (obj.get("fields") orelse return error.MissingFields) {
        .object => |value| value,
        else => return error.InvalidFields,
    };

    const primary = obj.get("primary") orelse return error.MissingPrimary;
    switch (primary) {
        .null => {},
        .object => |span| {
            _ = switch (span.get("start") orelse return error.MissingSpanStart) {
                .integer => |value| value,
                else => return error.InvalidSpanStart,
            };
            _ = switch (span.get("end") orelse return error.MissingSpanEnd) {
                .integer => |value| value,
                else => return error.InvalidSpanEnd,
            };
            if (span.get("file")) |file| switch (file) {
                .integer => {},
                else => return error.InvalidSpanFile,
            };
        },
        else => return error.InvalidPrimary,
    }
    return std.mem.eql(u8, code, expected_code);
}

fn stderrHasDiagnosticCode(stderr: []const u8, expected_code: []const u8) !bool {
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (try validateDiagnosticJsonShape(line, expected_code)) return true;
    }
    return false;
}

fn isCanonicalDiagFixtureName(name: []const u8) bool {
    if (!std.mem.endsWith(u8, name, ".sq")) return false;
    const stem = name[0 .. name.len - ".sq".len];
    if (stem.len == 0) return false;
    for (stem) |ch| switch (ch) {
        'A'...'Z', '0'...'9', '_' => {},
        else => return false,
    };
    return true;
}

fn countCanonicalDiagFixtureFiles(allocator: std.mem.Allocator) !usize {
    const dir_path = try fixturePath(allocator, "tests/cases/diag-fixtures");
    defer allocator.free(dir_path);
    var dir = try std.Io.Dir.cwd().openDir(testing.io, dir_path, .{ .iterate = true });
    defer dir.close(testing.io);

    var count: usize = 0;
    var iter = dir.iterate();
    while (try iter.next(testing.io)) |entry| {
        if (entry.kind != .file) continue;
        if (isCanonicalDiagFixtureName(entry.name)) count += 1;
    }
    return count;
}

fn docsMentionEveryRegistryCodeOnce() !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/diagnostics.md", testing.allocator, .limited(512 * 1024));
    defer testing.allocator.free(bytes);

    const stable_start = std.mem.indexOf(u8, bytes, "## Stable codes") orelse return error.MissingStableCodesSection;
    const examples_start = std.mem.indexOf(u8, bytes, "## Examples") orelse return error.MissingExamplesSection;
    const stable = bytes[stable_start..examples_start];

    for (diagnostics.registry) |entry| {
        const needle = try std.fmt.allocPrint(testing.allocator, "`{s}`", .{entry.code});
        defer testing.allocator.free(needle);
        const count = std.mem.count(u8, stable, needle);
        if (count != 1) {
            std.debug.print("docs/diagnostics.md stable table has {d} entries for {s}\n", .{ count, entry.code });
            return error.DiagnosticDocsDrift;
        }
    }
}

fn docsExampleFixturesMatchClaimedDiagnosticCodes() !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/diagnostics.md", testing.allocator, .limited(512 * 1024));
    defer testing.allocator.free(bytes);

    const fixture_marker = "Source fixture: `";
    const expected_marker = "expected `";
    var cursor: usize = 0;
    var checked: usize = 0;
    while (std.mem.indexOf(u8, bytes[cursor..], fixture_marker)) |marker_start_rel| {
        const marker_start = cursor + marker_start_rel;
        const path_start = marker_start + fixture_marker.len;
        const path_end_rel = std.mem.indexOfScalar(u8, bytes[path_start..], '`') orelse return error.MalformedDiagnosticExampleFixture;
        const path_end = path_start + path_end_rel;
        const rel = bytes[path_start..path_end];

        const window_end = @min(bytes.len, path_end + 200);
        const expected_start_rel = std.mem.indexOf(u8, bytes[path_end..window_end], expected_marker) orelse return error.MissingDiagnosticExampleExpectedCode;
        const code_start = path_end + expected_start_rel + expected_marker.len;
        const code_end_rel = std.mem.indexOfScalar(u8, bytes[code_start..window_end], '`') orelse return error.MalformedDiagnosticExampleCode;
        const code = bytes[code_start .. code_start + code_end_rel];

        const abs = try fixturePath(testing.allocator, rel);
        defer testing.allocator.free(abs);
        var outcome = try runArgv(testing.allocator, &.{ squidcBinary(), "check", "--format=json", abs });
        defer outcome.deinit(testing.allocator);
        try testing.expectEqual(@as(u8, 1), outcome.exit);
        try testing.expectEqualStrings("", outcome.stdout);
        if (!(try stderrHasDiagnosticCode(outcome.stderr, code))) {
            std.debug.print("docs diagnostic fixture {s} did not emit {s}; stderr={s}\n", .{ rel, code, outcome.stderr });
            return error.DiagnosticDocsExampleDrift;
        }

        checked += 1;
        cursor = path_end;
    }

    try testing.expect(checked > 0);
}

fn putActiveCodes(map: *std.StringHashMap(void)) !void {
    inline for (@typeInfo(squid.LexErrorKind).@"enum".fields) |field| {
        const kind: squid.LexErrorKind = @enumFromInt(field.value);
        try map.put(diagnostics.codeForLexErrorKind(kind), {});
    }
    inline for (@typeInfo(squid.ParseErrorKind).@"enum".fields) |field| {
        const kind: squid.ParseErrorKind = @enumFromInt(field.value);
        try map.put(diagnostics.codeForParseErrorKind(kind), {});
    }
    inline for (@typeInfo(squid.TypeErrorKind).@"enum".fields) |field| {
        const kind: squid.TypeErrorKind = @enumFromInt(field.value);
        try map.put(diagnostics.codeForTypeErrorKind(kind), {});
    }
    inline for (@typeInfo(squid.EffectErrorKind).@"enum".fields) |field| {
        const kind: squid.EffectErrorKind = @enumFromInt(field.value);
        try map.put(diagnostics.codeForEffectErrorKind(kind), {});
    }
    inline for (@typeInfo(squid.CodegenErrorKind).@"enum".fields) |field| {
        const kind: squid.CodegenErrorKind = @enumFromInt(field.value);
        try map.put(diagnostics.codeForCodegenErrorKind(kind), {});
    }
    inline for (@typeInfo(squid.ImportErrorKind).@"enum".fields) |field| {
        const kind: squid.ImportErrorKind = @enumFromInt(field.value);
        try map.put(diagnostics.codeForImportErrorKind(kind), {});
    }
}

fn assertRegistryTotality() !void {
    var active = std.StringHashMap(void).init(testing.allocator);
    defer active.deinit();
    try putActiveCodes(&active);

    var seen = std.StringHashMap(void).init(testing.allocator);
    defer seen.deinit();

    for (diagnostics.registry) |entry| {
        if (!active.contains(entry.code)) {
            std.debug.print("diagnostic registry has extra code {s}\n", .{entry.code});
            return error.ExtraDiagnosticRegistryCode;
        }
        if (seen.contains(entry.code)) {
            std.debug.print("diagnostic registry duplicates code {s}\n", .{entry.code});
            return error.DuplicateDiagnosticRegistryCode;
        }
        try seen.put(entry.code, {});
    }

    var it = active.keyIterator();
    while (it.next()) |code| {
        if (!seen.contains(code.*)) {
            std.debug.print("diagnostic registry missing code {s}\n", .{code.*});
            return error.MissingDiagnosticRegistryCode;
        }
    }

    try testing.expectEqual(active.count(), seen.count());
}

test "diagnostic registry CLI fixtures validate JSON for every cli_fixture code" {
    const schema = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/cases/diagnostics/json-schema.json", testing.allocator, .limited(16 * 1024));
    defer testing.allocator.free(schema);
    try testing.expect(std.mem.indexOf(u8, schema, "\"required\"") != null);

    var skipped_non_cli: usize = 0;
    var exercised: usize = 0;

    for (diagnostics.registry) |entry| {
        switch (entry.class) {
            .cli_fixture => {
                const rel = entry.fixture_path orelse return error.MissingDiagnosticFixturePath;
                const abs = try fixturePath(testing.allocator, rel);
                defer testing.allocator.free(abs);
                try std.Io.Dir.cwd().access(testing.io, abs, .{});

                var outcome = try runDiagnosticFixture(testing.allocator, entry, abs);
                defer outcome.deinit(testing.allocator);
                try testing.expectEqual(@as(u8, 1), outcome.exit);
                try testing.expectEqualStrings("", outcome.stdout);
                if (!(try stderrHasDiagnosticCode(outcome.stderr, entry.code))) {
                    std.debug.print("fixture {s} did not emit {s}; stderr={s}\n", .{ rel, entry.code, outcome.stderr });
                    return error.DiagnosticFixtureCodeMismatch;
                }
                exercised += 1;
            },
            .api_synth, .build_gated, .internal_fallback => skipped_non_cli += 1,
        }
    }

    try testing.expect(exercised > 70);
    try testing.expect(skipped_non_cli > 0);
}

test "api_synth diagnostics are covered through direct diagnostic API" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const diag = try diagnostics.buildLex(arena.allocator(), "", .{
        .kind = .source_too_large,
        .span = .{ .start = 0, .end = 0 },
    });
    try testing.expectEqualStrings("LEX_SOURCE_TOO_LARGE", diag.code);

    var api_synth_count: usize = 0;
    for (diagnostics.registry) |entry| {
        if (entry.class != .api_synth) continue;
        api_synth_count += 1;
        try testing.expectEqualStrings("LEX_SOURCE_TOO_LARGE", entry.code);
    }
    try testing.expectEqual(@as(usize, 1), api_synth_count);
}

test "diagnostic registry final summary gate" {
    try assertRegistryTotality();

    var cli_fixture_count: usize = 0;
    var build_gated_count: usize = 0;
    var internal_fallback_count: usize = 0;
    var fixture_paths = std.StringHashMap(void).init(testing.allocator);
    defer fixture_paths.deinit();

    for (diagnostics.registry) |entry| {
        switch (entry.class) {
            .cli_fixture => {
                cli_fixture_count += 1;
                const rel = entry.fixture_path orelse return error.MissingDiagnosticFixturePath;
                if (!std.mem.startsWith(u8, rel, "tests/cases/diag-fixtures/")) {
                    std.debug.print("cli fixture {s} lives outside diag-fixtures: {s}\n", .{ entry.code, rel });
                    return error.DiagnosticFixtureOutsideCorpus;
                }
                if (fixture_paths.contains(rel)) {
                    std.debug.print("duplicate diagnostic fixture path {s}\n", .{rel});
                    return error.DuplicateDiagnosticFixturePath;
                }
                try fixture_paths.put(rel, {});
            },
            .api_synth => {},
            .build_gated => {
                build_gated_count += 1;
                try testing.expect(entry.untestable);
                try testing.expect(entry.note.len != 0);
            },
            .internal_fallback => {
                internal_fallback_count += 1;
                try testing.expect(entry.untestable);
                try testing.expect(entry.note.len != 0);
            },
        }
    }

    try testing.expectEqual(cli_fixture_count, fixture_paths.count());
    try testing.expectEqual(cli_fixture_count, try countCanonicalDiagFixtureFiles(testing.allocator));
    try testing.expectEqual(@as(usize, 1), build_gated_count);
    try testing.expect(internal_fallback_count >= 1);
    try docsMentionEveryRegistryCodeOnce();
    try docsExampleFixturesMatchClaimedDiagnosticCodes();
}
