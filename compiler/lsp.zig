//! `squidc lsp`: the language server, over standard input and output.
const std = @import("std");

const Io = std.Io;
const A = std.mem.Allocator;
const Str = []const u8;
const J = std.json.Value;
const diag = @import("diag.zig");
const sema = @import("sema.zig");
const lexer = @import("lexer.zig");
const Span = @import("ast.zig").Span;
const project = @import("project.zig");
const Project = project.Project;
const List = std.ArrayList;
const fmt = std.fmt.allocPrint;
const max_text = 16 << 20;

fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}
fn get(v: J, k: Str) J {
    return if (v == .object) v.object.get(k) orelse .null else .null;
}
fn str(v: J, k: Str) !Str {
    const x = get(v, k);
    return if (x == .string) x.string else error.Invalid;
}
fn number(v: J, k: Str) !usize {
    const x = get(v, k);
    return if (x == .integer and x.integer >= 0) @intCast(x.integer) else error.Invalid;
}

const Pos = struct { line: usize = 0, character: usize = 0 };
const Range = struct { start: Pos, end: Pos };
const Location = struct { uri: Str, range: Range };
const Edit = struct { range: Range, newText: Str };

fn pos(src: Str, at: usize) Pos {
    var p: Pos = .{};
    for (src[0..@min(src.len, at)]) |c| {
        if (c == '\n') {
            p.line += 1;
            p.character = 0;
        } else if (c & 0xc0 != 0x80 and c != '\r') p.character += if (c >= 0xf0) @as(usize, 2) else 1;
    }
    return p;
}
fn offset(src: Str, v: J) !usize {
    var lines = try number(v, "line");
    var units = try number(v, "character");
    var i: usize = 0;
    while (lines > 0) : (lines -= 1) i = (std.mem.indexOfScalarPos(u8, src, i, '\n') orelse return error.Invalid) + 1;
    while (units > 0 and i < src.len and src[i] != '\n' and src[i] != '\r') {
        const width: usize = if (src[i] >= 0xf0) 2 else 1;
        if (units < width) return error.Invalid;
        units -= width;
        i += try std.unicode.utf8ByteSequenceLength(src[i]);
    }
    return i;
}
fn pathOf(a: A, uri: Str) !Str {
    if (!std.mem.startsWith(u8, uri, "file:///")) return error.Invalid;
    const path = std.Uri.percentDecodeInPlace(try a.dupe(u8, uri[7..]));
    if (std.mem.indexOfScalar(u8, path, 0) != null or !std.unicode.utf8ValidateSlice(path)) return error.Invalid;
    const resolved = try std.fs.path.resolve(a, &.{path});
    if (std.fs.path.dirname(resolved) == null) return error.Invalid;
    return resolved;
}
fn uriOf(a: A, path: Str) !Str {
    var out: List(u8) = .empty;
    try out.appendSlice(a, "file://");
    for (path) |c| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '/', '-', '_', '.', '~' => try out.append(a, c),
        else => try out.print(a, "%{X:0>2}", .{c}),
    };
    return out.items;
}

fn cachedSource(path: Str, src: Str) bool {
    const name = std.fs.path.stem(std.fs.path.basename(path));
    for ([_]project.Lib{project.core} ++ project.libs) |lib| {
        if (eq(lib.name, name)) return eq(src, lib.source);
    }
    return false;
}

// Each snapshot owns its source buffers. A parse failure keeps just the
// preceding parseable snapshot for read-only queries.
const Doc = struct {
    text: Str,
    current: ?*Analysis = null,
    good: ?*Analysis = null,
    fn clear(d: *Doc) void {
        if (d.current) |x| if (x != d.good) x.destroy();
        if (d.good) |x| x.destroy();
    }
};
const Analysis = struct {
    arena: std.heap.ArenaAllocator,
    p: Project,
    s: sema.Sema,
    d: diag.Diags,
    module: u32,
    parsed: bool,
    uris: []Str,

    fn destroy(x: *Analysis) void {
        const g = x.arena.child_allocator;
        x.arena.deinit();
        g.destroy(x);
    }
    fn create(server: *Server, path: Str, patch: ?Str) !*Analysis {
        const g = server.g;
        const x = try g.create(Analysis);
        x.arena = .init(g);
        errdefer x.destroy();
        const a = x.arena.allocator();
        x.d = .{ .arena = a };
        x.p = try .init(a, server.io, &x.d, server.cache);
        const p = &x.p;
        var it = server.docs.iterator();
        while (it.next()) |item| {
            const key = try a.dupe(u8, item.key_ptr.*);
            const src = if (eq(key, path)) patch orelse item.value_ptr.text else item.value_ptr.text;
            const copy = try a.dupe(u8, src);
            // The parser strips both quotes from import, test and extern strings.
            if (std.mem.endsWith(u8, copy, "\"") or std.mem.indexOf(u8, copy, "\"\n") != null) {
                for (try lex(a, copy)) |t| if (t.tag == .string and t.end == t.start + 1) {
                    copy[t.start] = ' ';
                };
            }
            try p.overlay.put(a, key, copy);
        }
        const own = try a.dupe(u8, path);
        const dir = std.fs.path.dirname(own) orelse return error.Invalid;
        // Following a definition into the cache should reopen the embedded module.
        if (eq(std.fs.path.dirname(dir) orelse "", p.join(&.{ p.cwd, p.cache, "sources" })) and patch == null and cachedSource(own, p.overlay.get(own).?)) {
            const name = std.fs.path.stem(std.fs.path.basename(own));
            x.module = if (eq(name, "core")) 0 else (try p.standard(name)) orelse return error.Invalid;
            p.root = x.module;
        } else {
            const root = p.findRoot(dir);
            const pkg = try p.openPackage(root orelse dir, null);
            if (root) |r| {
                const m = p.manifests.items[pkg];
                for ([_]Str{ m.entry, m.lib }) |e| if (try p.load(p.join(&.{ r, e }), pkg)) |id| {
                    p.root = id;
                    break;
                };
            }
            x.module = p.by_path.get(own) orelse (try p.load(own, pkg)) orelse return error.Invalid;
            if (p.root == 0) p.root = x.module;
        }
        x.s = try .init(a, &x.d, p.packages.items, p.modules.items, p.root);
        x.s.uses = .empty;
        x.parsed = x.d.errors == 0;
        if (x.parsed) try x.s.run();
        x.uris = try a.alloc(Str, x.d.files.items.len);
        for (x.d.files.items, 0..) |f, i| {
            var abs = p.join(&.{ p.cwd, f.path });
            if (x.standard(@intCast(i))) {
                const folder = p.join(&.{ p.cwd, p.cache, try fmt(a, "sources/{x:0>16}", .{std.hash.Wyhash.hash(0, f.source)}) });
                abs = p.join(&.{ folder, std.fs.path.basename(f.path) });
            } else if (p.overlay.get(abs)) |copy| {
                const original = if (eq(abs, path)) patch orelse server.docs.get(abs).?.text else server.docs.get(abs).?.text;
                for (copy, original, 0..) |c, b, j| if (c != b) {
                    x.parsed = false;
                    x.d.err("LEX_UNCLOSED_STRING", .{ .file = @intCast(i), .start = @intCast(j), .end = @intCast(j + 1) }, "this string is never closed", .{});
                };
            }
            x.uris[i] = try uriOf(a, abs);
        }
        return x;
    }
    fn standard(x: *Analysis, file: u32) bool {
        for (x.s.modules) |m| if (m.file == file) return m.package == 0;
        return false;
    }
    fn materialize(x: *Analysis, a: A, file: u32) !void {
        if (!x.standard(file)) return;
        const path = try pathOf(a, x.uris[file]);
        const io = x.p.io;
        const dir = Io.Dir.cwd();
        try dir.createDirPath(io, std.fs.path.dirname(path).?);
        const f = dir.createFile(io, path, .{ .exclusive = true, .permissions = .fromMode(0o444) }) catch |e| switch (e) {
            error.PathAlreadyExists => return,
            else => return e,
        };
        defer f.close(io);
        try f.writeStreamingAll(io, x.source(file));
    }
    fn source(x: *Analysis, file: u32) Str {
        return x.d.files.items[file].source;
    }
    fn fileId(x: *Analysis) u32 {
        return x.s.modules[x.module].file;
    }
    fn position(x: *Analysis, file: u32, at: u32) Pos {
        const line = x.d.pos(file, at).line - 1;
        const start = x.d.files.items[file].line_starts[line];
        return .{ .line = line, .character = pos(x.source(file)[start..], at - start).character };
    }
    fn location(x: *Analysis, sp: Span) Location {
        return .{ .uri = x.uris[sp.file], .range = .{ .start = x.position(sp.file, sp.start), .end = x.position(sp.file, sp.end) } };
    }
    fn uses(x: *Analysis) []const sema.Use {
        return x.s.uses.?.items;
    }
    fn lookup(x: *Analysis, at: usize) ?sema.Use {
        const file = x.fileId();
        var found: ?sema.Use = null;
        for (x.uses()) |u| if (u.span.file == file and u.span.start <= at and at <= u.span.end) {
            if (found == null or found.?.def == null or u.span.start >= found.?.span.start) found = u;
        };
        if (found != null) return found;
        const m = x.s.modules[x.module];
        for (m.names.values()) |sym| {
            const sp = x.s.symSpan(sym);
            if (sp.start <= at and at <= sp.end) return .{ .span = sp, .def = sp, .what = sema.Sema.asUse(sym) };
        }
        for (x.s.fns.items, 0..) |f, i| {
            const sp = f.decl.name.span;
            if (sp.file == file and sp.start <= at and at <= sp.end) return .{ .span = sp, .def = sp, .what = .{ .fn_ = @intCast(i) } };
        }
        return null;
    }
};

const Related = struct { location: Location, message: Str };
const Diagnostic = struct { range: Range, code: Str, message: Str, severity: u8, source: Str = "squid", relatedInformation: []const Related };
const Changes = struct {
    map: std.StringArrayHashMapUnmanaged(List(Edit)) = .empty,
    fn add(c: *Changes, a: A, loc: Location, text: Str) !void {
        const e = try c.map.getOrPut(a, loc.uri);
        if (!e.found_existing) e.value_ptr.* = .empty;
        for (e.value_ptr.items) |old| if (std.meta.eql(old.range, loc.range) and eq(old.newText, text)) return;
        try e.value_ptr.append(a, .{ .range = loc.range, .newText = text });
    }
    pub fn jsonStringify(c: Changes, w: *std.json.Stringify) !void {
        try w.beginObject();
        for (c.map.keys(), c.map.values()) |uri, edits| {
            try w.objectField(uri);
            try w.write(edits.items);
        }
        try w.endObject();
    }
};
const Action = struct { title: Str, kind: Str, edit: struct { changes: Changes } };
fn actions(a: A, x: *Analysis, params: J) ![]const Action {
    var out: List(Action) = .empty;
    var all: Changes = .{};
    const r = get(params, "range");
    const src = x.source(x.fileId());
    const lo = offset(src, get(r, "start")) catch 0;
    const hi = offset(src, get(r, "end")) catch src.len;
    const only = get(get(params, "context"), "only");
    var quick = only != .array;
    var bulk = quick;
    if (only == .array) for (only.array.items) |k| {
        if (k == .string) {
            quick = quick or eq(k.string, "quickfix");
            bulk = bulk or eq(k.string, "source") or eq(k.string, "source.fixAll") or eq(k.string, "source.fixAll.squid");
        }
    };
    for (x.d.list.items) |d| if (d.fix) |fix| {
        if (fix.span.file != x.fileId()) continue;
        const loc = x.location(fix.span);
        try all.add(a, loc, fix.text);
        if (quick and d.span.start <= hi and d.span.end >= lo) {
            var one: Changes = .{};
            try one.add(a, loc, fix.text);
            try out.append(a, .{ .title = d.message, .kind = "quickfix", .edit = .{ .changes = one } });
        }
    };
    if (bulk and all.map.count() > 0) try out.append(a, .{ .title = "Fix all Squid problems", .kind = "source.fixAll.squid", .edit = .{ .changes = all } });
    return out.items;
}

const Server = struct {
    g: A,
    io: Io,
    cache: Str,
    docs: std.StringArrayHashMapUnmanaged(Doc) = .empty,
    published: std.StringArrayHashMapUnmanaged(void) = .empty,
    dirty: bool = false,
    stopped: bool = false,
    fn deinit(s: *Server) void {
        for (s.docs.keys(), s.docs.values()) |k, *d| {
            d.clear();
            s.g.free(k);
            s.g.free(d.text);
        }
        s.docs.deinit(s.g);
        s.resetPublished();
    }
    fn resetPublished(s: *Server) void {
        for (s.published.keys()) |key| s.g.free(key);
        s.published.deinit(s.g);
        s.published = .empty;
    }
    fn send(s: *Server, a: A, msg: anytype) !void {
        const bytes = try std.json.Stringify.valueAlloc(a, msg, .{});
        const out = Io.File.stdout();
        try out.writeStreamingAll(s.io, try fmt(a, "Content-Length: {d}\r\n\r\n", .{bytes.len}));
        try out.writeStreamingAll(s.io, bytes);
    }
    fn reply(s: *Server, a: A, id: J, result: anytype) !void {
        try s.send(a, .{ .jsonrpc = "2.0", .id = id, .result = result });
    }
    fn fail(s: *Server, a: A, id: J, code: i32, message: Str) !void {
        try s.send(a, .{ .jsonrpc = "2.0", .id = id, .@"error" = .{ .code = code, .message = message } });
    }
    fn update(s: *Server, a: A, path: Str, method: Str, p: J) !void {
        const td = get(p, "textDocument");
        if (eq(method, "didClose")) {
            const e = s.docs.fetchSwapRemove(path) orelse return;
            var d = e.value;
            d.clear();
            s.g.free(e.key);
            s.g.free(d.text);
        } else {
            var src: Str = undefined;
            if (eq(method, "didOpen")) src = try str(td, "text") else {
                src = (s.docs.get(path) orelse return error.Invalid).text;
                if (eq(method, "didSave")) src = str(p, "text") catch src else {
                    const changes = get(p, "contentChanges");
                    if (changes != .array) return error.Invalid;
                    for (changes.array.items) |change| {
                        const r = get(change, "range");
                        const insert = try str(change, "text");
                        if (r == .null) {
                            src = insert;
                            continue;
                        }
                        const start = try offset(src, get(r, "start"));
                        const end = try offset(src, get(r, "end"));
                        if (end < start or src.len - (end - start) + insert.len > max_text) return error.Invalid;
                        src = try std.mem.concat(a, u8, &.{ src[0..start], insert, src[end..] });
                    }
                }
            }
            if (src.len > max_text) return error.Invalid;
            const copy = try s.g.dupe(u8, src);
            if (s.docs.getPtr(path)) |d| {
                s.g.free(d.text);
                d.text = copy;
            } else try s.docs.put(s.g, try s.g.dupe(u8, path), .{ .text = copy });
        }
        s.dirty = true;
    }
    fn analyze(s: *Server) !void {
        if (!s.dirty) return;
        for (s.docs.keys(), s.docs.values()) |path, *d| {
            const x = try Analysis.create(s, path, null);
            if (d.current) |old| if (old != d.good) old.destroy();
            d.current = x;
            if (x.parsed) {
                if (d.good) |old| old.destroy();
                d.good = x;
            }
        }
        s.dirty = false;
    }
    fn publish(s: *Server, a: A) !void {
        var files: std.StringArrayHashMapUnmanaged(List(Diagnostic)) = .empty;
        for (s.docs.values()) |d| {
            const x = d.current orelse continue;
            for (x.uris, 0..) |uri, i| {
                if (x.standard(@intCast(i)) and i != x.fileId()) continue;
                const e = try files.getOrPut(a, uri);
                if (!e.found_existing) e.value_ptr.* = .empty;
                for (x.d.list.items) |item| {
                    if (item.span.file != i) continue;
                    const range = x.location(item.span).range;
                    for (e.value_ptr.items) |old| {
                        if (eq(item.code, old.code) and std.meta.eql(old.range, range)) break;
                    } else {
                        var notes: List(Related) = .empty;
                        for (item.notes) |note| {
                            const sp = note.span orelse item.span;
                            x.materialize(a, sp.file) catch continue;
                            try notes.append(a, .{ .location = x.location(sp), .message = note.text });
                        }
                        try e.value_ptr.append(a, .{ .range = range, .code = item.code, .message = item.message, .severity = if (item.severity == .warning) 2 else 1, .relatedInformation = notes.items });
                    }
                }
            }
        }
        for (s.published.keys()) |uri| if (!files.contains(uri)) try s.diagnostics(a, uri, &.{});
        s.resetPublished();
        for (files.keys(), files.values()) |uri, list| {
            try s.diagnostics(a, uri, list.items);
            if (list.items.len > 0) try s.published.put(s.g, try s.g.dupe(u8, uri), {});
        }
    }
    fn diagnostics(s: *Server, a: A, uri: Str, items: []const Diagnostic) !void {
        try s.send(a, .{ .jsonrpc = "2.0", .method = "textDocument/publishDiagnostics", .params = .{ .uri = uri, .diagnostics = items } });
    }
    fn request(s: *Server, a: A, id: J, method: Str, p: J) !void {
        if (eq(method, "initialize")) return s.reply(a, id, .{ .capabilities = .{
            .textDocumentSync = .{ .openClose = true, .change = 2, .save = true },
            .hoverProvider = true,
            .definitionProvider = true,
            .referencesProvider = true,
            .renameProvider = true,
            .documentSymbolProvider = true,
            .codeActionProvider = .{ .codeActionKinds = &[_]Str{ "quickfix", "source.fixAll.squid" } },
            .completionProvider = .{ .triggerCharacters = &[_]Str{"."} },
            .signatureHelpProvider = .{ .triggerCharacters = &[_]Str{ "(", "," } },
            .documentFormattingProvider = true,
        } });
        if (eq(method, "shutdown")) {
            s.stopped = true;
            return s.reply(a, id, null);
        }
        if (s.stopped) return error.Invalid;
        const prefix = "textDocument/";
        if (!std.mem.startsWith(u8, method, prefix)) {
            if (id != .null) try s.fail(a, id, -32601, "Unknown method");
            return;
        }
        const m = method[prefix.len..];
        const path = try pathOf(a, try str(get(p, "textDocument"), "uri"));
        if (eq(m, "didOpen") or eq(m, "didChange") or eq(m, "didSave") or eq(m, "didClose")) return s.update(a, path, m, p);
        if (id == .null) return;
        try s.analyze();
        const d = s.docs.get(path) orelse return s.reply(a, id, null);
        const cur = d.current orelse return s.reply(a, id, null);
        if (eq(m, "codeAction")) return s.reply(a, id, try actions(a, cur, p));
        if (eq(m, "formatting")) {
            if (!cur.parsed) return s.reply(a, id, null);
            const formatted = (try @import("format.zig").format(a, d.text)) orelse return s.reply(a, id, null);
            return s.reply(a, id, &[_]Edit{.{ .range = .{ .start = .{}, .end = pos(d.text, d.text.len) }, .newText = formatted }});
        }
        if (eq(m, "documentSymbol")) return s.reply(a, id, try symbols(a, cur));
        if (!eq(m, "definition") and !eq(m, "references") and !eq(m, "hover") and !eq(m, "rename") and !eq(m, "completion") and !eq(m, "signatureHelp")) return s.fail(a, id, -32601, "Unknown method");
        const at = try offset(d.text, get(p, "position"));
        if (eq(m, "completion")) return s.complete(a, id, path, d, at);
        if (eq(m, "signatureHelp")) return s.signature(a, id, path, d, at);
        const x = if (cur.parsed) cur else d.good orelse return s.reply(a, id, null);
        const u = x.lookup(at) orelse return s.reply(a, id, null);
        if (x != cur) {
            if (!eq(m, "hover") and !eq(m, "definition")) return s.reply(a, id, null);
            if (!unchanged(x, u.span, d.text)) return s.reply(a, id, null);
        }
        if (eq(m, "hover")) {
            const info = try hover(a, x, u);
            return s.reply(a, id, .{ .contents = .{ .kind = "markdown", .value = info }, .range = x.location(u.span).range });
        }
        const def = u.def orelse return s.reply(a, id, null);
        if (eq(m, "definition")) {
            if (x != cur and !x.standard(def.file)) {
                const target = try pathOf(a, x.uris[def.file]);
                if (s.docs.get(target)) |open| {
                    if (!unchanged(x, def, open.text)) return s.reply(a, id, null);
                } else {
                    const content = Io.Dir.cwd().readFileAlloc(s.io, target, a, .limited(max_text)) catch return s.reply(a, id, null);
                    if (!unchanged(x, def, content)) return s.reply(a, id, null);
                }
            }
            try x.materialize(a, def.file);
            return s.reply(a, id, x.location(def));
        }
        const rename = eq(m, "rename");
        const name = if (rename) try str(p, "newName") else "";
        const type_name = u.what == .adt and std.meta.eql(def, x.s.adts.items[u.what.adt].decl.name.span);
        const synthetic = u.what == .value and !eq(x.source(def.file)[def.start..def.end], u.what.value.name);
        if (rename and (synthetic or !legal(name) or x.standard(def.file) or (type_name and !std.ascii.isUpper(name[0])))) return s.fail(a, id, -32602, "Expected a Squid identifier in an editable file");
        const include = get(get(p, "context"), "includeDeclaration");
        var locations: List(Location) = .empty;
        var edits: Changes = .{};
        var seen: std.AutoArrayHashMapUnmanaged(Span, void) = .empty;
        if (rename or (include == .bool and include.bool)) try seen.put(a, def, {});
        for (x.uses()) |use| if (use.def) |target| {
            if (std.meta.eql(target, def) and !std.meta.eql(use.span, def)) try seen.put(a, use.span, {});
        };
        // A shorthand field is both a field name and a binding or expression.
        var shorthand: std.AutoHashMapUnmanaged(Span, void) = .empty;
        if (rename) for (x.uses()) |other| {
            const target = other.def orelse continue;
            if (seen.contains(other.span) and !std.meta.eql(target, def)) try shorthand.put(a, other.span, {});
        };
        for (seen.keys()) |sp| {
            const loc = x.location(sp);
            if (rename) {
                const old = x.source(sp.file)[sp.start..sp.end];
                const replacement = if (shorthand.contains(sp)) try fmt(a, "{s}: {s}", .{ old, name }) else name;
                try edits.add(a, loc, replacement);
            } else {
                try x.materialize(a, sp.file);
                try locations.append(a, loc);
            }
        }
        if (rename) return s.reply(a, id, .{ .changes = edits });
        return s.reply(a, id, locations.items);
    }

    fn complete(s: *Server, a: A, id: J, path: Str, d: Doc, at: usize) !void {
        const src = d.text;
        var lo = at;
        var hi = at;
        while (lo > 0 and word(src[lo - 1])) lo -= 1;
        while (hi < src.len and word(src[hi])) hi += 1;
        const before = std.mem.trimEnd(u8, src[0..lo], " \t");
        const dot = std.mem.endsWith(u8, before, ".");
        var x = d.current.?;
        var tmp: ?*Analysis = null;
        defer if (tmp) |t| t.destroy();
        if (dot or !x.parsed) {
            const patch = try repair(a, src, lo, hi, "__cursor");
            tmp = try Analysis.create(s, path, patch);
            // An unfinished match arm needs a body as well as a variant.
            if (dot and !tmp.?.parsed and std.mem.indexOf(u8, before, "match") != null) {
                const arm = try repair(a, src, lo, hi, "__cursor => 0");
                const retry = try Analysis.create(s, path, arm);
                tmp.?.destroy();
                tmp = retry;
            }
            if (tmp.?.parsed) x = tmp.? else if (d.good) |good| x = good;
        }
        var items: Items = .{ .a = a };
        const m = x.s.modules[x.module];
        if (dot) {
            const owner = lastWord(before[0 .. before.len - 1]);
            if (x.lookup(lo)) |u| switch (u.what) {
                .value => |v| if (u.def == null) {
                    try items.receiver(x, v.ty);
                },
                .adt => |i| try items.members(x, i, false),
                else => {},
            };
            if (items.list.items.len == 0 and owner.len > 0) {
                if (m.imports.get(owner)) |im| try items.names(x, im.module) else try items.builtins(x, owner, false);
            }
        } else {
            try items.names(x, x.module);
            try items.names(x, 0);
            for (m.imports.keys()) |k| try items.add(k, 9);
            for (keywords) |k| try items.add(k, 14);
            for ([_]Str{ "invariant", "proved", "old" }) |k| try items.add(k, 14);
            try items.add("test", 14);
            for (@import("types.zig").primitives.keys()) |k| try items.add(k, 7);
            try items.add("Vec", 7);
            try items.add("HashMap", 7);
            const tokens = try lex(a, src);
            for (x.uses()) |u| {
                if (u.what != .value or u.span.file != m.file or u.span.end > at or u.def == null or !std.meta.eql(u.def.?, u.span)) continue;
                for (m.ast.decls) |decl| if (decl.span.start <= u.span.start and decl.span.end >= at) {
                    if (inScope(tokens, u.span.end, at)) try items.add(u.what.value.name, 6);
                    break;
                };
            }
        }
        return s.reply(a, id, items.list.items);
    }
    fn signature(s: *Server, a: A, id: J, path: Str, d: Doc, at: usize) !void {
        const tokens = try lex(a, d.text[0..at]);
        var depth: usize = 0;
        var active: usize = 0;
        var i = tokens.len;
        while (i > 0) {
            i -= 1;
            switch (tokens[i].tag) {
                .r_paren, .r_brace, .r_bracket => depth += 1,
                .l_paren, .l_brace, .l_bracket => if (depth > 0) {
                    depth -= 1;
                } else if (tokens[i].tag == .l_paren and i > 0) {
                    var x = d.current.?;
                    var tmp: ?*Analysis = null;
                    defer if (tmp) |t| t.destroy();
                    if (!x.parsed) {
                        const patch = try repair(a, d.text, at, at, "0");
                        tmp = try Analysis.create(s, path, patch);
                        x = if (tmp.?.parsed) tmp.? else d.good orelse x;
                    }
                    const sp = tokens[i - 1];
                    const u = x.lookup(sp.start) orelse break;
                    if (u.what != .fn_ or !unchanged(x, u.span, d.text)) break;
                    const f = x.s.fns.items[u.what.fn_];
                    var view = x.s;
                    view.arena = a;
                    var params: List(struct { label: Str }) = .empty;
                    for (f.params) |p| try params.append(a, .{ .label = p.name });
                    const sig = .{ .label = view.showSignature(&f), .documentation = f.decl.doc, .parameters = params.items };
                    return s.reply(a, id, .{ .signatures = &[_]@TypeOf(sig){sig}, .activeSignature = 0, .activeParameter = @min(active + @as(usize, @intFromBool(f.has_self)), params.items.len -| 1) });
                },
                .comma => if (depth == 0) {
                    active += 1;
                },
                else => {},
            }
        }
        return s.reply(a, id, null);
    }
};

fn unchanged(x: *Analysis, sp: Span, text: Str) bool {
    const old = x.source(sp.file);
    return sp.end <= text.len and sp.end <= old.len and eq(text[sp.start..sp.end], old[sp.start..sp.end]) and std.meta.eql(pos(text, sp.start), pos(old, sp.start));
}
fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}
fn lastWord(src: Str) Str {
    var i = src.len;
    while (i > 0 and word(src[i - 1])) i -= 1;
    return src[i..];
}
const keywords = blk: {
    var keys: []const Str = &.{};
    for (std.meta.fields(lexer.Tag)) |f| if (std.mem.startsWith(u8, f.name, "kw_")) {
        keys = keys ++ &[_]Str{f.name[3..]};
    };
    break :blk keys;
};
fn legal(name: Str) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0]) or eq(name, "_")) return false;
    for (name) |c| if (!word(c)) return false;
    for (keywords) |k| if (eq(name, k)) return false;
    return true;
}
fn lex(a: A, src: Str) ![]const lexer.Token {
    var d: diag.Diags = .{ .arena = a };
    var l: lexer.Lexer = .{ .arena = a, .source = src, .file = 0, .end = @intCast(src.len), .diags = &d };
    try l.run();
    return l.tokens.items;
}
fn inScope(tokens: []const lexer.Token, start: usize, at: usize) bool {
    var depth: usize = 0;
    for (tokens) |t| {
        if (t.start < start) continue;
        if (t.start >= at) break;
        if (t.tag == .l_brace) depth += 1;
        if (t.tag == .r_brace) {
            if (depth == 0) return false;
            depth -= 1;
        }
    }
    return true;
}
fn repair(a: A, src: Str, lo: usize, hi: usize, insert: Str) !Str {
    const text = try std.mem.concat(a, u8, &.{ src[0..lo], insert, src[hi..] });
    var stack: List(u8) = .empty;
    var out: List(u8) = .empty;
    var start: usize = 0;
    for (try lex(a, text)) |t| switch (t.tag) {
        .l_paren => try stack.append(a, ')'),
        .l_brace => try stack.append(a, '}'),
        .l_bracket => try stack.append(a, ']'),
        .r_paren, .r_brace, .r_bracket, .eof => {
            if (t.start >= lo) {
                try out.appendSlice(a, text[start..t.start]);
                start = t.start;
                while (stack.pop()) |close| {
                    if (t.tag != .eof and close == text[t.start]) break;
                    try out.append(a, close);
                }
            } else _ = stack.pop();
        },
        else => {},
    };
    return out.items;
}
const Items = struct {
    a: A,
    list: List(struct { label: Str, kind: u8 }) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    fn add(b: *Items, k: Str, kind: u8) !void {
        if ((try b.seen.getOrPut(b.a, k)).found_existing) return;
        try b.list.append(b.a, .{ .label = k, .kind = kind });
    }
    fn names(b: *Items, x: *Analysis, m: u32) !void {
        var it = x.s.modules[m].names.iterator();
        while (it.next()) |e| {
            const sym = e.value_ptr.*;
            if (m == x.module or x.s.isPub(sym)) try b.add(e.key_ptr.*, switch (sym) {
                .adt => 7,
                .fn_ => 3,
                .const_ => 21,
                .trait_ => 8,
            });
        }
    }
    fn members(b: *Items, x: *Analysis, id: u32, instance: bool) !void {
        const d = x.s.adts.items[id];
        if (instance) {
            for (d.fields) |f| if (d.module == x.module or f.name[0] != '_') try b.add(f.name, 5);
        } else for (d.variants) |v| try b.add(v.name, 20);
        for (d.methods.values()) |i| {
            const f = x.s.fns.items[i];
            if (f.has_self == instance and (f.is_pub or f.module == x.module)) try b.add(f.name, 2);
        }
    }
    fn receiver(b: *Items, x: *Analysis, ty: @import("types.zig").Type) !void {
        if (x.s.adtOf(ty)) |adt| return b.members(x, adt.id, true);
        var view = x.s;
        view.arena = b.a;
        const owner = switch (view.types.kind(ty)) {
            .array => {
                try b.add("len", 2);
                return b.add("to_vec", 2);
            },
            .vec => "Vec",
            .map => "HashMap",
            else => view.showPlain(ty),
        };
        try b.builtins(x, owner, true);
        if (ty.isNumber()) {
            const primitives = @import("types.zig").primitives;
            for (primitives.keys(), primitives.values()) |key, dest| {
                if (dest.isNumber()) try b.add(try fmt(b.a, "to_{s}", .{key}), 2);
                if (dest.isInt()) try b.add(try fmt(b.a, "wrap_{s}", .{key}), 2);
            }
        }
    }
    fn builtins(b: *Items, x: *Analysis, owner: Str, instance: bool) !void {
        for (x.s.fns.items) |f| if (f.f.owner) |o| {
            if (f.module == 0 and eq(o.text, owner) and f.is_pub and f.has_self == instance) try b.add(f.name, 2);
        };
    }
};
fn hover(a: A, x: *Analysis, u: sema.Use) !Str {
    var s = x.s;
    s.arena = a;
    var doc: Str = "";
    const label = switch (u.what) {
        .fn_ => |i| blk: {
            const f = s.fns.items[i];
            doc = f.decl.doc;
            break :blk s.showSignature(&f);
        },
        .value => |v| try fmt(a, "{s}: {s}", .{ v.name, s.showPlain(v.ty) }),
        .const_ => |i| blk: {
            const c = s.consts.items[i];
            doc = c.decl.doc;
            break :blk try fmt(a, "const {s}: {s}", .{ c.name, s.showPlain(c.ty) });
        },
        .adt => |i| blk: {
            const d = s.adts.items[i].decl;
            doc = d.doc;
            break :blk x.source(d.span.file)[d.span.start..d.span.end];
        },
        .module => |i| s.modules[i].name,
        .trait_ => "trait",
    };
    return fmt(a, "```squid\n{s}\n```\n\n{s}", .{ label, doc });
}
const Symbol = struct { name: Str, kind: u8, range: Range, selectionRange: Range };
fn symbols(a: A, x: *Analysis) ![]const Symbol {
    var out: List(Symbol) = .empty;
    for (x.s.modules[x.module].ast.decls) |d| {
        const kind: u8 = switch (d.kind) {
            .fn_ => |f| if (f.owner == null) 12 else 6,
            .struct_ => 23,
            .enum_ => 10,
            .const_ => 14,
            .trait_ => 11,
            .test_ => 12,
            .impl_ => continue,
        };
        const name = switch (d.kind) {
            .test_ => |t| t.title,
            else => d.name.text,
        };
        try out.append(a, .{ .name = name, .kind = kind, .range = x.location(d.span).range, .selectionRange = x.location(d.name.span).range });
    }
    return out.items;
}

fn frame(a: A, r: *Io.Reader) !?Str {
    var len: ?usize = null;
    while (true) {
        const line = r.takeDelimiter('\n') catch |e| switch (e) {
            error.StreamTooLong => {
                _ = try r.discardDelimiterInclusive('\n');
                continue;
            },
            else => return e,
        } orelse return null;
        const header = std.mem.trim(u8, line, " \t\r");
        if (header.len == 0) {
            const n = len orelse continue;
            if (n > 128 << 20) {
                len = null;
                continue;
            }
            return try r.readAlloc(a, n);
        }
        const prefix = "Content-Length:";
        if (std.ascii.findIgnoreCase(header, prefix)) |start| {
            len = std.fmt.parseUnsigned(usize, std.mem.trim(u8, header[start + prefix.len ..], " \t"), 10) catch null;
        }
    }
}
fn pending(r: *Io.Reader) bool {
    if (r.bufferedLen() > 0) return true;
    var fds = [_]std.posix.pollfd{.{ .fd = 0, .events = std.posix.POLL.IN, .revents = 0 }};
    return (std.posix.poll(&fds, 0) catch 0) > 0;
}
pub fn run(gpa: A, io: Io, cache: Str) !void {
    var server: Server = .{ .g = gpa, .io = io, .cache = cache };
    defer server.deinit();
    var buf: [16384]u8 = undefined;
    var input = Io.File.stdin().readerStreaming(io, &buf);
    const r = &input.interface;
    var publish = false;
    while (true) {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        // Check the pipe again after analysis. A newer edit supersedes this batch.
        if (publish and !pending(r)) {
            try server.analyze();
            if (!pending(r)) {
                try server.publish(a);
                publish = false;
            }
        }
        const bytes = (frame(a, r) catch return) orelse return;
        const msg = std.json.parseFromSliceLeaky(J, a, bytes, .{ .duplicate_field_behavior = .use_last }) catch {
            try server.fail(a, .null, -32700, "Invalid JSON");
            continue;
        };
        const method = str(msg, "method") catch continue;
        if (eq(method, "exit")) return;
        const id = get(msg, "id");
        if (id != .null and id != .integer and id != .string) continue;
        server.request(a, id, method, get(msg, "params")) catch |e| {
            if (id != .null) try server.fail(a, id, -32602, @errorName(e));
        };
        publish = publish or server.dirty;
    }
}
