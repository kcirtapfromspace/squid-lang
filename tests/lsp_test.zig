//! Phase 4.7 Round 3 LSP test suite.
//!
//! Two layers:
//!   1. Subprocess end-to-end tests — spawn `squidc lsp`, pipe a scripted
//!      sequence of Content-Length-framed JSON-RPC messages over stdin,
//!      parse the response stream, assert frame contents.
//!   2. Direct unit tests — call `lsp.findHoverTarget` against a parsed
//!      module to verify the hover lookup walks declaration name-spans,
//!      CallExpr.callee, and VariantCtorExpr enum/variant spans correctly.

const std = @import("std");
const testing = std.testing;
const squid = @import("squid");
const lsp = @import("lsp");

// ============================================================================
// Subprocess scripting helper
// ============================================================================

const Frame = struct {
    body: []u8,
};

const Outcome = struct {
    frames: []Frame,
    stderr: []u8,
    exit: u8,

    fn deinit(self: *Outcome, allocator: std.mem.Allocator) void {
        for (self.frames) |frame| allocator.free(frame.body);
        allocator.free(self.frames);
        allocator.free(self.stderr);
    }

    fn responseFor(self: Outcome, id: i64) ?[]const u8 {
        var id_buf: [32]u8 = undefined;
        const needle = std.fmt.bufPrint(&id_buf, "\"id\":{d}", .{id}) catch return null;
        for (self.frames) |frame| {
            if (std.mem.indexOf(u8, frame.body, needle)) |_| return frame.body;
        }
        return null;
    }

    fn notification(self: Outcome, method: []const u8) ?[]const u8 {
        var method_buf: [128]u8 = undefined;
        const needle = std.fmt.bufPrint(&method_buf, "\"method\":\"{s}\"", .{method}) catch return null;
        for (self.frames) |frame| {
            if (std.mem.indexOf(u8, frame.body, needle)) |_| return frame.body;
        }
        return null;
    }
};

fn squidcBinary() []const u8 {
    if (testing.environ.getPosix("SQUIDC_BIN")) |p| return p;
    return "zig-out/bin/squidc";
}

fn squidRoot() []const u8 {
    return testing.environ.getPosix("SQUID_ROOT") orelse ".";
}

fn buildFramedScript(allocator: std.mem.Allocator, requests: []const []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    for (requests) |req| {
        try aw.writer.print("Content-Length: {d}\r\n\r\n", .{req.len});
        try aw.writer.writeAll(req);
    }
    return aw.toOwnedSlice();
}

fn parseFrames(allocator: std.mem.Allocator, raw: []const u8) ![]Frame {
    var frames: std.ArrayList(Frame) = .empty;
    errdefer {
        for (frames.items) |frame| allocator.free(frame.body);
        frames.deinit(allocator);
    }

    var i: usize = 0;
    while (i < raw.len) {
        const cl_prefix = "Content-Length:";
        if (i + cl_prefix.len > raw.len) break;
        if (!std.mem.startsWith(u8, raw[i..], cl_prefix)) return error.InvalidFraming;
        i += cl_prefix.len;
        while (i < raw.len and (raw[i] == ' ' or raw[i] == '\t')) i += 1;
        const num_start = i;
        while (i < raw.len and raw[i] >= '0' and raw[i] <= '9') i += 1;
        const num = try std.fmt.parseInt(usize, raw[num_start..i], 10);
        // Skip until \r\n\r\n
        while (i < raw.len) {
            if (i + 4 <= raw.len and std.mem.eql(u8, raw[i .. i + 4], "\r\n\r\n")) break;
            i += 1;
        }
        if (i + 4 > raw.len) return error.InvalidFraming;
        i += 4;
        if (i + num > raw.len) return error.InvalidFraming;
        const body = try allocator.dupe(u8, raw[i .. i + num]);
        try frames.append(allocator, .{ .body = body });
        i += num;
    }
    return frames.toOwnedSlice(allocator);
}

fn runScript(
    allocator: std.mem.Allocator,
    requests: []const []const u8,
) !Outcome {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const script = try buildFramedScript(allocator, requests);
    defer allocator.free(script);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "in", .data = script });
    var input_file = try tmp.dir.openFile(testing.io, "in", .{ .mode = .read_only });
    defer input_file.close(testing.io);

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.append(allocator, squidcBinary());
    try argv.append(allocator, "lsp");

    var child = try std.process.spawn(testing.io, .{
        .argv = argv.items,
        .stdin = .{ .file = input_file },
        .stdout = .pipe,
        .stderr = .pipe,
    });

    var stdout_buf: [8192]u8 = undefined;
    var stderr_buf: [4096]u8 = undefined;
    var stdout_reader = child.stdout.?.reader(testing.io, &stdout_buf);
    var stderr_reader = child.stderr.?.reader(testing.io, &stderr_buf);

    const stdout_data = try stdout_reader.interface.allocRemaining(allocator, .limited(1 << 20));
    defer allocator.free(stdout_data);
    const stderr_data = try stderr_reader.interface.allocRemaining(allocator, .limited(1 << 20));
    errdefer allocator.free(stderr_data);

    const term = try child.wait(testing.io);
    const frames = try parseFrames(allocator, stdout_data);
    return .{
        .frames = frames,
        .stderr = stderr_data,
        .exit = switch (term) {
            .exited => |c| c,
            else => 255,
        },
    };
}

// ============================================================================
// Common request literals + builders
// ============================================================================

const REQ_INITIALIZE = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}";
const REQ_INITIALIZED = "{\"jsonrpc\":\"2.0\",\"method\":\"initialized\",\"params\":{}}";
const REQ_SHUTDOWN = "{\"jsonrpc\":\"2.0\",\"id\":99,\"method\":\"shutdown\"}";
const REQ_EXIT = "{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}";

fn buildDidOpen(allocator: std.mem.Allocator, uri: []const u8, source: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try aw.writer.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"");
    try aw.writer.writeAll(uri);
    try aw.writer.writeAll("\",\"languageId\":\"squid\",\"version\":1,\"text\":");
    try writeJsonString(&aw.writer, source);
    try aw.writer.writeAll("}}}");
    return aw.toOwnedSlice();
}

fn buildDidChange(allocator: std.mem.Allocator, uri: []const u8, version: i64, source: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try aw.writer.print("{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{{\"textDocument\":{{\"uri\":\"{s}\",\"version\":{d}}},\"contentChanges\":[{{\"text\":", .{ uri, version });
    try writeJsonString(&aw.writer, source);
    try aw.writer.writeAll("}]}}");
    return aw.toOwnedSlice();
}

fn buildDidClose(allocator: std.mem.Allocator, uri: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try aw.writer.print("{{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didClose\",\"params\":{{\"textDocument\":{{\"uri\":\"{s}\"}}}}}}", .{uri});
    return aw.toOwnedSlice();
}

fn buildHover(allocator: std.mem.Allocator, id: i64, uri: []const u8, line: u32, character: u32) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try aw.writer.print(
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"textDocument/hover\",\"params\":{{\"textDocument\":{{\"uri\":\"{s}\"}},\"position\":{{\"line\":{d},\"character\":{d}}}}}}}",
        .{ id, uri, line, character },
    );
    return aw.toOwnedSlice();
}

fn buildFormatting(allocator: std.mem.Allocator, id: i64, uri: []const u8) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try aw.writer.print(
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"textDocument/formatting\",\"params\":{{\"textDocument\":{{\"uri\":\"{s}\"}},\"options\":{{\"tabSize\":4,\"insertSpaces\":true}}}}}}",
        .{ id, uri },
    );
    return aw.toOwnedSlice();
}

fn writeJsonString(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |b| switch (b) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F => try w.print("\\u{x:0>4}", .{b}),
        else => try w.writeByte(b),
    };
    try w.writeByte('"');
}

fn lineColForOffset(source: []const u8, offset: usize) struct { line: u32, character: u32 } {
    var line: u32 = 0;
    var character: u32 = 0;
    for (source[0..offset]) |byte| {
        if (byte == '\n') {
            line += 1;
            character = 0;
        } else {
            character += 1;
        }
    }
    return .{ .line = line, .character = character };
}

fn markdownExamplePath(allocator: std.mem.Allocator, name: []const u8) ![]const u8 {
    return std.fs.path.join(allocator, &.{ squidRoot(), "examples", "markdown", name });
}

fn markdownExampleUri(allocator: std.mem.Allocator, abs_path: []const u8) ![]const u8 {
    return std.fmt.allocPrint(allocator, "file://{s}", .{abs_path});
}

// ============================================================================
// End-to-end subprocess tests
// ============================================================================

test "initialize advertises locked capabilities" {
    const allocator = testing.allocator;
    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const init_resp = outcome.responseFor(1) orelse return error.MissingInitializeResponse;
    try testing.expect(std.mem.indexOf(u8, init_resp, "\"textDocumentSync\":1") != null);
    try testing.expect(std.mem.indexOf(u8, init_resp, "\"hoverProvider\":true") != null);
    try testing.expect(std.mem.indexOf(u8, init_resp, "\"documentFormattingProvider\":true") != null);
    try testing.expect(std.mem.indexOf(u8, init_resp, "\"positionEncoding\":\"utf-16\"") != null);
}

test "non-exit request before initialize → ServerNotInitialized -32002" {
    const allocator = testing.allocator;
    const hover_pre_init = try buildHover(allocator, 7, "file:///t.sq", 0, 0);
    defer allocator.free(hover_pre_init);

    var outcome = try runScript(allocator, &.{ hover_pre_init, REQ_INITIALIZE, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const err_resp = outcome.responseFor(7) orelse return error.MissingPreInitErrorResponse;
    try testing.expect(std.mem.indexOf(u8, err_resp, "\"code\":-32002") != null);
}

test "didOpen with clean source → publishDiagnostics with empty list" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(allocator, "file:///t.sq", "fn main() -> i64 { return 0 }\n");
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"diagnostics\":[]") != null);
}

test "didOpen with effect error → EFF_MISSING_EFFECT + relatedInformation" {
    const allocator = testing.allocator;
    const source =
        "fn say(message: str) !io -> unit {\n" ++
        "    print(message)\n" ++
        "}\n" ++
        "fn broken(a: i64) -> i64 {\n" ++
        "    print(\"hello\")\n" ++
        "    return a\n" ++
        "}\n" ++
        "fn main() -> i64 { return broken(1) }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"EFF_MISSING_EFFECT\"") != null);
    try testing.expect(std.mem.indexOf(u8, diags, "\"severity\":1") != null);
    try testing.expect(std.mem.indexOf(u8, diags, "\"source\":\"squidc\"") != null);
    try testing.expect(std.mem.indexOf(u8, diags, "\"relatedInformation\":[") != null);
}

test "didOpen with type error → TYP_RETURN_TYPE_MISMATCH" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(allocator, "file:///t.sq", "fn main() -> i64 { return true }\n");
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"") != null);
}

test "didOpen with parse error → PRS_*" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(allocator, "file:///t.sq", "fn () -> i64 { return 0 }\n");
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"PRS_") != null);
}

test "didOpen with lex error → LEX_UNTERMINATED_STRING" {
    const allocator = testing.allocator;
    const source = "fn main() -> i64 { let s = \"hi\n    return 0\n}\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"LEX_UNTERMINATED_STRING\"") != null);
}

test "didChange re-publishes diagnostics" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(allocator, "file:///t.sq", "fn main() -> i64 { return 0 }\n");
    defer allocator.free(open);
    const change = try buildDidChange(allocator, "file:///t.sq", 2, "fn main() -> i64 { return true }\n");
    defer allocator.free(change);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, change, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    var pub_count: usize = 0;
    var saw_type_error = false;
    for (outcome.frames) |frame| {
        if (std.mem.indexOf(u8, frame.body, "\"method\":\"textDocument/publishDiagnostics\"") != null) {
            pub_count += 1;
            if (std.mem.indexOf(u8, frame.body, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"") != null) saw_type_error = true;
        }
    }
    try testing.expectEqual(@as(usize, 2), pub_count);
    try testing.expect(saw_type_error);
}

test "didClose publishes empty diagnostics list" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(allocator, "file:///t.sq", "fn main() -> i64 { return true }\n");
    defer allocator.free(open);
    const close = try buildDidClose(allocator, "file:///t.sq");
    defer allocator.free(close);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, close, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    var last_diag: ?[]const u8 = null;
    for (outcome.frames) |frame| {
        if (std.mem.indexOf(u8, frame.body, "\"method\":\"textDocument/publishDiagnostics\"") != null) {
            last_diag = frame.body;
        }
    }
    const last = last_diag orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, last, "\"diagnostics\":[]") != null);
}

test "hover on int_lit returns i64" {
    const allocator = testing.allocator;
    // `fn main() -> i64 { let x = 1\nreturn x\n}\n` — the `1` is at line 0, column 27.
    const source = "fn main() -> i64 { let x = 1\nreturn x\n}\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 5, "file:///t.sq", 0, 27);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(5) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"kind\":\"plaintext\"") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"i64\"") != null);
}

test "hover on no typed node returns null" {
    const allocator = testing.allocator;
    const source = "fn main() -> i64 { return 0 }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    // Line 1, col 5 is past the source's only line; should return null.
    const hover_req = try buildHover(allocator, 6, "file:///t.sq", 1, 5);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(6) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"result\":null") != null);
}

test "hover on fn name in CallExpr returns signature" {
    const allocator = testing.allocator;
    // `add` callee is at line 1, column 26 in the second fn.
    const source =
        "fn add(a: i64, b: i64) -> i64 { return a + b }\n" ++
        "fn main() -> i64 { return add(1, 2) }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 8, "file:///t.sq", 1, 26);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(8) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"kind\":\"plaintext\"") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "add") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "i64") != null);
}

test "hover on imported fn call returns merged signature" {
    const allocator = testing.allocator;
    const lib_source = "fn answer() -> i64 { return 42 }\n";
    const main_source = "import \"./lib\"\nfn main() -> i64 { return answer() }\n";
    const open_lib = try buildDidOpen(allocator, "file:///lib.sq", lib_source);
    defer allocator.free(open_lib);
    const open_main = try buildDidOpen(allocator, "file:///main.sq", main_source);
    defer allocator.free(open_main);
    const hover_req = try buildHover(allocator, 85, "file:///main.sq", 1, 26);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, open_lib, open_main, REQ_INITIALIZED, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(85) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"fn answer() -> i64\"") != null);
}

test "hover on root decl ignores imported decl at same byte offset" {
    const allocator = testing.allocator;
    const lib_source = "               fn same() -> bool { return true }\n";
    const main_source =
        "import \"./lib\"\n" ++
        "fn same() -> i64 { return 0 }\n" ++
        "fn main() -> i64 { return same() }\n";
    const open_lib = try buildDidOpen(allocator, "file:///lib.sq", lib_source);
    defer allocator.free(open_lib);
    const open_main = try buildDidOpen(allocator, "file:///main.sq", main_source);
    defer allocator.free(open_main);
    const hover_req = try buildHover(allocator, 86, "file:///main.sq", 1, 3);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, open_lib, open_main, REQ_INITIALIZED, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(86) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"fn same() -> i64\"") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "fn same() -> bool") == null);
}

test "didChange on imported file republishes importing diagnostics" {
    const allocator = testing.allocator;
    const lib_good = "fn answer() -> i64 { return 42 }\n";
    const lib_bad = "fn answer() -> bool { return true }\n";
    const main_source = "import \"./lib\"\nfn main() -> i64 { return answer() }\n";
    const open_lib = try buildDidOpen(allocator, "file:///lib.sq", lib_good);
    defer allocator.free(open_lib);
    const open_main = try buildDidOpen(allocator, "file:///main.sq", main_source);
    defer allocator.free(open_main);
    const change_lib = try buildDidChange(allocator, "file:///lib.sq", 2, lib_bad);
    defer allocator.free(change_lib);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, open_lib, open_main, REQ_INITIALIZED, change_lib, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    var saw_importing_error = false;
    for (outcome.frames) |frame| {
        if (std.mem.indexOf(u8, frame.body, "\"method\":\"textDocument/publishDiagnostics\"") == null) continue;
        if (std.mem.indexOf(u8, frame.body, "\"uri\":\"file:///main.sq\"") == null) continue;
        if (std.mem.indexOf(u8, frame.body, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"") != null) saw_importing_error = true;
    }
    try testing.expect(saw_importing_error);
}

test "didChange on imported file re-emits imported-file diagnostics through importer graph" {
    const allocator = testing.allocator;
    const lib_good = "fn helper() -> i64 { return 1 }\n";
    const lib_bad = "fn helper() -> i64 { return true }\n";
    const main_source = "import \"./lib\"\nfn main() -> i64 { return helper() }\n";
    const open_lib = try buildDidOpen(allocator, "file:///lib.sq", lib_good);
    defer allocator.free(open_lib);
    const open_main = try buildDidOpen(allocator, "file:///main.sq", main_source);
    defer allocator.free(open_main);
    const change_lib = try buildDidChange(allocator, "file:///lib.sq", 2, lib_bad);
    defer allocator.free(change_lib);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, open_lib, open_main, REQ_INITIALIZED, change_lib, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    var lib_error_publish_count: usize = 0;
    var saw_main_republish = false;
    for (outcome.frames) |frame| {
        if (std.mem.indexOf(u8, frame.body, "\"method\":\"textDocument/publishDiagnostics\"") == null) continue;
        if (std.mem.indexOf(u8, frame.body, "\"uri\":\"file:///lib.sq\"") != null and
            std.mem.indexOf(u8, frame.body, "\"code\":\"TYP_RETURN_TYPE_MISMATCH\"") != null)
        {
            lib_error_publish_count += 1;
        }
        if (std.mem.indexOf(u8, frame.body, "\"uri\":\"file:///main.sq\"") != null) {
            saw_main_republish = true;
        }
    }
    try testing.expect(lib_error_publish_count >= 2);
    try testing.expect(saw_main_republish);
}

test "hover on fn type parameter use returns owner" {
    const allocator = testing.allocator;
    const source =
        "fn id<T>(x: T) -> T {\n" ++
        "    let y: T = x\n" ++
        "    return y\n" ++
        "}\n" ++
        "fn main() -> i64 { return id(41) }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 81, "file:///t.sq", 1, 11);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(81) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"kind\":\"plaintext\"") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "type parameter T of fn id") != null);
}

test "hover on generic call returns substituted signature" {
    const allocator = testing.allocator;
    const source =
        "fn id<T>(x: T) -> T { return x }\n" ++
        "fn main() -> i64 { return id(41) }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 82, "file:///t.sq", 1, 26);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(82) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"kind\":\"plaintext\"") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "fn id(x: i64) -> i64") != null);
}

test "hover on Vec type name returns opaque builtin type" {
    const allocator = testing.allocator;
    const source = "fn f(v: Vec(i64)) -> i64 { return 0 }\nfn main() -> i64 { return 0 }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 83, "file:///t.sq", 0, 8);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(83) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "builtin opaque type Vec") != null);
}

test "hover on ptr type name returns ptr" {
    const allocator = testing.allocator;
    const source = "extern fn use_ptr(p: ptr) -> i64 !ffi from \"test\"\nfn main() -> i64 { return 0 }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 87, "file:///t.sq", 0, 22);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(87) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"kind\":\"plaintext\"") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"ptr\"") != null);
}

test "hover on extern fn returns ffi signature and library" {
    const allocator = testing.allocator;
    const source =
        "extern fn use_ptr(p: ptr) -> i64 !ffi from \"test\"\n" ++
        "fn main() !ffi -> i64 { return use_ptr(null_ptr()) }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 88, "file:///t.sq", 1, 31);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(88) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"kind\":\"plaintext\"") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "extern fn use_ptr(p: ptr) -&gt; i64 !ffi from \\\"test\\\"") == null);
    try testing.expect(std.mem.indexOf(u8, resp, "extern fn use_ptr(p: ptr) -> i64 !ffi from \\\"test\\\"") != null);
}

test "hover on collection builtin call returns substituted signature" {
    const allocator = testing.allocator;
    const source =
        "fn main() !alloc -> i64 {\n" ++
        "    let v: Vec(i64) = vec_new(c_allocator())\n" ++
        "    vec_push(v, 1)\n" ++
        "    vec_free(v)\n" ++
        "    return 0\n" ++
        "}\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 84, "file:///t.sq", 2, 5);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(84) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "vec_push: (Vec(i64), i64) -> unit !alloc") != null);
}

test "hover inside defer expression returns nested expression type" {
    const allocator = testing.allocator;
    const source =
        "fn main() !io -> i64 {\n" ++
        "    let s = \"x\"\n" ++
        "    defer print(s)\n" ++
        "    return 0\n" ++
        "}\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 9, "file:///t.sq", 2, 16);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(9) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"kind\":\"plaintext\"") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"str\"") != null);
}

test "formatting on canonical doc returns one TextEdit byte-equal to canonical" {
    const allocator = testing.allocator;
    const source = "fn main() -> i64 {\n    return 0\n}\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const fmt_req = try buildFormatting(allocator, 9, "file:///t.sq");
    defer allocator.free(fmt_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, fmt_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(9) orelse return error.MissingFormattingResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"result\":[{") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "\"newText\":\"fn main() -> i64 {\\n    return 0\\n}\\n\"") != null);
}

test "formatting on parse error → empty edits" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(allocator, "file:///t.sq", "fn () -> i64 { return 0 }\n");
    defer allocator.free(open);
    const fmt_req = try buildFormatting(allocator, 10, "file:///t.sq");
    defer allocator.free(fmt_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, fmt_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(10) orelse return error.MissingFormattingResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"result\":[]") != null);
}

test "markdown exemplar files support LSP diagnostics hover and format" {
    const allocator = testing.allocator;
    const names = [_][]const u8{ "lexer.sq", "parser.sq", "render.sq", "main.sq" };

    for (names) |name| {
        const abs_path = try markdownExamplePath(allocator, name);
        defer allocator.free(abs_path);
        const source = try std.Io.Dir.cwd().readFileAlloc(testing.io, abs_path, allocator, .limited(256 * 1024));
        defer allocator.free(source);
        const uri = try markdownExampleUri(allocator, abs_path);
        defer allocator.free(uri);

        const fn_pos = std.mem.indexOf(u8, source, "fn ") orelse return error.MissingMarkdownFn;
        const pos = lineColForOffset(source, fn_pos + "fn ".len);
        const open = try buildDidOpen(allocator, uri, source);
        defer allocator.free(open);
        const hover_req = try buildHover(allocator, 300, uri, pos.line, pos.character);
        defer allocator.free(hover_req);
        const fmt_req = try buildFormatting(allocator, 301, uri);
        defer allocator.free(fmt_req);

        var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, fmt_req, REQ_SHUTDOWN, REQ_EXIT });
        defer outcome.deinit(allocator);

        try testing.expectEqual(@as(u8, 0), outcome.exit);
        const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
        try testing.expect(std.mem.indexOf(u8, diags, "\"diagnostics\"") != null);
        const hover_resp = outcome.responseFor(300) orelse return error.MissingHoverResponse;
        try testing.expect(std.mem.indexOf(u8, hover_resp, "\"kind\":\"plaintext\"") != null);
        try testing.expect(std.mem.indexOf(u8, hover_resp, "\"value\":\"\"") == null);
        const fmt_resp = outcome.responseFor(301) orelse return error.MissingFormattingResponse;
        try testing.expect(std.mem.indexOf(u8, fmt_resp, "\"result\":[") != null);
    }
}

test "shutdown returns null then exit yields exit code 0" {
    const allocator = testing.allocator;
    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(99) orelse return error.MissingShutdownResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"result\":null") != null);
}

test "exit without prior shutdown yields exit code 1" {
    const allocator = testing.allocator;
    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
}

test "EOF without prior shutdown yields exit code 1" {
    const allocator = testing.allocator;
    var outcome = try runScript(allocator, &.{REQ_INITIALIZE});
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
}

test "EOF after shutdown yields exit code 0" {
    const allocator = testing.allocator;
    // initialize + shutdown, then EOF (no exit notification).
    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_SHUTDOWN });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(99) orelse return error.MissingShutdownResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"result\":null") != null);
}

test "post-shutdown non-exit request → -32099" {
    const allocator = testing.allocator;
    // After shutdown, hover should respond with -32099 Unknown request after shutdown.
    const hover_after_shutdown = try buildHover(allocator, 50, "file:///t.sq", 0, 0);
    defer allocator.free(hover_after_shutdown);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_SHUTDOWN, hover_after_shutdown, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(50) orelse return error.MissingPostShutdownErrorResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"code\":-32099") != null);
}

test "hover on Option.some variant ctor returns Option(i64)" {
    const allocator = testing.allocator;
    // Hover on `s` of `some` in the stdlib Option constructor.
    const source =
        "fn main() -> i64 {\n" ++
        "    let x: Option(i64) = Option.some(42)\n" ++
        "    return 0\n" ++
        "}\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 11, "file:///t.sq", 1, 32);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(11) orelse return error.MissingHoverResponse;
    // Per acceptance #10: variant ctor on Option.some(42) returns the
    // INSTANTIATED type Option(i64), not the variant signature.
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"Option(i64)\"") != null);
}

test "hover on stdlib Result.ok variant ctor returns Result type" {
    const allocator = testing.allocator;
    const source =
        "fn main() -> i64 {\n" ++
        "    let r: Result(i64, FsError) = Result.ok(42)\n" ++
        "    return match r {\n" ++
        "        Result.ok(n) => n,\n" ++
        "        Result.err(_) => 0,\n" ++
        "    }\n" ++
        "}\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 12, "file:///t.sq", 1, 42);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(12) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"Result(i64, FsError)\"") != null);
}

test "decl_redeclared diagnostic carries relatedInformation pointing at first decl" {
    const allocator = testing.allocator;
    // Two `main` decls trigger TYP_DECL_REDECLARED. The second declaration's
    // span is primary; the first's span goes into relatedInformation.
    const source =
        "fn main() -> i64 { return 0 }\n" ++
        "fn main() -> i64 { return 0 }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"TYP_DECL_REDECLARED\"") != null);
    try testing.expect(std.mem.indexOf(u8, diags, "\"relatedInformation\":[") != null);
    // The relatedInformation entry must contain a `location.range` whose
    // start.line is 0 (first declaration is on line 0).
    try testing.expect(std.mem.indexOf(u8, diags, "\"location\":{\"uri\":\"file:///t.sq\",\"range\":{\"start\":{\"line\":0") != null);
}

test "cross-file decl_redeclared relatedInformation points at imported URI" {
    const allocator = testing.allocator;
    const lib_source = "fn dup() -> i64 { return 1 }\n";
    const main_source =
        "import \"./lib\"\n" ++
        "fn dup() -> i64 { return 2 }\n" ++
        "fn main() -> i64 { return dup() }\n";
    const open_lib = try buildDidOpen(allocator, "file:///lib.sq", lib_source);
    defer allocator.free(open_lib);
    const open_main = try buildDidOpen(allocator, "file:///main.sq", main_source);
    defer allocator.free(open_main);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open_lib, open_main, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    var saw = false;
    for (outcome.frames) |frame| {
        if (std.mem.indexOf(u8, frame.body, "\"method\":\"textDocument/publishDiagnostics\"") == null) continue;
        if (std.mem.indexOf(u8, frame.body, "\"uri\":\"file:///main.sq\"") == null) continue;
        if (std.mem.indexOf(u8, frame.body, "\"code\":\"TYP_DECL_REDECLARED\"") == null) continue;
        try testing.expect(std.mem.indexOf(u8, frame.body, "\"relatedInformation\":[") != null);
        try testing.expect(std.mem.indexOf(u8, frame.body, "\"location\":{\"uri\":\"file:///lib.sq\"") != null);
        saw = true;
    }
    try testing.expect(saw);
}

test "non-ASCII string literal: diagnostic range counts UTF-16 surrogate pairs" {
    const allocator = testing.allocator;
    // 𝕊 = U+1D54A = 4 bytes UTF-8 (F0 9D 95 8A) = 2 UTF-16 code units.
    // `let x: i64 = "𝕊"` triggers a type mismatch (str ≠ i64). The literal
    // sits at byte 17..23 within line 1, and at UTF-16 column 17..21.
    // If position math counts bytes instead of UTF-16 units, end.character
    // would be 23 — the test asserts 21 to lock the surrogate-pair handling.
    const source =
        "fn f() -> i64 {\n" ++
        "    let x: i64 = \"\xF0\x9D\x95\x8A\"\n" ++
        "    return x\n" ++
        "}\n" ++
        "fn main() -> i64 { return 0 }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"TYP_TYPE_MISMATCH\"") != null);
    // The literal `"𝕊"` ends at UTF-16 column 21 on line 1.
    try testing.expect(std.mem.indexOf(u8, diags, "\"end\":{\"line\":1,\"character\":21}") != null);
}

// ============================================================================
// Direct unit tests — findHoverTarget on a parsed module
// ============================================================================

const ParsedPieces = struct {
    lex_result: squid.LexResult,
    parse_result: squid.ParseResult,
};

fn parseModule(allocator: std.mem.Allocator, source: []const u8) !ParsedPieces {
    var lex_result = try squid.tokenize(allocator, source);
    errdefer lex_result.deinit(allocator);
    if (lex_result.errors.len > 0) return error.LexFailed;

    var parse_result = try squid.parse(allocator, source, lex_result.tokens);
    errdefer parse_result.deinit();
    if (parse_result.errors.len > 0) return error.ParseFailed;

    return .{ .lex_result = lex_result, .parse_result = parse_result };
}

test "findHoverTarget: cursor on FnDecl name returns fn_name" {
    const allocator = testing.allocator;
    const source = "fn add(a: i64, b: i64) -> i64 { return a + b }\n";
    var pieces = try parseModule(allocator, source);
    defer pieces.lex_result.deinit(allocator);
    defer pieces.parse_result.deinit();

    // `add` starts at byte 3.
    const target = lsp.findHoverTarget(&pieces.parse_result.module, 4) orelse return error.NoTarget;
    try testing.expect(target == .fn_name);
    try testing.expectEqualStrings("add", target.fn_name.name);
}

test "findHoverTarget: cursor on EnumDecl name returns enum_name" {
    const allocator = testing.allocator;
    const source = "enum Color {\n    red,\n    green,\n}\n\nfn main() -> i64 { return 0 }\n";
    var pieces = try parseModule(allocator, source);
    defer pieces.lex_result.deinit(allocator);
    defer pieces.parse_result.deinit();

    // `Color` starts at byte 5.
    const target = lsp.findHoverTarget(&pieces.parse_result.module, 6) orelse return error.NoTarget;
    try testing.expect(target == .enum_name);
    try testing.expectEqualStrings("Color", target.enum_name.name);
}

test "findHoverTarget: cursor on EnumVariant name returns variant_ctor" {
    const allocator = testing.allocator;
    const source = "enum Color {\n    red,\n    green,\n}\n\nfn main() -> i64 { return 0 }\n";
    var pieces = try parseModule(allocator, source);
    defer pieces.lex_result.deinit(allocator);
    defer pieces.parse_result.deinit();

    // `red` starts at byte 17 (after "enum Color {\n    ").
    const target = lsp.findHoverTarget(&pieces.parse_result.module, 18) orelse return error.NoTarget;
    try testing.expect(target == .variant_ctor);
    try testing.expectEqualStrings("Color", target.variant_ctor.decl.name);
    try testing.expectEqual(@as(u32, 0), target.variant_ctor.variant_index);
}

test "findHoverTarget: cursor on int_lit returns expr" {
    const allocator = testing.allocator;
    const source = "fn main() -> i64 { return 42 }\n";
    var pieces = try parseModule(allocator, source);
    defer pieces.lex_result.deinit(allocator);
    defer pieces.parse_result.deinit();

    // `42` starts at byte 26.
    const target = lsp.findHoverTarget(&pieces.parse_result.module, 26) orelse return error.NoTarget;
    try testing.expect(target == .expr);
    try testing.expect(target.expr.* == .int_lit);
}

// ============================================================================
// Phase 4.6 — contracts via LSP
// ============================================================================

test "TYP_CONTRACT_NOT_BOOL flows through to LSP publishDiagnostics" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(
        allocator,
        "file:///t.sq",
        "fn bad(n: i64) -> i64\n" ++
            "    requires n + 1\n" ++
            "{\n" ++
            "    return n\n" ++
            "}\n" ++
            "fn main() -> i64 { return bad(5) }\n",
    );
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"TYP_CONTRACT_NOT_BOOL\"") != null);
}

test "TYP_CONTRACT_HAS_EFFECTS flows through to LSP publishDiagnostics" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(
        allocator,
        "file:///t.sq",
        "fn bad(s: str) -> i64\n" ++
            "    requires print(s)\n" ++
            "{\n" ++
            "    return 0\n" ++
            "}\n" ++
            "fn main() -> i64 { return bad(\"hi\") }\n",
    );
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"TYP_CONTRACT_HAS_EFFECTS\"") != null);
}

test "TYP_RESULT_OUTSIDE_ENSURES flows through to LSP publishDiagnostics" {
    const allocator = testing.allocator;
    const open = try buildDidOpen(
        allocator,
        "file:///t.sq",
        "fn bad() -> i64\n" ++
            "    requires result > 0\n" ++
            "{\n" ++
            "    return 0\n" ++
            "}\n" ++
            "fn main() -> i64 { return bad() }\n",
    );
    defer allocator.free(open);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const diags = outcome.notification("textDocument/publishDiagnostics") orelse return error.MissingDiagnostics;
    try testing.expect(std.mem.indexOf(u8, diags, "\"code\":\"TYP_RESULT_OUTSIDE_ENSURES\"") != null);
}

test "hover on `result` inside ensures returns fn return type (i64)" {
    const allocator = testing.allocator;
    // Source has `ensures result >= 0` on line 2. `result` starts at col 12.
    const source =
        "fn pos(n: i64) -> i64\n" ++
        "    requires n >= 0\n" ++
        "    ensures result >= 0\n" ++
        "{\n" ++
        "    return n\n" ++
        "}\n" ++
        "fn main() -> i64 { return pos(5) }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 70, "file:///t.sq", 2, 12);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(70) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"i64\"") != null);
}

test "hover on contract predicate binary expr returns bool" {
    const allocator = testing.allocator;
    // Source has `requires n >= 0` on line 1. The binary expr `n >= 0` spans
    // cols 13..19; col 15 is on the ` ` before `>=`, which finds the binary
    // expr (deepest container) rather than its lhs/rhs.
    const source =
        "fn pos(n: i64) -> i64\n" ++
        "    requires n >= 0\n" ++
        "    ensures result >= 0\n" ++
        "{\n" ++
        "    return n\n" ++
        "}\n" ++
        "fn main() -> i64 { return pos(5) }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 71, "file:///t.sq", 1, 15);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(71) orelse return error.MissingHoverResponse;
    try testing.expect(std.mem.indexOf(u8, resp, "\"value\":\"bool\"") != null);
}

test "hover on fn name with contracts returns signature including clauses" {
    const allocator = testing.allocator;
    // `pos` declaration starts at line 0 col 3.
    const source =
        "fn pos(n: i64) -> i64\n" ++
        "    requires n >= 0\n" ++
        "    ensures result >= 0\n" ++
        "{\n" ++
        "    return n\n" ++
        "}\n" ++
        "fn main() -> i64 { return pos(5) }\n";
    const open = try buildDidOpen(allocator, "file:///t.sq", source);
    defer allocator.free(open);
    const hover_req = try buildHover(allocator, 72, "file:///t.sq", 0, 3);
    defer allocator.free(hover_req);

    var outcome = try runScript(allocator, &.{ REQ_INITIALIZE, REQ_INITIALIZED, open, hover_req, REQ_SHUTDOWN, REQ_EXIT });
    defer outcome.deinit(allocator);

    try testing.expectEqual(@as(u8, 0), outcome.exit);
    const resp = outcome.responseFor(72) orelse return error.MissingHoverResponse;
    // The plaintext signature must contain both `requires n >= 0` and
    // `ensures result >= 0` — each on its own line in the hover string.
    try testing.expect(std.mem.indexOf(u8, resp, "fn pos(n: i64) -> i64") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "requires n >= 0") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "ensures result >= 0") != null);
}
