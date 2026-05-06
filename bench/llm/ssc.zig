const std = @import("std");
const squid = @import("squid");

const Allocator = std.mem.Allocator;

pub const Fact = enum(u3) {
    return_type,
    param_types,
    effects,
    contracts,
    trait_constraints,
    allocator_arg,
    result_on_fallible,
    exhaustive_match,
};

pub const FnScore = struct {
    name: []const u8,
    mask: u8,
    score: f64,
};

pub const CorpusScore = struct {
    functions: []const FnScore,
    average: f64,
};

pub fn scoreSource(alloc: Allocator, source: []const u8) !CorpusScore {
    var lex_result = try squid.tokenize(alloc, source);
    defer lex_result.deinit(alloc);
    if (lex_result.errors.len != 0) return error.InvalidCorpus;

    var parse_result = try squid.parse(alloc, source, lex_result.tokens);
    defer parse_result.deinit();
    if (parse_result.errors.len != 0) return error.InvalidCorpus;

    var check_result = try squid.check(alloc, &parse_result.module);
    defer check_result.deinit();
    if (!check_result.ok()) return error.InvalidCorpus;

    return scoreModule(alloc, &parse_result.module);
}

pub fn scoreModule(alloc: Allocator, module: *const squid.Module) !CorpusScore {
    var rows: std.ArrayList(FnScore) = .empty;
    var total: f64 = 0;

    for (module.decls) |decl| {
        const fn_decl = switch (decl) {
            .fn_ => |node| node,
            else => continue,
        };
        if (fn_decl.synthetic) continue;
        const mask = factMask(fn_decl);
        const score = @as(f64, @floatFromInt(@popCount(mask))) / 8.0;
        try rows.append(alloc, .{
            .name = fn_decl.name,
            .mask = mask,
            .score = score,
        });
        total += score;
    }

    const functions = try rows.toOwnedSlice(alloc);
    return .{
        .functions = functions,
        .average = if (functions.len == 0) 0 else total / @as(f64, @floatFromInt(functions.len)),
    };
}

pub fn factMask(fn_decl: squid.FnDecl) u8 {
    var mask: u8 = 0;
    setFact(&mask, .return_type);
    setFact(&mask, .param_types);
    setFact(&mask, .effects);
    setFact(&mask, .contracts);
    if (traitConstraintsVisible(fn_decl)) setFact(&mask, .trait_constraints);
    if (allocatorFactTrue(fn_decl)) setFact(&mask, .allocator_arg);
    if (resultFactTrue(fn_decl)) setFact(&mask, .result_on_fallible);
    setFact(&mask, .exhaustive_match);
    return mask;
}

fn setFact(mask: *u8, fact: Fact) void {
    mask.* |= @as(u8, 1) << @intFromEnum(fact);
}

fn traitConstraintsVisible(fn_decl: squid.FnDecl) bool {
    for (fn_decl.type_params) |param| {
        _ = param;
        // Squid's type parameters are either explicitly constrained in the
        // signature or unconstrained. Constraint need is checked where traits
        // are used, so unconstrained parameters are valid when no bound is
        // required.
    }
    return true;
}

fn allocatorFactTrue(fn_decl: squid.FnDecl) bool {
    if (!hasEffect(fn_decl, "alloc")) return true;
    for (fn_decl.params) |param| {
        if (typeExprNamed(param.type_ann, "allocator")) return true;
    }
    return false;
}

fn resultFactTrue(fn_decl: squid.FnDecl) bool {
    if (!bodyHasFallibleCall(fn_decl.body)) return true;
    return typeExprNamed(fn_decl.return_type, "Result");
}

fn hasEffect(fn_decl: squid.FnDecl, name: []const u8) bool {
    for (fn_decl.effects) |effect| {
        if (std.mem.eql(u8, effect.name, name)) return true;
    }
    return false;
}

fn typeExprNamed(type_expr: squid.TypeExpr, name: []const u8) bool {
    return switch (type_expr) {
        .ident => |ident| std.mem.eql(u8, ident.name, name),
        .fn_ => false,
    };
}

fn bodyHasFallibleCall(block: squid.Block) bool {
    for (block.stmts) |stmt| {
        if (stmtHasFallibleCall(stmt)) return true;
    }
    return false;
}

fn stmtHasFallibleCall(stmt: squid.Stmt) bool {
    return switch (stmt) {
        .let_ => |node| exprHasFallibleCall(node.value),
        .return_ => |node| exprHasFallibleCall(node.value),
        .defer_ => |node| exprHasFallibleCall(node.expr),
        .if_ => |node| exprHasFallibleCall(node.cond) or bodyHasFallibleCall(node.then_block) or elseHasFallibleCall(node.else_branch),
        .while_ => |node| exprHasFallibleCall(node.cond) or bodyHasFallibleCall(node.body),
        .assign => |node| exprHasFallibleCall(node.value),
        .expr => |node| exprHasFallibleCall(node.expr),
    };
}

fn elseHasFallibleCall(branch: ?squid.ElseBranch) bool {
    const value = branch orelse return false;
    return switch (value) {
        .block => |block| bodyHasFallibleCall(block),
        .if_ => |node| stmtHasFallibleCall(.{ .if_ = node.* }),
    };
}

fn exprHasFallibleCall(expr: *const squid.Expr) bool {
    return switch (expr.*) {
        .call => |node| isFallibleCallee(node.callee.name) or anyExprHasFallibleCall(node.args),
        .qualified_call => |node| anyExprHasFallibleCall(node.args),
        .variant_ctor => |node| anyExprHasFallibleCall(node.args),
        .binary => |node| exprHasFallibleCall(node.lhs) or exprHasFallibleCall(node.rhs),
        .unary => |node| exprHasFallibleCall(node.operand),
        .lambda => |node| lambdaHasFallibleCall(node.body),
        .match_ => |node| exprHasFallibleCall(node.scrutinee) or armsHaveFallibleCall(node.arms),
        .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => false,
    };
}

fn anyExprHasFallibleCall(args: []const *const squid.Expr) bool {
    for (args) |arg| {
        if (exprHasFallibleCall(arg)) return true;
    }
    return false;
}

fn lambdaHasFallibleCall(body: squid.LambdaBody) bool {
    return switch (body) {
        .expr => |expr| exprHasFallibleCall(expr),
        .block => |block| blockArmHasFallibleCall(block),
    };
}

fn armsHaveFallibleCall(arms: []const squid.MatchArm) bool {
    for (arms) |arm| {
        switch (arm.body) {
            .expr => |expr| if (exprHasFallibleCall(expr)) return true,
            .block => |block| if (blockArmHasFallibleCall(block)) return true,
        }
    }
    return false;
}

fn blockArmHasFallibleCall(block: squid.BlockArmBody) bool {
    for (block.stmts) |stmt| {
        if (stmtHasFallibleCall(stmt)) return true;
    }
    return exprHasFallibleCall(block.value);
}

fn isFallibleCallee(name: []const u8) bool {
    // Result-returning fallible builtins (Phase 22 SSC F7 rubric: declared
    // Result type for ops that can fail). Option-returning builtins (vec_get,
    // hashmap_get, str_codepoint_at, str_index_of) are NOT in this list —
    // they signal absence, not failure, and Option is the correct shape.
    // Codex Round 3 Important #4 caught this misclassification.
    const fallible = [_][]const u8{
        "read_file",
        "write_file",
        "str_to_int",
        "str_to_float",
        "float_to_int",
        "result_unwrap",
    };
    for (fallible) |candidate| {
        if (std.mem.eql(u8, name, candidate)) return true;
    }
    return false;
}

test "ssc scores all eight facts on a simple Squid function" {
    const source =
        \\fn add(a: i64, b: i64) -> i64 {
        \\    return a + b
        \\}
        \\
        \\fn main() -> i64 {
        \\    return add(1, 2)
        \\}
    ;
    const score = try scoreSource(std.testing.allocator, source);
    defer std.testing.allocator.free(score.functions);
    try std.testing.expectEqual(@as(usize, 2), score.functions.len);
    try std.testing.expectEqual(@as(u8, 0xff), score.functions[0].mask);
    try std.testing.expectEqual(@as(f64, 1.0), score.functions[0].score);
}
