const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

fn lex(source: []const u8) !squid.LexResult {
    return squid.tokenize(testing.allocator, source);
}

test "empty source emits only eof and frees cleanly via deinit" {
    var r = try lex("");
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), r.tokens.len);
    try testing.expectEqual(squid.TokenKind.eof, r.tokens[0].kind);
    try testing.expectEqual(@as(usize, 0), r.comments.len);
    try testing.expectEqual(@as(usize, 0), r.errors.len);
}

test "single keywords and idents" {
    const src = "fn let return if else while import trait impl for true false Self foo _bar baz123";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    const expected = [_]squid.TokenKind{
        .kw_fn,     .kw_let,   .kw_return, .kw_if,  .kw_else, .kw_while,
        .kw_import, .kw_trait, .kw_impl,   .kw_for, .kw_true, .kw_false,
        .ident,     .ident,    .ident,     .ident,  .eof,
    };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "import path tokenizes as keyword string eof" {
    const src = "import \"./parser\"";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 3), r.tokens.len);
    try testing.expectEqual(squid.TokenKind.kw_import, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.str_lit, r.tokens[1].kind);
    try testing.expectEqual(squid.TokenKind.eof, r.tokens[2].kind);
    try testing.expectEqualStrings("import", src[r.tokens[0].span.start..r.tokens[0].span.end]);
    try testing.expectEqualStrings("\"./parser\"", src[r.tokens[1].span.start..r.tokens[1].span.end]);
    try testing.expectEqualStrings("./parser", src[r.tokens[1].span.start + 1 .. r.tokens[1].span.end - 1]);
}

test "contract words are reserved keywords" {
    const src = "requires ensures result";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    const expected = [_]squid.TokenKind{ .kw_requires, .kw_ensures, .kw_result, .eof };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "defer is a reserved keyword" {
    var r = try lex("defer deferred");
    defer r.deinit(testing.allocator);

    const expected = [_]squid.TokenKind{ .kw_defer, .ident, .eof };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "punctuation and operators" {
    const src = "(){}, : :: . -> ! = == != < <= << > >= >> >>> + - * / % & | ^ ~";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    const expected = [_]squid.TokenKind{
        .lparen,  .rparen, .lbrace, .rbrace,         .comma,  .colon, .colon_colon, .dot,
        .arrow,   .bang,   .eq,     .eqeq,           .bangeq, .lt,    .lteq,        .lshift,
        .gt,      .gteq,   .rshift, .rshift_logical, .plus,   .minus, .star,        .slash,
        .percent, .amp,    .pipe,   .caret,          .tilde,  .eof,
    };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "colon_colon tokenizes greedily before colon" {
    const src = ":: : :::";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    const expected = [_]squid.TokenKind{ .colon_colon, .colon, .colon_colon, .colon, .eof };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "slash token does not steal line comments" {
    const src = "/ // comment\n/";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    const expected = [_]squid.TokenKind{ .slash, .newline, .slash, .eof };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
    try testing.expectEqual(@as(usize, 1), r.comments.len);
    try testing.expectEqualStrings("// comment", src[r.comments[0].span.start..r.comments[0].span.end]);
}

test "phase 13 operator token spans" {
    const src = "* / % & | ^ << >> ~";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    const expected_text = [_][]const u8{ "*", "/", "%", "&", "|", "^", "<<", ">>", "~" };
    try testing.expectEqual(expected_text.len + 1, r.tokens.len);
    for (expected_text, 0..) |text, idx| {
        const token = r.tokens[idx];
        try testing.expectEqualStrings(text, src[token.span.start..token.span.end]);
    }
}

test "effect bang has no whitespace from following ident" {
    const src = "!net";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), r.tokens.len);
    try testing.expectEqual(squid.TokenKind.bang, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.ident, r.tokens[1].kind);
    try testing.expectEqualStrings("net", src[r.tokens[1].span.start..r.tokens[1].span.end]);
}

test "newlines tokenize and CRLF normalizes to one newline" {
    const src = "a\nb\r\nc\rd";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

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
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(squid.TokenKind.int_lit, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.int_lit, r.tokens[1].kind);
    try testing.expectEqual(squid.TokenKind.int_lit, r.tokens[2].kind);
    try testing.expectEqualStrings("1234567890", src[r.tokens[2].span.start..r.tokens[2].span.end]);
}

test "unsigned int literals use distinct token and include suffix span" {
    const src = "0u 42u 18446744073709551615u";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(squid.TokenKind.int_lit_unsigned, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.int_lit_unsigned, r.tokens[1].kind);
    try testing.expectEqual(squid.TokenKind.int_lit_unsigned, r.tokens[2].kind);
    try testing.expectEqualStrings("18446744073709551615u", src[r.tokens[2].span.start..r.tokens[2].span.end]);
}

test "float literals accept decimal and exponent forms" {
    const src = "1.5 1e3 1.5e-3 2E+4";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), r.errors.len);
    const expected = [_][]const u8{ "1.5", "1e3", "1.5e-3", "2E+4" };
    for (expected, 0..) |text, idx| {
        try testing.expectEqual(squid.TokenKind.float_lit, r.tokens[idx].kind);
        try testing.expectEqualStrings(text, src[r.tokens[idx].span.start..r.tokens[idx].span.end]);
    }
    try testing.expectEqual(squid.TokenKind.eof, r.tokens[expected.len].kind);
}

test "invalid float spellings do not form float tokens" {
    const src = ".5 5. 1e";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), r.errors.len);

    const expected = [_]squid.TokenKind{
        .dot,     .int_lit,
        .int_lit, .dot,
        .int_lit, .ident,
        .eof,
    };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "logical right shift tokenizes greedily before arithmetic right shift" {
    const src = ">>> >> >>>>";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    const expected = [_]squid.TokenKind{ .rshift_logical, .rshift, .rshift_logical, .gt, .eof };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "string literal with allowed escapes" {
    const src = "\"hello\\n\\t\\\"\\\\world\"";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), r.errors.len);
    try testing.expectEqual(squid.TokenKind.str_lit, r.tokens[0].kind);
}

test "string literal with invalid escape reports error but still produces token" {
    const src = "\"bad\\xescape\"";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(squid.TokenKind.str_lit, r.tokens[0].kind);
    try testing.expect(r.errors.len >= 1);
    try testing.expectEqual(squid.LexErrorKind.invalid_escape, r.errors[0].kind);
}

test "unterminated string reports error" {
    const src = "\"never closes";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), r.errors.len);
    try testing.expectEqual(squid.LexErrorKind.unterminated_string, r.errors[0].kind);
}

test "line comment skipped to end of line" {
    const src = "fn // a comment\nlet";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    const expected = [_]squid.TokenKind{ .kw_fn, .newline, .kw_let, .eof };
    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
    try testing.expectEqual(@as(usize, 1), r.comments.len);
    try testing.expectEqual(@as(u32, 3), r.comments[0].span.start);
    try testing.expectEqual(@as(u32, 15), r.comments[0].span.end);
    try testing.expectEqualStrings("// a comment", src[r.comments[0].span.start..r.comments[0].span.end]);
}

test "comment at top of file is recorded in side channel" {
    const src = "// hello\nfn main() -> i64 {\n    return 0\n}\n";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), r.comments.len);
    try testing.expectEqual(@as(u32, 0), r.comments[0].span.start);
    try testing.expectEqual(@as(u32, 8), r.comments[0].span.end);
    try testing.expectEqualStrings("// hello", src[r.comments[0].span.start..r.comments[0].span.end]);
}

test "consecutive comment lines are each recorded" {
    const src = "// one\n// two\nfn main() -> i64 { return 0 }\n";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 2), r.comments.len);
    try testing.expectEqualStrings("// one", src[r.comments[0].span.start..r.comments[0].span.end]);
    try testing.expectEqualStrings("// two", src[r.comments[1].span.start..r.comments[1].span.end]);
}

test "trailing comment span starts after preceding token" {
    const src = "return 0 // trailing\n";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), r.comments.len);
    try testing.expectEqual(@as(u32, 9), r.comments[0].span.start);
    try testing.expectEqualStrings("// trailing", src[r.comments[0].span.start..r.comments[0].span.end]);
}

test "comment span stops before CRLF terminator" {
    const src = "// hello\r\nfn main() -> i64 { return 0 }\r\n";
    var r = try lex(src);
    defer r.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), r.comments.len);
    try testing.expectEqual(@as(u32, 0), r.comments[0].span.start);
    try testing.expectEqual(@as(u32, 8), r.comments[0].span.end);
    try testing.expectEqualStrings("// hello", src[r.comments[0].span.start..r.comments[0].span.end]);
}

test "spans round-trip the source slice" {
    const src = "fn fetch(url: str) !net";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(squid.TokenKind.kw_fn, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.ident, r.tokens[1].kind);
    try testing.expectEqualStrings("fetch", src[r.tokens[1].span.start..r.tokens[1].span.end]);
}

test "extern and from are keywords" {
    const src = "extern fn cos(x: f64) -> f64 !ffi from \"m\"";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), r.errors.len);
    try testing.expectEqual(squid.TokenKind.kw_extern, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.kw_fn, r.tokens[1].kind);
    try testing.expectEqual(squid.TokenKind.kw_from, r.tokens[12].kind);
}

test "invalid char reports error and continues" {
    const src = "let @ x";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), r.errors.len);
    try testing.expectEqual(squid.LexErrorKind.invalid_char, r.errors[0].kind);
    try testing.expectEqual(squid.TokenKind.kw_let, r.tokens[0].kind);
    try testing.expectEqual(squid.TokenKind.ident, r.tokens[1].kind);
    try testing.expectEqual(squid.TokenKind.eof, r.tokens[2].kind);
}

test "collects multiple errors in one pass" {
    // Two invalid chars and one unterminated string in one source.
    const src = "@ # \"never";
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expect(r.errors.len >= 3);

    var saw_invalid_char_count: usize = 0;
    var saw_unterminated_string = false;
    for (r.errors) |e| {
        switch (e.kind) {
            .invalid_char => saw_invalid_char_count += 1,
            .unterminated_string => saw_unterminated_string = true,
            else => {},
        }
    }
    try testing.expectEqual(@as(usize, 2), saw_invalid_char_count);
    try testing.expect(saw_unterminated_string);
}

test "tokenizes lexer coverage multi-token sequence end-to-end" {
    const src =
        \\fn fetch(url: str) !net -> bytes {
        \\    let resp = http.get(url)
        \\    return resp.body
        \\}
    ;
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), r.errors.len);

    const expected = [_]squid.TokenKind{
        // lexer coverage — not a current builtin; lexer should still tokenize multi-token sequences correctly
        .kw_fn,  .ident,   .lparen,    .ident, .colon,  .ident,   .rparen,
        .bang,   .ident,   .arrow,     .ident, .lbrace, .newline,
        // let resp = http.get(url)
        .kw_let,
        .ident,  .eq,      .ident,     .dot,   .ident,  .lparen,  .ident,
        .rparen, .newline,
        // return resp.body
        .kw_return, .ident, .dot,    .ident,   .newline,
        // } (no trailing newline — Zig multiline strings end at the last \\ line)
        .rbrace, .eof,
    };

    try testing.expectEqual(expected.len, r.tokens.len);
    for (expected, 0..) |kind, idx| {
        try testing.expectEqual(kind, r.tokens[idx].kind);
    }
}

test "tokenizes pure_add example with int literals and operators" {
    const src =
        \\fn pure_add(a: i64, b: i64) -> i64 {
        \\    return a + b
        \\}
    ;
    var r = try lex(src);
    defer r.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), r.errors.len);

    // Smoke-check key tokens
    try testing.expectEqual(squid.TokenKind.kw_fn, r.tokens[0].kind);
    try testing.expectEqualStrings("pure_add", src[r.tokens[1].span.start..r.tokens[1].span.end]);
    // somewhere in there: plus operator
    var saw_plus = false;
    for (r.tokens) |t| {
        if (t.kind == .plus) saw_plus = true;
    }
    try testing.expect(saw_plus);
}
