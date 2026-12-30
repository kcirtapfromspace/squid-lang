// PCRE2's byte API, also used by the C row. Patterns all consume at least one byte.
const std = @import("std");
const Code = opaque {};
const Match = opaque {};
extern fn pcre2_compile_8([*]const u8, usize, u32, *c_int, *usize, ?*anyopaque) ?*Code;
extern fn pcre2_code_free_8(*Code) void;
extern fn pcre2_match_data_create_from_pattern_8(*Code, ?*anyopaque) ?*Match;
extern fn pcre2_match_data_free_8(*Match) void;
extern fn pcre2_match_8(*Code, [*]const u8, usize, usize, u32, *Match, ?*anyopaque) c_int;
extern fn pcre2_get_ovector_pointer_8(*Match) *const [2]usize;

fn scan(text: []const u8, pattern: []const u8, replacement: ?[]const u8, out: *std.Io.Writer) !usize {
    var err: c_int = undefined;
    var offset: usize = undefined;
    const code = pcre2_compile_8(pattern.ptr, pattern.len, 0, &err, &offset, null) orelse return error.InvalidPattern;
    defer pcre2_code_free_8(code);
    const m = pcre2_match_data_create_from_pattern_8(code, null) orelse return error.OutOfMemory;
    defer pcre2_match_data_free_8(m);
    var pos: usize = 0;
    var hits: usize = 0;
    while (pos < text.len) {
        const rc = pcre2_match_8(code, text.ptr, text.len, pos, 0, m, null);
        if (rc == -1) break;
        if (rc <= 0) return error.MatchFailed;
        const span = pcre2_get_ovector_pointer_8(m);
        if (replacement) |r| {
            try out.writeAll(text[pos..span[0]]);
            try out.writeAll(r);
        }
        pos = span[1];
        hits += 1;
    }
    if (replacement != null) try out.writeAll(text[pos..]);
    return hits;
}

fn replace(text: []const u8, pattern: []const u8, r: []const u8, alloc: std.mem.Allocator) ![]const u8 {
    var out = std.Io.Writer.Allocating.init(alloc);
    _ = try scan(text, pattern, r, &out.writer);
    return out.written();
}

fn solve(data: []const u8, alloc: std.mem.Allocator, out: *std.Io.Writer) !void {
    var seq = try replace(data, ">.*\n|\n", "", alloc);
    const clean = seq.len;
    const patterns = [_][]const u8{
        "agggtaaa|tttaccct",         "[cgt]gggtaaa|tttaccc[acg]", "a[act]ggtaaa|tttacc[agt]t",
        "ag[act]gtaaa|tttac[agt]ct", "agg[act]taaa|ttta[agt]cct", "aggg[acg]aaa|ttt[cgt]ccct",
        "agggt[cgt]aa|tt[acg]accct", "agggta[cgt]a|t[acg]taccct", "agggtaa[cgt]|[acg]ttaccct",
    };
    for (patterns) |p| try out.print("{s} {d}\n", .{ p, try scan(seq, p, null, out) });
    seq = try replace(seq, "tHa[Nt]", "<4>", alloc);
    seq = try replace(seq, "aND|caN|Ha[DS]|WaS", "<3>", alloc);
    seq = try replace(seq, "a[NSt]|BY", "<2>", alloc);
    seq = try replace(seq, "<[^>]*>", "|", alloc);
    seq = try replace(seq, "[|][^|]+[|]", "-", alloc);
    try out.print("\n{d}\n{d}\n{d}\n", .{ data.len, clean, seq.len });
}

pub fn main(init: std.process.Init) !void {
    try @import("stream.zig").run(init, solve);
}
