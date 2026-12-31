//! `squid.toml` and `squid.lock`: the small part of TOML they need. Tables, strings, booleans, arrays
//! of strings and whole numbers, and inline tables.
const std = @import("std");
const types = @import("types.zig");
const Allocator = std.mem.Allocator;

pub const Dep = struct {
    name: []const u8,
    path: ?[]const u8 = null,
    git: ?[]const u8 = null,
    rev: ?[]const u8 = null,
    trusted: bool = false,
    effects: ?types.Effects = null,
};

/// What is left of `!fs` and `!net` to the finished program. `runtime/confine.c` reads the text: a line for each, `r`, `w`, `l` or `c` first.
pub const Limits = struct { files: bool = false, network: bool = false, text: []const u8 = "" };

pub const Manifest = struct {
    name: []const u8 = "",
    version: []const u8 = "0.0.0",
    entry: []const u8 = "src/main.sq",
    lib: []const u8 = "src/lib.sq",
    deps: []const Dep = &.{},
    limits: Limits = .{},

    pub fn dep(m: *const Manifest, name: []const u8) ?Dep {
        for (m.deps) |d| if (std.mem.eql(u8, d.name, name)) return d;
        return null;
    }
};

pub const Failure = struct { line: u32 = 0, message: []const u8 = "" };

const Value = union(enum) {
    str: []const u8,
    bool_: bool,
    list: []const []const u8,
    table: []const Entry,
};
const Entry = struct { key: []const u8, value: Value };

const Reader = struct {
    a: Allocator,
    src: []const u8,
    i: usize = 0,
    failure: *Failure,

    const Error = error{ Manifest, OutOfMemory };

    fn fail(r: *Reader, comptime fmt: []const u8, args: anytype) Error {
        r.failure.* = .{ .line = @intCast(std.mem.count(u8, r.src[0..@min(r.i, r.src.len)], "\n") + 1), .message = try std.fmt.allocPrint(r.a, fmt, args) };
        return error.Manifest;
    }

    fn peek(r: *Reader) u8 {
        return if (r.i < r.src.len) r.src[r.i] else 0;
    }

    fn space(r: *Reader, lines: bool) void {
        while (r.i < r.src.len) switch (r.src[r.i]) {
            ' ', '\t', '\r' => r.i += 1,
            '\n' => if (lines) {
                r.i += 1;
            } else return,
            '#' => while (r.i < r.src.len and r.src[r.i] != '\n') {
                r.i += 1;
            },
            else => return,
        };
    }

    fn key(r: *Reader) Error![]const u8 {
        if (r.peek() == '"') return r.string();
        const start = r.i;
        while (std.ascii.isAlphanumeric(r.peek()) or r.peek() == '_' or r.peek() == '-') r.i += 1;
        if (r.i == start) return r.fail("expected a name", .{});
        return r.src[start..r.i];
    }

    fn string(r: *Reader) Error![]const u8 {
        r.i += 1;
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            const c = r.peek();
            if (c == 0 or c == '\n') return r.fail("a string is not closed", .{});
            r.i += 1;
            if (c == '"') return out.items;
            if (c != '\\') {
                try out.append(r.a, c);
                continue;
            }
            const e = r.peek();
            r.i += 1;
            try out.append(r.a, switch (e) {
                'n' => '\n',
                't' => '\t',
                '"', '\\' => e,
                else => return r.fail("`\\{c}` is not an escape here", .{e}),
            });
        }
    }

    fn value(r: *Reader) Error!Value {
        switch (r.peek()) {
            '"' => return .{ .str = try r.string() },
            '[' => {
                r.i += 1;
                var out: std.ArrayList([]const u8) = .empty;
                while (true) {
                    r.space(true);
                    if (r.peek() == ']') break;
                    if (std.ascii.isDigit(r.peek())) {
                        const start = r.i;
                        while (std.ascii.isDigit(r.peek())) r.i += 1;
                        try out.append(r.a, r.src[start..r.i]);
                    } else if (r.peek() == '"') try out.append(r.a, try r.string()) else return r.fail("a list holds strings or whole numbers", .{});
                    r.space(true);
                    if (r.peek() == ',') r.i += 1 else if (r.peek() != ']') return r.fail("expected `,` or `]`", .{});
                }
                r.i += 1;
                return .{ .list = out.items };
            },
            '{' => {
                r.i += 1;
                var out: std.ArrayList(Entry) = .empty;
                while (true) {
                    r.space(false);
                    if (r.peek() == '}') break;
                    const k = try r.key();
                    try r.equals();
                    try out.append(r.a, .{ .key = k, .value = try r.value() });
                    r.space(false);
                    if (r.peek() == ',') r.i += 1 else if (r.peek() != '}') return r.fail("expected `,` or `}}`", .{});
                }
                r.i += 1;
                return .{ .table = out.items };
            },
            else => {
                inline for (.{ .{ "true", true }, .{ "false", false } }) |b| if (std.mem.startsWith(u8, r.src[r.i..], b[0])) {
                    r.i += b[0].len;
                    return .{ .bool_ = b[1] };
                };
                return r.fail("expected a string, `true`, `false`, a list or a table", .{});
            },
        }
    }

    fn equals(r: *Reader) Error!void {
        r.space(false);
        if (r.peek() != '=') return r.fail("expected `=`", .{});
        r.i += 1;
        r.space(false);
    }

    fn text(r: *Reader, k: []const u8, v: Value) Error![]const u8 {
        return if (v == .str) v.str else r.fail("`{s}` is a string", .{k});
    }

    fn limit(r: *Reader, out: *std.ArrayList(u8), k: []const u8, v: Value) Error!void {
        const example = if (std.mem.eql(u8, k, "listen")) "8080" else if (std.mem.eql(u8, k, "connect")) "\"example.com:443\"" else "\"data\"";
        if (v != .list) return r.fail("`{s}` is a list: `{s} = [{s}]`", .{ k, k, example });
        for (v.list) |x| {
            switch (k[0]) {
                'l' => if (!std.mem.eql(u8, x, "*") and !isPort(x)) return r.fail("`listen` holds ports from 0 to 65535, or \"*\" for every one; `{s}` is neither", .{x}),
                'c' => if (!std.mem.eql(u8, x, "*") and !isPlace(x)) return r.fail("`connect` holds hosts with their port, as in \"example.com:443\"; `{s}` is none", .{x}),
                else => {
                    if (x.len == 0) return r.fail("`{s}` has an empty path in it", .{k});
                    for (x) |c| if (c < ' ') return r.fail("`{s}` has a path with a line break in it", .{k});
                },
            }
            try out.append(r.a, k[0]);
            try out.appendSlice(r.a, x);
            try out.append(r.a, '\n');
        }
        if (out.items.len > 8000) return r.fail("`[limits]` is too long", .{});
    }
};

fn isPort(x: []const u8) bool {
    if (x.len == 0 or x.len > 5) return false;
    for (x) |c| if (!std.ascii.isDigit(c)) return false;
    return (std.fmt.parseInt(u32, x, 10) catch 65536) < 65536;
}

/// `example.com:443`, `[::1]:5432`, or `*:443` for any host. What a name stands for is found out by the program's gate, later.
fn isPlace(x: []const u8) bool {
    const at = std.mem.lastIndexOfScalar(u8, x, ':') orelse return false;
    const host = x[0..at];
    if (!isPort(x[at + 1 ..]) or std.mem.trim(u8, x[at + 1 ..], "0").len == 0 or host.len == 0 or host.len > 255) return false;
    if (std.mem.eql(u8, host, "*")) return true;
    const six = host[0] == '[' and host.len > 2 and host[host.len - 1] == ']';
    for (if (six) host[1 .. host.len - 1] else host) |c| {
        if (!(if (six) std.ascii.isHex(c) or c == ':' or c == '.' else std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.')) return false;
    }
    return true;
}

pub fn parse(a: Allocator, src: []const u8, failure: *Failure) Reader.Error!Manifest {
    var r: Reader = .{ .a = a, .src = src, .failure = failure };
    var m: Manifest = .{};
    var deps: std.ArrayList(Dep) = .empty;
    var limits: std.ArrayList(u8) = .empty;
    var table: enum { none, package, dependencies, limits } = .none;
    while (true) {
        r.space(true);
        if (r.i >= src.len) break;
        if (r.peek() == '[') {
            r.i += 1;
            const name = try r.key();
            table = std.meta.stringToEnum(@TypeOf(table), name) orelse .none;
            if (table == .none) return r.fail("there is no table `[{s}]`; there are `[package]`, `[dependencies]` and `[limits]`", .{name});
            if (r.peek() != ']') return r.fail("expected `]`", .{});
            r.i += 1;
            continue;
        }
        const k = try r.key();
        try r.equals();
        const v = try r.value();
        r.space(false);
        if (r.i < src.len and r.peek() != '\n') return r.fail("one setting a line", .{});
        switch (table) {
            .none => return r.fail("`{s}` must be under `[package]`, `[dependencies]` or `[limits]`", .{k}),
            .limits => {
                const files = std.mem.eql(u8, k, "read") or std.mem.eql(u8, k, "write");
                if (!files and !std.mem.eql(u8, k, "listen") and !std.mem.eql(u8, k, "connect")) return r.fail("`[limits]` has no setting `{s}`; there are read, write, listen and connect", .{k});
                try r.limit(&limits, k, v);
                if (files) m.limits.files = true else m.limits.network = true;
            },
            .package => inline for (.{ "name", "version", "entry", "lib" }) |f| {
                if (std.mem.eql(u8, k, f)) {
                    @field(m, f) = try r.text(k, v);
                    break;
                }
            } else return r.fail("`[package]` has no setting `{s}`; there are name, version, entry and lib", .{k}),
            .dependencies => {
                var d: Dep = .{ .name = k };
                if (v != .table) return r.fail("a dependency is a table: `{s} = {{ path = \"../{s}\" }}`", .{ k, k });
                for (v.table) |e| {
                    if (std.mem.eql(u8, e.key, "trusted")) {
                        if (e.value != .bool_) return r.fail("`trusted` is `true` or `false`", .{});
                        d.trusted = e.value.bool_;
                    } else if (std.mem.eql(u8, e.key, "effects")) {
                        if (e.value != .list) return r.fail("`effects` is a list: `effects = [\"alloc\", \"io\"]`", .{});
                        var set: types.Effects = 0;
                        for (e.value.list) |x| set |= types.effect(x) orelse return r.fail("there is no effect `{s}`", .{x});
                        d.effects = set;
                    } else inline for (.{ "path", "git", "rev" }) |f| {
                        if (std.mem.eql(u8, e.key, f)) {
                            @field(d, f) = try r.text(e.key, e.value);
                            break;
                        }
                    } else return r.fail("a dependency has no setting `{s}`; there are path, git, rev, effects and trusted", .{e.key});
                }
                if ((d.path == null) == (d.git == null)) return r.fail("`{s}` needs either `path` or `git`", .{k});
                if (d.git != null and d.rev == null) return r.fail("`{s}` needs a `rev`: a tag or a commit", .{k});
                try deps.append(a, d);
            },
        }
    }
    m.deps = deps.items;
    m.limits.text = limits.items;
    return m;
}

test parse {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var f: Failure = .{};
    const m = try parse(arena.allocator(),
        \\[package]
        \\name = "spotter" # a comment
        \\
        \\[dependencies]
        \\geo = { path = "../geo", effects = ["alloc", "io"] }
        \\maps = { git = "https://example.com/maps", rev = "v1.2", trusted = true }
    , &f);
    try std.testing.expectEqualStrings("spotter", m.name);
    try std.testing.expectEqual(2, m.deps.len);
    try std.testing.expectEqual(types.effect("alloc").? | types.effect("io").?, m.deps[0].effects.?);
    try std.testing.expect(m.deps[1].trusted);
    try std.testing.expectError(error.Manifest, parse(arena.allocator(), "[package]\nnaem = \"x\"\n", &f));
    try std.testing.expectEqual(2, f.line);
    const l = (try parse(arena.allocator(), "[limits]\nread = [\"data\", \"/etc/x\"]\nlisten = [8080, 0]\nconnect = [\"a.example:443\", \"[::1]:80\", \"*:25\", \"*\"]\n", &f)).limits;
    try std.testing.expect(l.files and l.network);
    try std.testing.expectEqualStrings("rdata\nr/etc/x\nl8080\nl0\nca.example:443\nc[::1]:80\nc*:25\nc*\n", l.text);
    for ([_][]const u8{ "read = \"data\"", "read = [\"\"]", "listen = [65536]", "listen = [\"x\"]", "connect = [\"a.example\"]", "connect = [\"a.example:0\"]", "connect = [\"a b:1\"]", "connect = [\"https://a.example:443\"]", "connect = [\":80\"]", "run = []" }) |x| {
        try std.testing.expectError(error.Manifest, parse(arena.allocator(), try std.fmt.allocPrint(arena.allocator(), "[limits]\n{s}\n", .{x}), &f));
    }
}
