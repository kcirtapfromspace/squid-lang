const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

fn parseSource(source: []const u8) !squid.ParseResult {
    var lexed = try squid.tokenize(testing.allocator, source);
    defer lexed.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), lexed.errors.len);
    return squid.parse(testing.allocator, source, lexed.tokens);
}

fn expectNoParseErrors(result: squid.ParseResult) !void {
    try testing.expectEqual(@as(usize, 0), result.errors.len);
}

fn expectIdentExpr(expr: *const squid.Expr, name: []const u8) !void {
    switch (expr.*) {
        .ident => |ident| try testing.expectEqualStrings(name, ident.name),
        else => return error.TestUnexpectedResult,
    }
}

fn expectIntExpr(expr: *const squid.Expr, value: i64) !void {
    switch (expr.*) {
        .int_lit => |int_lit| try testing.expectEqual(value, int_lit.value),
        else => return error.TestUnexpectedResult,
    }
}

fn readExample(path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(std.math.maxInt(usize)));
}

test "literal exprs preserve int bool and raw string text" {
    const src =
        \\fn literals() -> i64 {
        \\    42
        \\    true
        \\    "hi\n"
        \\    return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const stmts = result.module.decls[0].body.stmts;
    try testing.expectEqual(@as(usize, 4), stmts.len);

    switch (stmts[0]) {
        .expr => |node| try expectIntExpr(node.expr, 42),
        else => return error.TestUnexpectedResult,
    }
    switch (stmts[1]) {
        .expr => |node| switch (node.expr.*) {
            .bool_lit => |lit| try testing.expect(lit.value),
            else => return error.TestUnexpectedResult,
        },
        else => return error.TestUnexpectedResult,
    }
    switch (stmts[2]) {
        .expr => |node| switch (node.expr.*) {
            .str_lit => |lit| try testing.expectEqualStrings("\"hi\\n\"", lit.raw),
            else => return error.TestUnexpectedResult,
        },
        else => return error.TestUnexpectedResult,
    }
}

test "binary precedence and associativity" {
    const src =
        \\fn calc(a: i64, b: i64, c: i64) -> i64 {
        \\    return a + b - c
        \\}
        \\
        \\fn cmp(a: i64, b: i64) -> bool {
        \\    return a == b
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const calc_return = result.module.decls[0].body.stmts[0].return_;
    switch (calc_return.value.*) {
        .binary => |sub| {
            try testing.expectEqual(squid.BinaryOp.sub, sub.op);
            switch (sub.lhs.*) {
                .binary => |add| {
                    try testing.expectEqual(squid.BinaryOp.add, add.op);
                    try expectIdentExpr(add.lhs, "a");
                    try expectIdentExpr(add.rhs, "b");
                },
                else => return error.TestUnexpectedResult,
            }
            try expectIdentExpr(sub.rhs, "c");
        },
        else => return error.TestUnexpectedResult,
    }

    const cmp_return = result.module.decls[1].body.stmts[0].return_;
    switch (cmp_return.value.*) {
        .binary => |eq| try testing.expectEqual(squid.BinaryOp.eq, eq.op),
        else => return error.TestUnexpectedResult,
    }
}

test "non associative comparison reports an error" {
    const src =
        \\fn bad(a: i64, b: i64, c: i64) -> bool {
        \\    return a < b < c
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len >= 1);
    try testing.expectEqual(squid.ParseErrorKind.unexpected_token, result.errors[0].kind);
}

test "call with multiple args" {
    const src =
        \\fn main() -> i64 {
        \\    return add(1, 2, 3)
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const ret = result.module.decls[0].body.stmts[0].return_;
    switch (ret.value.*) {
        .call => |call| {
            try testing.expectEqualStrings("add", call.callee.name);
            try testing.expectEqual(@as(usize, 3), call.args.len);
            try expectIntExpr(call.args[0], 1);
            try expectIntExpr(call.args[1], 2);
            try expectIntExpr(call.args[2], 3);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "fn decl captures effects" {
    const src =
        \\fn fetch(url: str) !net !io -> bytes {
        \\    return url
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = result.module.decls[0];
    try testing.expectEqual(@as(usize, 1), decl.params.len);
    try testing.expectEqual(@as(usize, 2), decl.effects.len);
    try testing.expectEqualStrings("net", decl.effects[0].name);
    try testing.expectEqualStrings("io", decl.effects[1].name);
}

test "if else supports else on a new line after closing brace" {
    const src =
        \\fn main(a: bool) -> i64 {
        \\    if a {
        \\        return 1
        \\    }
        \\    else {
        \\        return 2
        \\    }
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    switch (result.module.decls[0].body.stmts[0]) {
        .if_ => |node| try testing.expect(node.else_branch != null),
        else => return error.TestUnexpectedResult,
    }
}

test "while loop parses with assignment body" {
    const src =
        \\fn main(n: i64) -> i64 {
        \\    while n < 3 {
        \\        n = n + 1
        \\    }
        \\    return n
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    switch (result.module.decls[0].body.stmts[0]) {
        .while_ => |node| {
            try testing.expectEqual(@as(usize, 1), node.body.stmts.len);
            switch (node.body.stmts[0]) {
                .assign => {},
                else => return error.TestUnexpectedResult,
            }
        },
        else => return error.TestUnexpectedResult,
    }
}

test "let and assignment statements parse" {
    const src =
        \\fn main() -> i64 {
        \\    let x = 1
        \\    x = x + 1
        \\    return x
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const stmts = result.module.decls[0].body.stmts;
    try testing.expectEqual(@as(usize, 3), stmts.len);
    switch (stmts[0]) {
        .let_ => {},
        else => return error.TestUnexpectedResult,
    }
    switch (stmts[1]) {
        .assign => {},
        else => return error.TestUnexpectedResult,
    }
}

test "bare return reports expected return value" {
    const src =
        \\fn main() -> i64 {
        \\    return
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expectEqual(@as(usize, 1), result.errors.len);
    try testing.expectEqual(squid.ParseErrorKind.expected_return_value, result.errors[0].kind);
}

test "hello example parses cleanly" {
    const src = try readExample("examples/hello.sq");
    defer testing.allocator.free(src);
    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);
}

test "fib example parses to the expected shape" {
    const src = try readExample("examples/fib.sq");
    defer testing.allocator.free(src);
    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    try testing.expectEqual(@as(usize, 2), result.module.decls.len);
    try testing.expectEqualStrings("fib", result.module.decls[0].name);
    try testing.expectEqualStrings("main", result.module.decls[1].name);

    switch (result.module.decls[0].body.stmts[0]) {
        .if_ => |node| try testing.expect(node.else_branch == null),
        else => return error.TestUnexpectedResult,
    }
    switch (result.module.decls[0].body.stmts[1]) {
        .return_ => |ret| switch (ret.value.*) {
            .binary => |binary| try testing.expectEqual(squid.BinaryOp.add, binary.op),
            else => return error.TestUnexpectedResult,
        },
        else => return error.TestUnexpectedResult,
    }
}

test "missing arrow reports error" {
    const src =
        \\fn main() i64 {
        \\    return 1
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len >= 1);
    try testing.expectEqual(squid.ParseErrorKind.expected_arrow, result.errors[0].kind);
}

test "integer too large reports error" {
    const src =
        \\fn main() -> i64 {
        \\    return 9223372036854775808
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len >= 1);
    try testing.expectEqual(squid.ParseErrorKind.integer_too_large, result.errors[0].kind);
}

test "non ident callee is rejected at the call paren" {
    const src =
        \\fn main() -> i64 {
        \\    return foo.bar(1)
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len >= 1);
    try testing.expectEqual(squid.ParseErrorKind.expected_callee_ident, result.errors[0].kind);
}

test "multiple parse errors are collected in one pass" {
    const src =
        \\fn main() i64 {
        \\    return
        \\}
        \\
        \\oops
        \\
        \\fn next() -> i64 {
        \\    return 9223372036854775808
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len >= 3);
}

test "ParseResult deinit is the only deallocation path" {
    const src =
        \\fn main() -> i64 {
        \\    let x = 1
        \\    return x
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);
}
