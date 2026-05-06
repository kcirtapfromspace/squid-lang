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

fn moduleFn(module: squid.Module, index: usize) !squid.FnDecl {
    return switch (try visibleDecl(module, index)) {
        .fn_ => |decl| decl,
        else => error.TestUnexpectedResult,
    };
}

fn moduleExternFn(module: squid.Module, index: usize) !squid.ExternFnDecl {
    return switch (try visibleDecl(module, index)) {
        .extern_fn => |decl| decl,
        else => error.TestUnexpectedResult,
    };
}

fn moduleTrait(module: squid.Module, index: usize) !squid.TraitDecl {
    return switch (try visibleDecl(module, index)) {
        .trait_ => |decl| decl,
        else => error.TestUnexpectedResult,
    };
}

fn moduleImpl(module: squid.Module, index: usize) !squid.ImplDecl {
    return switch (try visibleDecl(module, index)) {
        .impl => |decl| decl,
        else => error.TestUnexpectedResult,
    };
}

fn moduleImport(module: squid.Module, index: usize) !squid.ImportDecl {
    return switch (try visibleDecl(module, index)) {
        .import => |decl| decl,
        else => error.TestUnexpectedResult,
    };
}

fn visibleDecl(module: squid.Module, index: usize) !squid.Decl {
    var seen: usize = 0;
    for (module.decls) |decl| {
        if (squid.isSyntheticDecl(decl)) continue;
        if (seen == index) return decl;
        seen += 1;
    }
    return error.TestUnexpectedResult;
}

fn visibleDeclCount(module: squid.Module) usize {
    var count: usize = 0;
    for (module.decls) |decl| {
        if (!squid.isSyntheticDecl(decl)) count += 1;
    }
    return count;
}

fn expectIdentExpr(expr: *const squid.Expr, name: []const u8) !void {
    switch (expr.*) {
        .ident => |ident| try testing.expectEqualStrings(name, ident.name),
        else => return error.TestUnexpectedResult,
    }
}

fn expectIntExpr(expr: *const squid.Expr, value: i64) !void {
    switch (expr.*) {
        .int_lit => |int_lit| {
            try testing.expectEqual(@as(u64, @intCast(value)), int_lit.value);
            try testing.expect(!int_lit.is_unsigned);
        },
        else => return error.TestUnexpectedResult,
    }
}

fn expectUnsignedIntExpr(expr: *const squid.Expr, value: u64) !void {
    switch (expr.*) {
        .int_lit => |int_lit| {
            try testing.expectEqual(value, int_lit.value);
            try testing.expect(int_lit.is_unsigned);
        },
        else => return error.TestUnexpectedResult,
    }
}

fn expectFloatExpr(expr: *const squid.Expr, value: f64) !void {
    switch (expr.*) {
        .float_lit => |float_lit| try testing.expectEqual(value, float_lit.value),
        else => return error.TestUnexpectedResult,
    }
}

fn expectBinaryExpr(expr: *const squid.Expr, op: squid.BinaryOp) !squid.BinaryExpr {
    return switch (expr.*) {
        .binary => |node| blk: {
            try testing.expectEqual(op, node.op);
            break :blk node;
        },
        else => return error.TestUnexpectedResult,
    };
}

fn expectUnaryExpr(expr: *const squid.Expr, op: squid.UnaryOp) !squid.UnaryExpr {
    return switch (expr.*) {
        .unary => |node| blk: {
            try testing.expectEqual(op, node.op);
            break :blk node;
        },
        else => return error.TestUnexpectedResult,
    };
}

fn expectIdentType(ty: squid.TypeExpr, name: []const u8) !squid.IdentTypeExpr {
    return switch (ty) {
        .ident => |ident| blk: {
            try testing.expectEqualStrings(name, ident.name);
            break :blk ident;
        },
        else => return error.TestUnexpectedResult,
    };
}

fn expectFnType(ty: squid.TypeExpr) !squid.FnTypeExpr {
    return switch (ty) {
        .fn_ => |fn_ty| fn_ty,
        else => return error.TestUnexpectedResult,
    };
}

fn expectLambdaExpr(expr: *const squid.Expr) !squid.LambdaExpr {
    return switch (expr.*) {
        .lambda => |lambda| lambda,
        else => return error.TestUnexpectedResult,
    };
}

fn expectQualifiedCall(expr: *const squid.Expr) !squid.QualifiedCallExpr {
    return switch (expr.*) {
        .qualified_call => |node| node,
        else => return error.TestUnexpectedResult,
    };
}

fn expectIdentArmBody(body: squid.ArmBody, name: []const u8) !void {
    switch (body) {
        .expr => |expr| try expectIdentExpr(expr, name),
        .block => return error.TestUnexpectedResult,
    }
}

fn expectIntArmBody(body: squid.ArmBody, value: i64) !void {
    switch (body) {
        .expr => |expr| try expectIntExpr(expr, value),
        .block => return error.TestUnexpectedResult,
    }
}

fn readExample(path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(std.math.maxInt(usize)));
}

test "import decl captures relative path" {
    var result = try parseSource(
        \\import "./parser"
        \\fn main() -> i64 { return 0 }
        \\
    );
    defer result.deinit();
    try expectNoParseErrors(result);
    try testing.expectEqual(@as(usize, 2), visibleDeclCount(result.module));
    const import_decl = try moduleImport(result.module, 0);
    try testing.expectEqualStrings("./parser", import_decl.path);
}

test "multiple import decls parse before functions" {
    var result = try parseSource(
        \\import "./a"
        \\import "../b.sq"
        \\fn main() -> i64 { return 0 }
        \\
    );
    defer result.deinit();
    try expectNoParseErrors(result);
    try testing.expectEqualStrings("./a", (try moduleImport(result.module, 0)).path);
    try testing.expectEqualStrings("../b.sq", (try moduleImport(result.module, 1)).path);
}

test "import-only file parses with parseFile" {
    const source =
        \\import "./lib"
        \\
    ;
    var lexed = try squid.tokenize(testing.allocator, source);
    defer lexed.deinit(testing.allocator);
    var result = try squid.parseFile(testing.allocator, source, lexed.tokens);
    defer result.deinit();
    try expectNoParseErrors(result);
    try testing.expectEqual(@as(usize, 1), result.module.decls.len);
    try testing.expectEqualStrings("./lib", result.module.decls[0].import.path);
}

test "import after fn reports top-level-decl error" {
    var result = try parseSource(
        \\fn main() -> i64 { return 0 }
        \\import "./late"
        \\
    );
    defer result.deinit();
    try testing.expect(result.errors.len >= 1);
    try testing.expectEqual(squid.ParseErrorKind.expected_top_level_decl, result.errors[0].kind);
}

test "import requires string literal path" {
    var result = try parseSource(
        \\import 123
        \\fn main() -> i64 { return 0 }
        \\
    );
    defer result.deinit();
    try testing.expect(result.errors.len >= 1);
    try testing.expectEqual(squid.ParseErrorKind.expected_import_path, result.errors[0].kind);
}

test "extern fn decl parses library effects and no body" {
    var result = try parseSource(
        \\extern fn cos(x: f64) -> f64 !ffi from "m"
        \\fn main() !ffi -> i64 { return 0 }
        \\
    );
    defer result.deinit();
    try expectNoParseErrors(result);
    try testing.expectEqual(@as(usize, 2), visibleDeclCount(result.module));

    const decl = try moduleExternFn(result.module, 0);
    try testing.expectEqualStrings("cos", decl.name);
    try testing.expectEqual(@as(usize, 1), decl.params.len);
    try testing.expectEqualStrings("x", decl.params[0].name);
    _ = try expectIdentType(decl.params[0].type_ann, "f64");
    _ = try expectIdentType(decl.return_type, "f64");
    try testing.expectEqual(@as(usize, 1), decl.effects.len);
    try testing.expectEqualStrings("ffi", decl.effects[0].name);
    try testing.expectEqualStrings("m", decl.library);
}

test "extern fn rejects empty library string" {
    var result = try parseSource(
        \\extern fn bad() -> i64 !ffi from ""
        \\fn main() -> i64 { return 0 }
        \\
    );
    defer result.deinit();
    try testing.expect(result.errors.len >= 1);
    try testing.expectEqual(squid.ParseErrorKind.expected_import_path, result.errors[0].kind);
}

test "extern fn requires from library clause" {
    var result = try parseSource(
        \\extern fn bad() -> i64 !ffi
        \\fn main() -> i64 { return 0 }
        \\
    );
    defer result.deinit();
    try testing.expect(result.errors.len >= 1);
}

test "literal exprs preserve int bool and decoded string text" {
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

    const stmts = (try moduleFn(result.module, 0)).body.stmts;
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
            .str_lit => |lit| try testing.expectEqualStrings("hi\n", lit.value),
            else => return error.TestUnexpectedResult,
        },
        else => return error.TestUnexpectedResult,
    }
}

test "float literal exprs preserve f64 values" {
    const src =
        \\fn floats() -> f64 {
        \\    1.5
        \\    1e3
        \\    return 1.5e-3
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const stmts = (try moduleFn(result.module, 0)).body.stmts;
    try testing.expectEqual(@as(usize, 3), stmts.len);
    switch (stmts[0]) {
        .expr => |node| try expectFloatExpr(node.expr, 1.5),
        else => return error.TestUnexpectedResult,
    }
    switch (stmts[1]) {
        .expr => |node| try expectFloatExpr(node.expr, 1000.0),
        else => return error.TestUnexpectedResult,
    }
    try expectFloatExpr(stmts[2].return_.value, 0.0015);
}

test "non-finite float literals report parse error" {
    var lexed = try squid.tokenize(testing.allocator, "fn main() -> f64 { return 1e4000 }\n");
    defer lexed.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), lexed.errors.len);
    var result = try squid.parse(testing.allocator, "fn main() -> f64 { return 1e4000 }\n", lexed.tokens);
    defer result.deinit();
    try testing.expectEqual(@as(usize, 1), result.errors.len);
    try testing.expectEqual(squid.ParseErrorKind.float_literal_not_finite, result.errors[0].kind);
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

    const calc_return = (try moduleFn(result.module, 0)).body.stmts[0].return_;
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

    const cmp_return = (try moduleFn(result.module, 1)).body.stmts[0].return_;
    switch (cmp_return.value.*) {
        .binary => |eq| try testing.expectEqual(squid.BinaryOp.eq, eq.op),
        else => return error.TestUnexpectedResult,
    }
}

test "unsigned int literal and logical shift parse" {
    const src =
        \\fn main() -> u64 {
        \\    return 18446744073709551615u >>> 1u
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const main_fn = try moduleFn(result.module, 0);
    _ = try expectIdentType(main_fn.return_type, "u64");
    const ret = main_fn.body.stmts[0].return_.value;
    const shift = try expectBinaryExpr(ret, .lshr_);
    try expectUnsignedIntExpr(shift.lhs, std.math.maxInt(u64));
    try expectUnsignedIntExpr(shift.rhs, 1);
}

test "phase 13 operator precedence and bitnot" {
    const src =
        \\fn mul_add(a: i64, b: i64, c: i64) -> i64 {
        \\    return a + b * c
        \\}
        \\
        \\fn mul_chain(a: i64, b: i64, c: i64, d: i64) -> i64 {
        \\    return a * b / c % d
        \\}
        \\
        \\fn shift_add(a: i64, b: i64, c: i64, d: i64) -> i64 {
        \\    return a + b << c + d
        \\}
        \\
        \\fn bit_layers(a: i64, b: i64, c: i64, d: i64) -> i64 {
        \\    return a & b ^ c | d
        \\}
        \\
        \\fn bit_cmp(a: i64, b: i64, c: i64) -> bool {
        \\    return a & b == c
        \\}
        \\
        \\fn unary_bitnot(a: i64, b: i64) -> i64 {
        \\    return ~a * b
        \\}
        \\
        \\fn grouped(a: i64, b: i64, c: i64) -> i64 {
        \\    return a * (b + c)
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const mul_add = (try moduleFn(result.module, 0)).body.stmts[0].return_.value;
    const add = try expectBinaryExpr(mul_add, .add);
    _ = try expectBinaryExpr(add.rhs, .mul_);

    const mul_chain = (try moduleFn(result.module, 1)).body.stmts[0].return_.value;
    const rem = try expectBinaryExpr(mul_chain, .rem_);
    const div = try expectBinaryExpr(rem.lhs, .div_);
    _ = try expectBinaryExpr(div.lhs, .mul_);

    const shift_add = (try moduleFn(result.module, 2)).body.stmts[0].return_.value;
    const shl = try expectBinaryExpr(shift_add, .shl_);
    _ = try expectBinaryExpr(shl.lhs, .add);
    _ = try expectBinaryExpr(shl.rhs, .add);

    const bit_layers = (try moduleFn(result.module, 3)).body.stmts[0].return_.value;
    const bit_or = try expectBinaryExpr(bit_layers, .bit_or_);
    const bit_xor = try expectBinaryExpr(bit_or.lhs, .bit_xor_);
    _ = try expectBinaryExpr(bit_xor.lhs, .bit_and_);

    const bit_cmp = (try moduleFn(result.module, 4)).body.stmts[0].return_.value;
    const eq = try expectBinaryExpr(bit_cmp, .eq);
    _ = try expectBinaryExpr(eq.lhs, .bit_and_);

    const unary_bitnot = (try moduleFn(result.module, 5)).body.stmts[0].return_.value;
    const mul = try expectBinaryExpr(unary_bitnot, .mul_);
    _ = try expectUnaryExpr(mul.lhs, .bitnot);

    const grouped = (try moduleFn(result.module, 6)).body.stmts[0].return_.value;
    const grouped_mul = try expectBinaryExpr(grouped, .mul_);
    _ = try expectBinaryExpr(grouped_mul.rhs, .add);
}

test "phase 13 shift operators are left associative" {
    var result = try parseSource(
        \\fn f(a: i64, b: i64, c: i64) -> i64 {
        \\    return a << b >> c
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const root = (try moduleFn(result.module, 0)).body.stmts[0].return_.value;
    const shr = try expectBinaryExpr(root, .shr_);
    _ = try expectBinaryExpr(shr.lhs, .shl_);
}

test "phase 13 bit-or operators are left associative" {
    var result = try parseSource(
        \\fn f(a: i64, b: i64, c: i64) -> i64 {
        \\    return a | b | c
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const root = (try moduleFn(result.module, 0)).body.stmts[0].return_.value;
    const rhs_or = try expectBinaryExpr(root, .bit_or_);
    _ = try expectBinaryExpr(rhs_or.lhs, .bit_or_);
}

test "phase 13 bitwise binds tighter than comparison" {
    var result = try parseSource(
        \\fn f(a: i64, b: i64, c: i64) -> bool {
        \\    return a | b == c
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const root = (try moduleFn(result.module, 0)).body.stmts[0].return_.value;
    const eq = try expectBinaryExpr(root, .eq);
    _ = try expectBinaryExpr(eq.lhs, .bit_or_);
}

test "phase 13 unary bitnot nests with negation" {
    var result = try parseSource(
        \\fn f(a: i64) -> i64 {
        \\    return ~-a
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const root = (try moduleFn(result.module, 0)).body.stmts[0].return_.value;
    const bitnot = try expectUnaryExpr(root, .bitnot);
    _ = try expectUnaryExpr(bitnot.operand, .neg);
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

    const ret = (try moduleFn(result.module, 0)).body.stmts[0].return_;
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

test "lambda expressions parse empty single multi and block bodies" {
    const src =
        \\fn main() -> i64 {
        \\    let empty: fn() -> i64 = || 42
        \\    let single: fn(i64) -> i64 = |x: i64| x + 1
        \\    let multi: fn(i64, i64) -> i64 = |x: i64, y: i64| x + y
        \\    let blocky: fn(i64) -> i64 = |x: i64| {
        \\        let y = x + 1
        \\        y
        \\    }
        \\    return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    const empty = try expectLambdaExpr(decl.body.stmts[0].let_.value);
    try testing.expectEqual(@as(usize, 0), empty.params.len);
    switch (empty.body) {
        .expr => |expr| try expectIntExpr(expr, 42),
        else => return error.TestUnexpectedResult,
    }

    const single = try expectLambdaExpr(decl.body.stmts[1].let_.value);
    try testing.expectEqual(@as(usize, 1), single.params.len);
    try testing.expectEqualStrings("x", single.params[0].name);
    _ = try expectIdentType(single.params[0].type_ann, "i64");

    const multi = try expectLambdaExpr(decl.body.stmts[2].let_.value);
    try testing.expectEqual(@as(usize, 2), multi.params.len);
    try testing.expectEqualStrings("x", multi.params[0].name);
    try testing.expectEqualStrings("y", multi.params[1].name);

    const blocky = try expectLambdaExpr(decl.body.stmts[3].let_.value);
    switch (blocky.body) {
        .block => |body| {
            try testing.expectEqual(@as(usize, 1), body.stmts.len);
            try expectIdentExpr(body.value, "y");
        },
        else => return error.TestUnexpectedResult,
    }
}

test "fn type expressions parse params return and effects" {
    const src =
        \\fn main() -> i64 {
        \\    let f: fn(i64, bool) -> str !io !alloc = |x: i64, b: bool| "ok"
        \\    return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    const fn_ty = try expectFnType(decl.body.stmts[0].let_.type_ann.?);
    try testing.expectEqual(@as(usize, 2), fn_ty.params.len);
    _ = try expectIdentType(fn_ty.params[0], "i64");
    _ = try expectIdentType(fn_ty.params[1], "bool");
    _ = try expectIdentType(fn_ty.return_type.*, "str");
    try testing.expectEqual(@as(usize, 2), fn_ty.effects.len);
    try testing.expectEqualStrings("io", fn_ty.effects[0].name);
    try testing.expectEqualStrings("alloc", fn_ty.effects[1].name);
}

test "lambda IIFE is rejected because call callee must be ident" {
    const src =
        \\fn main() -> i64 {
        \\    return (|x: i64| x)(1)
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len > 0);
    var saw = false;
    for (result.errors) |err| {
        if (err.kind == .expected_callee_ident) saw = true;
    }
    try testing.expect(saw);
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

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqual(@as(usize, 1), decl.params.len);
    try testing.expectEqual(@as(usize, 2), decl.effects.len);
    try testing.expectEqualStrings("net", decl.effects[0].name);
    try testing.expectEqualStrings("io", decl.effects[1].name);
}

test "fn decl captures proc effects without lexer keyword" {
    const src =
        \\fn run(argv: Vec(str)) !proc !alloc -> i64 {
        \\    return spawn_process(c_allocator(), argv)
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqual(@as(usize, 2), decl.effects.len);
    try testing.expectEqualStrings("proc", decl.effects[0].name);
    try testing.expectEqualStrings("alloc", decl.effects[1].name);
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

    switch ((try moduleFn(result.module, 0)).body.stmts[0]) {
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

    switch ((try moduleFn(result.module, 0)).body.stmts[0]) {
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

    const stmts = (try moduleFn(result.module, 0)).body.stmts;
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

test "defer statement parses a deferred call" {
    const src =
        \\fn main() -> i64 {
        \\    defer cleanup()
        \\    return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const stmts = (try moduleFn(result.module, 0)).body.stmts;
    try testing.expectEqual(@as(usize, 2), stmts.len);
    switch (stmts[0]) {
        .defer_ => |node| switch (node.expr.*) {
            .call => |call| try testing.expectEqualStrings("cleanup", call.callee.name),
            else => return error.TestUnexpectedResult,
        },
        else => return error.TestUnexpectedResult,
    }
}

test "defer can appear between let and return" {
    const src =
        \\fn main() -> i64 {
        \\    let x = 1
        \\    defer cleanup(x)
        \\    return x
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const stmts = (try moduleFn(result.module, 0)).body.stmts;
    try testing.expectEqual(@as(usize, 3), stmts.len);
    switch (stmts[1]) {
        .defer_ => {},
        else => return error.TestUnexpectedResult,
    }
}

test "defer parses inside an if block" {
    const src =
        \\fn main() -> i64 {
        \\    if true {
        \\        defer cleanup()
        \\    }
        \\    return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const if_stmt = (try moduleFn(result.module, 0)).body.stmts[0].if_;
    try testing.expectEqual(@as(usize, 1), if_stmt.then_block.stmts.len);
    switch (if_stmt.then_block.stmts[0]) {
        .defer_ => {},
        else => return error.TestUnexpectedResult,
    }
}

test "defer return produces expected expression and terminator errors at return" {
    const src =
        \\fn main() -> i64 {
        \\    defer return 1
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expectEqual(@as(usize, 2), result.errors.len);
    try testing.expectEqual(squid.ParseErrorKind.expected_expression, result.errors[0].kind);
    try testing.expectEqual(squid.ParseErrorKind.expected_statement_terminator, result.errors[1].kind);
    try testing.expectEqual(result.errors[0].span.start, result.errors[1].span.start);
    try testing.expectEqual(result.errors[0].span.end, result.errors[1].span.end);
    const start: usize = @intCast(result.errors[0].span.start);
    const end: usize = @intCast(result.errors[0].span.end);
    try testing.expectEqualStrings("return", src[start..end]);
}

test "defer expression must be statement-terminated before next statement" {
    const src =
        \\fn main() -> i64 {
        \\    defer cleanup() return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try testing.expectEqual(@as(usize, 1), result.errors.len);
    try testing.expectEqual(squid.ParseErrorKind.expected_statement_terminator, result.errors[0].kind);
    const start: usize = @intCast(result.errors[0].span.start);
    const end: usize = @intCast(result.errors[0].span.end);
    try testing.expectEqualStrings("return", src[start..end]);
}

test "defer can be the last statement in a block" {
    const src =
        \\fn cleanup() -> unit {
        \\    defer done()
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const stmts = (try moduleFn(result.module, 0)).body.stmts;
    try testing.expectEqual(@as(usize, 1), stmts.len);
    switch (stmts[0]) {
        .defer_ => {},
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

    try testing.expectEqual(@as(usize, 2), visibleDeclCount(result.module));
    try testing.expectEqualStrings("fib", (try moduleFn(result.module, 0)).name);
    try testing.expectEqualStrings("main", (try moduleFn(result.module, 1)).name);

    switch ((try moduleFn(result.module, 0)).body.stmts[0]) {
        .if_ => |node| try testing.expect(node.else_branch == null),
        else => return error.TestUnexpectedResult,
    }
    switch ((try moduleFn(result.module, 0)).body.stmts[1]) {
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

test "dot postfix parses as a variant constructor path" {
    const src =
        \\fn main() -> i64 {
        \\    return foo.bar(1)
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const ret = (try moduleFn(result.module, 0)).body.stmts[0].return_;
    switch (ret.value.*) {
        .variant_ctor => |ctor| {
            try testing.expectEqualStrings("foo", ctor.enum_name);
            try testing.expectEqualStrings("bar", ctor.variant_name);
            try testing.expectEqual(@as(usize, 1), ctor.args.len);
        },
        else => return error.TestUnexpectedResult,
    }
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

test "generic fn decl parses one type parameter" {
    var result = try parseSource(
        \\fn id<T>(x: T) -> T { return x }
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqualStrings("id", decl.name);
    try testing.expectEqual(@as(usize, 1), decl.type_params.len);
    try testing.expectEqualStrings("T", decl.type_params[0].name);
    _ = try expectIdentType(decl.params[0].type_ann, "T");
    _ = try expectIdentType(decl.return_type, "T");
}

test "generic fn decl parses multiple type parameters with trailing comma" {
    var result = try parseSource(
        \\fn pick<T, U,>(x: T, y: U) -> T { return x }
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqual(@as(usize, 2), decl.type_params.len);
    try testing.expectEqualStrings("T", decl.type_params[0].name);
    try testing.expectEqualStrings("U", decl.type_params[1].name);
}

test "generic fn decl rejects empty and unterminated type parameter lists" {
    {
        var result = try parseSource(
            \\fn bad<>() -> i64 { return 0 }
        );
        defer result.deinit();
        try testing.expectEqual(@as(usize, 1), result.errors.len);
        try testing.expectEqual(squid.ParseErrorKind.expected_ident, result.errors[0].kind);
    }
    {
        var result = try parseSource(
            \\fn bad<T() -> i64 { return 0 }
        );
        defer result.deinit();
        try testing.expect(result.errors.len >= 1);
        var saw_rangle = false;
        for (result.errors) |err| {
            if (err.kind == .expected_rangle) saw_rangle = true;
        }
        try testing.expect(saw_rangle);
    }
}

test "generic fn decl rejects malformed type parameter punctuation" {
    // Double comma — the parser should flag a missing identifier between commas.
    {
        var result = try parseSource(
            \\fn bad<T,,U>() -> i64 { return 0 }
        );
        defer result.deinit();
        try testing.expect(result.errors.len >= 1);
        var saw_ident = false;
        for (result.errors) |err| {
            if (err.kind == .expected_ident) saw_ident = true;
        }
        try testing.expect(saw_ident);
    }
    // Missing comma between two idents — the parser should flag the second
    // ident as `unexpected_token` and recover to `>`.
    {
        var result = try parseSource(
            \\fn bad<T U>() -> i64 { return 0 }
        );
        defer result.deinit();
        try testing.expect(result.errors.len >= 1);
        var saw_unexpected = false;
        for (result.errors) |err| {
            if (err.kind == .unexpected_token) saw_unexpected = true;
        }
        try testing.expect(saw_unexpected);
    }
    // Mismatched closing delimiter — `<T, U)` should still flag a missing `>`.
    {
        var result = try parseSource(
            \\fn bad<T, U)() -> i64 { return 0 }
        );
        defer result.deinit();
        try testing.expect(result.errors.len >= 1);
        var saw_rangle = false;
        for (result.errors) |err| {
            if (err.kind == .expected_rangle) saw_rangle = true;
        }
        try testing.expect(saw_rangle);
    }
}

test "parser prepends synthetic stdlib enums" {
    const src =
        \\fn main() -> i64 { return 0 }
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    try testing.expect(result.module.decls.len >= 3);
    const result_decl = switch (result.module.decls[0]) {
        .enum_ => |decl| decl,
        else => return error.TestUnexpectedResult,
    };
    const fs_error_decl = switch (result.module.decls[1]) {
        .enum_ => |decl| decl,
        else => return error.TestUnexpectedResult,
    };
    try testing.expect(result_decl.synthetic);
    try testing.expect(fs_error_decl.synthetic);
    try testing.expectEqualStrings("Result", result_decl.name);
    try testing.expectEqualStrings("FsError", fs_error_decl.name);
    try testing.expectEqualStrings("main", (try moduleFn(result.module, 0)).name);
}

test "enum decl with nullary and payload variants" {
    const src =
        \\enum MyResult(T, E) {
        \\    ok(T),
        \\    err(E),
        \\    pending,
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = switch (try visibleDecl(result.module, 0)) {
        .enum_ => |d| d,
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqualStrings("MyResult", decl.name);
    try testing.expectEqual(@as(usize, 2), decl.type_params.len);
    try testing.expectEqualStrings("T", decl.type_params[0].name);
    try testing.expectEqualStrings("E", decl.type_params[1].name);
    try testing.expectEqual(@as(usize, 3), decl.variants.len);

    try testing.expectEqualStrings("ok", decl.variants[0].name);
    try testing.expectEqual(@as(usize, 1), decl.variants[0].payload_types.len);
    _ = try expectIdentType(decl.variants[0].payload_types[0], "T");

    try testing.expectEqualStrings("err", decl.variants[1].name);
    _ = try expectIdentType(decl.variants[1].payload_types[0], "E");

    try testing.expectEqualStrings("pending", decl.variants[2].name);
    try testing.expectEqual(@as(usize, 0), decl.variants[2].payload_types.len);
}

test "parametric type in fn signature" {
    const src =
        \\enum Option(T) { some(T), none }
        \\fn use(x: Option(i64)) -> i64 { return 0 }
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const fn_decl = try moduleFn(result.module, 1);
    try testing.expectEqualStrings("use", fn_decl.name);
    try testing.expectEqual(@as(usize, 1), fn_decl.params.len);
    const ty = try expectIdentType(fn_decl.params[0].type_ann, "Option");
    try testing.expectEqual(@as(usize, 1), ty.args.len);
    const arg_ty = try expectIdentType(ty.args[0], "i64");
    try testing.expectEqual(@as(usize, 0), arg_ty.args.len);
}

test "typed-let parses with type annotation" {
    const src =
        \\enum Option(T) { some(T), none }
        \\fn main() -> i64 {
        \\    let x: Option(i64) = Option.none
        \\    return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const main_fn = try moduleFn(result.module, 1);
    const let_stmt = main_fn.body.stmts[0].let_;
    try testing.expectEqualStrings("x", let_stmt.name);
    const type_ann = let_stmt.type_ann orelse return error.TestUnexpectedResult;
    const option_ty = try expectIdentType(type_ann, "Option");
    try testing.expectEqual(@as(usize, 1), option_ty.args.len);
    _ = try expectIdentType(option_ty.args[0], "i64");

    switch (let_stmt.value.*) {
        .variant_ctor => |ctor| {
            try testing.expectEqualStrings("Option", ctor.enum_name);
            try testing.expectEqualStrings("none", ctor.variant_name);
            try testing.expectEqual(@as(usize, 0), ctor.args.len);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "match expr parses with wildcard, variant patterns, and bindings" {
    const src =
        \\enum Option(T) { some(T), none }
        \\fn unwrap_or(opt: Option(i64), default: i64) -> i64 {
        \\    return match opt {
        \\        Option.some(n) => n,
        \\        Option.none => default,
        \\        _ => 0,
        \\    }
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const fn_decl = try moduleFn(result.module, 1);
    const ret = fn_decl.body.stmts[0].return_;
    const m = switch (ret.value.*) {
        .match_ => |m| m,
        else => return error.TestUnexpectedResult,
    };

    try testing.expectEqual(@as(usize, 3), m.arms.len);

    switch (m.arms[0].pattern) {
        .variant => |p| {
            try testing.expectEqualStrings("Option", p.enum_name);
            try testing.expectEqualStrings("some", p.variant_name);
            try testing.expectEqual(@as(usize, 1), p.bindings.len);
            switch (p.bindings[0]) {
                .ident => |id| try testing.expectEqualStrings("n", id.name),
                .wildcard => return error.TestUnexpectedResult,
            }
        },
        .wildcard => return error.TestUnexpectedResult,
    }
    try expectIdentArmBody(m.arms[0].body, "n");

    switch (m.arms[1].pattern) {
        .variant => |p| {
            try testing.expectEqualStrings("none", p.variant_name);
            try testing.expectEqual(@as(usize, 0), p.bindings.len);
        },
        .wildcard => return error.TestUnexpectedResult,
    }
    try expectIdentArmBody(m.arms[1].body, "default");

    switch (m.arms[2].pattern) {
        .wildcard => {},
        .variant => return error.TestUnexpectedResult,
    }
    try expectIntArmBody(m.arms[2].body, 0);
}

test "match arm block body parses statements and final expression" {
    const src =
        \\enum Option(T) { some(T), none }
        \\fn use(opt: Option(i64)) -> i64 {
        \\    return match opt {
        \\        Option.some(n) => {
        \\            let doubled = n + n
        \\            doubled
        \\        },
        \\        Option.none => 0,
        \\    }
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const fn_decl = try moduleFn(result.module, 1);
    const ret = fn_decl.body.stmts[0].return_;
    const m = switch (ret.value.*) {
        .match_ => |m| m,
        else => return error.TestUnexpectedResult,
    };

    const block = switch (m.arms[0].body) {
        .block => |block| block,
        .expr => return error.TestUnexpectedResult,
    };
    try testing.expectEqual(@as(usize, 1), block.stmts.len);
    switch (block.stmts[0]) {
        .let_ => |let_stmt| try testing.expectEqualStrings("doubled", let_stmt.name),
        else => return error.TestUnexpectedResult,
    }
    try expectIdentExpr(block.value, "doubled");

    const empty_src =
        \\enum Option(T) { some(T), none }
        \\fn bad(opt: Option(i64)) -> i64 {
        \\    return match opt {
        \\        Option.some(_) => {},
        \\        Option.none => 0,
        \\    }
        \\}
    ;
    var empty_result = try parseSource(empty_src);
    defer empty_result.deinit();
    try testing.expectEqual(@as(usize, 1), empty_result.errors.len);
    try testing.expectEqual(squid.ParseErrorKind.expected_expression, empty_result.errors[0].kind);
}

test "variant constructor with multi-arg payload" {
    const src =
        \\enum Pair(A, B) { both(A, B), nothing }
        \\fn main() -> i64 {
        \\    let p: Pair(i64, bool) = Pair.both(1, true)
        \\    return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const main_fn = try moduleFn(result.module, 1);
    const let_stmt = main_fn.body.stmts[0].let_;
    switch (let_stmt.value.*) {
        .variant_ctor => |ctor| {
            try testing.expectEqualStrings("Pair", ctor.enum_name);
            try testing.expectEqualStrings("both", ctor.variant_name);
            try testing.expectEqual(@as(usize, 2), ctor.args.len);
            try expectIntExpr(ctor.args[0], 1);
            switch (ctor.args[1].*) {
                .bool_lit => |b| try testing.expect(b.value),
                else => return error.TestUnexpectedResult,
            }
        },
        else => return error.TestUnexpectedResult,
    }
}

// ============================================================================
// Phase 4.6 — contracts (requires / ensures / result)
// ============================================================================

test "fn decl with single requires and single ensures parses" {
    const src =
        \\fn pos(n: i64) -> i64
        \\    requires n >= 0
        \\    ensures result >= 0
        \\{
        \\    return n
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqual(@as(usize, 2), decl.contracts.len);
    try testing.expectEqual(squid.ContractKind.requires_, decl.contracts[0].kind);
    try testing.expectEqual(squid.ContractKind.ensures_, decl.contracts[1].kind);
}

test "fn decl preserves source order across multiple clauses" {
    const src =
        \\fn add(a: i64, b: i64) -> i64
        \\    ensures result >= 0
        \\    requires a >= 0
        \\    requires b >= 0
        \\    ensures result == a + b
        \\{
        \\    return a + b
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqual(@as(usize, 4), decl.contracts.len);
    try testing.expectEqual(squid.ContractKind.ensures_, decl.contracts[0].kind);
    try testing.expectEqual(squid.ContractKind.requires_, decl.contracts[1].kind);
    try testing.expectEqual(squid.ContractKind.requires_, decl.contracts[2].kind);
    try testing.expectEqual(squid.ContractKind.ensures_, decl.contracts[3].kind);
}

test "result inside ensures parses as Expr.result_ref" {
    const src =
        \\fn always_zero() -> i64
        \\    ensures result == 0
        \\{
        \\    return 0
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqual(@as(usize, 1), decl.contracts.len);
    // The ensures predicate is `result == 0` — a binary expr whose lhs is result_ref.
    switch (decl.contracts[0].expr.*) {
        .binary => |bin| switch (bin.lhs.*) {
            .result_ref => {},
            else => return error.TestUnexpectedResult,
        },
        else => return error.TestUnexpectedResult,
    }
}

test "fn decl without contracts has empty contracts slice" {
    const src =
        \\fn add(a: i64, b: i64) -> i64 {
        \\    return a + b
        \\}
    ;

    var result = try parseSource(src);
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqual(@as(usize, 0), decl.contracts.len);
}

test "let bound to `result` rejected — kw_result is not an ident" {
    // `result` is reserved; using it as a binding name no longer matches `ident`.
    const src =
        \\fn f() -> i64 {
        \\    let result = 1
        \\    return result
        \\}
    ;
    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len > 0);
}

test "requires without a predicate is a parse error" {
    // `requires` followed by `{` (no predicate expression) must error.
    const src =
        \\fn bad() -> i64
        \\    requires
        \\{
        \\    return 0
        \\}
    ;
    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len > 0);
}

test "newline between requires keyword and predicate is rejected" {
    // Single-line constraint: parseExpression begins immediately after the
    // keyword and cannot span a newline outside parens, so the predicate
    // fails to parse.
    const src =
        \\fn bad(n: i64) -> i64
        \\    requires
        \\        n >= 0
        \\{
        \\    return n
        \\}
    ;
    var result = try parseSource(src);
    defer result.deinit();
    try testing.expect(result.errors.len > 0);
}

test "collections: Vec(i64) parses in return type" {
    var result = try parseSource(
        \\fn values() -> Vec(i64) {
        \\    return vec_new(c_allocator())
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);
    const decl = try moduleFn(result.module, 0);
    const ret_ty = try expectIdentType(decl.return_type, "Vec");
    try testing.expectEqual(@as(usize, 1), ret_ty.args.len);
    _ = try expectIdentType(ret_ty.args[0], "i64");
}

test "collections: nested HashMap(str, Vec(i64)) parses in type annotation" {
    var result = try parseSource(
        \\fn main() -> i64 {
        \\    let m: HashMap(str, Vec(i64)) = hashmap_new(c_allocator())
        \\    return 0
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);
    const decl = try moduleFn(result.module, 0);
    const let_stmt = decl.body.stmts[0].let_;
    const ty = try expectIdentType(let_stmt.type_ann.?, "HashMap");
    try testing.expectEqual(@as(usize, 2), ty.args.len);
    _ = try expectIdentType(ty.args[1], "Vec");
}

test "traits: trait and impl declarations parse" {
    var result = try parseSource(
        \\trait Hashable {
        \\    fn hash(self: Self) -> i64
        \\}
        \\impl Hashable for i64 {
        \\    fn hash(self: Self) -> i64 {
        \\        return self
        \\    }
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);
    try testing.expectEqual(@as(usize, 2), visibleDeclCount(result.module));

    const trait_decl = try moduleTrait(result.module, 0);
    try testing.expectEqualStrings("Hashable", trait_decl.name);
    try testing.expectEqual(@as(usize, 1), trait_decl.methods.len);
    try testing.expectEqualStrings("hash", trait_decl.methods[0].name);
    try testing.expectEqual(@as(usize, 1), trait_decl.methods[0].params.len);
    _ = try expectIdentType(trait_decl.methods[0].params[0].type_ann, "Self");

    const impl_decl = try moduleImpl(result.module, 1);
    try testing.expectEqualStrings("Hashable", impl_decl.trait_name);
    _ = try expectIdentType(impl_decl.type_expr, "i64");
    try testing.expectEqual(@as(usize, 1), impl_decl.methods.len);
    try testing.expectEqualStrings("hash", impl_decl.methods[0].name);
}

test "traits: constrained type params parse" {
    var result = try parseSource(
        \\fn dedup<T: Hash + Eq>(x: T) -> T {
        \\    return x
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    try testing.expectEqual(@as(usize, 1), decl.type_params.len);
    try testing.expectEqualStrings("T", decl.type_params[0].name);
    try testing.expectEqual(@as(usize, 2), decl.type_params[0].constraints.len);
    try testing.expectEqualStrings("Hash", decl.type_params[0].constraints[0].name);
    try testing.expectEqualStrings("Eq", decl.type_params[0].constraints[1].name);
}

test "traits: trait method effects parse" {
    var result = try parseSource(
        \\trait Logger {
        \\    fn write(self: Self, s: str) !io !alloc -> unit
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const trait_decl = try moduleTrait(result.module, 0);
    try testing.expectEqual(@as(usize, 1), trait_decl.methods.len);
    try testing.expectEqual(@as(usize, 2), trait_decl.methods[0].effects.len);
    try testing.expectEqualStrings("io", trait_decl.methods[0].effects[0].name);
    try testing.expectEqualStrings("alloc", trait_decl.methods[0].effects[1].name);
}

test "traits: UFCS qualified call parses as qualified_call" {
    var result = try parseSource(
        \\fn main() -> i64 {
        \\    return Hash::hash(7)
        \\}
    );
    defer result.deinit();
    try expectNoParseErrors(result);

    const decl = try moduleFn(result.module, 0);
    const call = try expectQualifiedCall(decl.body.stmts[0].return_.value);
    try testing.expectEqualStrings("Hash", call.trait_name.name);
    try testing.expectEqualStrings("hash", call.method_name.name);
    try testing.expectEqual(@as(usize, 1), call.args.len);
}

test "traits: generic impl syntax is rejected" {
    var result = try parseSource(
        \\impl<T> Hash for T {
        \\    fn hash(self: Self) -> i64 {
        \\        return 0
        \\    }
        \\}
    );
    defer result.deinit();
    try testing.expect(result.errors.len > 0);
}
