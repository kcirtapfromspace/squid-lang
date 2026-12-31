//! Source text to tokens. Comments are kept aside for the formatter and for docs.
const std = @import("std");
const ast = @import("ast.zig");
const diag = @import("diag.zig");

pub const Tag = enum {
    eof, ident, int, float, string, block_string,
    // keywords
    kw_import, kw_as, kw_pub, kw_fn, kw_struct, kw_enum, kw_const, kw_trait, kw_impl, kw_for, kw_in,
    kw_extern, kw_trusted, kw_let, kw_mut, kw_return, kw_defer, kw_if, kw_else, kw_match, kw_while,
    kw_break, kw_continue, kw_true, kw_false, kw_requires, kw_ensures,
    // punctuation
    l_paren, r_paren, l_brace, r_brace, l_bracket, r_bracket, comma, colon, dot, dot_dot, arrow, fat_arrow,
    semicolon, eq, eq_eq, bang, bang_eq, lt, lt_eq, gt, gt_eq, shl, shr, plus, minus, star, slash, percent,
    amp, amp_amp, pipe, pipe_pipe, caret, tilde, question, question_question,
    plus_eq, minus_eq, star_eq, slash_eq, percent_eq,
};

pub const Token = struct {
    tag: Tag,
    start: u32,
    end: u32,
    /// The first token on its line, and how far in it is.
    first: bool,
    col: u32,
};

pub const Comment = struct { start: u32, end: u32, doc: bool };

const keywords = std.StaticStringMap(Tag).initComptime(.{
    .{ "import", .kw_import }, .{ "as", .kw_as },           .{ "pub", .kw_pub },         .{ "fn", .kw_fn },
    .{ "struct", .kw_struct }, .{ "enum", .kw_enum },       .{ "const", .kw_const },     .{ "trait", .kw_trait },
    .{ "impl", .kw_impl },     .{ "for", .kw_for },         .{ "in", .kw_in },
    .{ "extern", .kw_extern }, .{ "trusted", .kw_trusted }, .{ "let", .kw_let },
    .{ "mut", .kw_mut },       .{ "return", .kw_return },   .{ "defer", .kw_defer },     .{ "if", .kw_if },
    .{ "else", .kw_else },     .{ "match", .kw_match },     .{ "while", .kw_while },     .{ "break", .kw_break },
    .{ "continue", .kw_continue }, .{ "true", .kw_true },   .{ "false", .kw_false },     .{ "requires", .kw_requires },
    .{ "ensures", .kw_ensures },
});

/// Whether the `<` at `at` opens types, as in `json.decode<Config>(text)`: it touches the name before it,
/// only what can be in a type follows, and `>` touches the parenthesis.
pub fn startsTypes(tokens: []const Token, at: usize) bool {
    if (at == 0 or tokens[at - 1].tag != .ident or tokens[at - 1].end != tokens[at].start) return false;
    var i = at + 1;
    var depth: u32 = 0;
    while (i + 1 < tokens.len) : (i += 1) switch (tokens[i].tag) {
        .ident, .dot, .comma, .kw_fn, .kw_mut, .arrow, .bang, .semicolon => {},
        .l_paren, .l_bracket => depth += 1,
        // `[T; 4]`, `[T; N]`, `[T; sizes.N]`, and not `xs[i]`.
        .int => if (tokens[i - 1].tag != .semicolon) return false,
        .r_bracket => {
            if (depth == 0 or tokens[i - 2].tag != .semicolon and !(tokens[i - 2].tag == .dot and tokens[i - 4].tag == .semicolon)) return false;
            depth -= 1;
        },
        .r_paren => {
            if (depth == 0) return false;
            depth -= 1;
        },
        .gt => return depth == 0 and i > at + 1 and tokens[i + 1].tag == .l_paren and tokens[i + 1].start == tokens[i].end,
        else => return false,
    };
    return false;
}

pub const Lexer = struct {
    arena: std.mem.Allocator,
    source: []const u8,
    file: u32,
    diags: *diag.Diags,
    /// A string did not end.
    torn: bool = false,
    i: u32 = 0,
    end: u32,
    tokens: std.ArrayList(Token) = .empty,
    comments: std.ArrayList(Comment) = .empty,
    /// How many strings we are inside of.
    depth: u32 = 0,

    pub fn run(l: *Lexer) !void {
        var line_start: u32 = l.i;
        while (line_start > 0 and l.source[line_start - 1] != '\n') line_start -= 1;
        var first = line_start == l.i;
        while (true) {
            while (l.i < l.end) : (l.i += 1) switch (l.source[l.i]) {
                ' ', '\t', '\r' => {},
                '\n' => {
                    first = true;
                    line_start = l.i + 1;
                },
                else => break,
            };
            if (l.i >= l.end) break;
            const start = l.i;
            if (l.at("//")) {
                while (l.i < l.end and l.source[l.i] != '\n') l.i += 1;
                const doc = std.mem.startsWith(u8, l.source[start..l.i], "///") and !std.mem.startsWith(u8, l.source[start..l.i], "////");
                try l.comments.append(l.arena, .{ .start = start, .end = l.i, .doc = doc });
                continue;
            }
            const tag = l.next() orelse {
                l.i += 1;
                while (l.i < l.end and l.source[l.i] & 0xC0 == 0x80) l.i += 1;
                l.diags.err("LEX_BAD_CHARACTER", .{ .file = l.file, .start = start, .end = l.i }, "`{s}` is not part of the language{s}", .{ l.source[start..l.i], if (l.source[start] == '\'') "; strings take double quotes, and `'a'` is the number of one ASCII character" else "" });
                continue;
            };
            try l.tokens.append(l.arena, .{ .tag = tag, .start = start, .end = l.i, .first = first, .col = start - line_start });
            first = false;
        }
        try l.tokens.append(l.arena, .{ .tag = .eof, .start = l.end, .end = l.end, .first = true, .col = 0 });
    }

    fn at(l: *Lexer, s: []const u8) bool {
        return std.mem.startsWith(u8, l.source[l.i..l.end], s);
    }

    fn next(l: *Lexer) ?Tag {
        const c = l.source[l.i];
        switch (c) {
            'a'...'z', 'A'...'Z', '_' => {
                const start = l.i;
                while (l.i < l.end and isWord(l.source[l.i])) l.i += 1;
                return keywords.get(l.source[start..l.i]) orelse .ident;
            },
            '0'...'9' => return l.number(),
            '"' => {
                if (l.at("\"\"\"")) {
                    const start = l.i;
                    l.i += 3;
                    while (l.i < l.end and !l.at("\"\"\"")) _ = l.skipStringPiece();
                    if (l.i >= l.end) return l.unclosed(start, .block_string);
                    l.i += 3;
                    return .block_string;
                }
                return l.string();
            },
            '\'' => if (byteAt(l.source[l.i..l.end])) |b| {
                l.i += b.len;
                return .int;
            },
            else => {},
        }
        const table = [_]struct { []const u8, Tag }{
            .{ "..", .dot_dot },   .{ "->", .arrow },     .{ "=>", .fat_arrow }, .{ "==", .eq_eq },   .{ "!=", .bang_eq },
            .{ "<=", .lt_eq },     .{ ">=", .gt_eq },     .{ "<<", .shl },       .{ ">>", .shr },     .{ "&&", .amp_amp },
            .{ "||", .pipe_pipe }, .{ "??", .question_question }, .{ "+=", .plus_eq }, .{ "-=", .minus_eq }, .{ "*=", .star_eq },
            .{ "/=", .slash_eq },  .{ "%=", .percent_eq }, .{ "(", .l_paren },   .{ ")", .r_paren },  .{ "{", .l_brace },
            .{ "}", .r_brace },    .{ "[", .l_bracket },  .{ "]", .r_bracket },  .{ ",", .comma },    .{ ":", .colon },
            .{ ".", .dot },        .{ ";", .semicolon },  .{ "=", .eq },         .{ "!", .bang },     .{ "<", .lt },
            .{ ">", .gt },         .{ "+", .plus },       .{ "-", .minus },      .{ "*", .star },     .{ "/", .slash },
            .{ "%", .percent },    .{ "&", .amp },        .{ "|", .pipe },       .{ "^", .caret },    .{ "~", .tilde },
            .{ "?", .question },
        };
        for (table) |t| if (l.at(t[0])) {
            l.i += @intCast(t[0].len);
            return t[1];
        };
        return null;
    }

    pub const Byte = struct { value: u8, len: u32 };

    /// `'a'` or `'\n'` at the start of `s`: another way to write a number.
    pub fn byteAt(s: []const u8) ?Byte {
        if (s.len < 3 or s[0] != '\'' or s[1] == '\n' or s[1] == '\'' or s[1] >= 0x80) return null;
        if (s[1] != '\\') return if (s[2] == '\'') .{ .value = s[1], .len = 3 } else null;
        if (s.len < 4 or s[3] != '\'') return null;
        return .{ .len = 4, .value = switch (s[2]) {
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            '0' => 0,
            '\\', '\'' => s[2],
            else => return null,
        } };
    }

    fn isWord(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_';
    }

    fn number(l: *Lexer) Tag {
        const start = l.i;
        if (l.at("0x") or l.at("0b")) {
            l.i += 2;
            while (l.i < l.end and isWord(l.source[l.i])) l.i += 1;
            return .int;
        }
        const digits = struct {
            fn skip(x: *Lexer) void {
                while (x.i < x.end and (std.ascii.isDigit(x.source[x.i]) or x.source[x.i] == '_')) x.i += 1;
            }
        };
        digits.skip(l);
        var tag: Tag = .int;
        if (l.i + 1 < l.end and l.source[l.i] == '.' and std.ascii.isDigit(l.source[l.i + 1])) {
            tag = .float;
            l.i += 1;
            digits.skip(l);
        }
        if (l.i < l.end and (l.source[l.i] == 'e' or l.source[l.i] == 'E')) {
            const save = l.i;
            l.i += 1;
            if (l.i < l.end and (l.source[l.i] == '-' or l.source[l.i] == '+')) l.i += 1;
            if (l.i < l.end and std.ascii.isDigit(l.source[l.i])) {
                tag = .float;
                digits.skip(l);
            } else l.i = save;
        }
        if (l.i < l.end and isWord(l.source[l.i])) {
            while (l.i < l.end and isWord(l.source[l.i])) l.i += 1;
            l.diags.err("LEX_BAD_NUMBER", .{ .file = l.file, .start = start, .end = l.i }, "`{s}` is not a number; a literal has no type suffix, it takes the type its context wants", .{l.source[start..l.i]});
        }
        return tag;
    }

    fn unclosed(l: *Lexer, start: u32, tag: Tag) Tag {
        l.torn = true;
        l.diags.err("LEX_UNCLOSED_STRING", .{ .file = l.file, .start = start, .end = start + 1 }, "this string is never closed{s}", .{if (std.mem.startsWith(u8, l.source[start..], "\"\"\"")) "" else "; text over several lines goes between `\"\"\"`"});
        return tag;
    }

    fn string(l: *Lexer) Tag {
        const start = l.i;
        l.depth += 1;
        defer l.depth -= 1;
        if (l.depth > 16) {
            l.diags.err("LEX_TOO_DEEP", .{ .file = l.file, .start = start, .end = start + 1 }, "strings are inside each other 16 deep; give the inner ones names with `let`", .{});
            l.i = l.end;
            return .string;
        }
        l.i += 1;
        while (l.i < l.end) {
            switch (l.source[l.i]) {
                '"' => {
                    l.i += 1;
                    return .string;
                },
                '\n' => return l.unclosed(start, .string),
                else => _ = l.skipStringPiece(),
            }
        }
        return l.unclosed(start, .string);
    }

    /// One character, one escape, or one whole `${...}`, which may hold strings itself. False if that
    /// is not closed.
    pub fn skipStringPiece(l: *Lexer) bool {
        if (l.source[l.i] == '\\') {
            l.i = @min(l.i + 2, l.end);
        } else if (l.at("${")) {
            l.i += 2;
            var depth: u32 = 1;
            while (l.i < l.end and depth > 0) switch (l.source[l.i]) {
                '{' => {
                    depth += 1;
                    l.i += 1;
                },
                '}' => {
                    depth -= 1;
                    l.i += 1;
                },
                '"' => _ = l.string(),
                '\n' => return false,
                '\'' => l.i += if (byteAt(l.source[l.i..l.end])) |b| b.len else 1,
                else => l.i += 1,
            };
            return depth == 0;
        } else l.i += 1;
        return true;
    }
};
