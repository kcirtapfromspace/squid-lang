const std = @import("std");
const squid = @import("squid");

const Allocator = std.mem.Allocator;
const Io = std.Io;

const zero_span = squid.Span{ .start = 0, .end = 0 };

pub fn runFnI64WithIo(
    alloc: Allocator,
    io: Io,
    module: *const squid.Module,
    fn_name: []const u8,
    input: i64,
) !i64 {
    if (std.mem.eql(u8, fn_name, "main")) return error.UnsupportedFuzzTarget;
    if (std.mem.eql(u8, fn_name, "__fuzz_main")) return error.UnsupportedFuzzTarget;

    const target = findFn(module, fn_name) orelse return error.UnknownFuzzTarget;

    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const fuzz_module = try moduleWithFuzzMain(arena, module, target, input);
    var check_result = try squid.check(alloc, &fuzz_module);
    defer check_result.deinit();
    if (!check_result.ok()) return error.InvalidFuzzWrapper;

    const result = try squid.runWithIo(io, alloc, &fuzz_module, &check_result);
    return switch (result) {
        .ok => |n| n,
        .runtime_error => error.FuzzRuntimeError,
    };
}

fn moduleWithFuzzMain(
    arena: Allocator,
    module: *const squid.Module,
    target: squid.FnDecl,
    input: i64,
) !squid.Module {
    var count: usize = 2;
    for (module.decls) |decl| {
        switch (decl) {
            .fn_ => |fn_decl| {
                if (!std.mem.eql(u8, fn_decl.name, "main")) count += 1;
                if (std.mem.eql(u8, fn_decl.name, "__fuzz_main")) count -= 1;
            },
            else => count += 1,
        }
    }

    const decls = try arena.alloc(squid.Decl, count);
    var out: usize = 0;
    for (module.decls) |decl| {
        switch (decl) {
            .fn_ => |fn_decl| {
                if (std.mem.eql(u8, fn_decl.name, "main")) continue;
                if (std.mem.eql(u8, fn_decl.name, "__fuzz_main")) continue;
            },
            else => {},
        }
        decls[out] = decl;
        out += 1;
    }
    decls[out] = .{ .fn_ = try fuzzTarget(arena, target, input) };
    out += 1;
    decls[out] = .{ .fn_ = try fuzzMain(arena, target.effects) };
    return .{ .decls = decls };
}

fn fuzzTarget(arena: Allocator, target: squid.FnDecl, input: i64) !squid.FnDecl {
    const call_expr = try arena.create(squid.Expr);
    const arg_expr = try makeI64Expr(arena, input);
    const args = try arena.alloc(*const squid.Expr, 1);
    args[0] = arg_expr;
    call_expr.* = .{ .call = .{
        .callee = .{ .name = target.name, .span = zero_span, .constraints = &.{} },
        .args = args,
        .span = zero_span,
    } };

    const stmts = try arena.alloc(squid.Stmt, 1);
    stmts[0] = .{ .return_ = .{ .value = call_expr, .span = zero_span } };

    return .{
        .name = "__fuzz_main",
        .name_span = zero_span,
        .type_params = &.{},
        .params = &.{},
        .effects = target.effects,
        .return_type = i64Type(),
        .contracts = &.{},
        .body = .{ .stmts = stmts, .span = zero_span },
        .span = zero_span,
    };
}

fn fuzzMain(arena: Allocator, effects: []const squid.EffectRef) !squid.FnDecl {
    const call_expr = try arena.create(squid.Expr);
    call_expr.* = .{ .call = .{
        .callee = .{ .name = "__fuzz_main", .span = zero_span, .constraints = &.{} },
        .args = &.{},
        .span = zero_span,
    } };

    const stmts = try arena.alloc(squid.Stmt, 1);
    stmts[0] = .{ .return_ = .{ .value = call_expr, .span = zero_span } };

    return .{
        .name = "main",
        .name_span = zero_span,
        .type_params = &.{},
        .params = &.{},
        .effects = effects,
        .return_type = i64Type(),
        .contracts = &.{},
        .body = .{ .stmts = stmts, .span = zero_span },
        .span = zero_span,
    };
}

fn makeI64Expr(arena: Allocator, value: i64) !*const squid.Expr {
    if (value == std.math.minInt(i64)) {
        const left = try makeBinary(arena, .sub, try makeIntLit(arena, 0), try makeIntLit(arena, @intCast(std.math.maxInt(i64))));
        return makeBinary(arena, .sub, left, try makeIntLit(arena, 1));
    }
    if (value < 0) {
        const expr = try arena.create(squid.Expr);
        expr.* = .{ .unary = .{
            .op = .neg,
            .op_span = zero_span,
            .operand = try makeIntLit(arena, @intCast(-value)),
            .span = zero_span,
        } };
        return expr;
    }
    return makeIntLit(arena, @intCast(value));
}

fn makeIntLit(arena: Allocator, value: u64) !*const squid.Expr {
    const expr = try arena.create(squid.Expr);
    expr.* = .{ .int_lit = .{ .value = value, .span = zero_span } };
    return expr;
}

fn makeBinary(
    arena: Allocator,
    op: squid.BinaryOp,
    lhs: *const squid.Expr,
    rhs: *const squid.Expr,
) !*const squid.Expr {
    const expr = try arena.create(squid.Expr);
    expr.* = .{ .binary = .{
        .op = op,
        .op_span = zero_span,
        .lhs = lhs,
        .rhs = rhs,
        .span = zero_span,
    } };
    return expr;
}

fn i64Type() squid.TypeExpr {
    return .{ .ident = .{
        .name = "i64",
        .name_span = zero_span,
        .args = &.{},
        .span = zero_span,
    } };
}

fn findFn(module: *const squid.Module, name: []const u8) ?squid.FnDecl {
    for (module.decls) |decl| {
        switch (decl) {
            .fn_ => |fn_decl| if (std.mem.eql(u8, fn_decl.name, name)) return fn_decl,
            else => {},
        }
    }
    return null;
}

test "str fuzz helper runs a synthesized main wrapper" {
    const source =
        \\fn inc(n: i64) -> i64 {
        \\    return n + 1
        \\}
        \\fn main() -> i64 {
        \\    return inc(41)
        \\}
    ;
    var lex_result = try squid.tokenize(std.testing.allocator, source);
    defer lex_result.deinit(std.testing.allocator);
    var parse_result = try squid.parse(std.testing.allocator, source, lex_result.tokens);
    defer parse_result.deinit();

    const got = try runFnI64WithIo(std.testing.allocator, std.testing.io, &parse_result.module, "inc", 4);
    try std.testing.expectEqual(@as(i64, 5), got);
}
