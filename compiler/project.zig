//! Finds the files of a program: its own, those of its packages, and the standard library, which is
//! inside the compiler.
const std = @import("std");
const Io = std.Io;
const ast = @import("ast.zig");
const diag = @import("diag.zig");
const parser = @import("parser.zig");
const sema = @import("sema.zig");
const manifest = @import("manifest.zig");
const Allocator = std.mem.Allocator;

pub const Lib = struct { name: []const u8, source: []const u8, c: []const u8 = "" };

fn std_(comptime name: []const u8, comptime c: bool) Lib {
    return .{ .name = name, .source = @embedFile("lib/std/" ++ name ++ ".sq"), .c = if (c) @embedFile("lib/runtime/" ++ name ++ ".c") else "" };
}

pub const core: Lib = std_("core", false);
pub const libs = [_]Lib{
    std_("_h2", true),
    std_("_hpack", false),
    std_("_h3", false),
    std_("_lz", false),
    std_("_qpack", false),
    std_("_search", true),
    std_("audio", false),
    std_("base", false),
    std_("bigint", false),
    std_("binfmt", false),
    std_("bits", false),
    std_("blake", false),
    std_("brotli", false),
    std_("bytes", false),
    std_("cbor", false),
    std_("cli", false),
    std_("color", false),
    std_("config", false),
    std_("cron", false),
    std_("crypto", false),
    std_("csv", false),
    std_("decimal", false),
    std_("diagram", false),
    std_("diff", false),
    std_("env", true),
    std_("explore", false),
    std_("font", false),
    std_("fs", true),
    std_("fuzzy", false),
    std_("gguf", false),
    std_("gif", false),
    std_("git", false),
    std_("glob", false),
    std_("graph", false),
    std_("gzip", true),
    std_("hash", true),
    std_("heap", false),
    std_("html", false),
    std_("http", true),
    std_("image", false),
    std_("io", true),
    std_("jpeg", false),
    std_("json", true),
    std_("jsonrpc", false),
    std_("jwt", false),
    std_("kv", false),
    std_("limits", true),
    std_("linear", false),
    std_("log", false),
    std_("lru", false),
    std_("lz4", false),
    std_("mail", false),
    std_("markdown", false),
    std_("math", false),
    std_("mcp", false),
    std_("merkle", false),
    std_("metrics", false),
    std_("mime", false),
    std_("msgpack", false),
    std_("native", true),
    std_("net", true),
    std_("noise", false),
    std_("ordered", false),
    std_("otel", false),
    std_("parquet", false),
    std_("path", false),
    std_("pdf", false),
    std_("png", false),
    std_("pool", false),
    std_("postgres", true),
    std_("proc", true),
    std_("proto", false),
    std_("rand", true),
    std_("ratelimit", false),
    std_("rational", false),
    std_("redis", false),
    std_("regex", false),
    std_("retry", false),
    std_("schedule", false),
    std_("schema", false),
    std_("semver", false),
    std_("sketch", false),
    std_("snappy", false),
    std_("sql", false),
    std_("sqlite", true),
    std_("sse", false),
    std_("stats", false),
    std_("svg", false),
    std_("syntax", false),
    std_("tar", false),
    std_("task", true),
    std_("term", true),
    std_("time", true),
    std_("toml", false),
    std_("totp", false),
    std_("trie", false),
    std_("tui", false),
    std_("unicode", false),
    std_("url", false),
    std_("uuid", false),
    std_("wav", false),
    std_("webp", false),
    std_("ws", true),
    std_("xml", false),
    std_("xz", false),
    std_("yaml", false),
    std_("zip", false),
    std_("zstd", false),
};
pub const runtime_h = @embedFile("lib/runtime/squid.h");
pub const runtime_c = @embedFile("lib/runtime/squid.c");
pub const trace_c = @embedFile("lib/runtime/trace.c");
pub const profile_c = @embedFile("lib/runtime/profile.c");
pub const confine_c = @embedFile("lib/runtime/confine.c");
pub const dial_c = @embedFile("lib/runtime/dial.c");
pub const gate_c = @embedFile("lib/runtime/gate.c");

fn lib(name: []const u8) ?Lib {
    for (libs) |l| if (std.mem.eql(u8, l.name, name)) return l;
    return null;
}

const Error = error{OutOfMemory};

pub const Project = struct {
    a: Allocator,
    io: Io,
    diags: *diag.Diags,
    cache: []const u8,
    packages: std.ArrayList(sema.Package) = .empty,
    manifests: std.ArrayList(manifest.Manifest) = .empty,
    modules: std.ArrayList(sema.Module) = .empty,
    by_path: std.StringHashMapUnmanaged(u32) = .empty,
    /// Text that takes the place of files, for editors.
    overlay: std.StringHashMapUnmanaged([]const u8) = .empty,
    cwd: []const u8 = "",
    /// The commit of each git package, by address and `rev`.
    lock: std.StringHashMapUnmanaged([]const u8) = .empty,
    root: u32 = 0,

    pub fn init(a: Allocator, io: Io, diags: *diag.Diags, cache: []const u8) !Project {
        var p: Project = .{ .a = a, .io = io, .diags = diags, .cache = cache };
        p.cwd = std.process.currentPathAlloc(io, a) catch "";
        try p.packages.append(a, .{ .name = "std", .dir = "", .trusted = true, .is_std = true });
        try p.manifests.append(a, .{});
        _ = try p.add("std/core", "std/core.sq", core.source, 0);
        return p;
    }

    pub fn exists(p: *Project, path: []const u8) bool {
        Io.Dir.cwd().access(p.io, path, .{}) catch return false;
        return true;
    }

    fn read(p: *Project, path: []const u8) ?[]const u8 {
        if (p.overlay.get(path)) |x| return x;
        return Io.Dir.cwd().readFileAlloc(p.io, path, p.a, .limited(16 << 20)) catch null;
    }

    /// As people would type it from where they are.
    pub fn short(p: *Project, path: []const u8) []const u8 {
        if (p.cwd.len > 1 and std.mem.startsWith(u8, path, p.cwd) and path.len > p.cwd.len and path[p.cwd.len] == '/') return path[p.cwd.len + 1 ..];
        return path;
    }

    /// The nearest folder with a `squid.toml`, looking up from `dir`.
    pub fn findRoot(p: *Project, dir: []const u8) ?[]const u8 {
        var at: ?[]const u8 = dir;
        while (at) |d| : (at = std.fs.path.dirname(d)) if (p.exists(p.join(&.{ d, "squid.toml" }))) return d;
        return null;
    }

    pub fn join(p: *Project, parts: []const []const u8) []const u8 {
        return std.fs.path.resolve(p.a, parts) catch @panic("out of memory");
    }

    /// Reads a package's manifest and gives the package's number.
    pub fn openPackage(p: *Project, dir: []const u8, name: ?[]const u8) Error!u32 {
        for (p.packages.items, 0..) |k, i| if (i > 0 and std.mem.eql(u8, k.dir, dir)) return @intCast(i);
        var m: manifest.Manifest = .{};
        const path = p.join(&.{ dir, "squid.toml" });
        if (p.read(path)) |src| {
            var failure: manifest.Failure = .{};
            const file = try p.addFile(p.short(path), src);
            m = manifest.parse(p.a, src, &failure) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Manifest => blk: {
                    const starts = p.diags.files.items[file].line_starts;
                    const start = starts[@min(failure.line, starts.len) - 1];
                    p.diags.err("PKG_MANIFEST", .{ .file = file, .start = start, .end = start }, "{s}", .{failure.message});
                    break :blk .{};
                },
            };
        }
        const id: u32 = @intCast(p.packages.items.len);
        if (id == 1) try p.readLock(p.read(p.join(&.{ dir, "squid.lock" })) orelse "");
        const given = name orelse m.name;
        // Only the program's own manifest gives rights.
        const grant: manifest.Dep = if (id == 1) .{ .name = given, .trusted = true } else p.manifests.items[1].dep(given) orelse .{ .name = given };
        // The compiler's own library, when it is the program: `squidc test compiler/lib/std/fs.sq`.
        const own = id == 1 and std.mem.endsWith(u8, dir, "/lib/std");
        try p.packages.append(p.a, .{ .name = given, .dir = dir, .trusted = grant.trusted, .allowed = grant.effects, .limits = m.limits, .is_std = own });
        try p.manifests.append(p.a, m);
        return id;
    }

    fn readLock(p: *Project, text: []const u8) !void {
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |l| {
            if (l[0] == '#') continue;
            var it = std.mem.tokenizeScalar(u8, l, ' ');
            _ = it.next();
            const git = it.next() orelse continue;
            const rev = it.next() orelse continue;
            try p.lock.put(p.a, p.diags.print("{s} {s}", .{ git, rev }), it.next() orelse continue);
        }
    }

    fn addFile(p: *Project, shown: []const u8, source: []const u8) Error!u32 {
        try p.diags.files.append(p.a, .{ .path = shown, .source = source, .line_starts = try diag.lineStarts(p.a, source) });
        return @intCast(p.diags.files.items.len - 1);
    }

    fn add(p: *Project, name: []const u8, path: []const u8, input: ?[]const u8, package: u32) Error!u32 {
        const source = input orelse "";
        const file = try p.addFile(p.short(path), source);
        const id: u32 = @intCast(p.modules.items.len);
        try p.by_path.put(p.a, path, id);
        try p.modules.append(p.a, .{ .file = file, .package = package, .name = name, .ast = .{ .imports = &.{}, .decls = &.{} } });
        if (!std.unicode.utf8ValidateSlice(source)) {
            p.diags.err("LEX_UTF8", .{ .file = file }, "this file is not UTF-8 text", .{});
            return id;
        }
        if (input == null) {
            p.diags.err("LEX_TOO_LONG", .{ .file = file }, "a file must be smaller than 16 MiB", .{});
            return id;
        }
        const tree = try parser.parse(p.a, p.diags, file);
        p.modules.items[id].ast = tree;
        for (tree.imports) |im| {
            const target = try p.import(id, im) orelse continue;
            const slot = try p.modules.items[id].imports.getOrPut(p.a, im.name.text);
            if (slot.found_existing) {
                p.diags.err("NAM_DUPLICATE", im.span, "there already is an import called `{s}`; write `import \"{s}\" as another_name`", .{ im.name.text, im.path });
                continue;
            }
            slot.value_ptr.* = .{ .module = target, .span = im.span };
        }
        return id;
    }

    /// A file of a package, once.
    pub fn load(p: *Project, path: []const u8, package: u32) Error!?u32 {
        if (p.by_path.get(path)) |id| return id;
        const limit = 16 << 20;
        const source: ?[]const u8 = if (p.overlay.get(path)) |x|
            (if (x.len >= limit) null else x)
        else
            Io.Dir.cwd().readFileAlloc(p.io, path, p.a, .limited(limit)) catch |e| switch (e) {
                error.StreamTooLong => null,
                else => return null,
            };
        const dir = p.packages.items[package].dir;
        var name = if (std.mem.startsWith(u8, path, dir) and path.len > dir.len) path[dir.len + 1 ..] else std.fs.path.basename(path);
        if (std.mem.endsWith(u8, name, ".sq")) name = name[0 .. name.len - 3];
        if (std.mem.startsWith(u8, name, "src/")) name = name[4..];
        if (p.packages.items[package].is_std) name = p.diags.print("std/{s}", .{name});
        return try p.add(name, path, source, package);
    }

    fn import(p: *Project, from: u32, im: ast.Import) Error!?u32 {
        const package = p.modules.items[from].package;
        const missing = "there is no {s}";
        if (std.mem.startsWith(u8, im.path, "std/")) {
            const l = lib(im.path[4..]);
            // Only embedded modules can import embedded helpers. When testing the
            // library from disk, its modules use the helper beside them.
            const internal = std.mem.startsWith(u8, im.path[4..], "_") and package != 0;
            if (l != null and p.packages.items.len > 1 and p.packages.items[1].is_std) {
                const importer = p.modules.items[from].name;
                if (!internal or (package == 1 and std.mem.startsWith(u8, importer, "std/") and lib(importer[4..]) != null)) {
                    const file = p.join(&.{ p.packages.items[1].dir, p.diags.print("{s}.sq", .{im.path[4..]}) });
                    if (try p.load(file, 1)) |id| return id;
                }
            }
            if (l == null or internal) {
                p.diags.err("IMP_NOT_FOUND", im.path_span, "the standard library has no `{s}`; it has {s}", .{ im.path[4..], comptime names() });
                return null;
            }
            const path = p.diags.print("{s}.sq", .{im.path});
            return p.by_path.get(path) orelse try p.add(im.path, path, l.?.source, 0);
        }
        if (package == 0) return null;
        if (std.mem.startsWith(u8, im.path, "./") or std.mem.startsWith(u8, im.path, "../")) {
            const here = p.absolute(from);
            const path = p.join(&.{ std.fs.path.dirname(here) orelse "/", p.diags.print("{s}{s}", .{ im.path, if (std.mem.endsWith(u8, im.path, ".sq")) "" else ".sq" }) });
            const dir = p.packages.items[package].dir;
            if (!std.mem.startsWith(u8, path, dir)) {
                p.diags.err("IMP_OUTSIDE", im.path_span, "this file is outside the package; make it a package of its own and add it to squid.toml", .{});
                return null;
            }
            return try p.load(path, package) orelse {
                p.diags.err("IMP_NOT_FOUND", im.path_span, missing, .{p.short(path)});
                return null;
            };
        }
        const cut = std.mem.indexOfScalar(u8, im.path, '/') orelse im.path.len;
        const name = im.path[0..cut];
        const dep = p.manifests.items[package].dep(name) orelse {
            const local = p.join(&.{ std.fs.path.dirname(p.absolute(from)) orelse "/", p.diags.print("{s}.sq", .{im.path}) });
            if (p.exists(local)) {
                p.diags.add(.{ .severity = .@"error", .code = "IMP_NOT_FOUND", .span = im.path_span, .message = p.diags.print("a file next to this one is `\"./{s}\"`", .{im.path}), .fix = .{ .span = im.path_span, .text = p.diags.print("\"./{s}\"", .{im.path}) } });
            } else if (!std.mem.startsWith(u8, im.path, "_") and lib(im.path) != null) {
                p.diags.add(.{ .severity = .@"error", .code = "IMP_NOT_FOUND", .span = im.path_span, .message = p.diags.print("the standard library's is `\"std/{s}\"`", .{im.path}), .fix = .{ .span = im.path_span, .text = p.diags.print("\"std/{s}\"", .{im.path}) } });
            } else p.diags.err("IMP_NOT_FOUND", im.path_span, "squid.toml has no dependency `{s}`; add it with `squidc add {s} --path DIR` or `--git URL --rev TAG`", .{ name, name });
            return null;
        };
        const dir = if (dep.path) |x| p.join(&.{ p.packages.items[package].dir, x }) else p.gitDir(dep) orelse "/nowhere";
        if (!p.exists(p.join(&.{ dir, "squid.toml" }))) {
            if (dep.git != null) p.diags.err("PKG_NOT_FETCHED", im.path_span, "`{s}` is not here yet; run `squidc fetch`", .{name}) else p.diags.err("PKG_NOT_FOUND", im.path_span, "there is no package in {s}", .{p.short(dir)});
            return null;
        }
        const id = try p.openPackage(dir, name);
        const path = if (cut == im.path.len) p.join(&.{ dir, p.manifests.items[id].lib }) else p.join(&.{ dir, "src", p.diags.print("{s}.sq", .{im.path[cut + 1 ..]}) });
        return try p.load(path, id) orelse {
            p.diags.err("IMP_NOT_FOUND", im.path_span, missing, .{p.short(path)});
            return null;
        };
    }

    /// A module of the standard library by its short name.
    pub fn standard(p: *Project, name: []const u8) Error!?u32 {
        const l = lib(name) orelse return null;
        const path = p.diags.print("std/{s}.sq", .{name});
        return p.by_path.get(path) orelse try p.add(path[0 .. path.len - 3], path, l.source, 0);
    }

    fn names() []const u8 {
        var out: []const u8 = "";
        for (libs) |l| {
            if (l.name[0] != '_') out = out ++ (if (out.len == 0) "" else ", ") ++ l.name;
        }
        return out;
    }

    fn absolute(p: *Project, module: u32) []const u8 {
        var it = p.by_path.iterator();
        while (it.next()) |e| if (e.value_ptr.* == module) return e.key_ptr.*;
        unreachable;
    }

    /// Where a git dependency is kept. Null until `squidc fetch` has settled which commit it is.
    pub fn gitDir(p: *Project, dep: manifest.Dep) ?[]const u8 {
        const commit = p.lock.get(p.diags.print("{s} {s}", .{ dep.git.?, dep.rev.? })) orelse return null;
        return p.join(&.{ p.cache, "git", p.diags.print("{s}-{s}", .{ dep.name, commit }) });
    }
};
