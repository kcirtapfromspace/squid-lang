//! `squidc profile`: runs a program built with lib/runtime/profile.c, reads what that wrote, asks the
//! system's symbolizer which lines the addresses belong to, and prints one screen about it.
const std = @import("std");
const builtin = @import("builtin");
const codegen = @import("codegen.zig");
const Io = std.Io;

const Kind = enum(u16) { cpu = 0, alloc = 1, copy = 2, wait = 3, name = 4, _ };
const Head = extern struct { magic: [8]u8, used: i64, slide: u64, start: f64, end: f64, cpu: f64, lost: i64, threads: i64 };
const Record = extern struct { size: u32, kind: Kind, n: u16, thread: u32, count: u32, weight: i64 };

/// A function that runs at an address. The C compiler puts functions into each other, so an address has several, the innermost first.
const Frame = struct {
    /// Its place in the program, or null for the runtime and other libraries.
    fn_: ?*const codegen.Name,
    text: []const u8,
    line: u32 = 0,
};

const Amount = struct { self: i64 = 0, total: i64 = 0, seen: u32 = 0 };
/// A line of the program that something was counted for.
const Place = struct { path: []const u8, line: u32, weight: i64 = 0, count: i64 = 0, below: std.StringArrayHashMapUnmanaged(i64) = .empty };

pub const Profile = struct {
    a: std.mem.Allocator,
    io: Io,
    names: *const std.StringHashMapUnmanaged(codegen.Name),
    once: std.StringHashMapUnmanaged(*const codegen.Name) = .empty,
    /// The C file begins with this many lines of small functions that belong to the code that uses them.
    header: u32,
    head: Head = undefined,
    frames: std.AutoHashMapUnmanaged(u64, []const Frame) = .empty,
    /// Seconds of processor time for a second of samples.
    scale: f64 = 1,
    fns: std.AutoArrayHashMapUnmanaged(*const codegen.Name, Amount) = .empty,
    /// By kind.
    lines: [4]std.StringArrayHashMapUnmanaged(Place) = @splat(.empty),
    totals: [4]i64 = @splat(0),
    counts: [4]i64 = @splat(0),
    /// Time in the runtime and in other libraries, by function.
    below: std.StringArrayHashMapUnmanaged(i64) = .empty,
    /// The sample that `Amount.seen` was last touched by.
    stamp: u32 = 0,
    /// Time where nothing of the program was running, such as in a server that reads requests.
    outside: i64 = 0,
    folded: std.StringArrayHashMapUnmanaged(i64) = .empty,
    want_folded: bool = false,
    exact_copies: bool = false,
    // For the sample at hand. There can be millions, of only a few kinds.
    stack: std.ArrayList(Frame) = .empty,
    key: std.ArrayList(u8) = .empty,

    pub const Error = error{ NotProfiled, NoSymbolizer } || std.mem.Allocator.Error;

    pub fn read(p: *Profile, data: []align(8) const u8, bin: []const u8, tmp: []const u8) Error!void {
        if (data.len < @sizeOf(Head) or !std.mem.startsWith(u8, data, "squidp1")) return error.NotProfiled;
        p.head = std.mem.bytesToValue(Head, data[0..@sizeOf(Head)]);
        const end: usize = @min(data.len, @as(usize, @intCast(p.head.used)));
        var own: std.AutoArrayHashMapUnmanaged(u64, void) = .empty;
        try p.frames.put(p.a, 1, &.{.{ .fn_ = null, .text = "..." }}); // Where the middle of a deep stack is left out.
        var it: Records = .{ .data = data[0..end] };
        while (it.next()) |r| if (r.head.kind == .name) {
            const text = std.mem.sliceTo(std.mem.sliceAsBytes(r.rest), 0);
            var parts = std.mem.splitScalar(u8, text, '\n');
            const file = parts.first();
            const f = try p.a.alloc(Frame, 1);
            f[0] = .{ .fn_ = null, .text = try p.libraryName(file, parts.rest()) };
            try p.frames.put(p.a, r.at[0], f);
        };
        it = .{ .data = data[0..end] };
        while (it.next()) |r| if (r.head.kind != .name) for (r.at, 0..) |at, i| {
            const x = call(at, i);
            if (at != 0 and !p.frames.contains(at)) try own.put(p.a, x -% p.head.slide, {});
        };
        try p.symbolize(own.keys(), bin, tmp);
        it = .{ .data = data[0..end] };
        while (it.next()) |r| if (r.head.kind != .name) try p.add(r);
        // One that is killed in its first hundredth of a second had no time to say how long it ran.
        if (p.head.cpu <= 0) p.head.cpu = seconds(p.totals[0]);
        if (p.head.end <= p.head.start) p.head.end = p.head.start + p.head.cpu;
        // Some systems take fewer samples than asked, so each stands for more.
        if (p.totals[0] > 0 and p.head.cpu > 0) p.scale = p.head.cpu / seconds(p.totals[0]);
    }

    const Records = struct {
        data: []align(8) const u8,
        i: usize = @sizeOf(Head),

        const Item = struct { head: Record, at: []const u64, rest: []const u64 };

        fn next(r: *Records) ?Item {
            while (r.i + @sizeOf(Record) <= r.data.len) {
                const h = std.mem.bytesToValue(Record, r.data[r.i..][0..@sizeOf(Record)]);
                if (h.size < @sizeOf(Record) or r.i + h.size > r.data.len) return null;
                const words: []const u64 = @alignCast(std.mem.bytesAsSlice(u64, r.data[r.i + @sizeOf(Record) .. r.i + h.size]));
                r.i += h.size;
                if (h.n > 0 and h.n <= words.len) return .{ .head = h, .at = words[0..h.n], .rest = words[h.n..] };
            }
            return null;
        }
    };

    /// A return address is behind the call, which may be on the line before.
    fn call(at: u64, i: usize) u64 {
        return if (i == 0) at else at -% 1;
    }

    /// The parts of the system's own library are told apart; of the others the name is enough, since
    /// the system knows only the functions that they offer.
    fn libraryName(p: *Profile, file: []const u8, symbol: []const u8) ![]const u8 {
        const short = file[0 .. std.mem.indexOfScalar(u8, file, '.') orelse file.len];
        const system = std.mem.startsWith(u8, short, "libsystem_") or std.mem.eql(u8, short, "libc") or std.mem.startsWith(u8, short, "ld-");
        if (!system) return short;
        for ([_]struct { []const u8, []const u8 }{
            .{ "libsystem_malloc", "malloc and free" }, .{ "malloc", "malloc and free" }, .{ "calloc", "malloc and free" },
            .{ "realloc", "malloc and free" },          .{ "cfree", "malloc and free" },  .{ "free", "malloc and free" },
        }) |x| if (std.mem.eql(u8, short, x[0]) or std.mem.eql(u8, symbol, x[0])) return x[1];
        if (std.mem.indexOf(u8, symbol, "memmove") != null or std.mem.indexOf(u8, symbol, "memcpy") != null) return "copying memory";
        if (std.mem.eql(u8, short, "libsystem_kernel")) return std.fmt.allocPrint(p.a, "system call {s}", .{std.mem.trimStart(u8, symbol, "_")});
        return if (symbol.len > 0) std.mem.trimStart(u8, symbol, "_") else "libc";
    }

    fn symbolize(p: *Profile, own: []const u64, bin: []const u8, tmp: []const u8) Error!void {
        if (own.len == 0) return;
        const mac = builtin.os.tag == .macos;
        var list: std.ArrayList(u8) = .empty;
        for (own) |x| try list.print(p.a, "0x{x}\n", .{x});
        Io.Dir.cwd().writeFile(p.io, .{ .sub_path = tmp, .data = list.items }) catch return error.NoSymbolizer;
        const tries: []const []const []const u8 = if (mac)
            &.{&.{ "atos", "-i", "-fullPath", "-o", bin, "-f", tmp }}
        else
            // The one of LLVM first: the other mixes up inlined functions in what clang writes.
            &.{ &.{ "sh", "-c", "exec llvm-addr2line -a -f -i -e \"$0\" < \"$1\"", bin, tmp }, &.{ "sh", "-c", "exec addr2line -a -f -i -e \"$0\" < \"$1\"", bin, tmp } };
        const text = for (tries) |argv| {
            const r = std.process.run(p.a, p.io, .{ .argv = argv }) catch continue;
            if (r.term == .exited and r.term.exited == 0) break r.stdout;
        } else return error.NoSymbolizer;
        if (mac) return p.macFrames(own, text);
        var here: std.ArrayList(Frame) = .empty;
        var i: usize = 0;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |l| {
            // The address, then "name" and "/path/file:12" for each function.
            if (std.mem.startsWith(u8, l, "0x") or l.len == 0) {
                if (here.items.len > 0) {
                    try p.frames.put(p.a, own[i], try here.toOwnedSlice(p.a));
                    here = .empty;
                    i += 1;
                }
                continue;
            }
            const at = lines.next() orelse break;
            if (i < own.len) try here.append(p.a, try p.frame(l, at[0 .. std.mem.indexOf(u8, at, " (discriminator") orelse at.len]));
        }
    }

    /// With inline frames, atos separates addresses with two newlines. An
    /// unresolved address can have no text at all. It still takes up a place.
    fn macFrames(p: *Profile, own: []const u64, text: []const u8) Error!void {
        var groups = std.mem.splitSequence(u8, text, "\n\n");
        for (own) |address| {
            const group = groups.next() orelse break;
            if (group.len == 0) continue;
            var frames: std.ArrayList(Frame) = .empty;
            var lines = std.mem.tokenizeScalar(u8, group, '\n');
            while (lines.next()) |l| {
                const name = l[0 .. std.mem.indexOf(u8, l, " (in ") orelse l.len];
                try frames.append(p.a, try p.frame(name, std.mem.trimEnd(u8, l[name.len..], ")")));
            }
            try p.frames.put(p.a, address, try frames.toOwnedSlice(p.a));
        }
    }

    /// `at` ends in "/path/file:12".
    fn frame(p: *Profile, c_name: []const u8, at: []const u8) !Frame {
        const colon = std.mem.lastIndexOfScalar(u8, at, ':') orelse at.len;
        var line = if (colon < at.len) std.fmt.parseInt(u32, at[colon + 1 ..], 10) catch 0 else 0;
        // The compiler may have split a function: `f12_main.part.0`.
        const name = std.mem.sliceTo(c_name, '.');
        var known: ?*const codegen.Name = p.names.getPtr(name);
        // A generic function is one, however many types it is compiled for.
        if (known) |k| known = (try p.once.getOrPutValue(p.a, try std.fmt.allocPrint(p.a, "{s}:{d}:{s}", .{ k.path, k.line, k.name }), k)).value_ptr.*;
        // A line of the C code says nothing, and some instructions have none. Then the function's own is better.
        if (known) |k| if (line == 0 or !std.mem.endsWith(u8, at[0..colon], std.fs.path.basename(k.path))) {
            line = k.line;
        };
        return .{ .fn_ = known, .text = if (known) |k| k.name else name, .line = line };
    }

    fn at_(p: *Profile, at: u64, i: usize) []const Frame {
        return p.frames.get(at) orelse p.frames.get(call(at, i) -% p.head.slide) orelse &.{};
    }

    fn add(p: *Profile, r: Records.Item) !void {
        const kind: usize = @intFromEnum(r.head.kind);
        if (kind > 3) return;
        p.totals[kind] += r.head.weight;
        p.counts[kind] += r.head.count;
        const stack = &p.stack;
        stack.clearRetainingCapacity();
        const key = &p.key;
        for (r.at, 0..) |at, i| {
            if (at == 0) continue;
            const here = p.at_(at, i);
            if (i == 1) {
                // Only a guess: right if it is neither in the same function nor what comes next anyway.
                const first = p.at_(r.at[0], 0);
                if (here.len == 0 or (r.at.len > 2 and r.at[2] == at)) continue;
                if (first.len > 0 and same(first[first.len - 1], here[here.len - 1])) continue;
                if (first.len > 0 and first[0].fn_ != null and here[here.len - 1].fn_ == null) continue;
            }
            try stack.appendSlice(p.a, here);
        }
        const s = stack.items;
        // The first function of the program, and the first that is not from the standard library.
        const inner = for (s, 0..) |f, i| {
            if (f.fn_ != null) break i;
        } else s.len;
        const mine = for (s, 0..) |f, i| {
            if (f.fn_) |k| if (!k.std_) break i;
        } else inner;
        const under = p.belowName(s[0..inner]);
        if (r.head.kind == .cpu) {
            if (inner == s.len) p.outside += r.head.weight;
            p.stamp += 1;
            for (s, 0..) |f, i| if (f.fn_) |k| {
                const e = try p.fns.getOrPutValue(p.a, k, .{});
                if (i == inner) e.value_ptr.self += r.head.weight;
                if (e.value_ptr.seen != p.stamp) e.value_ptr.total += r.head.weight;
                e.value_ptr.seen = p.stamp;
            };
            if (under.len > 0) (try p.below.getOrPutValue(p.a, under, 0)).value_ptr.* += r.head.weight;
            key.clearRetainingCapacity();
            // What the system calls before the program begins is the same everywhere.
            var i = if (p.want_folded) s.len else 0;
            while (i > 0 and s[i - 1].fn_ == null) i -= 1;
            if (i == 0 and p.want_folded) i = s.len;
            while (i > 0) {
                i -= 1;
                if (key.items.len > 0) try key.append(p.a, ';');
                try key.appendSlice(p.a, s[i].text);
            }
            if (key.items.len > 0) (try p.entry(&p.folded, 0)).* += r.head.weight;
        }
        if (mine < s.len) {
            const path = s[mine].fn_.?.path;
            key.clearRetainingCapacity();
            try key.print(p.a, "{s}:{d}", .{ path, s[mine].line });
            const e = try p.entry(&p.lines[kind], .{ .path = path, .line = s[mine].line });
            e.weight += r.head.weight;
            e.count += r.head.count;
            const through = if (mine > inner) s[mine - 1].text else under;
            if (through.len > 0) (try e.below.getOrPutValue(p.a, through, 0)).value_ptr.* += r.head.weight;
        }
    }

    /// What `m` has for the text in `key`, which is copied only if it is new.
    fn entry(p: *Profile, m: anytype, new: @TypeOf(m.values()[0])) !*@TypeOf(m.values()[0]) {
        const e = try m.getOrPut(p.a, p.key.items);
        if (!e.found_existing) {
            e.key_ptr.* = try p.a.dupe(u8, p.key.items);
            e.value_ptr.* = new;
        }
        return e.value_ptr;
    }

    fn same(a: Frame, b: Frame) bool {
        return a.fn_ == b.fn_ and std.mem.eql(u8, a.text, b.text);
    }

    /// What the runtime was doing, in words where a name of C says little.
    fn belowName(p: *Profile, s: []const Frame) []const u8 {
        const words = [_]struct { []const u8, []const u8 }{
            .{ "sq_alloc", "malloc and free" },     .{ "sq_realloc", "malloc and free" },  .{ "sq_profile_note", "malloc and free" },
            .{ "sq_free_deep", "malloc and free" }, .{ "sq_vec_free", "malloc and free" }, .{ "sq_map_free", "malloc and free" },
            .{ "to_B", "malloc and free" },         .{ "sq_block_", "malloc and free" },   .{ "sq_str_gone", "malloc and free" },
            .{ "sq_vec_gone", "malloc and free" },  .{ "sq_map_gone", "malloc and free" }, .{ "sq_fn_gone", "malloc and free" },
            .{ "sq_handle_gone", "malloc and free" },
            .{ "sq_str_drop", "malloc and free" },  .{ "sq_vec_copy", "copying a Vec" },   .{ "sq_map_room", "growing a HashMap" },
            .{ "sq_map_", "HashMap" },              .{ "sq_hash_", "hashing" },            .{ "sq_show", "turning values to text" },
            .{ "sq_str_", "building text" },
        };
        var first: []const u8 = "";
        for (s) |f| {
            for (words) |x| if (std.mem.startsWith(u8, f.text, x[0])) return x[1];
            if (first.len == 0 and !(f.line > 0 and f.line <= p.header and std.mem.startsWith(u8, f.text, "sq_"))) first = f.text;
        }
        return first;
    }

    // ---- the report

    /// The numbers of a map's entries, the largest first.
    fn sorted(p: *Profile, m: anytype, comptime key: []const u8) ![]usize {
        const order = try p.a.alloc(usize, m.count());
        for (order, 0..) |*o, i| o.* = i;
        const V = @TypeOf(m.values()[0]);
        std.mem.sort(usize, order, @as([]const V, m.values()), struct {
            fn less(v: []const V, x: usize, y: usize) bool {
                return @field(v[x], key) > @field(v[y], key);
            }
        }.less);
        return order;
    }

    fn top(m: *const std.StringArrayHashMapUnmanaged(i64)) struct { []const u8, i64 } {
        var best: struct { []const u8, i64 } = .{ "", 0 };
        for (m.keys(), m.values()) |k, v| if (v > best[1]) {
            best = .{ k, v };
        };
        return best;
    }

    fn part(x: i64, of: i64) f64 {
        return if (of <= 0) 0 else 100 * @as(f64, @floatFromInt(x)) / @as(f64, @floatFromInt(of));
    }

    fn seconds(ns: i64) f64 {
        return @as(f64, @floatFromInt(ns)) / 1e9;
    }

    fn copySize(w: *Io.Writer, size: i64, count: i64) !void {
        try w.print("   {d} byte{s} in {d} {s}", .{ size, if (size == 1) "" else "s", count, if (count == 1) "copy" else "copies" });
    }

    /// `short` makes a path fit for people; `source` gives the text of a line.
    pub fn report(p: *Profile, w: *Io.Writer, ctx: anytype) !void {
        const cpu = p.totals[0];
        try w.print("\n{d:.2} s of processor time in {d:.2} s, {d} thread{s}, {d} samples\n", .{ p.head.cpu, p.head.end - p.head.start, p.head.threads, if (p.head.threads == 1) "" else "s", p.counts[0] });
        if (p.head.lost > 0) try w.print("The profile is incomplete. It lost {d} record{s}.\n", .{ p.head.lost, if (p.head.lost == 1) "" else "s" });
        if (cpu > 0) {
            try w.writeAll("\n   self   total  function\n");
            const order = try p.sorted(&p.fns, "self");
            for (order[0..@min(order.len, 12)]) |i| {
                const f = p.fns.keys()[i];
                const x = p.fns.values()[i];
                if (part(x.self, cpu) < 0.5) break;
                try w.print(" {d:5.1}%  {d:5.1}%  {s: <32} {s}:{d}\n", .{ part(x.self, cpu), part(x.total, cpu), f.name, ctx.short(f.path), f.line });
            }
            if (part(p.outside, cpu) >= 0.5) try w.print(" {d:5.1}%          outside the program's functions\n", .{part(p.outside, cpu)});
            try p.section(w, ctx, .cpu, "time by line, with what the standard library did for it", 10);
            if (p.below.count() > 0) {
                try w.writeAll("\nbelow the program's functions\n");
                var left: usize = 8;
                while (left > 0) : (left -= 1) {
                    const x = top(&p.below);
                    if (part(x[1], cpu) < 1) break;
                    try w.print(" {d:5.1}%  {s}\n", .{ part(x[1], cpu), x[0] });
                    p.below.getPtr(x[0]).?.* = 0;
                }
            }
        }
        if (p.totals[1] > 1 << 20) {
            try w.print("\nmemory asked for: {d:.0} MB in {d} blocks\n", .{ @as(f64, @floatFromInt(p.totals[1])) / 1048576, p.counts[1] });
            try p.section(w, ctx, .alloc, "", 5);
        }
        if (p.exact_copies) {
            try w.writeAll("\ncopy on write");
            try copySize(w, p.totals[2], p.counts[2]);
            try w.writeAll("\n");
            try p.section(w, ctx, .copy, "", 5);
            if (p.counts[2] > 0) try w.writeAll("Check which names or closures still hold the old value at these writes.\n");
        } else if (p.totals[2] > 1 << 20) {
            try w.print("\ncopied because a value was changed while something else held it: {d:.0} MB in {d} copies (sampled)\n", .{ @as(f64, @floatFromInt(p.totals[2])) / 1048576, p.counts[2] });
            try p.section(w, ctx, .copy, "", 5);
        }
        if (seconds(p.totals[3]) > 0.01 * (p.head.end - p.head.start)) {
            try w.print("\nwaiting for a `Mutex`: {d:.2} s over all threads, {d} times\n", .{ seconds(p.totals[3]), p.counts[3] });
            try p.section(w, ctx, .wait, "", 5);
        }
    }

    fn section(p: *Profile, w: *Io.Writer, ctx: anytype, kind: Kind, title: []const u8, most: usize) !void {
        const m = &p.lines[@intFromEnum(kind)];
        const order = try p.sorted(m, "weight");
        if (order.len > 0 and title.len > 0) try w.print("\n{s}\n", .{title});
        for (order[0..@min(order.len, most)]) |i| {
            const x = m.values()[i];
            const share = part(x.weight, p.totals[@intFromEnum(kind)]);
            const exact = kind == .copy and p.exact_copies;
            if (share < 1 and !exact) break;
            const where = try std.fmt.allocPrint(p.a, "{s}:{d}", .{ ctx.short(x.path), x.line });
            const b = top(&x.below);
            try w.print(" {d:5.1}%  {s: <24} {s}", .{ share, where, ctx.source(x.path, x.line) });
            if (exact) try copySize(w, x.weight, x.count);
            if (b[1] * 4 > x.weight and kind != .wait and (kind == .cpu or !std.mem.eql(u8, b[0], "malloc and free"))) try w.print("   [{s} {d:.0}%]", .{ b[0], part(b[1], x.weight) });
            try w.writeAll("\n");
        }
    }

    /// One stack in each line, from the outside in, and its microseconds: what flame graph viewers read.
    pub fn writeFolded(p: *Profile, w: *Io.Writer) !void {
        for (p.folded.keys(), p.folded.values()) |k, v| try w.print("{s} {d:.0}\n", .{ k, @as(f64, @floatFromInt(v)) * p.scale / 1000 });
    }

    pub fn json(p: *Profile, w: *Io.Writer, ctx: anytype) !void {
        var j: std.json.Stringify = .{ .writer = w, .options = .{ .whitespace = .indent_1 } };
        try j.beginObject();
        try j.objectField("seconds");
        try j.write(p.head.end - p.head.start);
        try j.objectField("cpu_seconds");
        try j.write(p.head.cpu);
        try j.objectField("threads");
        try j.write(p.head.threads);
        try j.objectField("lost_records");
        try j.write(p.head.lost);
        try j.objectField("copy_totals");
        try j.write(.{ .sampled = !p.exact_copies, .bytes = p.totals[2], .count = p.counts[2] });
        try j.objectField("functions");
        try j.beginArray();
        for (try p.sorted(&p.fns, "self")) |i| {
            const f = p.fns.keys()[i];
            const x = p.fns.values()[i];
            try j.write(.{ .name = f.name, .file = ctx.short(f.path), .line = f.line, .self = seconds(x.self) * p.scale, .total = seconds(x.total) * p.scale });
        }
        try j.endArray();
        for ([_][]const u8{ "lines", "allocations", "copies", "waits" }, 0..) |title, k| {
            try j.objectField(title);
            try j.beginArray();
            for (try p.sorted(&p.lines[k], "weight")) |i| {
                const x = p.lines[k].values()[i];
                const file = ctx.short(x.path);
                if (k == 0 or k == 3) try j.write(.{ .file = file, .line = x.line, .seconds = seconds(x.weight) * if (k == 0) p.scale else 1 }) else try j.write(.{ .file = file, .line = x.line, .bytes = x.weight, .count = x.count });
            }
            try j.endArray();
        }
        try j.endObject();
        try w.writeAll("\n");
    }
};

test "blank output for an address in atos does not shift the following frames" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const names: std.StringHashMapUnmanaged(codegen.Name) = .empty;
    var p: Profile = .{ .a = arena.allocator(), .io = std.testing.io, .names = &names, .header = 0 };
    try p.macFrames(&.{ 10, 20, 30, 40 }, "foo (in app) (/p.sq:7)\n\n\n\nbar (in app) (/p.sq:8)\nbaz (in app) (/p.sq:9)\n\n\n\n");
    try std.testing.expectEqual(@as(u32, 7), p.frames.get(10).?[0].line);
    try std.testing.expect(!p.frames.contains(20));
    const pair = p.frames.get(30).?;
    try std.testing.expectEqual(@as(usize, 2), pair.len);
    try std.testing.expectEqualStrings("bar", pair[0].text);
    try std.testing.expectEqual(@as(u32, 9), pair[1].line);
    try std.testing.expect(!p.frames.contains(40));
}
