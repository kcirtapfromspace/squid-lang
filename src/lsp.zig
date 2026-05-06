const std = @import("std");
const Io = std.Io;
const diagnostics = @import("diagnostics.zig");
const formatter = @import("formatter.zig");
const source_map = @import("source_map.zig");
const squid = @import("squid");

const Allocator = std.mem.Allocator;
const JsonValue = std.json.Value;
const Position = source_map.Position;
const LineStarts = source_map.LineStarts;
const Span = squid.Span;

pub const LspArgs = struct {
    log_path: ?[]const u8 = null,
};

const JsonRpcError = struct {
    code: i32,
    message: []const u8,
};

const parse_error = JsonRpcError{ .code = -32700, .message = "Parse error" };
const invalid_request = JsonRpcError{ .code = -32600, .message = "Invalid Request" };
const method_not_found = JsonRpcError{ .code = -32601, .message = "Method not found" };
const invalid_params = JsonRpcError{ .code = -32602, .message = "Invalid params" };
const internal_error = JsonRpcError{ .code = -32603, .message = "Internal error" };
const server_not_initialized = JsonRpcError{ .code = -32002, .message = "Server not initialized" };
const request_after_shutdown = JsonRpcError{ .code = -32099, .message = "Unknown request after shutdown" };

const HandlerError = anyerror;

pub fn run(io: Io, gpa: Allocator, args: LspArgs) !u8 {
    var stdin_buf: [8192]u8 = undefined;
    var stdin_reader = Io.File.stdin().reader(io, &stdin_buf);

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);

    var log_file: ?Io.File = null;
    if (args.log_path) |path| {
        log_file = try Io.Dir.cwd().createFile(io, path, .{});
    }
    defer if (log_file) |file| file.close(io);

    var log_buf: [4096]u8 = undefined;
    var log_writer_storage: ?Io.File.Writer = null;
    if (log_file) |file| {
        log_writer_storage = file.writer(io, &log_buf);
    }
    defer if (log_writer_storage) |*log_writer| log_writer.interface.flush() catch {};

    var server = Server.init(io, gpa, &stdout_writer.interface, if (log_writer_storage) |*log_writer| &log_writer.interface else null);
    defer server.deinit();

    return server.loop(&stdin_reader.interface);
}

const DocState = struct {
    source: []u8,
    version: ?i64,
};

const RequestId = union(enum) {
    none,
    null,
    string: []const u8,
    integer: i64,
    float: f64,
    number_string: []const u8,

    fn responds(self: RequestId) bool {
        return self != .none;
    }
};

const Request = struct {
    id: RequestId,
    method: []const u8,
    params: ?JsonValue,
};

const Server = struct {
    io: Io,
    gpa: Allocator,
    stdout: *Io.Writer,
    log: ?*Io.Writer,
    docs: std.StringHashMap(DocState),
    initialize_received: bool = false,
    initialized: bool = false,
    shutdown_received: bool = false,

    fn init(io: Io, gpa: Allocator, stdout: *Io.Writer, log: ?*Io.Writer) Server {
        return .{
            .io = io,
            .gpa = gpa,
            .stdout = stdout,
            .log = log,
            .docs = std.StringHashMap(DocState).init(gpa),
        };
    }

    fn deinit(self: *Server) void {
        var it = self.docs.iterator();
        while (it.next()) |entry| {
            self.gpa.free(entry.key_ptr.*);
            self.gpa.free(entry.value_ptr.source);
        }
        self.docs.deinit();
    }

    fn loop(self: *Server, stdin: *Io.Reader) !u8 {
        while (true) {
            const body = readMessage(self.gpa, stdin) catch |err| switch (err) {
                error.InvalidFraming => {
                    try self.sendError(.null, invalid_request);
                    continue;
                },
                error.EndOfStream => return if (self.shutdown_received) 0 else 1,
                else => return err,
            } orelse return if (self.shutdown_received) 0 else 1;
            defer self.gpa.free(body);
            try self.logMessage("in", body);

            var parsed = std.json.parseFromSlice(JsonValue, self.gpa, body, .{}) catch {
                try self.sendError(.null, parse_error);
                continue;
            };
            defer parsed.deinit();

            const id = extractIdLenient(parsed.value);
            const req = parseRequest(parsed.value) catch {
                try self.sendError(id, invalid_request);
                continue;
            };

            if (try self.dispatch(req)) |exit_code| return exit_code;
        }
    }

    fn dispatch(self: *Server, req: Request) !?u8 {
        if (std.mem.eql(u8, req.method, "exit")) {
            return if (self.shutdown_received) 0 else 1;
        }
        if (std.mem.eql(u8, req.method, "$/cancelRequest")) {
            return null;
        }

        if (!self.initialize_received and !std.mem.eql(u8, req.method, "initialize")) {
            if (req.id.responds()) try self.sendError(req.id, server_not_initialized);
            return null;
        }
        if (self.shutdown_received) {
            if (req.id.responds()) try self.sendError(req.id, request_after_shutdown);
            return null;
        }

        self.handle(req) catch |err| switch (err) {
            error.InvalidParams => {
                if (req.id.responds()) try self.sendError(req.id, invalid_params);
            },
            error.OutOfMemory => return error.OutOfMemory,
            error.WriteFailed => return error.WriteFailed,
            else => {
                if (req.id.responds()) try self.sendError(req.id, internal_error);
            },
        };
        return null;
    }

    fn handle(self: *Server, req: Request) HandlerError!void {
        if (std.mem.eql(u8, req.method, "initialize")) {
            if (self.initialize_received) {
                if (req.id.responds()) try self.sendError(req.id, invalid_request);
                return;
            }
            self.initialize_received = true;
            if (req.id.responds()) try self.sendInitialize(req.id);
            return;
        }
        if (std.mem.eql(u8, req.method, "initialized")) {
            self.initialized = true;
            if (req.id.responds()) try self.sendNullResult(req.id);
            return;
        }
        if (std.mem.eql(u8, req.method, "shutdown")) {
            self.shutdown_received = true;
            if (req.id.responds()) try self.sendNullResult(req.id);
            return;
        }
        if (std.mem.eql(u8, req.method, "textDocument/didOpen")) {
            try self.didOpen(req.params orelse return error.InvalidParams);
            if (req.id.responds()) try self.sendNullResult(req.id);
            return;
        }
        if (std.mem.eql(u8, req.method, "textDocument/didChange")) {
            try self.didChange(req.params orelse return error.InvalidParams);
            if (req.id.responds()) try self.sendNullResult(req.id);
            return;
        }
        if (std.mem.eql(u8, req.method, "textDocument/didClose")) {
            try self.didClose(req.params orelse return error.InvalidParams);
            if (req.id.responds()) try self.sendNullResult(req.id);
            return;
        }
        if (std.mem.eql(u8, req.method, "textDocument/hover")) {
            if (!req.id.responds()) return;
            try self.hover(req.id, req.params orelse return error.InvalidParams);
            return;
        }
        if (std.mem.eql(u8, req.method, "textDocument/formatting")) {
            if (!req.id.responds()) return;
            try self.formatting(req.id, req.params orelse return error.InvalidParams);
            return;
        }

        if (req.id.responds()) try self.sendError(req.id, method_not_found);
    }

    fn didOpen(self: *Server, params: JsonValue) HandlerError!void {
        const td = objectField(params, "textDocument") orelse return error.InvalidParams;
        const uri = stringField(td, "uri") orelse return error.InvalidParams;
        const text = stringField(td, "text") orelse return error.InvalidParams;
        const version = optionalI64Field(td, "version");
        try self.upsertDoc(uri, text, version);
        if (self.initialized) try self.publishDiagnosticsForOpenDocs(uri);
    }

    fn didChange(self: *Server, params: JsonValue) HandlerError!void {
        const td = objectField(params, "textDocument") orelse return error.InvalidParams;
        const uri = stringField(td, "uri") orelse return error.InvalidParams;
        const version = optionalI64Field(td, "version");
        const changes = arrayField(params, "contentChanges") orelse return error.InvalidParams;
        if (changes.items.len == 0) return error.InvalidParams;
        const text = stringField(changes.items[0], "text") orelse return error.InvalidParams;
        try self.upsertDoc(uri, text, version);
        if (self.initialized) try self.publishDiagnosticsForOpenDocs(uri);
    }

    fn didClose(self: *Server, params: JsonValue) HandlerError!void {
        const td = objectField(params, "textDocument") orelse return error.InvalidParams;
        const uri = stringField(td, "uri") orelse return error.InvalidParams;
        if (self.initialized) try self.publishDiagnosticsEmpty(uri, null);
        if (self.docs.fetchRemove(uri)) |kv| {
            self.gpa.free(kv.key);
            self.gpa.free(kv.value.source);
        }
    }

    fn upsertDoc(self: *Server, uri: []const u8, text: []const u8, version: ?i64) Allocator.Error!void {
        if (self.docs.getPtr(uri)) |doc| {
            self.gpa.free(doc.source);
            doc.source = try self.gpa.dupe(u8, text);
            doc.version = version;
            return;
        }

        const owned_uri = try self.gpa.dupe(u8, uri);
        errdefer self.gpa.free(owned_uri);
        const owned_text = try self.gpa.dupe(u8, text);
        errdefer self.gpa.free(owned_text);
        try self.docs.put(owned_uri, .{
            .source = owned_text,
            .version = version,
        });
    }

    fn publishDiagnosticsForOpenDocs(self: *Server, changed_uri: []const u8) HandlerError!void {
        try self.publishDiagnostics(changed_uri);
        var it = self.docs.iterator();
        while (it.next()) |entry| {
            if (std.mem.eql(u8, entry.key_ptr.*, changed_uri)) continue;
            try self.publishDiagnostics(entry.key_ptr.*);
        }
    }

    fn buildSourceOverlay(self: *Server, arena: Allocator) !squid.SourceOverlay {
        var paths: std.ArrayList([]const u8) = .empty;
        var sources: std.ArrayList([]const u8) = .empty;
        var it = self.docs.iterator();
        while (it.next()) |entry| {
            const path = fileUriPath(entry.key_ptr.*) orelse continue;
            try paths.append(arena, try canonicalPath(arena, path));
            try sources.append(arena, entry.value_ptr.source);
        }
        return .{
            .paths = try paths.toOwnedSlice(arena),
            .sources = try sources.toOwnedSlice(arena),
        };
    }

    fn graphUris(self: *Server, arena: Allocator, files: []const squid.ParsedFile) ![]const []const u8 {
        var uris = try arena.alloc([]const u8, files.len);
        for (files, 0..) |file, i| {
            uris[i] = (try self.uriForCanonicalPath(arena, file.canonical_path)) orelse
                try std.fmt.allocPrint(arena, "file://{s}", .{file.canonical_path});
        }
        return uris;
    }

    fn uriForCanonicalPath(self: *Server, arena: Allocator, canonical_path: []const u8) !?[]const u8 {
        var it = self.docs.iterator();
        while (it.next()) |entry| {
            const path = fileUriPath(entry.key_ptr.*) orelse continue;
            const canonical = try canonicalPath(arena, path);
            if (std.mem.eql(u8, canonical, canonical_path)) return entry.key_ptr.*;
        }
        return null;
    }

    fn fileIdForUri(self: *Server, arena: Allocator, files: []const squid.ParsedFile, uri: []const u8) !?squid.FileId {
        _ = self;
        const path = fileUriPath(uri) orelse return null;
        const canonical = try canonicalPath(arena, path);
        for (files) |file| {
            if (std.mem.eql(u8, file.canonical_path, canonical)) return file.id;
        }
        return null;
    }

    fn versionForUri(self: *Server, uri: []const u8) ?i64 {
        if (self.docs.get(uri)) |doc| return doc.version;
        return null;
    }

    fn publishDiagnostics(self: *Server, uri: []const u8) HandlerError!void {
        if (try self.publishGraphDiagnostics(uri)) return;

        const doc = self.docs.get(uri) orelse return;
        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        var body: std.Io.Writer.Allocating = .init(self.gpa);
        defer body.deinit();
        try self.writePublishDiagnosticsStart(&body.writer, uri, doc.version);

        var first = true;
        const line_starts = try LineStarts.build(arena, doc.source);
        var lex_result = try squid.tokenize(self.gpa, doc.source);
        defer lex_result.deinit(self.gpa);
        if (lex_result.errors.len > 0) {
            for (lex_result.errors) |err| {
                const diag = try diagnostics.buildLex(arena, doc.source, err);
                try writeLspDiagnostic(&body.writer, uri, doc.source, line_starts, diag, &first);
            }
            try self.finishAndSend(&body.writer, "]}}");
            return;
        }

        var parse_result = try squid.parse(self.gpa, doc.source, lex_result.tokens);
        defer parse_result.deinit();
        if (parse_result.errors.len > 0) {
            for (parse_result.errors) |err| {
                const diag = try diagnostics.buildParse(arena, doc.source, err);
                try writeLspDiagnostic(&body.writer, uri, doc.source, line_starts, diag, &first);
            }
            try self.finishAndSend(&body.writer, "]}}");
            return;
        }

        var check_result = try squid.check(self.gpa, &parse_result.module);
        defer check_result.deinit();
        if (check_result.type_errors.len > 0) {
            for (check_result.type_errors) |err| {
                const diag = try diagnostics.buildType(arena, doc.source, &parse_result.module, err);
                try writeLspDiagnostic(&body.writer, uri, doc.source, line_starts, diag, &first);
            }
        } else {
            for (check_result.effect_errors) |err| {
                const diag = try diagnostics.buildEffect(arena, doc.source, err);
                try writeLspDiagnostic(&body.writer, uri, doc.source, line_starts, diag, &first);
            }
        }

        try self.finishAndSend(&body.writer, "]}}");
    }

    fn publishGraphDiagnostics(self: *Server, uri: []const u8) HandlerError!bool {
        const root_path = fileUriPath(uri) orelse return false;
        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const overlay = try self.buildSourceOverlay(arena);
        var graph = squid.parseGraphWithOverlay(self.io, self.gpa, root_path, overlay) catch return false;
        defer graph.deinit();
        if (graph.files.len == 0) return false;

        const uris = try self.graphUris(arena, graph.files);
        var sources = try arena.alloc([]const u8, graph.files.len);
        var line_starts = try arena.alloc(LineStarts, graph.files.len);
        for (graph.files, 0..) |file, i| {
            sources[i] = file.source;
            line_starts[i] = try LineStarts.build(arena, file.source);
        }
        const lsp_sources: LspSourceContext = .{
            .uris = uris,
            .sources = sources,
            .line_starts = line_starts,
        };

        var merged: squid.MergeResult = undefined;
        var check_result: ?squid.StaticCheckResult = null;
        defer if (check_result) |*result| result.deinit();
        if (!graphHasFrontendErrors(&graph)) {
            merged = try squid.mergeModules(graph.arena.allocator(), graph.files, graph.topo_order);
            check_result = try squid.checkGraph(self.gpa, &merged.module, &merged.graph);
        }

        for (graph.files, 0..) |file, file_index| {
            var body: std.Io.Writer.Allocating = .init(self.gpa);
            defer body.deinit();
            const file_uri = uris[file_index];
            try self.writePublishDiagnosticsStart(&body.writer, file_uri, self.versionForUri(file_uri));
            var first = true;

            if (file.lex_result.errors.len > 0) {
                for (file.lex_result.errors) |err| {
                    var diag = try diagnostics.buildLex(arena, file.source, err);
                    annotateDiagnosticPrimaryFile(&diag, file.id);
                    try writeLspDiagnosticGraph(&body.writer, lsp_sources, diag, &first);
                }
            } else if (file.parse_result) |parse_result| {
                if (parse_result.errors.len > 0) {
                    for (parse_result.errors) |err| {
                        var diag = try diagnostics.buildParse(arena, file.source, err);
                        annotateDiagnosticPrimaryFile(&diag, file.id);
                        try writeLspDiagnosticGraph(&body.writer, lsp_sources, diag, &first);
                    }
                }
            }

            for (graph.import_errors) |err| {
                const import_span = importErrorSpan(err);
                if (import_span.file != file.id) continue;
                const diag = try diagnostics.buildImport(arena, err);
                try writeLspDiagnosticGraph(&body.writer, lsp_sources, diag, &first);
            }

            if (check_result) |*result| {
                if (result.type_errors.len > 0) {
                    for (result.type_errors) |err| {
                        const diag = try diagnostics.buildTypeFiles(arena, graph.files, &merged.module, err);
                        const primary = diag.primary orelse continue;
                        if (primary.file != file.id) continue;
                        try writeLspDiagnosticGraph(&body.writer, lsp_sources, diag, &first);
                    }
                } else if (result.import_errors.len > 0) {
                    for (result.import_errors) |err| {
                        const import_span = importErrorSpan(err);
                        if (import_span.file != file.id) continue;
                        const diag = try diagnostics.buildImport(arena, err);
                        try writeLspDiagnosticGraph(&body.writer, lsp_sources, diag, &first);
                    }
                } else {
                    for (result.effect_errors) |err| {
                        const diag = try diagnostics.buildEffectFiles(arena, graph.files, err);
                        const primary = diag.primary orelse continue;
                        if (primary.file != file.id) continue;
                        try writeLspDiagnosticGraph(&body.writer, lsp_sources, diag, &first);
                    }
                }
            }

            try self.finishAndSend(&body.writer, "]}}");
        }
        return true;
    }

    fn publishDiagnosticsEmpty(self: *Server, uri: []const u8, version: ?i64) HandlerError!void {
        var body: std.Io.Writer.Allocating = .init(self.gpa);
        defer body.deinit();
        try self.writePublishDiagnosticsStart(&body.writer, uri, version);
        try self.finishAndSend(&body.writer, "]}}");
    }

    fn writePublishDiagnosticsStart(self: *Server, w: *Io.Writer, uri: []const u8, version: ?i64) !void {
        _ = self;
        try w.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":");
        try writeJsonString(w, uri);
        try w.writeAll(",\"version\":");
        if (version) |v| {
            try w.print("{d}", .{v});
        } else {
            try w.writeAll("null");
        }
        try w.writeAll(",\"diagnostics\":[");
    }

    fn hover(self: *Server, id: RequestId, params: JsonValue) HandlerError!void {
        const parsed = try parseTextDocumentPosition(params);
        const doc = self.docs.get(parsed.uri) orelse {
            try self.sendRawResult(id, "null");
            return;
        };

        if (try self.hoverGraph(id, parsed, doc)) return;

        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const line_starts = try LineStarts.build(arena, doc.source);
        const byte_offset = source_map.positionToByte(line_starts, doc.source, parsed.position, .utf16);

        var lex_result = try squid.tokenize(self.gpa, doc.source);
        defer lex_result.deinit(self.gpa);
        if (lex_result.errors.len > 0) {
            try self.sendRawResult(id, "null");
            return;
        }

        var parse_result = try squid.parse(self.gpa, doc.source, lex_result.tokens);
        defer parse_result.deinit();
        if (parse_result.errors.len > 0) {
            try self.sendRawResult(id, "null");
            return;
        }

        var check_result = try squid.check(self.gpa, &parse_result.module);
        defer check_result.deinit();

        const target = findHoverTarget(&parse_result.module, byte_offset) orelse {
            try self.sendRawResult(id, "null");
            return;
        };
        const hover_value = try buildHoverValue(
            arena,
            &parse_result.module,
            &check_result,
            .{},
            target,
            byte_offset,
        ) orelse {
            try self.sendRawResult(id, "null");
            return;
        };

        var body: std.Io.Writer.Allocating = .init(self.gpa);
        defer body.deinit();
        try writeResponsePrefix(&body.writer, id);
        try body.writer.writeAll("\"result\":{\"contents\":{\"kind\":\"plaintext\",\"value\":");
        try writeJsonString(&body.writer, hover_value.value);
        try body.writer.writeAll("},\"range\":");
        try writeRange(&body.writer, doc.source, line_starts, hover_value.span);
        try body.writer.writeAll("}}");
        try self.sendBody(try body.toOwnedSlice());
    }

    fn hoverGraph(self: *Server, id: RequestId, parsed: TextDocumentPosition, doc: DocState) HandlerError!bool {
        const root_path = fileUriPath(parsed.uri) orelse return false;
        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const overlay = try self.buildSourceOverlay(arena);
        var graph = squid.parseGraphWithOverlay(self.io, self.gpa, root_path, overlay) catch return false;
        defer graph.deinit();
        if (graphHasFrontendErrors(&graph)) return false;

        const file_id = (try self.fileIdForUri(arena, graph.files, parsed.uri)) orelse return false;
        const line_starts = try LineStarts.build(arena, doc.source);
        const byte_offset = source_map.positionToByte(line_starts, doc.source, parsed.position, .utf16);

        const merged = try squid.mergeModules(graph.arena.allocator(), graph.files, graph.topo_order);
        var check_result = try squid.checkGraph(self.gpa, &merged.module, &merged.graph);
        defer check_result.deinit();

        const search: HoverSearch = .{ .graph = &merged.graph, .file_id = file_id };
        const target = findHoverTargetWithSearch(&merged.module, search, byte_offset) orelse {
            try self.sendRawResult(id, "null");
            return true;
        };
        const hover_value = try buildHoverValue(
            arena,
            &merged.module,
            &check_result,
            search,
            target,
            byte_offset,
        ) orelse {
            try self.sendRawResult(id, "null");
            return true;
        };

        var body: std.Io.Writer.Allocating = .init(self.gpa);
        defer body.deinit();
        try writeResponsePrefix(&body.writer, id);
        try body.writer.writeAll("\"result\":{\"contents\":{\"kind\":\"plaintext\",\"value\":");
        try writeJsonString(&body.writer, hover_value.value);
        try body.writer.writeAll("},\"range\":");
        try writeRange(&body.writer, doc.source, line_starts, hover_value.span);
        try body.writer.writeAll("}}");
        try self.sendBody(try body.toOwnedSlice());
        return true;
    }

    fn formatting(self: *Server, id: RequestId, params: JsonValue) HandlerError!void {
        const parsed = try parseTextDocumentOnly(params);
        const doc = self.docs.get(parsed.uri) orelse {
            try self.sendRawResult(id, "[]");
            return;
        };

        var lex_result = try squid.tokenize(self.gpa, doc.source);
        defer lex_result.deinit(self.gpa);
        if (lex_result.errors.len > 0) {
            try self.sendRawResult(id, "[]");
            return;
        }

        var parse_result = try squid.parse(self.gpa, doc.source, lex_result.tokens);
        defer parse_result.deinit();
        if (parse_result.errors.len > 0) {
            try self.sendRawResult(id, "[]");
            return;
        }

        var formatted_writer: std.Io.Writer.Allocating = .init(self.gpa);
        defer formatted_writer.deinit();
        try formatter.format(self.gpa, doc.source, lex_result.comments, &parse_result.module, &formatted_writer.writer);
        const formatted = try formatted_writer.toOwnedSlice();
        defer self.gpa.free(formatted);

        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const line_starts = try LineStarts.build(arena, doc.source);

        var body: std.Io.Writer.Allocating = .init(self.gpa);
        defer body.deinit();
        try writeResponsePrefix(&body.writer, id);
        try body.writer.writeAll("\"result\":[{\"range\":");
        try writeRange(&body.writer, doc.source, line_starts, .{ .start = 0, .end = @intCast(doc.source.len) });
        try body.writer.writeAll(",\"newText\":");
        try writeJsonString(&body.writer, formatted);
        try body.writer.writeAll("}]}");
        try self.sendBody(try body.toOwnedSlice());
    }

    fn sendInitialize(self: *Server, id: RequestId) !void {
        var body: std.Io.Writer.Allocating = .init(self.gpa);
        defer body.deinit();
        try writeResponsePrefix(&body.writer, id);
        try body.writer.writeAll(
            "\"result\":{\"capabilities\":{\"textDocumentSync\":1,\"hoverProvider\":true,\"documentFormattingProvider\":true,\"positionEncoding\":\"utf-16\"}}}",
        );
        try self.sendBody(try body.toOwnedSlice());
    }

    fn sendNullResult(self: *Server, id: RequestId) !void {
        try self.sendRawResult(id, "null");
    }

    fn sendRawResult(self: *Server, id: RequestId, raw_result: []const u8) !void {
        var body: std.Io.Writer.Allocating = .init(self.gpa);
        defer body.deinit();
        try writeResponsePrefix(&body.writer, id);
        try body.writer.writeAll("\"result\":");
        try body.writer.writeAll(raw_result);
        try body.writer.writeByte('}');
        try self.sendBody(try body.toOwnedSlice());
    }

    fn sendError(self: *Server, id: RequestId, err: JsonRpcError) !void {
        var body: std.Io.Writer.Allocating = .init(self.gpa);
        defer body.deinit();
        try writeResponsePrefix(&body.writer, id);
        try body.writer.writeAll("\"error\":{\"code\":");
        try body.writer.print("{d}", .{err.code});
        try body.writer.writeAll(",\"message\":");
        try writeJsonString(&body.writer, err.message);
        try body.writer.writeAll("}}");
        try self.sendBody(try body.toOwnedSlice());
    }

    fn finishAndSend(self: *Server, w: *Io.Writer, suffix: []const u8) !void {
        try w.writeAll(suffix);
        const allocating: *std.Io.Writer.Allocating = @fieldParentPtr("writer", w);
        try self.sendBody(try allocating.toOwnedSlice());
    }

    fn sendBody(self: *Server, body: []u8) !void {
        defer self.gpa.free(body);
        try self.logMessage("out", body);
        try self.stdout.print("Content-Length: {d}\r\n\r\n", .{body.len});
        try self.stdout.writeAll(body);
        try self.stdout.flush();
    }

    fn logMessage(self: *Server, dir: []const u8, body: []const u8) !void {
        const log = self.log orelse return;
        try log.writeAll("{\"ts\":0,\"dir\":");
        try writeJsonString(log, dir);
        try log.writeAll(",\"summary\":");
        try writeJsonString(log, body);
        try log.writeAll("}\n");
        try log.flush();
    }
};

pub const HoverTarget = union(enum) {
    expr: *const squid.Expr,
    fn_name: *const squid.FnDecl,
    fn_call: struct {
        decl: *const squid.FnDecl,
        call_expr: *const squid.Expr,
    },
    extern_fn_name: *const squid.ExternFnDecl,
    extern_fn_call: struct {
        decl: *const squid.ExternFnDecl,
        call_expr: *const squid.Expr,
    },
    builtin_call: struct {
        name: []const u8,
        call_expr: *const squid.Expr,
    },
    enum_name: *const squid.EnumDecl,
    builtin_type: struct {
        name: []const u8,
        span: Span,
    },
    variant_ctor: struct {
        decl: *const squid.EnumDecl,
        variant_index: u32,
    },
    type_param_use: struct {
        decl: *const squid.FnDecl,
        param_index: u32,
        span: Span,
    },
};

const HoverSearch = struct {
    graph: ?*const squid.GraphContext = null,
    file_id: squid.FileId = 0,
};

pub fn findHoverTarget(module: *const squid.Module, byte_offset: u32) ?HoverTarget {
    return findHoverTargetWithSearch(module, .{}, byte_offset);
}

fn findHoverTargetWithSearch(module: *const squid.Module, search: HoverSearch, byte_offset: u32) ?HoverTarget {
    for (module.decls, 0..) |*decl, decl_index| {
        if (!declInSearchFile(module, search, decl_index)) continue;
        switch (decl.*) {
            .import => {},
            .extern_fn => |*extern_decl| {
                if (contains(extern_decl.name_span, byte_offset)) return .{ .extern_fn_name = extern_decl };
                for (extern_decl.params) |param| {
                    if (findHoverTargetInTypeExpr(null, param.type_ann, byte_offset)) |target| return target;
                }
                if (findHoverTargetInTypeExpr(null, extern_decl.return_type, byte_offset)) |target| return target;
            },
            .fn_ => |*fn_decl| {
                if (contains(fn_decl.name_span, byte_offset)) return .{ .fn_name = fn_decl };
                for (fn_decl.type_params, 0..) |param, i| {
                    if (contains(param.span, byte_offset)) {
                        return .{ .type_param_use = .{ .decl = fn_decl, .param_index = @intCast(i), .span = param.span } };
                    }
                }
                for (fn_decl.params) |param| {
                    if (findHoverTargetInTypeExpr(fn_decl, param.type_ann, byte_offset)) |target| return target;
                }
                if (findHoverTargetInTypeExpr(fn_decl, fn_decl.return_type, byte_offset)) |target| return target;
                for (fn_decl.contracts) |contract| {
                    if (findHoverTargetInExpr(module, search, fn_decl, contract.expr, byte_offset)) |target| return target;
                }
            },
            .enum_ => |*enum_decl| {
                if (contains(enum_decl.name_span, byte_offset)) return .{ .enum_name = enum_decl };
                for (enum_decl.variants, 0..) |*variant, i| {
                    if (contains(variant.name_span, byte_offset)) {
                        return .{ .variant_ctor = .{ .decl = enum_decl, .variant_index = @intCast(i) } };
                    }
                }
            },
            .trait_, .impl => {},
        }
    }

    for (module.decls, 0..) |*decl, decl_index| {
        if (!declInSearchFile(module, search, decl_index)) continue;
        switch (decl.*) {
            .fn_ => |*fn_decl| if (findHoverTargetInBlock(module, search, fn_decl, fn_decl.body, byte_offset)) |target| return target,
            .extern_fn, .enum_, .trait_, .impl, .import => {},
        }
    }
    return null;
}

fn findHoverTargetInBlock(module: *const squid.Module, search: HoverSearch, fn_decl: *const squid.FnDecl, block: squid.Block, byte_offset: u32) ?HoverTarget {
    if (!contains(block.span, byte_offset)) return null;
    for (block.stmts) |stmt| {
        switch (stmt) {
            .let_ => |node| {
                if (node.type_ann) |type_ann| {
                    if (findHoverTargetInTypeExpr(fn_decl, type_ann, byte_offset)) |target| return target;
                }
                if (findHoverTargetInExpr(module, search, fn_decl, node.value, byte_offset)) |target| return target;
            },
            .return_ => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.value, byte_offset)) |target| return target,
            .defer_ => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.expr, byte_offset)) |target| return target,
            .if_ => |node| {
                if (findHoverTargetInExpr(module, search, fn_decl, node.cond, byte_offset)) |target| return target;
                if (findHoverTargetInBlock(module, search, fn_decl, node.then_block, byte_offset)) |target| return target;
                if (node.else_branch) |branch| switch (branch) {
                    .block => |else_block| if (findHoverTargetInBlock(module, search, fn_decl, else_block, byte_offset)) |target| return target,
                    .if_ => |nested| if (findHoverTargetInIf(module, search, fn_decl, nested, byte_offset)) |target| return target,
                };
            },
            .while_ => |node| {
                if (findHoverTargetInExpr(module, search, fn_decl, node.cond, byte_offset)) |target| return target;
                if (findHoverTargetInBlock(module, search, fn_decl, node.body, byte_offset)) |target| return target;
            },
            .assign => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.value, byte_offset)) |target| return target,
            .expr => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.expr, byte_offset)) |target| return target,
        }
    }
    return null;
}

fn findHoverTargetInIf(module: *const squid.Module, search: HoverSearch, fn_decl: *const squid.FnDecl, node: *const squid.IfStmt, byte_offset: u32) ?HoverTarget {
    if (!contains(node.span, byte_offset)) return null;
    if (findHoverTargetInExpr(module, search, fn_decl, node.cond, byte_offset)) |target| return target;
    if (findHoverTargetInBlock(module, search, fn_decl, node.then_block, byte_offset)) |target| return target;
    if (node.else_branch) |branch| switch (branch) {
        .block => |else_block| if (findHoverTargetInBlock(module, search, fn_decl, else_block, byte_offset)) |target| return target,
        .if_ => |nested| if (findHoverTargetInIf(module, search, fn_decl, nested, byte_offset)) |target| return target,
    };
    return null;
}

fn findHoverTargetInExpr(module: *const squid.Module, search: HoverSearch, fn_decl: *const squid.FnDecl, expr: *const squid.Expr, byte_offset: u32) ?HoverTarget {
    if (!contains(exprSpan(expr), byte_offset)) return null;
    switch (expr.*) {
        .binary => |node| {
            if (findHoverTargetInExpr(module, search, fn_decl, node.lhs, byte_offset)) |target| return target;
            if (findHoverTargetInExpr(module, search, fn_decl, node.rhs, byte_offset)) |target| return target;
        },
        .unary => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.operand, byte_offset)) |target| return target,
        .call => |node| {
            if (contains(node.callee.span, byte_offset)) {
                if (findFnDecl(module, search, node.callee.name)) |decl| return .{ .fn_call = .{ .decl = decl, .call_expr = expr } };
                if (findExternFnDecl(module, search, node.callee.name)) |decl| return .{ .extern_fn_call = .{ .decl = decl, .call_expr = expr } };
                if (squid.lookupIndex(node.callee.name) != null) return .{ .builtin_call = .{
                    .name = node.callee.name,
                    .call_expr = expr,
                } };
            }
            for (node.args) |arg| {
                if (findHoverTargetInExpr(module, search, fn_decl, arg, byte_offset)) |target| return target;
            }
        },
        .qualified_call => |node| {
            for (node.args) |arg| {
                if (findHoverTargetInExpr(module, search, fn_decl, arg, byte_offset)) |target| return target;
            }
        },
        .variant_ctor => |node| {
            if (contains(node.enum_name_span, byte_offset) or contains(node.variant_name_span, byte_offset)) {
                if (findEnumDecl(module, search, node.enum_name)) |decl| {
                    if (variantIndex(decl, node.variant_name)) |index| {
                        return .{ .variant_ctor = .{ .decl = decl, .variant_index = @intCast(index) } };
                    }
                }
            }
            for (node.args) |arg| {
                if (findHoverTargetInExpr(module, search, fn_decl, arg, byte_offset)) |target| return target;
            }
        },
        .match_ => |node| {
            if (findHoverTargetInExpr(module, search, fn_decl, node.scrutinee, byte_offset)) |target| return target;
            for (node.arms) |arm| {
                if (findHoverTargetInArmBody(module, search, fn_decl, arm.body, byte_offset)) |target| return target;
            }
        },
        .lambda => |node| {
            for (node.params) |param| {
                if (findHoverTargetInTypeExpr(fn_decl, param.type_ann, byte_offset)) |target| return target;
            }
            switch (node.body) {
                .expr => |body| if (findHoverTargetInExpr(module, search, fn_decl, body, byte_offset)) |target| return target,
                .block => |block| {
                    if (contains(block.span, byte_offset)) {
                        for (block.stmts) |stmt| {
                            if (findHoverTargetInStmt(module, search, fn_decl, stmt, byte_offset)) |target| return target;
                        }
                        if (findHoverTargetInExpr(module, search, fn_decl, block.value, byte_offset)) |target| return target;
                    }
                },
            }
        },
        .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => {},
    }
    return .{ .expr = expr };
}

fn findHoverTargetInArmBody(module: *const squid.Module, search: HoverSearch, fn_decl: *const squid.FnDecl, body: squid.ArmBody, byte_offset: u32) ?HoverTarget {
    return switch (body) {
        .expr => |expr| findHoverTargetInExpr(module, search, fn_decl, expr, byte_offset),
        .block => |block| blk: {
            if (!contains(block.span, byte_offset)) break :blk null;
            for (block.stmts) |stmt| {
                if (findHoverTargetInStmt(module, search, fn_decl, stmt, byte_offset)) |target| break :blk target;
            }
            break :blk findHoverTargetInExpr(module, search, fn_decl, block.value, byte_offset);
        },
    };
}

fn findHoverTargetInStmt(module: *const squid.Module, search: HoverSearch, fn_decl: *const squid.FnDecl, stmt: squid.Stmt, byte_offset: u32) ?HoverTarget {
    switch (stmt) {
        .let_ => |node| {
            if (node.type_ann) |type_ann| {
                if (findHoverTargetInTypeExpr(fn_decl, type_ann, byte_offset)) |target| return target;
            }
            if (findHoverTargetInExpr(module, search, fn_decl, node.value, byte_offset)) |target| return target;
        },
        .return_ => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.value, byte_offset)) |target| return target,
        .defer_ => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.expr, byte_offset)) |target| return target,
        .if_ => |node| {
            if (findHoverTargetInExpr(module, search, fn_decl, node.cond, byte_offset)) |target| return target;
            if (findHoverTargetInBlock(module, search, fn_decl, node.then_block, byte_offset)) |target| return target;
            if (node.else_branch) |branch| switch (branch) {
                .block => |else_block| if (findHoverTargetInBlock(module, search, fn_decl, else_block, byte_offset)) |target| return target,
                .if_ => |nested| if (findHoverTargetInIf(module, search, fn_decl, nested, byte_offset)) |target| return target,
            };
        },
        .while_ => |node| {
            if (findHoverTargetInExpr(module, search, fn_decl, node.cond, byte_offset)) |target| return target;
            if (findHoverTargetInBlock(module, search, fn_decl, node.body, byte_offset)) |target| return target;
        },
        .assign => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.value, byte_offset)) |target| return target,
        .expr => |node| if (findHoverTargetInExpr(module, search, fn_decl, node.expr, byte_offset)) |target| return target,
    }
    return null;
}

fn findHoverTargetInTypeExpr(fn_decl: ?*const squid.FnDecl, ty: squid.TypeExpr, byte_offset: u32) ?HoverTarget {
    if (!contains(typeExprSpan(ty), byte_offset)) return null;
    switch (ty) {
        .ident => |ident_ty| {
            if (contains(ident_ty.name_span, byte_offset)) {
                if (std.mem.eql(u8, ident_ty.name, "Vec") or std.mem.eql(u8, ident_ty.name, "HashMap") or std.mem.eql(u8, ident_ty.name, "ptr")) {
                    return .{ .builtin_type = .{ .name = ident_ty.name, .span = ident_ty.name_span } };
                }
                if (fn_decl) |decl| {
                    for (decl.type_params, 0..) |param, i| {
                        if (std.mem.eql(u8, param.name, ident_ty.name)) {
                            return .{ .type_param_use = .{ .decl = decl, .param_index = @intCast(i), .span = ident_ty.name_span } };
                        }
                    }
                }
            }
            for (ident_ty.args) |arg| {
                if (findHoverTargetInTypeExpr(fn_decl, arg, byte_offset)) |target| return target;
            }
        },
        .fn_ => |fn_ty| {
            for (fn_ty.params) |param| {
                if (findHoverTargetInTypeExpr(fn_decl, param, byte_offset)) |target| return target;
            }
            if (findHoverTargetInTypeExpr(fn_decl, fn_ty.return_type.*, byte_offset)) |target| return target;
        },
    }
    return null;
}

const HoverValue = struct {
    value: []const u8,
    span: Span,
};

fn buildHoverValue(
    arena: Allocator,
    module: *const squid.Module,
    check_result: *const squid.StaticCheckResult,
    search: HoverSearch,
    target: HoverTarget,
    byte_offset: u32,
) !?HoverValue {
    switch (target) {
        .expr => |expr| {
            const ty = check_result.typeOf(expr) orelse return null;
            if (isErrType(ty)) return null;
            return .{ .value = try typeString(arena, module, ty), .span = exprSpan(expr) };
        },
        .fn_name => |decl| return .{
            .value = try fnSignature(arena, decl),
            .span = fnHoverSpan(module, search, byte_offset, decl),
        },
        .extern_fn_name => |decl| return .{
            .value = try externSignature(arena, decl),
            .span = decl.name_span,
        },
        .fn_call => |call| {
            if (check_result.fn_call_instantiations.get(call.call_expr)) |instantiation| {
                return .{
                    .value = try fnSignatureInstantiated(arena, module, call.decl, instantiation.type_args),
                    .span = call.call_expr.call.callee.span,
                };
            }
            return .{
                .value = try fnSignature(arena, call.decl),
                .span = call.call_expr.call.callee.span,
            };
        },
        .extern_fn_call => |call| return .{
            .value = try externSignature(arena, call.decl),
            .span = call.call_expr.call.callee.span,
        },
        .builtin_call => |call| return .{
            .value = try builtinSignatureInstantiated(arena, module, check_result, call.name, call.call_expr),
            .span = call.call_expr.call.callee.span,
        },
        .enum_name => |decl| return .{
            .value = try enumHeader(arena, decl),
            .span = decl.name_span,
        },
        .builtin_type => |builtin| return .{
            .value = if (std.mem.eql(u8, builtin.name, "ptr")) "ptr" else try std.fmt.allocPrint(arena, "builtin opaque type {s}", .{builtin.name}),
            .span = builtin.span,
        },
        .variant_ctor => |ctor| {
            if (findDeepestExpr(module, search, byte_offset)) |expr| {
                if (check_result.typeOf(expr)) |ty| {
                    if (!isErrType(ty)) {
                        return .{ .value = try typeString(arena, module, ty), .span = exprSpan(expr) };
                    }
                }
            }
            return .{
                .value = try variantSignature(arena, ctor.decl, ctor.variant_index),
                .span = ctor.decl.variants[ctor.variant_index].name_span,
            };
        },
        .type_param_use => |use| return .{
            .value = try std.fmt.allocPrint(arena, "type parameter {s} of fn {s}", .{
                use.decl.type_params[use.param_index].name,
                use.decl.name,
            }),
            .span = use.span,
        },
    }
}

fn findDeepestExpr(module: *const squid.Module, search: HoverSearch, byte_offset: u32) ?*const squid.Expr {
    for (module.decls, 0..) |decl, decl_index| {
        if (!declInSearchFile(module, search, decl_index)) continue;
        switch (decl) {
            .fn_ => |fn_decl| {
                for (fn_decl.contracts) |contract| {
                    if (findDeepestExprInExpr(contract.expr, byte_offset)) |expr| return expr;
                }
                if (findDeepestExprInBlock(fn_decl.body, byte_offset)) |expr| return expr;
            },
            .extern_fn, .enum_, .trait_, .impl, .import => {},
        }
    }
    return null;
}

fn findDeepestExprInBlock(block: squid.Block, byte_offset: u32) ?*const squid.Expr {
    if (!contains(block.span, byte_offset)) return null;
    for (block.stmts) |stmt| {
        switch (stmt) {
            .let_ => |node| if (findDeepestExprInExpr(node.value, byte_offset)) |expr| return expr,
            .return_ => |node| if (findDeepestExprInExpr(node.value, byte_offset)) |expr| return expr,
            .defer_ => |node| if (findDeepestExprInExpr(node.expr, byte_offset)) |expr| return expr,
            .if_ => |node| {
                if (findDeepestExprInExpr(node.cond, byte_offset)) |expr| return expr;
                if (findDeepestExprInBlock(node.then_block, byte_offset)) |expr| return expr;
                if (node.else_branch) |branch| switch (branch) {
                    .block => |else_block| if (findDeepestExprInBlock(else_block, byte_offset)) |expr| return expr,
                    .if_ => |nested| if (findDeepestExprInIf(nested, byte_offset)) |expr| return expr,
                };
            },
            .while_ => |node| {
                if (findDeepestExprInExpr(node.cond, byte_offset)) |expr| return expr;
                if (findDeepestExprInBlock(node.body, byte_offset)) |expr| return expr;
            },
            .assign => |node| if (findDeepestExprInExpr(node.value, byte_offset)) |expr| return expr,
            .expr => |node| if (findDeepestExprInExpr(node.expr, byte_offset)) |expr| return expr,
        }
    }
    return null;
}

fn findDeepestExprInIf(node: *const squid.IfStmt, byte_offset: u32) ?*const squid.Expr {
    if (!contains(node.span, byte_offset)) return null;
    if (findDeepestExprInExpr(node.cond, byte_offset)) |expr| return expr;
    if (findDeepestExprInBlock(node.then_block, byte_offset)) |expr| return expr;
    if (node.else_branch) |branch| switch (branch) {
        .block => |else_block| if (findDeepestExprInBlock(else_block, byte_offset)) |expr| return expr,
        .if_ => |nested| if (findDeepestExprInIf(nested, byte_offset)) |expr| return expr,
    };
    return null;
}

fn findDeepestExprInExpr(expr: *const squid.Expr, byte_offset: u32) ?*const squid.Expr {
    if (!contains(exprSpan(expr), byte_offset)) return null;
    switch (expr.*) {
        .binary => |node| {
            if (findDeepestExprInExpr(node.lhs, byte_offset)) |child| return child;
            if (findDeepestExprInExpr(node.rhs, byte_offset)) |child| return child;
        },
        .unary => |node| if (findDeepestExprInExpr(node.operand, byte_offset)) |child| return child,
        .call => |node| for (node.args) |arg| {
            if (findDeepestExprInExpr(arg, byte_offset)) |child| return child;
        },
        .qualified_call => |node| for (node.args) |arg| {
            if (findDeepestExprInExpr(arg, byte_offset)) |child| return child;
        },
        .variant_ctor => |node| for (node.args) |arg| {
            if (findDeepestExprInExpr(arg, byte_offset)) |child| return child;
        },
        .match_ => |node| {
            if (findDeepestExprInExpr(node.scrutinee, byte_offset)) |child| return child;
            for (node.arms) |arm| {
                if (findDeepestExprInArmBody(arm.body, byte_offset)) |child| return child;
            }
        },
        .lambda => |node| switch (node.body) {
            .expr => |body| if (findDeepestExprInExpr(body, byte_offset)) |child| return child,
            .block => |block| {
                if (contains(block.span, byte_offset)) {
                    if (findDeepestExprInBlock(.{ .stmts = block.stmts, .span = block.span }, byte_offset)) |child| return child;
                    if (findDeepestExprInExpr(block.value, byte_offset)) |child| return child;
                }
            },
        },
        .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => {},
    }
    return expr;
}

fn findDeepestExprInArmBody(body: squid.ArmBody, byte_offset: u32) ?*const squid.Expr {
    return switch (body) {
        .expr => |expr| findDeepestExprInExpr(expr, byte_offset),
        .block => |block| blk: {
            if (!contains(block.span, byte_offset)) break :blk null;
            for (block.stmts) |stmt| {
                if (findDeepestExprInStmt(stmt, byte_offset)) |expr| break :blk expr;
            }
            break :blk findDeepestExprInExpr(block.value, byte_offset);
        },
    };
}

fn findDeepestExprInStmt(stmt: squid.Stmt, byte_offset: u32) ?*const squid.Expr {
    switch (stmt) {
        .let_ => |node| if (findDeepestExprInExpr(node.value, byte_offset)) |expr| return expr,
        .return_ => |node| if (findDeepestExprInExpr(node.value, byte_offset)) |expr| return expr,
        .defer_ => |node| if (findDeepestExprInExpr(node.expr, byte_offset)) |expr| return expr,
        .if_ => |node| {
            if (findDeepestExprInExpr(node.cond, byte_offset)) |expr| return expr;
            if (findDeepestExprInBlock(node.then_block, byte_offset)) |expr| return expr;
            if (node.else_branch) |branch| switch (branch) {
                .block => |else_block| if (findDeepestExprInBlock(else_block, byte_offset)) |expr| return expr,
                .if_ => |nested| if (findDeepestExprInIf(nested, byte_offset)) |expr| return expr,
            };
        },
        .while_ => |node| {
            if (findDeepestExprInExpr(node.cond, byte_offset)) |expr| return expr;
            if (findDeepestExprInBlock(node.body, byte_offset)) |expr| return expr;
        },
        .assign => |node| if (findDeepestExprInExpr(node.value, byte_offset)) |expr| return expr,
        .expr => |node| if (findDeepestExprInExpr(node.expr, byte_offset)) |expr| return expr,
    }
    return null;
}

fn fnHoverSpan(module: *const squid.Module, search: HoverSearch, byte_offset: u32, decl: *const squid.FnDecl) Span {
    if (findDeepestExpr(module, search, byte_offset)) |expr| {
        switch (expr.*) {
            .call => |node| {
                if (std.mem.eql(u8, node.callee.name, decl.name) and contains(node.callee.span, byte_offset)) {
                    return node.callee.span;
                }
            },
            else => {},
        }
    }
    return decl.name_span;
}

fn readMessage(gpa: Allocator, reader: *Io.Reader) !?[]u8 {
    var content_length: ?usize = null;
    var saw_header = false;
    while (true) {
        const raw_line = reader.takeDelimiter('\n') catch |err| switch (err) {
            else => return err,
        } orelse return if (saw_header) error.InvalidFraming else null;
        saw_header = true;
        const line = if (raw_line.len > 0 and raw_line[raw_line.len - 1] == '\r')
            raw_line[0 .. raw_line.len - 1]
        else
            raw_line;
        if (line.len == 0) break;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidFraming;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "Content-Length")) {
            content_length = std.fmt.parseInt(usize, value, 10) catch return error.InvalidFraming;
        }
    }

    const len = content_length orelse return error.InvalidFraming;
    const body = try gpa.alloc(u8, len);
    errdefer gpa.free(body);
    reader.readSliceAll(body) catch |err| switch (err) {
        error.EndOfStream => return error.EndOfStream,
        else => return err,
    };
    return body;
}

fn parseRequest(value: JsonValue) !Request {
    const obj = switch (value) {
        .object => |object| object,
        else => return error.InvalidRequest,
    };
    const jsonrpc = switch (obj.get("jsonrpc") orelse return error.InvalidRequest) {
        .string => |s| s,
        else => return error.InvalidRequest,
    };
    if (!std.mem.eql(u8, jsonrpc, "2.0")) return error.InvalidRequest;
    const method = switch (obj.get("method") orelse return error.InvalidRequest) {
        .string => |s| s,
        else => return error.InvalidRequest,
    };
    return .{
        .id = extractIdLenient(value),
        .method = method,
        .params = obj.get("params"),
    };
}

fn extractIdLenient(value: JsonValue) RequestId {
    const obj = switch (value) {
        .object => |object| object,
        else => return .null,
    };
    const id_value = obj.get("id") orelse return .none;
    return switch (id_value) {
        .null => .null,
        .string => |s| .{ .string = s },
        .integer => |i| .{ .integer = i },
        .float => |f| .{ .float = f },
        .number_string => |s| .{ .number_string = s },
        else => .null,
    };
}

const TextDocumentPosition = struct {
    uri: []const u8,
    position: Position,
};

const TextDocumentOnly = struct {
    uri: []const u8,
};

fn parseTextDocumentPosition(params: JsonValue) !TextDocumentPosition {
    const td = objectField(params, "textDocument") orelse return error.InvalidParams;
    const pos = objectField(params, "position") orelse return error.InvalidParams;
    return .{
        .uri = stringField(td, "uri") orelse return error.InvalidParams,
        .position = .{
            .line = u32Field(pos, "line") orelse return error.InvalidParams,
            .character = u32Field(pos, "character") orelse return error.InvalidParams,
        },
    };
}

fn parseTextDocumentOnly(params: JsonValue) !TextDocumentOnly {
    const td = objectField(params, "textDocument") orelse return error.InvalidParams;
    return .{ .uri = stringField(td, "uri") orelse return error.InvalidParams };
}

fn objectField(value: JsonValue, name: []const u8) ?JsonValue {
    return switch (value) {
        .object => |obj| obj.get(name),
        else => null,
    };
}

fn arrayField(value: JsonValue, name: []const u8) ?std.json.Array {
    const field = objectField(value, name) orelse return null;
    return switch (field) {
        .array => |array| array,
        else => null,
    };
}

fn stringField(value: JsonValue, name: []const u8) ?[]const u8 {
    const field = objectField(value, name) orelse return null;
    return switch (field) {
        .string => |s| s,
        else => null,
    };
}

fn optionalI64Field(value: JsonValue, name: []const u8) ?i64 {
    const field = objectField(value, name) orelse return null;
    return jsonI64(field);
}

fn u32Field(value: JsonValue, name: []const u8) ?u32 {
    const field = objectField(value, name) orelse return null;
    const i = jsonI64(field) orelse return null;
    if (i < 0 or i > std.math.maxInt(u32)) return null;
    return @intCast(i);
}

fn jsonI64(value: JsonValue) ?i64 {
    return switch (value) {
        .integer => |i| i,
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

fn fileUriPath(uri: []const u8) ?[]const u8 {
    const prefix = "file://";
    if (!std.mem.startsWith(u8, uri, prefix)) return null;
    var path = uri[prefix.len..];
    if (std.mem.startsWith(u8, path, "localhost/")) path = path["localhost".len..];
    return path;
}

fn canonicalPath(arena: Allocator, path: []const u8) ![]const u8 {
    return std.fs.path.resolve(arena, &.{path});
}

fn graphHasFrontendErrors(graph: *const squid.GraphParseResult) bool {
    if (graph.import_errors.len != 0) return true;
    for (graph.files) |file| {
        if (file.lex_result.errors.len != 0) return true;
        if (file.parse_result) |parse_result| {
            if (parse_result.errors.len != 0) return true;
        }
    }
    return false;
}

fn importErrorSpan(err: squid.ImportError) squid.FileSpan {
    return switch (err) {
        .not_found => |x| x.import_span,
        .circular => |x| x.import_span,
        .path_escapes_root => |x| x.import_span,
        .unused_import => |x| x.import_span,
    };
}

fn annotateDiagnosticPrimaryFile(diag: *diagnostics.StructuredDiagnostic, file_id: squid.FileId) void {
    if (file_id == 0) return;
    if (diag.primary) |primary| {
        diag.primary = .{ .span = primary.span, .file = file_id };
    }
}

const LspSourceContext = struct {
    uris: []const []const u8,
    sources: []const []const u8,
    line_starts: []const LineStarts,
};

fn writeLspDiagnostic(
    w: *Io.Writer,
    uri: []const u8,
    source: []const u8,
    line_starts: LineStarts,
    diag: diagnostics.StructuredDiagnostic,
    first: *bool,
) !void {
    if (first.*) {
        first.* = false;
    } else {
        try w.writeByte(',');
    }

    try w.writeAll("{\"range\":");
    const primary = if (diag.primary) |span| span.span else Span{ .start = 0, .end = 0 };
    try writeRange(w, source, line_starts, primary);
    try w.writeAll(",\"severity\":");
    try w.print("{d}", .{lspSeverity(diag.severity)});
    try w.writeAll(",\"code\":");
    try writeJsonString(w, diag.code);
    try w.writeAll(",\"source\":\"squidc\",\"message\":");
    try writeJsonString(w, diag.message);
    if (diag.secondary.len != 0) {
        try w.writeAll(",\"relatedInformation\":[");
        for (diag.secondary, 0..) |secondary, i| {
            if (i != 0) try w.writeByte(',');
            try w.writeAll("{\"location\":{\"uri\":");
            try writeJsonString(w, uri);
            try w.writeAll(",\"range\":");
            try writeRange(w, source, line_starts, secondary.span.span);
            try w.writeAll("},\"message\":");
            try writeJsonString(w, secondary.message);
            try w.writeByte('}');
        }
        try w.writeByte(']');
    }
    try w.writeByte('}');
}

fn writeLspDiagnosticGraph(
    w: *Io.Writer,
    sources: LspSourceContext,
    diag: diagnostics.StructuredDiagnostic,
    first: *bool,
) !void {
    if (first.*) {
        first.* = false;
    } else {
        try w.writeByte(',');
    }

    const primary_file = if (diag.primary) |primary| primary.file else 0;
    const primary_index: usize = if (primary_file < sources.sources.len) primary_file else 0;
    const primary_span = if (diag.primary) |primary| primary.span else Span{ .start = 0, .end = 0 };

    try w.writeAll("{\"range\":");
    try writeRange(w, sources.sources[primary_index], sources.line_starts[primary_index], primary_span);
    try w.writeAll(",\"severity\":");
    try w.print("{d}", .{lspSeverity(diag.severity)});
    try w.writeAll(",\"code\":");
    try writeJsonString(w, diag.code);
    try w.writeAll(",\"source\":\"squidc\",\"message\":");
    try writeJsonString(w, diag.message);
    if (diag.secondary.len != 0) {
        try w.writeAll(",\"relatedInformation\":[");
        for (diag.secondary, 0..) |secondary, i| {
            if (i != 0) try w.writeByte(',');
            const secondary_file = secondary.span.file;
            const secondary_index: usize = if (secondary_file < sources.sources.len) secondary_file else 0;
            try w.writeAll("{\"location\":{\"uri\":");
            try writeJsonString(w, sources.uris[secondary_index]);
            try w.writeAll(",\"range\":");
            try writeRange(w, sources.sources[secondary_index], sources.line_starts[secondary_index], secondary.span.span);
            try w.writeAll("},\"message\":");
            try writeJsonString(w, secondary.message);
            try w.writeByte('}');
        }
        try w.writeByte(']');
    }
    try w.writeByte('}');
}

fn lspSeverity(severity: diagnostics.Severity) u8 {
    return switch (severity) {
        .error_ => 1,
        .warning => 2,
        .info => 3,
        .hint => 4,
    };
}

fn writeRange(w: *Io.Writer, source: []const u8, line_starts: LineStarts, span: Span) !void {
    const start = source_map.byteToPosition(line_starts, source, span.start, .utf16);
    const end = source_map.byteToPosition(line_starts, source, span.end, .utf16);
    try w.writeAll("{\"start\":");
    try writePosition(w, start);
    try w.writeAll(",\"end\":");
    try writePosition(w, end);
    try w.writeByte('}');
}

fn writePosition(w: *Io.Writer, pos: Position) !void {
    try w.print("{{\"line\":{d},\"character\":{d}}}", .{ pos.line, pos.character });
}

fn writeResponsePrefix(w: *Io.Writer, id: RequestId) !void {
    try w.writeAll("{\"jsonrpc\":\"2.0\",\"id\":");
    try writeRequestId(w, id);
    try w.writeByte(',');
}

fn writeRequestId(w: *Io.Writer, id: RequestId) !void {
    switch (id) {
        .none, .null => try w.writeAll("null"),
        .string => |s| try writeJsonString(w, s),
        .integer => |i| try w.print("{d}", .{i}),
        .float => |f| try w.print("{d}", .{f}),
        .number_string => |s| try w.writeAll(s),
    }
}

fn writeJsonString(w: *Io.Writer, slice: []const u8) !void {
    try w.writeByte('"');
    try writeJsonStringContent(w, slice);
    try w.writeByte('"');
}

fn writeJsonStringContent(w: *Io.Writer, slice: []const u8) !void {
    var i: usize = 0;
    while (i < slice.len) {
        const b = slice[i];
        switch (b) {
            '"' => {
                try w.writeAll("\\\"");
                i += 1;
            },
            '\\' => {
                try w.writeAll("\\\\");
                i += 1;
            },
            '\n' => {
                try w.writeAll("\\n");
                i += 1;
            },
            '\r' => {
                try w.writeAll("\\r");
                i += 1;
            },
            '\t' => {
                try w.writeAll("\\t");
                i += 1;
            },
            0...0x08, 0x0b...0x0c, 0x0e...0x1f => {
                try w.print("\\u00{X:0>2}", .{b});
                i += 1;
            },
            0x20...0x21, 0x23...0x5b, 0x5d...0x7f => {
                try w.writeByte(b);
                i += 1;
            },
            else => {
                const len = utf8SequenceLen(slice[i..]) orelse {
                    try w.print("\\u00{X:0>2}", .{b});
                    i += 1;
                    continue;
                };
                try w.writeAll(slice[i .. i + len]);
                i += len;
            },
        }
    }
}

fn utf8SequenceLen(slice: []const u8) ?usize {
    if (slice.len == 0) return null;
    const b0 = slice[0];
    if (b0 < 0x80) return 1;
    if (b0 >= 0xc2 and b0 <= 0xdf) {
        if (slice.len < 2) return null;
        if (!isUtf8Cont(slice[1])) return null;
        return 2;
    }
    if (b0 >= 0xe0 and b0 <= 0xef) {
        if (slice.len < 3) return null;
        const b1 = slice[1];
        const b2 = slice[2];
        if (!isUtf8Cont(b1) or !isUtf8Cont(b2)) return null;
        if (b0 == 0xe0 and b1 < 0xa0) return null;
        if (b0 == 0xed and b1 > 0x9f) return null;
        return 3;
    }
    if (b0 >= 0xf0 and b0 <= 0xf4) {
        if (slice.len < 4) return null;
        const b1 = slice[1];
        const b2 = slice[2];
        const b3 = slice[3];
        if (!isUtf8Cont(b1) or !isUtf8Cont(b2) or !isUtf8Cont(b3)) return null;
        if (b0 == 0xf0 and b1 < 0x90) return null;
        if (b0 == 0xf4 and b1 > 0x8f) return null;
        return 4;
    }
    return null;
}

fn isUtf8Cont(b: u8) bool {
    return b >= 0x80 and b <= 0xbf;
}

fn typeString(arena: Allocator, module: *const squid.Module, ty: *const squid.Type) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    try squid.formatType(ty, module, &out.writer);
    return out.toOwnedSlice();
}

fn fnSignature(arena: Allocator, decl: *const squid.FnDecl) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    try out.writer.writeAll("fn ");
    try out.writer.writeAll(decl.name);
    if (decl.type_params.len != 0) {
        try out.writer.writeByte('<');
        for (decl.type_params, 0..) |param, i| {
            if (i != 0) try out.writer.writeAll(", ");
            try out.writer.writeAll(param.name);
        }
        try out.writer.writeByte('>');
    }
    try out.writer.writeByte('(');
    for (decl.params, 0..) |param, i| {
        if (i != 0) try out.writer.writeAll(", ");
        try out.writer.writeAll(param.name);
        try out.writer.writeAll(": ");
        try writeTypeExprText(&out.writer, param.type_ann);
    }
    try out.writer.writeByte(')');
    for (decl.effects) |effect| {
        try out.writer.writeAll(" !");
        try out.writer.writeAll(effect.name);
    }
    try out.writer.writeAll(" -> ");
    try writeTypeExprText(&out.writer, decl.return_type);
    for (decl.contracts) |contract| {
        try out.writer.writeByte('\n');
        try out.writer.writeAll("    ");
        try out.writer.writeAll(contractKindText(contract.kind));
        try out.writer.writeByte(' ');
        try writeExprText(&out.writer, contract.expr);
    }
    return out.toOwnedSlice();
}

fn externSignature(arena: Allocator, decl: *const squid.ExternFnDecl) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    try out.writer.writeAll("extern fn ");
    try out.writer.writeAll(decl.name);
    try out.writer.writeByte('(');
    for (decl.params, 0..) |param, i| {
        if (i != 0) try out.writer.writeAll(", ");
        try out.writer.writeAll(param.name);
        try out.writer.writeAll(": ");
        try writeTypeExprText(&out.writer, param.type_ann);
    }
    try out.writer.writeAll(") -> ");
    try writeTypeExprText(&out.writer, decl.return_type);
    for (decl.effects) |effect| {
        try out.writer.writeAll(" !");
        try out.writer.writeAll(effect.name);
    }
    try out.writer.writeAll(" from \"");
    try out.writer.writeAll(decl.library);
    try out.writer.writeByte('"');
    return out.toOwnedSlice();
}

fn fnSignatureInstantiated(
    arena: Allocator,
    module: *const squid.Module,
    decl: *const squid.FnDecl,
    type_args: []const *const squid.Type,
) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    try out.writer.writeAll("fn ");
    try out.writer.writeAll(decl.name);
    try out.writer.writeByte('(');
    for (decl.params, 0..) |param, i| {
        if (i != 0) try out.writer.writeAll(", ");
        try out.writer.writeAll(param.name);
        try out.writer.writeAll(": ");
        try writeTypeExprSubstituted(&out.writer, module, decl, type_args, param.type_ann);
    }
    try out.writer.writeByte(')');
    for (decl.effects) |effect| {
        try out.writer.writeAll(" !");
        try out.writer.writeAll(effect.name);
    }
    try out.writer.writeAll(" -> ");
    try writeTypeExprSubstituted(&out.writer, module, decl, type_args, decl.return_type);
    return out.toOwnedSlice();
}

fn builtinSignatureInstantiated(
    arena: Allocator,
    module: *const squid.Module,
    check_result: *const squid.StaticCheckResult,
    name: []const u8,
    call_expr: *const squid.Expr,
) ![]const u8 {
    const builtin = squid.lookup(name) orelse unreachable;
    const call = call_expr.call;
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    try out.writer.writeAll(name);
    try out.writer.writeAll(": (");
    for (call.args, 0..) |arg, i| {
        if (i != 0) try out.writer.writeAll(", ");
        if (check_result.typeOf(arg)) |ty| {
            try squid.formatType(ty, module, &out.writer);
        } else {
            try out.writer.writeAll("<unknown>");
        }
    }
    try out.writer.writeAll(") -> ");
    if (check_result.typeOf(call_expr)) |ty| {
        try squid.formatType(ty, module, &out.writer);
    } else {
        try out.writer.writeAll("<unknown>");
    }
    var effects = builtin.effects.iterator();
    while (effects.next()) |effect| {
        try out.writer.writeAll(" !");
        try out.writer.writeAll(@tagName(effect));
    }
    return out.toOwnedSlice();
}

fn writeTypeExprSubstituted(
    w: *Io.Writer,
    module: *const squid.Module,
    decl: *const squid.FnDecl,
    type_args: []const *const squid.Type,
    ty: squid.TypeExpr,
) !void {
    switch (ty) {
        .ident => |ident_ty| {
            if (ident_ty.args.len == 0) {
                for (decl.type_params, 0..) |param, i| {
                    if (std.mem.eql(u8, param.name, ident_ty.name)) {
                        try squid.formatType(type_args[i], module, w);
                        return;
                    }
                }
            }

            try w.writeAll(ident_ty.name);
            if (ident_ty.args.len != 0) {
                try w.writeByte('(');
                for (ident_ty.args, 0..) |arg, i| {
                    if (i != 0) try w.writeAll(", ");
                    try writeTypeExprSubstituted(w, module, decl, type_args, arg);
                }
                try w.writeByte(')');
            }
        },
        .fn_ => |fn_ty| {
            try w.writeAll("fn(");
            for (fn_ty.params, 0..) |param, i| {
                if (i != 0) try w.writeAll(", ");
                try writeTypeExprSubstituted(w, module, decl, type_args, param);
            }
            try w.writeAll(") -> ");
            try writeTypeExprSubstituted(w, module, decl, type_args, fn_ty.return_type.*);
            for (fn_ty.effects) |effect| try w.print(" !{s}", .{effect.name});
        },
    }
}

fn enumHeader(arena: Allocator, decl: *const squid.EnumDecl) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    try out.writer.writeAll(decl.name);
    if (decl.type_params.len != 0) {
        try out.writer.writeByte('(');
        for (decl.type_params, 0..) |param, i| {
            if (i != 0) try out.writer.writeAll(", ");
            try out.writer.writeAll(param.name);
        }
        try out.writer.writeByte(')');
    }
    return out.toOwnedSlice();
}

fn variantSignature(arena: Allocator, decl: *const squid.EnumDecl, variant_index: u32) ![]const u8 {
    const variant = decl.variants[variant_index];
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    try out.writer.writeAll(decl.name);
    try out.writer.writeByte('.');
    try out.writer.writeAll(variant.name);
    try out.writer.writeByte('(');
    for (variant.payload_types, 0..) |ty, i| {
        if (i != 0) try out.writer.writeAll(", ");
        try writeTypeExprText(&out.writer, ty);
    }
    try out.writer.writeAll(") -> ");
    try out.writer.writeAll(decl.name);
    if (decl.type_params.len != 0) {
        try out.writer.writeByte('(');
        for (decl.type_params, 0..) |param, i| {
            if (i != 0) try out.writer.writeAll(", ");
            try out.writer.writeAll(param.name);
        }
        try out.writer.writeByte(')');
    }
    return out.toOwnedSlice();
}

fn writeTypeExprText(w: *Io.Writer, ty: squid.TypeExpr) !void {
    switch (ty) {
        .ident => |ident_ty| {
            try w.writeAll(ident_ty.name);
            if (ident_ty.args.len != 0) {
                try w.writeByte('(');
                for (ident_ty.args, 0..) |arg, i| {
                    if (i != 0) try w.writeAll(", ");
                    try writeTypeExprText(w, arg);
                }
                try w.writeByte(')');
            }
        },
        .fn_ => |fn_ty| {
            try w.writeAll("fn(");
            for (fn_ty.params, 0..) |param, i| {
                if (i != 0) try w.writeAll(", ");
                try writeTypeExprText(w, param);
            }
            try w.writeAll(") -> ");
            try writeTypeExprText(w, fn_ty.return_type.*);
            for (fn_ty.effects) |effect| try w.print(" !{s}", .{effect.name});
        },
    }
}

fn writeExprText(w: *Io.Writer, expr: *const squid.Expr) anyerror!void {
    try writeExprTextPrec(w, expr, 0);
}

fn writeExprTextPrec(w: *Io.Writer, expr: *const squid.Expr, parent_prec: u8) anyerror!void {
    const prec = exprPrecedence(expr);
    const wrapped = prec < parent_prec;
    if (wrapped) try w.writeByte('(');
    switch (expr.*) {
        .int_lit => |node| {
            try w.print("{d}", .{node.value});
            if (node.is_unsigned) try w.writeByte('u');
        },
        .float_lit => |node| try w.print("{d}", .{node.value}),
        .bool_lit => |node| try w.writeAll(if (node.value) "true" else "false"),
        .str_lit => |node| try writeStringLiteral(w, node.value),
        .ident => |node| try w.writeAll(node.name),
        .result_ref => try w.writeAll("result"),
        .lambda => |node| {
            try w.writeByte('|');
            for (node.params, 0..) |param, i| {
                if (i != 0) try w.writeAll(", ");
                try w.print("{s}: ", .{param.name});
                try writeTypeExprText(w, param.type_ann);
            }
            try w.writeAll("| ");
            switch (node.body) {
                .expr => |body| try writeExprText(w, body),
                .block => try w.writeAll("{ ... }"),
            }
        },
        .binary => |node| {
            try writeExprTextPrec(w, node.lhs, prec);
            try w.writeByte(' ');
            try w.writeAll(binaryOpText(node.op));
            try w.writeByte(' ');
            try writeExprTextPrec(w, node.rhs, prec + 1);
        },
        .unary => |node| {
            try w.writeAll(unaryOpText(node.op));
            try writeExprTextPrec(w, node.operand, prec);
        },
        .call => |node| {
            try w.writeAll(node.callee.name);
            try w.writeByte('(');
            for (node.args, 0..) |arg, i| {
                if (i != 0) try w.writeAll(", ");
                try writeExprText(w, arg);
            }
            try w.writeByte(')');
        },
        .qualified_call => |node| {
            try w.print("{s}::{s}(", .{ node.trait_name.name, node.method_name.name });
            for (node.args, 0..) |arg, i| {
                if (i != 0) try w.writeAll(", ");
                try writeExprText(w, arg);
            }
            try w.writeByte(')');
        },
        .variant_ctor => |node| {
            try w.writeAll(node.enum_name);
            try w.writeByte('.');
            try w.writeAll(node.variant_name);
            if (node.args.len != 0) {
                try w.writeByte('(');
                for (node.args, 0..) |arg, i| {
                    if (i != 0) try w.writeAll(", ");
                    try writeExprText(w, arg);
                }
                try w.writeByte(')');
            }
        },
        .match_ => |node| {
            try w.writeAll("match ");
            try writeExprText(w, node.scrutinee);
            try w.writeAll(" { ... }");
        },
    }
    if (wrapped) try w.writeByte(')');
}

fn exprPrecedence(expr: *const squid.Expr) u8 {
    return switch (expr.*) {
        .binary => |node| switch (node.op) {
            .eq, .neq, .lt, .lte, .gt, .gte => 1,
            .bit_or_ => 2,
            .bit_xor_ => 3,
            .bit_and_ => 4,
            .shl_, .shr_, .lshr_ => 5,
            .add, .sub => 6,
            .mul_, .div_, .rem_ => 7,
        },
        .unary => 8,
        else => 9,
    };
}

fn writeStringLiteral(w: *Io.Writer, value: []const u8) !void {
    try w.writeByte('"');
    for (value) |byte| {
        switch (byte) {
            '\n' => try w.writeAll("\\n"),
            '\t' => try w.writeAll("\\t"),
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            else => try w.writeByte(byte),
        }
    }
    try w.writeByte('"');
}

fn findFnDecl(module: *const squid.Module, search: HoverSearch, name: []const u8) ?*const squid.FnDecl {
    for (module.decls, 0..) |*decl, decl_index| {
        if (!declVisibleFromSearch(module, search, decl_index)) continue;
        switch (decl.*) {
            .fn_ => |*fn_decl| if (std.mem.eql(u8, fn_decl.name, name)) return fn_decl,
            .extern_fn, .enum_, .trait_, .impl, .import => {},
        }
    }
    return null;
}

fn findExternFnDecl(module: *const squid.Module, search: HoverSearch, name: []const u8) ?*const squid.ExternFnDecl {
    for (module.decls, 0..) |*decl, decl_index| {
        if (!declVisibleFromSearch(module, search, decl_index)) continue;
        switch (decl.*) {
            .extern_fn => |*extern_decl| if (std.mem.eql(u8, extern_decl.name, name)) return extern_decl,
            .fn_, .enum_, .trait_, .impl, .import => {},
        }
    }
    return null;
}

fn findEnumDecl(module: *const squid.Module, search: HoverSearch, name: []const u8) ?*const squid.EnumDecl {
    for (module.decls, 0..) |*decl, decl_index| {
        if (!declVisibleFromSearch(module, search, decl_index)) continue;
        switch (decl.*) {
            .fn_, .extern_fn, .trait_, .impl, .import => {},
            .enum_ => |*enum_decl| if (std.mem.eql(u8, enum_decl.name, name)) return enum_decl,
        }
    }
    return null;
}

fn declInSearchFile(module: *const squid.Module, search: HoverSearch, decl_index: usize) bool {
    const graph = search.graph orelse return true;
    if (decl_index >= graph.decl_files.len) return false;
    if (squid.isSyntheticDecl(module.decls[decl_index])) return true;
    return graph.decl_files[decl_index] == search.file_id;
}

fn declVisibleFromSearch(module: *const squid.Module, search: HoverSearch, decl_index: usize) bool {
    const graph = search.graph orelse return true;
    if (decl_index >= graph.decl_files.len) return false;
    if (squid.isSyntheticDecl(module.decls[decl_index])) return true;
    const decl_file = graph.decl_files[decl_index];
    if (decl_file == search.file_id) return true;
    if (search.file_id >= graph.file_imports.len) return false;
    for (graph.file_imports[search.file_id]) |imported_file| {
        if (decl_file == imported_file) return true;
    }
    return false;
}

fn variantIndex(decl: *const squid.EnumDecl, name: []const u8) ?usize {
    for (decl.variants, 0..) |variant, i| {
        if (std.mem.eql(u8, variant.name, name)) return i;
    }
    return null;
}

fn contractKindText(kind: squid.ContractKind) []const u8 {
    return switch (kind) {
        .requires_ => "requires",
        .ensures_ => "ensures",
    };
}

fn binaryOpText(op: squid.BinaryOp) []const u8 {
    return switch (op) {
        .add => "+",
        .sub => "-",
        .mul_ => "*",
        .div_ => "/",
        .rem_ => "%",
        .bit_and_ => "&",
        .bit_or_ => "|",
        .bit_xor_ => "^",
        .shl_ => "<<",
        .shr_ => ">>",
        .lshr_ => ">>>",
        .eq => "==",
        .neq => "!=",
        .lt => "<",
        .lte => "<=",
        .gt => ">",
        .gte => ">=",
    };
}

fn unaryOpText(op: squid.UnaryOp) []const u8 {
    return switch (op) {
        .neg => "-",
        .bitnot => "~",
    };
}

fn contains(span: Span, byte_offset: u32) bool {
    return byte_offset >= span.start and byte_offset < span.end;
}

fn exprSpan(expr: *const squid.Expr) Span {
    return switch (expr.*) {
        .int_lit => |node| node.span,
        .float_lit => |node| node.span,
        .bool_lit => |node| node.span,
        .str_lit => |node| node.span,
        .ident => |node| node.span,
        .result_ref => |node| node.span,
        .lambda => |node| node.span,
        .binary => |node| node.span,
        .unary => |node| node.span,
        .call => |node| node.span,
        .qualified_call => |node| node.span,
        .variant_ctor => |node| node.span,
        .match_ => |node| node.span,
    };
}

fn typeExprSpan(ty: squid.TypeExpr) Span {
    return switch (ty) {
        .ident => |node| node.span,
        .fn_ => |node| node.span,
    };
}

fn isErrType(ty: *const squid.Type) bool {
    return switch (ty.*) {
        .err_ => true,
        else => false,
    };
}
