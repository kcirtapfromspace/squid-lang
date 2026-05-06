const std = @import("std");
const squid = @import("squid");

const Allocator = std.mem.Allocator;

pub const FnContextScore = struct {
    name: []const u8,
    body_loc: u32,
    signature_loc: u32,
    imported_public_loc: u32,
    trait_impl_loc: u32,
    required_loc: u32,
};

pub const CorpusScore = struct {
    functions: []const FnContextScore,
    average_required_loc: f64,
};

pub fn scoreSource(alloc: Allocator, source: []const u8) !CorpusScore {
    var lex_result = try squid.tokenize(alloc, source);
    defer lex_result.deinit(alloc);
    if (lex_result.errors.len != 0) return error.InvalidCorpus;

    var parse_result = try squid.parse(alloc, source, lex_result.tokens);
    defer parse_result.deinit();
    if (parse_result.errors.len != 0) return error.InvalidCorpus;

    return scoreModule(alloc, source, &parse_result.module, null);
}

pub fn scoreModule(
    alloc: Allocator,
    source: []const u8,
    module: *const squid.Module,
    graph: ?*const squid.GraphContext,
) !CorpusScore {
    var rows: std.ArrayList(FnContextScore) = .empty;
    var total: u64 = 0;

    for (module.decls, 0..) |decl, decl_index| {
        const fn_decl = switch (decl) {
            .fn_ => |node| node,
            else => continue,
        };
        if (fn_decl.synthetic) continue;

        var callees: std.ArrayList([]const u8) = .empty;
        defer callees.deinit(alloc);
        try collectBlockCallees(alloc, fn_decl.body, &callees);

        const decl_source = sourceForDecl(graph, source, decl_index);
        const body_loc = locForSpan(decl_source, fn_decl.body.span);
        const signature_loc = try calleeSignatureLoc(source, module, graph, callees.items);
        const imported_public_loc = importedPublicLoc(source, module, graph, decl_index);
        const trait_impl_loc = traitImplLoc(source, module, graph, fn_decl.body);
        const required = body_loc + signature_loc + imported_public_loc + trait_impl_loc;

        try rows.append(alloc, .{
            .name = fn_decl.name,
            .body_loc = body_loc,
            .signature_loc = signature_loc,
            .imported_public_loc = imported_public_loc,
            .trait_impl_loc = trait_impl_loc,
            .required_loc = required,
        });
        total += required;
    }

    const functions = try rows.toOwnedSlice(alloc);
    return .{
        .functions = functions,
        .average_required_loc = if (functions.len == 0) 0 else @as(f64, @floatFromInt(total)) / @as(f64, @floatFromInt(functions.len)),
    };
}

pub fn locForSpan(source: []const u8, span: squid.Span) u32 {
    if (span.end <= span.start) return 0;
    if (span.start >= source.len) return 0;
    var loc: u32 = 1;
    for (source[span.start..@min(span.end, source.len)]) |byte| {
        if (byte == '\n') loc += 1;
    }
    return loc;
}

fn calleeSignatureLoc(
    source: []const u8,
    module: *const squid.Module,
    graph: ?*const squid.GraphContext,
    callees: []const []const u8,
) !u32 {
    var total: u32 = 0;
    for (callees) |callee| {
        const found = findFn(module, callee) orelse continue;
        total += signatureLoc(sourceForDecl(graph, source, found.decl_index), found.decl);
    }
    return total;
}

fn signatureLoc(source: []const u8, fn_decl: squid.FnDecl) u32 {
    const sig_end = @min(fn_decl.body.span.start + 1, fn_decl.span.end);
    return locForSpan(source, .{ .start = fn_decl.span.start, .end = sig_end });
}

fn importedPublicLoc(
    source: []const u8,
    module: *const squid.Module,
    graph: ?*const squid.GraphContext,
    decl_index: usize,
) u32 {
    const ctx = graph orelse return 0;
    if (decl_index >= ctx.decl_files.len) return 0;
    const file_id = ctx.decl_files[decl_index];
    if (file_id >= ctx.file_imports.len) return 0;

    var total: u32 = 0;
    for (module.decls, 0..) |decl, other_index| {
        if (squid.isSyntheticDecl(decl)) continue;
        if (other_index >= ctx.decl_files.len) continue;
        const other_file = ctx.decl_files[other_index];
        if (!directlyImported(ctx, file_id, other_file)) continue;
        total += switch (decl) {
            .fn_ => |fn_decl| signatureLoc(sourceForGraph(ctx, source, other_file), fn_decl),
            .extern_fn => |extern_decl| locForSpan(sourceForGraph(ctx, source, other_file), extern_decl.span),
            .enum_ => |enum_decl| locForSpan(sourceForGraph(ctx, source, other_file), enum_decl.span),
            .trait_ => |trait_decl| locForSpan(sourceForGraph(ctx, source, other_file), trait_decl.span),
            .impl, .import => 0,
        };
    }
    return total;
}

fn sourceForGraph(graph: *const squid.GraphContext, fallback: []const u8, file_id: squid.FileId) []const u8 {
    if (file_id < graph.files.len) return graph.files[file_id].source;
    return fallback;
}

fn sourceForDecl(graph: ?*const squid.GraphContext, fallback: []const u8, decl_index: usize) []const u8 {
    const ctx = graph orelse return fallback;
    if (decl_index >= ctx.decl_files.len) return fallback;
    return sourceForGraph(ctx, fallback, ctx.decl_files[decl_index]);
}

fn directlyImported(graph: *const squid.GraphContext, from: squid.FileId, to: squid.FileId) bool {
    if (from >= graph.file_imports.len) return false;
    for (graph.file_imports[from]) |imported| {
        if (imported == to) return true;
    }
    return false;
}

fn traitImplLoc(source: []const u8, module: *const squid.Module, graph: ?*const squid.GraphContext, body: squid.Block) u32 {
    if (!blockHasQualifiedCall(body)) return 0;
    var total: u32 = 0;
    for (module.decls, 0..) |decl, decl_index| {
        switch (decl) {
            .impl => |impl_decl| total += locForSpan(sourceForDecl(graph, source, decl_index), impl_decl.span),
            else => {},
        }
    }
    return total;
}

const FnDeclRef = struct {
    decl_index: usize,
    decl: squid.FnDecl,
};

fn findFn(module: *const squid.Module, name: []const u8) ?FnDeclRef {
    for (module.decls, 0..) |decl, decl_index| {
        switch (decl) {
            .fn_ => |fn_decl| if (std.mem.eql(u8, fn_decl.name, name)) return .{
                .decl_index = decl_index,
                .decl = fn_decl,
            },
            else => {},
        }
    }
    return null;
}

fn collectBlockCallees(alloc: Allocator, block: squid.Block, callees: *std.ArrayList([]const u8)) Allocator.Error!void {
    for (block.stmts) |stmt| try collectStmtCallees(alloc, stmt, callees);
}

fn collectStmtCallees(alloc: Allocator, stmt: squid.Stmt, callees: *std.ArrayList([]const u8)) Allocator.Error!void {
    switch (stmt) {
        .let_ => |node| try collectExprCallees(alloc, node.value, callees),
        .return_ => |node| try collectExprCallees(alloc, node.value, callees),
        .defer_ => |node| try collectExprCallees(alloc, node.expr, callees),
        .if_ => |node| {
            try collectExprCallees(alloc, node.cond, callees);
            try collectBlockCallees(alloc, node.then_block, callees);
            if (node.else_branch) |branch| switch (branch) {
                .block => |block| try collectBlockCallees(alloc, block, callees),
                .if_ => |nested| try collectStmtCallees(alloc, .{ .if_ = nested.* }, callees),
            };
        },
        .while_ => |node| {
            try collectExprCallees(alloc, node.cond, callees);
            try collectBlockCallees(alloc, node.body, callees);
        },
        .assign => |node| try collectExprCallees(alloc, node.value, callees),
        .expr => |node| try collectExprCallees(alloc, node.expr, callees),
    }
}

fn collectExprCallees(alloc: Allocator, expr: *const squid.Expr, callees: *std.ArrayList([]const u8)) Allocator.Error!void {
    switch (expr.*) {
        .call => |node| {
            try appendUnique(alloc, callees, node.callee.name);
            for (node.args) |arg| try collectExprCallees(alloc, arg, callees);
        },
        .qualified_call => |node| for (node.args) |arg| try collectExprCallees(alloc, arg, callees),
        .variant_ctor => |node| for (node.args) |arg| try collectExprCallees(alloc, arg, callees),
        .binary => |node| {
            try collectExprCallees(alloc, node.lhs, callees);
            try collectExprCallees(alloc, node.rhs, callees);
        },
        .unary => |node| try collectExprCallees(alloc, node.operand, callees),
        .lambda => |node| switch (node.body) {
            .expr => |body_expr| try collectExprCallees(alloc, body_expr, callees),
            .block => |block| try collectBlockArmCallees(alloc, block, callees),
        },
        .match_ => |node| {
            try collectExprCallees(alloc, node.scrutinee, callees);
            for (node.arms) |arm| switch (arm.body) {
                .expr => |arm_expr| try collectExprCallees(alloc, arm_expr, callees),
                .block => |block| try collectBlockArmCallees(alloc, block, callees),
            };
        },
        .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => {},
    }
}

fn collectBlockArmCallees(alloc: Allocator, block: squid.BlockArmBody, callees: *std.ArrayList([]const u8)) Allocator.Error!void {
    for (block.stmts) |stmt| try collectStmtCallees(alloc, stmt, callees);
    try collectExprCallees(alloc, block.value, callees);
}

fn appendUnique(alloc: Allocator, list: *std.ArrayList([]const u8), name: []const u8) Allocator.Error!void {
    for (list.items) |existing| {
        if (std.mem.eql(u8, existing, name)) return;
    }
    try list.append(alloc, name);
}

fn blockHasQualifiedCall(block: squid.Block) bool {
    for (block.stmts) |stmt| {
        if (stmtHasQualifiedCall(stmt)) return true;
    }
    return false;
}

fn stmtHasQualifiedCall(stmt: squid.Stmt) bool {
    return switch (stmt) {
        .let_ => |node| exprHasQualifiedCall(node.value),
        .return_ => |node| exprHasQualifiedCall(node.value),
        .defer_ => |node| exprHasQualifiedCall(node.expr),
        .if_ => |node| exprHasQualifiedCall(node.cond) or blockHasQualifiedCall(node.then_block) or elseHasQualifiedCall(node.else_branch),
        .while_ => |node| exprHasQualifiedCall(node.cond) or blockHasQualifiedCall(node.body),
        .assign => |node| exprHasQualifiedCall(node.value),
        .expr => |node| exprHasQualifiedCall(node.expr),
    };
}

fn elseHasQualifiedCall(branch: ?squid.ElseBranch) bool {
    const value = branch orelse return false;
    return switch (value) {
        .block => |block| blockHasQualifiedCall(block),
        .if_ => |node| stmtHasQualifiedCall(.{ .if_ = node.* }),
    };
}

fn exprHasQualifiedCall(expr: *const squid.Expr) bool {
    return switch (expr.*) {
        .qualified_call => true,
        .call => |node| anyExprHasQualifiedCall(node.args),
        .variant_ctor => |node| anyExprHasQualifiedCall(node.args),
        .binary => |node| exprHasQualifiedCall(node.lhs) or exprHasQualifiedCall(node.rhs),
        .unary => |node| exprHasQualifiedCall(node.operand),
        .lambda => |node| switch (node.body) {
            .expr => |body_expr| exprHasQualifiedCall(body_expr),
            .block => |block| blockArmHasQualifiedCall(block),
        },
        .match_ => |node| exprHasQualifiedCall(node.scrutinee) or armsHaveQualifiedCall(node.arms),
        .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => false,
    };
}

fn anyExprHasQualifiedCall(args: []const *const squid.Expr) bool {
    for (args) |arg| {
        if (exprHasQualifiedCall(arg)) return true;
    }
    return false;
}

fn blockArmHasQualifiedCall(block: squid.BlockArmBody) bool {
    for (block.stmts) |stmt| {
        if (stmtHasQualifiedCall(stmt)) return true;
    }
    return exprHasQualifiedCall(block.value);
}

fn armsHaveQualifiedCall(arms: []const squid.MatchArm) bool {
    for (arms) |arm| switch (arm.body) {
        .expr => |expr| if (exprHasQualifiedCall(expr)) return true,
        .block => |block| if (blockArmHasQualifiedCall(block)) return true,
    };
    return false;
}

test "cer counts function body plus callee signatures" {
    const source =
        \\fn inc(n: i64) -> i64 {
        \\    return n + 1
        \\}
        \\
        \\fn main() -> i64 {
        \\    return inc(1)
        \\}
    ;
    const score = try scoreSource(std.testing.allocator, source);
    defer std.testing.allocator.free(score.functions);
    try std.testing.expectEqual(@as(usize, 2), score.functions.len);
    try std.testing.expect(score.functions[1].required_loc > score.functions[1].body_loc);
}
