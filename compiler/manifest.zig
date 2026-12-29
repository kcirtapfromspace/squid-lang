//! `squid.toml` and `squid.lock`: the small part of TOML they need. Tables, strings, booleans, arrays
//! of strings and inline tables.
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

pub const Manifest = struct {
    name: []const u8 = "",
    version: []const u8 = "0.0.0",
    entry: []const u8 = "src/main.sq",
    lib: []const u8 = "src/lib.sq",
    deps: []const Dep = &.{},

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
                    if (r.peek() != '"') return r.fail("a list holds strings", .{});
                    try out.append(r.a, try r.string());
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
};

pub fn parse(a: Allocator, src: []const u8, failure: *Failure) Reader.Error!Manifest {
    var r: Reader = .{ .a = a, .src = src, .failure = failure };
    var m: Manifest = .{};
    var deps: std.ArrayList(Dep) = .empty;
    var table: enum { none, package, dependencies } = .none;
    while (true) {
        r.space(true);
        if (r.i >= src.len) break;
        if (r.peek() == '[') {
            r.i += 1;
            const name = try r.key();
            table = std.meta.stringToEnum(@TypeOf(table), name) orelse .none;
            if (table == .none) return r.fail("there is no table `[{s}]`; there are `[package]` and `[dependencies]`", .{name});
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
            .none => return r.fail("`{s}` must be under `[package]` or `[dependencies]`", .{k}),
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
}
