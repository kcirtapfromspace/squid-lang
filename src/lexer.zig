const std = @import("std");
const token = @import("token.zig");

const Token = token.Token;
const TokenKind = token.TokenKind;
const Span = token.Span;
const Comment = token.Comment;
const LexError = token.LexError;
const Allocator = std.mem.Allocator;

pub const LexResult = struct {
    tokens: []Token,
    comments: []Comment,
    errors: []LexError,

    pub fn deinit(self: *LexResult, allocator: Allocator) void {
        allocator.free(self.tokens);
        allocator.free(self.comments);
        allocator.free(self.errors);
        self.* = undefined;
    }
};

const keywords = std.StaticStringMap(TokenKind).initComptime(.{
    .{ "extern", .kw_extern },
    .{ "fn", .kw_fn },
    .{ "enum", .kw_enum },
    .{ "trait", .kw_trait },
    .{ "impl", .kw_impl },
    .{ "for", .kw_for },
    .{ "from", .kw_from },
    .{ "import", .kw_import },
    .{ "let", .kw_let },
    .{ "return", .kw_return },
    .{ "defer", .kw_defer },
    .{ "if", .kw_if },
    .{ "else", .kw_else },
    .{ "match", .kw_match },
    .{ "while", .kw_while },
    .{ "true", .kw_true },
    .{ "false", .kw_false },
    .{ "requires", .kw_requires },
    .{ "ensures", .kw_ensures },
    .{ "result", .kw_result },
});

pub fn tokenize(allocator: Allocator, source: []const u8) Allocator.Error!LexResult {
    if (source.len > std.math.maxInt(u32)) {
        const errs = try allocator.alloc(LexError, 1);
        errdefer allocator.free(errs);
        errs[0] = .{ .kind = .source_too_large, .span = .{ .start = 0, .end = 0 } };
        const empty_tokens = try allocator.alloc(Token, 0);
        errdefer allocator.free(empty_tokens);
        const empty_comments = try allocator.alloc(Comment, 0);
        return .{ .tokens = empty_tokens, .comments = empty_comments, .errors = errs };
    }

    var tokens: std.ArrayList(Token) = .empty;
    errdefer tokens.deinit(allocator);
    var comments: std.ArrayList(Comment) = .empty;
    errdefer comments.deinit(allocator);
    var errors: std.ArrayList(LexError) = .empty;
    errdefer errors.deinit(allocator);

    var i: usize = 0;
    while (i < source.len) {
        const c = source[i];

        if (c == ' ' or c == '\t') {
            i += 1;
            continue;
        }

        if (c == '\n') {
            try tokens.append(allocator, .{
                .kind = .newline,
                .span = span(i, i + 1),
            });
            i += 1;
            continue;
        }
        if (c == '\r') {
            const start = i;
            i += 1;
            if (i < source.len and source[i] == '\n') i += 1;
            try tokens.append(allocator, .{
                .kind = .newline,
                .span = span(start, i),
            });
            continue;
        }

        if (c == '/' and i + 1 < source.len and source[i + 1] == '/') {
            const start = i;
            while (i < source.len and source[i] != '\n' and source[i] != '\r') i += 1;
            try comments.append(allocator, .{ .span = span(start, i) });
            continue;
        }

        if (c == '-' and i + 1 < source.len and source[i + 1] == '>') {
            try tokens.append(allocator, .{ .kind = .arrow, .span = span(i, i + 2) });
            i += 2;
            continue;
        }
        if (c == '=' and i + 1 < source.len and source[i + 1] == '>') {
            try tokens.append(allocator, .{ .kind = .fat_arrow, .span = span(i, i + 2) });
            i += 2;
            continue;
        }
        if (c == '!' and i + 1 < source.len and source[i + 1] == '=') {
            try tokens.append(allocator, .{ .kind = .bangeq, .span = span(i, i + 2) });
            i += 2;
            continue;
        }
        if (c == '=' and i + 1 < source.len and source[i + 1] == '=') {
            try tokens.append(allocator, .{ .kind = .eqeq, .span = span(i, i + 2) });
            i += 2;
            continue;
        }
        if (c == '<' and i + 1 < source.len and source[i + 1] == '=') {
            try tokens.append(allocator, .{ .kind = .lteq, .span = span(i, i + 2) });
            i += 2;
            continue;
        }
        if (c == '<' and i + 1 < source.len and source[i + 1] == '<') {
            try tokens.append(allocator, .{ .kind = .lshift, .span = span(i, i + 2) });
            i += 2;
            continue;
        }
        if (c == '>' and i + 2 < source.len and source[i + 1] == '>' and source[i + 2] == '>') {
            try tokens.append(allocator, .{ .kind = .rshift_logical, .span = span(i, i + 3) });
            i += 3;
            continue;
        }
        if (c == '>' and i + 1 < source.len and source[i + 1] == '=') {
            try tokens.append(allocator, .{ .kind = .gteq, .span = span(i, i + 2) });
            i += 2;
            continue;
        }
        if (c == '>' and i + 1 < source.len and source[i + 1] == '>') {
            try tokens.append(allocator, .{ .kind = .rshift, .span = span(i, i + 2) });
            i += 2;
            continue;
        }
        if (c == ':' and i + 1 < source.len and source[i + 1] == ':') {
            try tokens.append(allocator, .{ .kind = .colon_colon, .span = span(i, i + 2) });
            i += 2;
            continue;
        }

        const single: ?TokenKind = switch (c) {
            '(' => .lparen,
            ')' => .rparen,
            '{' => .lbrace,
            '}' => .rbrace,
            ',' => .comma,
            ':' => .colon,
            '.' => .dot,
            '!' => .bang,
            '=' => .eq,
            '<' => .lt,
            '>' => .gt,
            '+' => .plus,
            '-' => .minus,
            '*' => .star,
            '/' => .slash,
            '%' => .percent,
            '&' => .amp,
            '|' => .pipe,
            '^' => .caret,
            '~' => .tilde,
            else => null,
        };
        if (single) |kind| {
            try tokens.append(allocator, .{ .kind = kind, .span = span(i, i + 1) });
            i += 1;
            continue;
        }

        if (c == '"') {
            const start = i;
            i += 1;
            var terminated = false;
            while (i < source.len) {
                const ch = source[i];
                if (ch == '\\') {
                    if (i + 1 >= source.len) break;
                    const esc = source[i + 1];
                    if (esc != '\\' and esc != '"' and esc != 'n' and esc != 't') {
                        try errors.append(allocator, .{
                            .kind = .invalid_escape,
                            .span = span(i, i + 2),
                        });
                    }
                    i += 2;
                    continue;
                }
                if (ch == '"') {
                    i += 1;
                    terminated = true;
                    break;
                }
                if (ch == '\n' or ch == '\r') break;
                i += 1;
            }
            if (!terminated) {
                try errors.append(allocator, .{
                    .kind = .unterminated_string,
                    .span = span(start, i),
                });
            }
            try tokens.append(allocator, .{ .kind = .str_lit, .span = span(start, i) });
            continue;
        }

        if (isDigit(c)) {
            const start = i;
            while (i < source.len and isDigit(source[i])) i += 1;

            var kind: TokenKind = .int_lit;
            if (i < source.len and source[i] == '.' and i + 1 < source.len and isDigit(source[i + 1])) {
                i += 1;
                while (i < source.len and isDigit(source[i])) i += 1;
                kind = .float_lit;
            }
            if (i < source.len and (source[i] == 'e' or source[i] == 'E')) {
                var j = i + 1;
                if (j < source.len and (source[j] == '+' or source[j] == '-')) j += 1;
                if (j < source.len and isDigit(source[j])) {
                    i = j + 1;
                    while (i < source.len and isDigit(source[i])) i += 1;
                    kind = .float_lit;
                }
            }

            if (kind == .int_lit and i < source.len and source[i] == 'u') {
                i += 1;
                kind = .int_lit_unsigned;
            }
            try tokens.append(allocator, .{ .kind = kind, .span = span(start, i) });
            continue;
        }

        if (isIdentStart(c)) {
            const start = i;
            while (i < source.len and isIdentCont(source[i])) i += 1;
            const text = source[start..i];
            const kind = keywords.get(text) orelse .ident;
            try tokens.append(allocator, .{ .kind = kind, .span = span(start, i) });
            continue;
        }

        try errors.append(allocator, .{
            .kind = .invalid_char,
            .span = span(i, i + 1),
        });
        i += 1;
    }

    try tokens.append(allocator, .{
        .kind = .eof,
        .span = span(source.len, source.len),
    });

    const tokens_slice = try tokens.toOwnedSlice(allocator);
    errdefer allocator.free(tokens_slice);
    const comments_slice = try comments.toOwnedSlice(allocator);
    errdefer allocator.free(comments_slice);
    const errors_slice = try errors.toOwnedSlice(allocator);
    return .{ .tokens = tokens_slice, .comments = comments_slice, .errors = errors_slice };
}

fn span(start: usize, end: usize) Span {
    return .{ .start = @intCast(start), .end = @intCast(end) };
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isIdentStart(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_';
}

fn isIdentCont(c: u8) bool {
    return isIdentStart(c) or isDigit(c);
}
