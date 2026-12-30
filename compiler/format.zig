//! Keep line breaks. The lexer leaves comments in the gaps between tokens.
const std = @import("std");
const lex = @import("lexer.zig");
const diag = @import("diag.zig");
const Tag = lex.Tag;
const Token = lex.Token;
const Text = []const u8;
const Bytes = std.ArrayList(u8);
const Allocator = std.mem.Allocator;

fn closing(t: Tag) Tag {
    return switch (t) {
        .l_paren => .r_paren,
        .l_bracket => .r_bracket,
        .l_brace => .r_brace,
        else => .eof,
    };
}
fn closes(t: Tag) bool {
    return t == .r_brace or t == .r_bracket or t == .r_paren;
}

fn value(t: Tag) bool {
    return switch (t) {
        .ident, .int, .float, .string, .block_string, .kw_true, .kw_false, .r_brace, .r_bracket, .r_paren, .question => true,
        else => false,
    };
}

fn continuation(t: Token, prev: Tag, margin: u32, signature: bool) bool {
    return switch (t.tag) {
        .kw_requires, .kw_ensures, .arrow => true,
        .bang => signature,
        // At the statement margin these can start a variant, negation or closure.
        .dot, .minus, .pipe, .pipe_pipe => value(prev) and t.col > margin,
        .eq, .eq_eq, .bang_eq, .lt, .lt_eq, .gt, .gt_eq, .shl, .shr, .plus, .star, .slash, .percent, .amp, .amp_amp, .caret, .question_question, .plus_eq, .minus_eq, .star_eq, .slash_eq, .percent_eq, .dot_dot, .fat_arrow => true,
        else => false,
    };
}

const Role = enum { normal, prefix, open_angle, close_angle, open_pipe, close_pipe };

fn role(ts: []const Token, i: usize, operand: bool, angle: bool, pipe: bool) Role {
    return switch (ts[i].tag) {
        .bang, .tilde => .prefix,
        .minus => if (operand) .prefix else .normal,
        .pipe => if (pipe) .close_pipe else if (operand) .open_pipe else .normal,
        .lt => if ((i >= 2 and ts[i - 2].tag == .kw_fn and ts[i - 1].tag == .ident) or
            (i >= 4 and ts[i - 4].tag == .kw_fn and ts[i - 2].tag == .dot) or lex.startsTypes(ts, i)) .open_angle else .normal,
        .gt => if (angle) .close_angle else .normal,
        else => .normal,
    };
}

fn space(p: Tag, pr: Role, t: Tag, r: Role) bool {
    // Never fuse two tokens into a different operator or a float.
    if ((p == .dot and (t == .dot or t == .dot_dot or t == .int or t == .float)) or
        (p == .question and (t == .question or t == .question_question)) or
        (p == .pipe and (t == .pipe or t == .pipe_pipe)) or
        ((p == .bang or p == .minus or p == .gt) and (t == .eq or t == .eq_eq or t == .fat_arrow)) or
        (p == .minus and (t == .gt or t == .gt_eq or t == .shr)) or
        (p == .lt and (t == .lt or t == .lt_eq or t == .shl or t == .eq or t == .eq_eq or t == .fat_arrow))) return true;
    if (r == .close_angle and (p == .eq or p == .gt or p == .minus)) return true;
    if (p == .l_brace) return t != .r_brace;
    if (t == .r_brace) return true;
    if (p == .l_paren or p == .l_bracket or p == .dot or p == .dot_dot or pr == .prefix or pr == .open_pipe or pr == .open_angle) return false;
    if (r == .open_angle or r == .close_angle or r == .close_pipe) return false;
    return switch (t) {
        .comma, .colon, .semicolon, .r_paren, .r_bracket, .question => false,
        .dot, .dot_dot, .l_bracket => !value(p),
        .l_paren => p == .string or !value(p) and p != .kw_fn and pr != .close_angle,
        else => true,
    };
}

fn block(a: Allocator, out: *Bytes, raw: Text, indent: usize) !void {
    if (!std.mem.startsWith(u8, raw, "\"\"\"\n")) return out.appendSlice(a, raw);
    // As in Parser.stringParts, count the closing line even when it is empty.
    var lines = std.mem.splitScalar(u8, raw[4 .. raw.len - 3], '\n');
    var margin: usize = raw.len;
    while (lines.next()) |line| {
        const n = line.len - std.mem.trimStart(u8, line, " ").len;
        if (n < line.len or lines.peek() == null) margin = @min(margin, n);
    }
    try out.appendSlice(a, raw[0..4]);
    lines.reset();
    while (lines.next()) |line| {
        const content = line[@min(line.len, margin)..];
        if (content.len > 0 or lines.peek() == null) try out.appendNTimes(a, ' ', indent);
        try out.appendSlice(a, content);
        if (lines.peek() != null) try out.append(a, '\n');
    }
    try out.appendSlice(a, "\"\"\"");
}

fn comment(a: Allocator, out: *Bytes, raw: Text) !void {
    const body = std.mem.trimEnd(u8, raw[2..], " \t\r");
    try out.appendSlice(a, "//");
    if (body.len == 0) return;
    if (std.mem.indexOfScalar(u8, "/!~", body[0]) != null) return out.appendSlice(a, body);
    try out.append(a, ' ');
    try out.appendSlice(a, std.mem.trimStart(u8, body, " \t"));
}

const Import = struct {
    key: Text,
    line: Text,
    fn rank(path: Text) u8 {
        if (std.mem.startsWith(u8, path, "std/")) return 0;
        return if (std.mem.startsWith(u8, path, "./")) 2 else 1;
    }
    fn less(_: void, x: Import, y: Import) bool {
        if (rank(x.key) != rank(y.key)) return rank(x.key) < rank(y.key);
        return std.mem.lessThan(u8, x.key, y.key);
    }
};

// Move only a contiguous group of complete import lines. Aliases and
// trailing comments travel with the path.
fn sortImports(a: Allocator, out: *Bytes, top: usize, start: usize, paths: []const Text) !void {
    if (paths.len == 0) return;
    var lines = std.mem.splitScalar(u8, out.items[start..], '\n');
    var imports: std.ArrayList(Import) = .empty;
    var end = start;
    for (paths) |key| {
        var line = lines.next() orelse return;
        if (line.len == 0) line = lines.next() orelse return;
        if (!std.mem.startsWith(u8, line, "import ")) return;
        try imports.append(a, .{ .key = key, .line = line });
        end = start + (lines.index orelse return);
    }
    std.mem.sort(Import, imports.items, {}, Import.less);
    var sorted: Bytes = .empty;
    for (imports.items) |im| {
        try sorted.appendSlice(a, im.line);
        try sorted.append(a, '\n');
    }
    var cut = start;
    if (start > top and out.items[start - 2] == '\n' and (end == out.items.len or out.items[end] == '\n')) cut -= 1;
    out.replaceRangeAssumeCapacity(cut, end - cut, "");
    out.insertSliceAssumeCapacity(top, sorted.items);
}

fn importPath(ts: []const Token, i: usize, src: Text) ?Text {
    const path = ts[i + 1];
    if (!ts[i].first or path.tag != .string or path.first) return null;
    var next = i + 2;
    if (ts[next].tag == .kw_as) {
        if (ts[next].first or ts[next + 1].first or ts[next + 1].tag != .ident) return null;
        next += 2;
    }
    const key = src[path.start + 1 .. path.end - 1];
    if (!ts[next].first or std.mem.indexOfScalar(u8, key, '\n') != null) return null;
    return key;
}

const Frame = struct {
    margin: u32 = 0,
    indent: usize = 0,
    signature: bool = false,
    function: bool = false,
    loop: bool = false,
    inner: u32 = 0,
};

// Lexer.string recurses on strings inside interpolation. Skip them with an
// explicit stack, masking just those string bodies for the lexer.
fn stringEnd(src: Text, start: usize, stack: *std.ArrayList(u32), a: Allocator, masked: *?[]u8) !?usize {
    const triple = std.mem.startsWith(u8, src[start..], "\"\"\"");
    const quotes: usize = if (triple) 3 else 1;
    var i = start + quotes;
    var braces: u32 = 0;
    var nested = false;
    while (i < src.len) : (i += 1) {
        if (braces != 0) {
            switch (src[i]) {
                '{' => braces += 1,
                '}' => braces -= 1,
                '"' => {
                    try stack.append(a, braces);
                    braces = 0;
                    nested = true;
                },
                '\n' => braces = 0,
                '\'' => if (lex.Lexer.byteAt(src[i..])) |b| {
                    i += b.len - 1;
                },
                else => {},
            }
        } else if (src[i] == '\\') {
            i += 1;
        } else if (std.mem.startsWith(u8, src[i..], "${")) {
            braces = 1;
            i += 1;
        } else if (src[i] == '"') {
            if (stack.pop()) |saved| {
                braces = saved;
                continue;
            }
            if (triple and !std.mem.startsWith(u8, src[i..], "\"\"\"")) continue;
            if (nested) {
                if (masked.* == null) masked.* = try a.dupe(u8, src);
                @memset(masked.*.?[start + quotes .. i], ' ');
            }
            return i + quotes;
        } else if (src[i] == '\n' and (!triple or stack.items.len != 0)) return null;
    }
    return null;
}

// Diags.add scans every earlier error. Bound each run on junk input, ending
// chunks only between tokens. Offsets in the combined stream are file-relative.
fn tokenize(l: *lex.Lexer) !bool {
    const src = l.source;
    var masked: ?[]u8 = null;
    var stack: std.ArrayList(u32) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    var line: usize = 0;
    var prev: usize = 0;
    while (true) {
        while (i < src.len) {
            const c = src[i];
            if (c == '"') {
                i = try stringEnd(src, i, &stack, l.arena, &masked) orelse return false;
            } else if (c == '\'' and lex.Lexer.byteAt(src[i..]) != null) {
                i += lex.Lexer.byteAt(src[i..]).?.len;
            } else if (std.mem.startsWith(u8, src[i..], "//")) {
                i = std.mem.indexOfScalarPos(u8, src, i, '\n') orelse src.len;
            } else {
                i += 1;
                if (i - start < 1024) continue;
                // Do not cut words, decimal points, exponents or paired operators.
                if (std.ascii.isAlphanumeric(c) or c == '_') continue;
                if (c == '.') {
                    if (i < src.len and src[i] == '.') continue;
                    // A decimal point can only follow decimal digits.
                    var k = i - 1;
                    while (k > start and (std.ascii.isDigit(src[k - 1]) or src[k - 1] == '_')) k -= 1;
                    if (k != i - 1 and (k == start or !std.ascii.isAlphabetic(src[k - 1]))) continue;
                }
                if (i < src.len and std.mem.indexOfScalar(u8, "=><|&?/", src[i]) != null) continue;
                if ((c == '+' or c == '-') and (src[i - 2] == 'e' or src[i - 2] == 'E')) continue;
                break;
            }
        }
        const nt = l.tokens.items.len;
        const nc = l.comments.items.len;
        l.source = (masked orelse src)[start..i];
        l.i = 0;
        l.end = @intCast(i - start);
        try l.run();
        if (l.diags.errors != 0) return false;
        const offset: u32 = @intCast(start);
        for (l.comments.items[nc..]) |*c| {
            c.start += offset;
            c.end += offset;
        }
        for (l.tokens.items[nt..]) |*t| {
            t.start += offset;
            t.end += offset;
            if (t.tag == .eof) break;
            const nl = std.mem.lastIndexOfScalar(u8, src[prev..t.start], '\n');
            if (nl) |n| line = prev + n + 1;
            t.first = prev == 0 or nl != null;
            t.col = @intCast(t.start - line);
            prev = t.end;
        }
        if (i == src.len) return true;
        _ = l.tokens.pop();
        start = i;
    }
}

pub fn format(a: std.mem.Allocator, source: []const u8) error{OutOfMemory}!?[]const u8 {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const tmp = arena.allocator();
    var diags = diag.Diags{ .arena = tmp };
    var l = lex.Lexer{ .arena = tmp, .file = 0, .source = source, .end = @intCast(source.len), .diags = &diags };
    if (!try tokenize(&l)) return null;
    const ts = l.tokens.items;
    // Reject mismatches before a long run of openers can expand into gigabytes of spaces.
    var expected: std.ArrayList(Tag) = .empty;
    var padding: usize = 0;
    for (ts) |t| {
        if (closes(t.tag) and expected.pop() != t.tag) return null;
        if (t.first) padding += expected.items.len * 4;
        if (closing(t.tag) != .eof) try expected.append(tmp, closing(t.tag));
    }
    if (expected.items.len != 0) return null;
    if (padding > std.math.maxInt(u32)) return error.OutOfMemory;
    var stack: std.ArrayList(Frame) = .empty;
    var frame = Frame{};
    var out: Bytes = .empty;
    var prev: Tag = .eof;
    var pr: Role = .normal;
    var pipe = false;
    var angle = false;
    var ci: usize = 0;
    var end: usize = 0;
    var after_open = false;
    var after_proved = false;
    var top: usize = 0;
    var import_start: ?usize = null;
    var paths: std.ArrayList(Text) = .empty;
    var can_sort = true;
    var indent: usize = 0;
    var decl_start: usize = 0;
    var body_line: usize = 0;
    var last_multi = false;
    var line: usize = 0;
    var separators: std.ArrayList(usize) = .empty;
    for (ts, 0..) |t, i| {
        const tag = t.tag;
        if (tag == .comma and i > 0 and !t.first and closes(ts[i + 1].tag) and !ts[i + 1].first and prev != .comma and closing(prev) == .eof) continue;
        var insertion = out.items.len;
        while (ci < l.comments.items.len and l.comments.items[ci].start < t.start) : (ci += 1) {
            const c = l.comments.items[ci];
            const gap = std.mem.count(u8, source[end..c.start], "\n");
            if (gap == 0 and out.items.len != 0) {
                try out.append(tmp, ' ');
            } else {
                if (out.items.len != 0) try out.appendNTimes(tmp, '\n', if (gap > 1 and !after_open) 2 else 1);
                try out.appendNTimes(tmp, ' ', frame.indent);
            }
            try comment(tmp, &out, source[c.start..c.end]);
            if (gap == 0) insertion = out.items.len;
            after_open = false;
            end = c.end;
        }
        if (tag == .eof) break;
        const spelling = source[t.start..t.end];
        const proved = frame.function and tag == .ident and value(prev) and std.mem.eql(u8, spelling, "proved") and ts[i + 1].tag == .l_brace;
        const invariant = frame.loop and tag == .ident and value(prev) and std.mem.eql(u8, spelling, "invariant");
        const continued = proved or (t.first and (invariant or continuation(t, prev, frame.margin, frame.signature)));
        const closing_indent = frame.indent -| 4;
        const operand = !value(prev) or (t.first and !continued);
        const r = role(ts, i, operand, angle, pipe);
        if (r == .open_angle or r == .close_angle) angle = r == .open_angle;
        if (r == .open_pipe or r == .close_pipe) pipe = r == .open_pipe;
        if (closes(tag)) {
            frame = stack.pop().?;
        }
        if (t.first or proved or after_proved) {
            line += 1;
            if (!continued and !closes(tag)) frame.margin = t.col;
            indent = if (closes(tag)) closing_indent else if (continued) frame.indent + 4 else frame.indent;
            const gap = std.mem.count(u8, source[end..t.start], "\n");
            if (out.items.len != 0) try out.appendNTimes(tmp, '\n', if (gap > 1 and !after_open and !closes(tag)) 2 else 1);
            try out.appendNTimes(tmp, ' ', indent);
            if (stack.items.len == 0 and !continued and !closes(tag) and tag != .l_brace) {
                decl_start = insertion;
            }
        } else if (space(prev, pr, tag, r)) try out.append(tmp, ' ');
        if (i == 0) {
            if (tag == .kw_import) top = out.items.len else if (std.mem.lastIndexOf(u8, out.items, "\n\n")) |n| {
                top = n + 2;
            }
        }
        if (tag == .kw_import and can_sort) {
            if (importPath(ts, i, source)) |key| {
                if (import_start == null) import_start = out.items.len + separators.items.len;
                try paths.append(tmp, key);
            } else can_sort = false;
        }
        const raw = source[t.start..t.end];
        if (tag == .block_string) try block(tmp, &out, raw, indent + 4) else try out.appendSlice(tmp, raw);
        after_proved = proved;
        if (tag == .kw_fn) {
            frame.signature = true;
            frame.function = true;
        }
        if (tag == .kw_for or tag == .kw_while) {
            frame.loop = true;
            frame.inner = 0;
        }
        if (frame.loop and (tag == .kw_match or tag == .kw_if or (tag == .kw_else and ts[i + 1].tag == .l_brace))) frame.inner += 1;
        if (tag == .kw_requires or tag == .kw_ensures or tag == .arrow) frame.signature = false;
        if (stack.items.len == 0) {
            if (tag == .kw_extern or tag == .kw_const) last_multi = false;
            if (tag == .l_brace) body_line = line;
            if (tag == .r_brace) {
                const multi = line > body_line;
                if (last_multi and multi and decl_start > 0 and !std.mem.startsWith(u8, out.items[decl_start..], "\n\n")) {
                    try separators.append(tmp, decl_start);
                }
                decl_start = 0;
                last_multi = multi;
            }
        }
        after_open = closing(tag) != .eof;
        if (after_open) {
            if (tag == .l_brace) {
                frame.signature = false;
                // The braces of a `match` in a contract do not end the head of a loop.
                if (frame.inner > 0) frame.inner -= 1 else frame.loop = false;
            }
            try stack.append(tmp, frame);
            // One step however many brackets the line opens.
            frame = .{ .indent = indent + 4, .margin = ts[i + 1].col };
        }
        end = t.end;
        prev = if (invariant) .kw_requires else tag;
        pr = r;
    }
    try out.append(tmp, '\n');
    var result: Bytes = .empty;
    errdefer result.deinit(a);
    try result.ensureTotalCapacityPrecise(a, out.items.len + separators.items.len);
    var start: usize = 0;
    for (separators.items) |pos| {
        result.appendSliceAssumeCapacity(out.items[start..pos]);
        result.appendAssumeCapacity('\n');
        start = pos;
    }
    result.appendSliceAssumeCapacity(out.items[start..]);
    if (can_sort and paths.items.len > 0) try sortImports(tmp, &result, top, import_start.?, paths.items);
    return try result.toOwnedSlice(a);
}

fn readTest(a: Allocator, path: Text) !Text {
    return try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, a, .limited(16 << 20));
}

// See tests/fmt/runner.zig for the embedded run. The compiler build has no fixture dependencies.
test "layout" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const standalone = @hasDecl(@import("root"), "embedded_fixtures");
    inline for (.{ "style", "imports" }) |fixture| {
        const base = "tests/fmt/" ++ fixture;
        const input = if (standalone) @embedFile(fixture ++ "_in") else try readTest(a, base ++ ".in.sq");
        const expected = if (standalone) @embedFile(fixture ++ "_out") else try readTest(a, base ++ ".out.sq");
        try std.testing.expectEqualStrings(expected, (try format(a, input)).?);
        try std.testing.expectEqualStrings(expected, (try format(a, expected)).?);
    }
}

test "lexical errors, bracket depth and EOF" {
    const a = std.testing.allocator;
    for ([_]Text{ ")", "[)", "([)]", "{", "@", "\"", "123abc" }) |text| try std.testing.expect(try format(a, text) == null);
    const blank = (try format(a, " \n\t\n")).?;
    defer a.free(blank);
    try std.testing.expectEqualStrings("\n", blank);
    const deep = try a.alloc(u8, 100000);
    defer a.free(deep);
    @memset(deep[0..50000], '(');
    @memset(deep[50000..], ')');
    const result = (try format(a, deep)).?;
    defer a.free(result);
    try std.testing.expectEqual(deep.len + 1, result.len);
    @memset(deep, '@');
    try std.testing.expect(try format(a, deep) == null);
    for (0..20000) |i| {
        @memcpy(deep[i * 3 ..][0..3], "\"${");
        @memcpy(deep[60000 + i * 2 ..][0..2], "}\"");
    }
    // The innermost interpolation is empty. Only the lexer sees its contents.
    const nested = (try format(a, deep)).?;
    defer a.free(nested);
    try std.testing.expectEqualStrings(deep, nested[0 .. nested.len - 1]);
}

fn tokens(a: Allocator, source: Text) ![]const Token {
    var d = diag.Diags{ .arena = a };
    var l = lex.Lexer{ .arena = a, .diags = &d, .file = 0, .source = source, .end = @intCast(source.len) };
    try l.run();
    try std.testing.expectEqual(0, d.errors);
    return l.tokens.items;
}

fn roundTrip(source: Text) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const original = try tokens(a, source);
    const formatted = (try format(a, source)).?;
    try std.testing.expectEqualStrings(formatted, (try format(a, formatted)).?);
    const after = try tokens(a, formatted);
    var j: usize = 0;
    for (original) |t| {
        if (t.tag == .comma and after[j].tag != .comma) continue;
        const u = after[j];
        try std.testing.expectEqual(t.tag, u.tag);
        if (t.tag == .block_string) {
            var before: Bytes = .empty;
            var normalized: Bytes = .empty;
            try block(a, &before, source[t.start..t.end], 0);
            try block(a, &normalized, formatted[u.start..u.end], 0);
            try std.testing.expectEqualStrings(before.items, normalized.items);
        } else try std.testing.expectEqualStrings(source[t.start..t.end], formatted[u.start..u.end]);
        j += 1;
    }
    var rng = std.Random.DefaultPrng.init(1234);
    var noisy: Bytes = .empty;
    for (0..8) |_| {
        noisy.clearRetainingCapacity();
        const offset = rng.random().int(u3);
        var end: usize = 0;
        var angle = false;
        for (original, 0..) |t, i| {
            // Between a name and its types a space means something.
            const tight = angle or (t.tag == .lt and lex.startsTypes(original, i));
            if (t.tag == .lt) angle = tight;
            if (t.tag == .l_paren and i > 0 and original[i - 1].tag == .gt) angle = false;
            // Keep significant relative indentation, comments and literal contents.
            if (t.first) {
                try noisy.appendSlice(a, source[end..t.start]);
                try noisy.appendNTimes(a, ' ', offset);
            } else if (!tight) {
                if (end < t.start and std.mem.indexOfScalar(u8, "([{},:)", source[end - 1]) == null) try noisy.append(a, '\t');
                try noisy.appendNTimes(a, ' ', rng.random().int(u2));
            }
            try noisy.appendSlice(a, source[t.start..t.end]);
            end = t.end;
        }
        try std.testing.expectEqualStrings(formatted, (try format(a, noisy.items)).?);
    }
}

test "corpus token preservation, idempotence and whitespace fuzz" {
    const io = std.testing.io;
    const a = std.testing.allocator;
    for ([_]Text{ "compiler/lib/std", "tests/run" }) |path| {
        var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".sq")) continue;
            const source = try dir.readFileAlloc(io, entry.name, a, .limited(16 << 20));
            defer a.free(source);
            try roundTrip(source);
        }
    }
    const guide = try readTest(a, "docs/guide.md");
    defer a.free(guide);
    var examples = std.mem.splitSequence(u8, guide, "```squid\n");
    _ = examples.next();
    while (examples.next()) |example| try roundTrip(example[0..std.mem.indexOf(u8, example, "```").?]);
}

test "large file and comments at the edges" {
    const a = std.testing.allocator;
    const source = try a.alloc(u8, 16 << 20);
    defer a.free(source);
    @memset(source, ' ');
    @memcpy(source[source.len - 7 ..], "//hello");
    const result = (try format(a, source)).?;
    defer a.free(result);
    try std.testing.expectEqualStrings("// hello\n", result);
}

test "a continued call, then a fresh statement starting with a dot" {
    const a = std.testing.allocator;
    const input = "fn f(){\nx\n  .map(\n|x|x+1,\n)\n.none\n}\n";
    const expected = "fn f() {\n    x\n        .map(\n            |x| x + 1,\n        )\n    .none\n}\n";
    const result = (try format(a, input)).?;
    defer a.free(result);
    try std.testing.expectEqualStrings(expected, result);
    try roundTrip(input);
}
