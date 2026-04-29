const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

fn lex(source: []const u8) !squid.LexResult {
    return squid.tokenize(testing.allocator, source);
}

fn freeResult(r: squid.LexResult) void {
    testing.allocator.free(r.tokens);
    testing.allocator.free(r.errors);
}

test "empty source emits only eof" {
    const r = try lex("");
    defer freeResult(r);
    try testing.expectEqual(@as(usize, 1), r.tokens.len);
    try testing.expectEqual(squid.TokenKind.eof, r.tokens[0].kind);
    try testing.expectEqual(@as(usize, 0), r.errors.len);
}

test "single keywords and idents" {
    const src = "fn let return if else while true false foo _bar baz123";
    const r = try lex(src);
    defer freeResult(r);

    const expected = [_]squid.TokenKind{
        .kw_fn,    .kw_let, .kw_return, .kw_if, .kw_else, .kw_while,
        .kw_true,  .kw_false, .ident,   .ident, .ident,   .eof,
    };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "punctuation and operators" {
    const src = "(){}, : . -> ! = == != < <= > >= + -";
    const r = try lex(src);
    defer freeResult(r);

    const expected = [_]squid.TokenKind{
        .lparen, .rparen, .lbrace, .rbrace, .comma, .colon, .dot, .arrow,
        .bang,   .eq,     .eqeq,   .bangeq, .lt,    .lteq,  .gt,  .gteq,
        .plus,   .minus,  .eof,
    };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "effect bang has no whitespace from following ident" {
    // This exact form appears in SQUID.md and must lex as bang + ident.
    const src = "!net";
    const r = try lex(src);
    defer freeResult(r);
    try testing.expectEqual(@as(usize, 3), r.tokens.len); // bang, ident, eof
    try testing.expectEqual(squid.TokenKind.bang, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.ident, r.tokens[1].kind);
    try testing.expectEqualStrings("net", src[r.tokens[1].span.start..r.tokens[1].span.end]);
}

test "newlines tokenize and CRLF normalizes to one newline" {
    const src = "a\nb\r\nc\rd";
    const r = try lex(src);
    defer freeResult(r);

    const expected = [_]squid.TokenKind{
        .ident, .newline, .ident, .newline, .ident, .newline, .ident, .eof,
    };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "int literals" {
    const src = "0 42 1234567890";
    const r = try lex(src);
    defer freeResult(r);
    try testing.expectEqual(squid.TokenKind.int_lit, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.int_lit, r.tokens[1].kind);
    try testing.expectEqual(squid.TokenKind.int_lit, r.tokens[2].kind);
    try testing.expectEqualStrings("1234567890", src[r.tokens[2].span.start..r.tokens[2].span.end]);
}

test "string literal with allowed escapes" {
    const src = "\"hello\\n\\t\\\"\\\\world\"";
    const r = try lex(src);
    defer freeResult(r);
    try testing.expectEqual(@as(usize, 0), r.errors.len);
    try testing.expectEqual(squid.TokenKind.str_lit, r.tokens[0].kind);
}

test "string literal with invalid escape reports error but still produces token" {
    const src = "\"bad\\xescape\"";
    const r = try lex(src);
    defer freeResult(r);
    try testing.expectEqual(squid.TokenKind.str_lit, r.tokens[0].kind);
    try testing.expect(r.errors.len >= 1);
    try testing.expectEqual(squid.LexErrorKind.invalid_escape, r.errors[0].kind);
}

test "unterminated string reports error" {
    const src = "\"never closes";
    const r = try lex(src);
    defer freeResult(r);
    try testing.expectEqual(@as(usize, 1), r.errors.len);
    try testing.expectEqual(squid.LexErrorKind.unterminated_string, r.errors[0].kind);
}

test "line comment skipped to end of line" {
    const src = "fn // a comment\nlet";
    const r = try lex(src);
    defer freeResult(r);
    const expected = [_]squid.TokenKind{ .kw_fn, .newline, .kw_let, .eof };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "spans round-trip the source slice" {
    const src = "fn fetch(url: str) !net";
    const r = try lex(src);
    defer freeResult(r);
    // Find the ident `fetch` (second token)
    try testing.expectEqual(squid.TokenKind.kw_fn, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.ident, r.tokens[1].kind);
    try testing.expectEqualStrings("fetch", src[r.tokens[1].span.start..r.tokens[1].span.end]);
}

test "invalid char reports error and continues" {
    const src = "let @ x";
    const r = try lex(src);
    defer freeResult(r);
    try testing.expectEqual(@as(usize, 1), r.errors.len);
    try testing.expectEqual(squid.LexErrorKind.invalid_char, r.errors[0].kind);
    // Still got `let`, `x`, `eof`
    try testing.expectEqual(squid.TokenKind.kw_let, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.ident, r.tokens[1].kind);
    try testing.expectEqual(squid.TokenKind.eof, r.tokens[2].kind);
}

test "tokenizes the SQUID.md fetch example" {
    const src =
        \\fn fetch(url: str) !net -> bytes {
        \\    let resp = http.get(url)
        \\    return resp.body
        \\}
    ;
    const r = try lex(src);
    defer freeResult(r);
    try testing.expectEqual(@as(usize, 0), r.errors.len);
    // Should start with fn ident lparen ident colon ident rparen bang ident arrow ident lbrace newline...
    try testing.expectEqual(squid.TokenKind.kw_fn, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.ident, r.tokens[1].kind); // fetch
    try testing.expectEqual(squid.TokenKind.lparen, r.tokens[2].kind);
}
