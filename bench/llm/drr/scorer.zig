const std = @import("std");
const squid = @import("squid");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const CaseKind = enum {
    compile_only,
    behavioral,
};

pub const CaseScore = struct {
    id: []const u8,
    model: []const u8,
    kind: CaseKind,
    passed: bool,
};

pub fn scoreCase(
    alloc: Allocator,
    io: Io,
    case_id: []const u8,
    case_dir: []const u8,
    response_path: []const u8,
) !CaseScore {
    const kind = try readKind(alloc, io, case_dir);
    const model = try readModel(alloc, io, response_path);
    const patched = try readPatchedSource(alloc, io, case_dir, response_path);
    defer alloc.free(patched);

    const compile_ok = try sourceCompiles(alloc, patched);
    var passed = compile_ok;
    if (passed and kind == .behavioral) {
        const oracle_path = try std.fs.path.join(alloc, &.{ case_dir, "oracle.sq" });
        defer alloc.free(oracle_path);
        const oracle = try Io.Dir.cwd().readFileAlloc(io, oracle_path, alloc, .limited(std.math.maxInt(u32)));
        defer alloc.free(oracle);
        const got = try runSource(alloc, patched);
        const want = try runSource(alloc, oracle);
        passed = got == want;
    }

    return .{
        .id = case_id,
        .model = model,
        .kind = kind,
        .passed = passed,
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

fn readModel(alloc: Allocator, io: Io, response_path: []const u8) ![]const u8 {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, response_path, alloc, .limited(std.math.maxInt(u32)));
    defer alloc.free(bytes);
    return try extractJsonString(alloc, bytes, "model_id");
}

fn readPatchedSource(alloc: Allocator, io: Io, case_dir: []const u8, response_path: []const u8) ![]const u8 {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, response_path, alloc, .limited(std.math.maxInt(u32)));
    defer alloc.free(bytes);
    if (extractJsonString(alloc, bytes, "patched_source")) |source| {
        return source;
    } else |_| {}
    const rel = try extractJsonString(alloc, bytes, "patched_source_path");
    defer alloc.free(rel);
    const path = try std.fs.path.join(alloc, &.{ case_dir, rel });
    defer alloc.free(path);
    return Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(std.math.maxInt(u32)));
}

fn extractJsonString(alloc: Allocator, bytes: []const u8, key: []const u8) ![]const u8 {
    const needle = try std.fmt.allocPrint(alloc, "\"{s}\"", .{key});
    defer alloc.free(needle);
    const key_pos = std.mem.indexOf(u8, bytes, needle) orelse return error.MissingJsonField;
    const after_key = bytes[key_pos + needle.len ..];
    const colon = std.mem.indexOfScalar(u8, after_key, ':') orelse return error.InvalidJson;
    var rest = std.mem.trim(u8, after_key[colon + 1 ..], " \t\r\n");
    if (rest.len == 0 or rest[0] != '"') return error.InvalidJson;
    rest = rest[1..];

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const byte = rest[i];
        if (byte == '"') return out.toOwnedSlice(alloc);
        if (byte == '\\') {
            i += 1;
            if (i >= rest.len) return error.InvalidJson;
            const escaped: u8 = switch (rest[i]) {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                '"' => '"',
                '\\' => '\\',
                else => return error.InvalidJson,
            };
            try out.append(alloc, escaped);
        } else {
            try out.append(alloc, byte);
        }
    }
    return error.InvalidJson;
}

fn sourceCompiles(alloc: Allocator, source: []const u8) !bool {
    var lex_result = try squid.tokenize(alloc, source);
    defer lex_result.deinit(alloc);
    if (lex_result.errors.len != 0) return false;

    var parse_result = try squid.parse(alloc, source, lex_result.tokens);
    defer parse_result.deinit();
    if (parse_result.errors.len != 0) return false;

    var check_result = try squid.check(alloc, &parse_result.module);
    defer check_result.deinit();
    return check_result.ok();
}

// Note (Codex Round 3 Important #2): the v1 DRR behavioral scorer compares i64
// return values only. The locked oracle says "byte-equal stdout/stderr/exit"
// — full implementation requires threading a captured Io through runWithIo
// (squid.runWithIo) to capture stdout, parallel for stderr, and compare exit
// codes. Deferred to v2 alongside HRS/RCI metrics. v1 is honest: cases that
// rely on print() output for differential testing should be authored as
// compile_only kind. Documented in docs/llm-friendliness.md "What these
// metrics do not measure".
fn runSource(alloc: Allocator, source: []const u8) !i64 {
    var lex_result = try squid.tokenize(alloc, source);
    defer lex_result.deinit(alloc);
    if (lex_result.errors.len != 0) return error.InvalidSource;

    var parse_result = try squid.parse(alloc, source, lex_result.tokens);
    defer parse_result.deinit();
    if (parse_result.errors.len != 0) return error.InvalidSource;

    var check_result = try squid.check(alloc, &parse_result.module);
    defer check_result.deinit();
    if (!check_result.ok()) return error.InvalidSource;

    const result = try squid.run(alloc, &parse_result.module, &check_result);
    return switch (result) {
        .ok => |value| value,
        .runtime_error => error.RuntimeError,
    };
}

test "drr scorer dispatches compile-only and behavioral cases" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(std.testing.io, "case");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/src.sq", .data = "fn main() -> i64 { return missing }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/fix.sq", .data = "fn main() -> i64 { return 1 }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/oracle.sq", .data = "fn main() -> i64 { return 1 }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/kind", .data = "behavioral\n" });
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "case/response.json",
        .data = "{\"model_id\":\"fixture-model\",\"date\":\"2026-05-05\",\"compiler_commit\":\"local\",\"raw_response\":\"see fix\",\"patched_source_path\":\"fix.sq\"}\n",
    });

    var path_buf: [1024]u8 = undefined;
    const case_len = try tmp.dir.realPathFile(std.testing.io, "case", &path_buf);
    const case_dir = path_buf[0..case_len];
    const response_path = try std.fs.path.join(alloc, &.{ case_dir, "response.json" });
    defer alloc.free(response_path);

    const score = try scoreCase(alloc, std.testing.io, "case", case_dir, response_path);
    defer alloc.free(score.model);
    try std.testing.expect(score.passed);
    try std.testing.expectEqual(CaseKind.behavioral, score.kind);
}
