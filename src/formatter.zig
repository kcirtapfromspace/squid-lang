const std = @import("std");
const squid = @import("squid");
const source_map = @import("source_map.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Writer = Io.Writer;

const CommentSlice = @FieldType(squid.LexResult, "comments");
const Comment = std.meta.Child(CommentSlice);

const ExprClass = enum {
    comparison,
    bit_or,
    bit_xor,
    bit_and,
    shift,
    additive,
    multiplicative,
    unary,
    primary,
};

const ExprParent = union(enum) {
    none,
    unary,
    binary_multiplicative: Side,
    binary_additive: Side,
    binary_shift: Side,
    binary_bit_and: Side,
    binary_bit_xor: Side,
    binary_bit_or: Side,
    binary_comparison,
};

const Side = enum {
    left,
    right,
};

pub fn format(
    allocator: Allocator,
    source: []const u8,
    comments: CommentSlice,
    module: *const squid.Module,
    writer: *Writer,
) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    var printer = try Printer.init(arena.allocator(), source, comments, module, writer);
    try printer.formatModule();
}

const Printer = struct {
    arena: Allocator,
    source: []const u8,
    comments: CommentSlice,
    module: *const squid.Module,
    writer: *Writer,
    line_starts: source_map.LineStarts,
    comment_index: usize = 0,

    fn init(
        arena: Allocator,
        source: []const u8,
        comments: CommentSlice,
        module: *const squid.Module,
        writer: *Writer,
    ) anyerror!Printer {
        return .{
            .arena = arena,
            .source = source,
            .comments = comments,
            .module = module,
            .writer = writer,
            .line_starts = try source_map.LineStarts.build(arena, source),
        };
    }

    fn formatModule(self: *Printer) anyerror!void {
        const first_visible = firstVisibleDeclIndex(self.module);
        if (first_visible == null) {
            if (self.comments.len == 0) {
                try self.writer.writeByte('\n');
                return;
            }

            while (self.comment_index < self.comments.len) {
                try self.emitStandaloneComment(self.comments[self.comment_index], 0);
                self.comment_index += 1;
            }
            return;
        }

        try self.emitStandaloneCommentsBefore(declStart(self.module.decls[first_visible.?]), 0);

        var emitted_any = false;
        var previous_was_import = false;
        for (self.module.decls, 0..) |decl, i| {
            if (squid.isSyntheticDecl(decl)) continue;
            const current_is_import = decl == .import;
            if (emitted_any) {
                try self.writer.writeByte('\n');
                if (!previous_was_import or !current_is_import) try self.writer.writeByte('\n');
                try self.emitStandaloneCommentsBefore(declStart(decl), 0);
            }
            emitted_any = true;
            previous_was_import = current_is_import;

            const limit_after = nextVisibleDeclStart(self.module, i + 1) orelse @as(u32, @intCast(self.source.len));
            try self.formatDecl(decl, 0, limit_after);
        }

        if (self.comment_index < self.comments.len) {
            try self.writer.writeByte('\n');
            while (self.comment_index < self.comments.len) {
                try self.emitStandaloneComment(self.comments[self.comment_index], 0);
                self.comment_index += 1;
            }
            return;
        }

        try self.writer.writeByte('\n');
    }

    fn formatDecl(self: *Printer, decl: squid.Decl, indent: usize, limit_after: u32) anyerror!void {
        switch (decl) {
            .import => |node| try self.formatImportDecl(node, indent, limit_after),
            .fn_ => |node| try self.formatFnDecl(node, indent, limit_after),
            .extern_fn => |node| try self.formatExternFnDecl(node, indent, limit_after),
            .enum_ => |node| try self.formatEnumDecl(node, indent, limit_after),
            .trait_ => |node| try self.formatTraitDecl(node, indent, limit_after),
            .impl => |node| try self.formatImplDecl(node, indent, limit_after),
        }
    }

    fn formatImportDecl(self: *Printer, node: squid.ImportDecl, indent: usize, limit_after: u32) anyerror!void {
        try writeIndent(self.writer, indent);
        try self.writer.writeAll("import \"");
        try self.writer.writeAll(node.path);
        try self.writer.writeByte('"');
        _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
    }

    fn formatExternFnDecl(self: *Printer, node: squid.ExternFnDecl, indent: usize, limit_after: u32) anyerror!void {
        const params_bounds = try self.findDelimitedAfter(node.name_span.end, typeExprSpan(node.return_type).start, '(', ')');

        try writeIndent(self.writer, indent);
        try self.writer.writeAll("extern fn ");
        try self.writer.writeAll(node.name);
        try self.formatParamList(node.params, indent, params_bounds.open, params_bounds.close);
        try self.writer.writeAll(" -> ");
        try self.formatTypeExpr(node.return_type, indent);

        for (node.effects) |effect| {
            try self.writer.writeByte(' ');
            try self.writer.writeByte('!');
            try self.writer.writeAll(effect.name);
        }

        try self.writer.writeAll(" from \"");
        try self.writer.writeAll(node.library);
        try self.writer.writeByte('"');
        _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
    }

    fn formatFnDecl(self: *Printer, node: squid.FnDecl, indent: usize, limit_after: u32) anyerror!void {
        const params_bounds = try self.findFnParamBounds(node);

        try writeIndent(self.writer, indent);
        try self.writer.writeAll("fn ");
        try self.writer.writeAll(node.name);
        if (node.type_params.len != 0) {
            const bounds = try self.findDelimitedAfter(node.name_span.end, node.body.span.start, '<', '>');
            try self.formatFnTypeParamList(node.type_params, indent, bounds.open, bounds.close);
        }
        try self.formatParamList(node.params, indent, params_bounds.open, params_bounds.close);

        for (node.effects) |effect| {
            try self.writer.writeByte(' ');
            try self.writer.writeByte('!');
            try self.writer.writeAll(effect.name);
        }

        try self.writer.writeAll(" -> ");
        try self.formatTypeExpr(node.return_type, indent);
        if (node.contracts.len == 0) {
            try self.writer.writeByte(' ');
            try self.formatBlock(node.body, indent);
        } else {
            try self.writer.writeByte('\n');
            try self.formatContracts(node, indent);
            try self.emitStandaloneCommentsBefore(node.body.span.start, indent + 4);
            try writeIndent(self.writer, indent);
            try self.formatBlock(node.body, indent);
        }
        _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
    }

    fn formatContracts(self: *Printer, node: squid.FnDecl, indent: usize) anyerror!void {
        for (node.contracts, 0..) |clause, i| {
            try self.emitStandaloneCommentsBefore(clause.span.start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.writer.writeAll(contractKindText(clause.kind));
            try self.writer.writeByte(' ');
            if (!(try self.formatGroupedBinaryExprIfAny(clause.expr, indent + 4))) {
                try self.formatExpr(clause.expr, indent + 4, .none);
            }
            const next_limit = if (i + 1 < node.contracts.len)
                node.contracts[i + 1].span.start
            else
                node.body.span.start;
            _ = try self.emitTrailingCommentIfAny(exprSpan(clause.expr).end, next_limit);
            try self.writer.writeByte('\n');
        }
    }

    fn formatEnumDecl(self: *Printer, node: squid.EnumDecl, indent: usize, limit_after: u32) anyerror!void {
        try writeIndent(self.writer, indent);
        try self.writer.writeAll("enum ");
        try self.writer.writeAll(node.name);

        if (node.type_params.len != 0) {
            const bounds = try self.findDelimitedAfter(node.name_span.end, node.span.end, '(', ')');
            try self.formatEnumTypeParamList(node.type_params, indent, bounds.open, bounds.close);
        }

        try self.writer.writeAll(" {\n");
        const closer_start = node.span.end - 1;

        for (node.variants, 0..) |variant, i| {
            try self.emitStandaloneCommentsBefore(variant.span.start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatEnumVariant(variant, indent + 4);
            try self.writer.writeByte(',');
            const next_limit = if (i + 1 < node.variants.len)
                node.variants[i + 1].span.start
            else
                closer_start;
            _ = try self.emitTrailingCommentIfAny(variant.span.end, next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(closer_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte('}');
        _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
    }

    fn formatTraitDecl(self: *Printer, node: squid.TraitDecl, indent: usize, limit_after: u32) anyerror!void {
        try writeIndent(self.writer, indent);
        try self.writer.writeAll("trait ");
        try self.writer.writeAll(node.name);
        try self.writer.writeAll(" {\n");
        const closer_start = node.span.end - 1;

        for (node.methods, 0..) |method, i| {
            try self.emitStandaloneCommentsBefore(method.span.start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatTraitMethodSig(method, indent + 4);
            const next_limit = if (i + 1 < node.methods.len)
                node.methods[i + 1].span.start
            else
                closer_start;
            _ = try self.emitTrailingCommentIfAny(method.span.end, next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(closer_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte('}');
        _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
    }

    fn formatTraitMethodSig(self: *Printer, node: squid.TraitMethodSig, indent: usize) anyerror!void {
        try self.writer.writeAll("fn ");
        try self.writer.writeAll(node.name);
        if (node.type_params.len != 0) {
            const bounds = try self.findDelimitedAfter(node.name_span.end, node.span.end, '<', '>');
            try self.formatFnTypeParamList(node.type_params, indent, bounds.open, bounds.close);
        }
        const params_bounds = try self.findDelimitedAfter(node.name_span.end, node.span.end, '(', ')');
        try self.formatParamList(node.params, indent, params_bounds.open, params_bounds.close);
        for (node.effects) |effect| {
            try self.writer.writeByte(' ');
            try self.writer.writeByte('!');
            try self.writer.writeAll(effect.name);
        }
        try self.writer.writeAll(" -> ");
        try self.formatTypeExpr(node.return_type, indent);
    }

    fn formatImplDecl(self: *Printer, node: squid.ImplDecl, indent: usize, limit_after: u32) anyerror!void {
        try writeIndent(self.writer, indent);
        try self.writer.writeAll("impl ");
        try self.writer.writeAll(node.trait_name);
        try self.writer.writeAll(" for ");
        try self.formatTypeExpr(node.type_expr, indent);
        try self.writer.writeAll(" {\n");
        const closer_start = node.span.end - 1;

        for (node.methods, 0..) |method, i| {
            try self.emitStandaloneCommentsBefore(method.span.start, indent + 4);
            try self.formatFnDecl(method, indent + 4, if (i + 1 < node.methods.len) node.methods[i + 1].span.start else closer_start);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(closer_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte('}');
        _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
    }

    fn formatEnumVariant(self: *Printer, node: squid.EnumVariant, indent: usize) anyerror!void {
        try self.writer.writeAll(node.name);
        if (node.payload_types.len == 0) return;

        const bounds = try self.findDelimitedAfter(node.name_span.end, node.span.end, '(', ')');
        try self.formatTypeList(node.payload_types, indent, bounds.open, bounds.close);
    }

    fn formatBlock(self: *Printer, block: squid.Block, indent: usize) anyerror!void {
        try self.writer.writeAll("{\n");
        const closer_start = block.span.end - 1;

        for (block.stmts, 0..) |stmt, i| {
            try self.emitStandaloneCommentsBefore(stmtStart(stmt), indent + 4);
            const limit_after = if (i + 1 < block.stmts.len)
                stmtStart(block.stmts[i + 1])
            else
                closer_start;
            try self.formatStmt(stmt, indent + 4, limit_after);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(closer_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte('}');
    }

    fn formatStmt(self: *Printer, stmt: squid.Stmt, indent: usize, limit_after: u32) anyerror!void {
        switch (stmt) {
            .let_ => |node| {
                try writeIndent(self.writer, indent);
                try self.writer.writeAll("let ");
                try self.writer.writeAll(node.name);
                if (node.type_ann) |type_ann| {
                    try self.writer.writeAll(": ");
                    try self.formatTypeExpr(type_ann, indent);
                }
                try self.writer.writeAll(" = ");
                if (!(try self.formatGroupedBinaryExprIfAny(node.value, indent))) {
                    try self.formatExpr(node.value, indent, .none);
                }
                _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
            },
            .return_ => |node| {
                try writeIndent(self.writer, indent);
                try self.writer.writeAll("return ");
                if (!(try self.formatGroupedBinaryExprIfAny(node.value, indent))) {
                    try self.formatExpr(node.value, indent, .none);
                }
                _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
            },
            .defer_ => |node| {
                try writeIndent(self.writer, indent);
                try self.writer.writeAll("defer ");
                if (!(try self.formatGroupedBinaryExprIfAny(node.expr, indent))) {
                    try self.formatExpr(node.expr, indent, .none);
                }
                _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
            },
            .if_ => |node| {
                try writeIndent(self.writer, indent);
                try self.formatIfStmtBody(node, indent, limit_after);
            },
            .while_ => |node| {
                try writeIndent(self.writer, indent);
                try self.writer.writeAll("while ");
                try self.formatExpr(node.cond, indent, .none);
                try self.writer.writeByte(' ');
                try self.formatBlock(node.body, indent);
                _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
            },
            .assign => |node| {
                try writeIndent(self.writer, indent);
                try self.writer.writeAll(node.target);
                try self.writer.writeAll(" = ");
                if (!(try self.formatGroupedBinaryExprIfAny(node.value, indent))) {
                    try self.formatExpr(node.value, indent, .none);
                }
                _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
            },
            .expr => |node| {
                try writeIndent(self.writer, indent);
                if (!(try self.formatGroupedBinaryExprIfAny(node.expr, indent))) {
                    try self.formatExpr(node.expr, indent, .none);
                }
                _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
            },
        }
    }

    fn formatIfStmtBody(self: *Printer, node: squid.IfStmt, indent: usize, limit_after: u32) anyerror!void {
        try self.writer.writeAll("if ");
        try self.formatExpr(node.cond, indent, .none);
        try self.writer.writeByte(' ');
        try self.formatBlock(node.then_block, indent);

        if (node.else_branch) |else_branch| {
            const else_start = elseBranchStart(else_branch);
            const break_chain = try self.emitTrailingCommentIfAny(node.then_block.span.end, else_start);
            if (break_chain) {
                try self.writer.writeByte('\n');
                try writeIndent(self.writer, indent);
                try self.writer.writeAll("else ");
            } else {
                try self.writer.writeAll(" else ");
            }

            switch (else_branch) {
                .block => |block| try self.formatBlock(block, indent),
                .if_ => |nested| try self.formatIfStmtBody(nested.*, indent, limit_after),
            }
        }

        _ = try self.emitTrailingCommentIfAny(node.span.end, limit_after);
    }

    fn formatExpr(self: *Printer, expr: *const squid.Expr, indent: usize, parent: ExprParent) anyerror!void {
        const wrapped = self.exprNeedsParens(expr, parent);
        if (wrapped) try self.writer.writeByte('(');

        switch (expr.*) {
            .int_lit => |node| {
                try self.writer.print("{d}", .{node.value});
                if (node.is_unsigned) try self.writer.writeByte('u');
            },
            .float_lit => |node| try self.writer.writeAll(self.slice(node.span)),
            .bool_lit => |node| try self.writer.writeAll(if (node.value) "true" else "false"),
            .str_lit => |node| try self.writer.writeAll(self.slice(node.span)),
            .ident => |node| try self.writer.writeAll(node.name),
            .result_ref => try self.writer.writeAll("result"),
            .lambda => |node| try self.formatLambdaExpr(node, indent),
            .binary => |node| {
                try self.formatExpr(node.lhs, indent, self.binaryParent(node.op, .left));
                try self.writer.writeByte(' ');
                try self.writer.writeAll(binaryOpText(node.op));
                try self.writer.writeByte(' ');
                try self.formatExpr(node.rhs, indent, self.binaryParent(node.op, .right));
            },
            .unary => |node| {
                try self.writer.writeAll(unaryOpText(node.op));
                try self.formatExpr(node.operand, indent, .unary);
            },
            .call => |node| {
                try self.writer.writeAll(node.callee.name);
                const bounds = try self.findDelimitedAfter(node.callee.span.end, node.span.end, '(', ')');
                try self.formatExprList(node.args, indent, bounds.open, bounds.close);
            },
            .qualified_call => |node| {
                try self.writer.writeAll(node.trait_name.name);
                try self.writer.writeAll("::");
                try self.writer.writeAll(node.method_name.name);
                const bounds = try self.findDelimitedAfter(node.method_name.span.end, node.span.end, '(', ')');
                try self.formatExprList(node.args, indent, bounds.open, bounds.close);
            },
            .variant_ctor => |node| {
                try self.writer.writeAll(node.enum_name);
                try self.writer.writeByte('.');
                try self.writer.writeAll(node.variant_name);
                if (node.args.len != 0) {
                    const bounds = try self.findDelimitedAfter(node.variant_name_span.end, node.span.end, '(', ')');
                    try self.formatExprList(node.args, indent, bounds.open, bounds.close);
                }
            },
            .match_ => |node| try self.formatMatchExpr(node, indent),
        }

        if (wrapped) try self.writer.writeByte(')');
    }

    fn formatLambdaExpr(self: *Printer, node: squid.LambdaExpr, indent: usize) anyerror!void {
        try self.writer.writeByte('|');
        for (node.params, 0..) |param, i| {
            if (i != 0) try self.writer.writeAll(", ");
            try self.formatParam(param, indent);
        }
        try self.writer.writeAll("| ");
        switch (node.body) {
            .expr => |body| try self.formatExpr(body, indent, .none),
            .block => |block| try self.formatBlockArmBody(block, indent),
        }
    }

    fn formatMatchExpr(self: *Printer, node: squid.MatchExpr, indent: usize) anyerror!void {
        try self.writer.writeAll("match ");
        try self.formatExpr(node.scrutinee, indent, .none);
        try self.writer.writeAll(" {\n");
        const closer_start = node.span.end - 1;

        for (node.arms, 0..) |arm, i| {
            try self.emitStandaloneCommentsBefore(arm.span.start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatPattern(arm.pattern, indent + 4);
            try self.writer.writeAll(" => ");
            try self.formatArmBody(arm.body, indent + 4);
            try self.writer.writeByte(',');
            const next_limit = if (i + 1 < node.arms.len)
                node.arms[i + 1].span.start
            else
                closer_start;
            _ = try self.emitTrailingCommentIfAny(arm.span.end, next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(closer_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte('}');
    }

    fn formatArmBody(self: *Printer, body: squid.ArmBody, indent: usize) anyerror!void {
        switch (body) {
            .expr => |expr| try self.formatExpr(expr, indent, .none),
            .block => |block| try self.formatBlockArmBody(block, indent),
        }
    }

    fn formatBlockArmBody(self: *Printer, block: squid.BlockArmBody, indent: usize) anyerror!void {
        try self.writer.writeAll("{\n");
        const closer_start = block.span.end - 1;

        for (block.stmts, 0..) |stmt, i| {
            try self.emitStandaloneCommentsBefore(stmtStart(stmt), indent + 4);
            const limit_after = if (i + 1 < block.stmts.len)
                stmtStart(block.stmts[i + 1])
            else
                exprSpan(block.value).start;
            try self.formatStmt(stmt, indent + 4, limit_after);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(exprSpan(block.value).start, indent + 4);
        try writeIndent(self.writer, indent + 4);
        if (!(try self.formatGroupedBinaryExprIfAny(block.value, indent + 4))) {
            try self.formatExpr(block.value, indent + 4, .none);
        }
        _ = try self.emitTrailingCommentIfAny(exprSpan(block.value).end, closer_start);
        try self.writer.writeByte('\n');

        try self.emitStandaloneCommentsBefore(closer_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte('}');
    }

    fn formatPattern(self: *Printer, pattern: squid.Pattern, indent: usize) anyerror!void {
        switch (pattern) {
            .wildcard => try self.writer.writeByte('_'),
            .variant => |node| {
                try self.writer.writeAll(node.enum_name);
                try self.writer.writeByte('.');
                try self.writer.writeAll(node.variant_name);
                if (node.bindings.len == 0) return;

                const bounds = try self.findDelimitedAfter(node.variant_name_span.end, node.span.end, '(', ')');
                try self.formatPatternBindingList(node.bindings, indent, bounds.open, bounds.close);
            },
        }
    }

    fn formatPatternBindingList(
        self: *Printer,
        bindings: []const squid.PatternBinding,
        indent: usize,
        open_start: u32,
        close_start: u32,
    ) anyerror!void {
        if (!self.hasCommentInRange(open_start, close_start)) {
            try self.writer.writeByte('(');
            for (bindings, 0..) |binding, i| {
                if (i != 0) try self.writer.writeAll(", ");
                try self.formatPatternBinding(binding);
            }
            try self.writer.writeByte(')');
            return;
        }

        try self.writer.writeAll("(\n");
        for (bindings, 0..) |binding, i| {
            try self.emitStandaloneCommentsBefore(patternBindingStart(binding), indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatPatternBinding(binding);
            try self.writer.writeByte(',');
            const next_limit = if (i + 1 < bindings.len)
                patternBindingStart(bindings[i + 1])
            else
                close_start;
            _ = try self.emitTrailingCommentIfAny(patternBindingEnd(binding), next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(close_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte(')');
    }

    fn formatPatternBinding(self: *Printer, binding: squid.PatternBinding) anyerror!void {
        switch (binding) {
            .ident => |ident| try self.writer.writeAll(ident.name),
            .wildcard => try self.writer.writeByte('_'),
        }
    }

    fn formatTypeExpr(self: *Printer, type_expr: squid.TypeExpr, indent: usize) anyerror!void {
        switch (type_expr) {
            .ident => |node| {
                try self.writer.writeAll(node.name);
                if (node.args.len == 0) return;

                const bounds = try self.findDelimitedAfter(node.name_span.end, node.span.end, '(', ')');
                try self.formatTypeList(node.args, indent, bounds.open, bounds.close);
            },
            .fn_ => |node| {
                try self.writer.writeAll("fn(");
                for (node.params, 0..) |param, i| {
                    if (i != 0) try self.writer.writeAll(", ");
                    try self.formatTypeExpr(param, indent);
                }
                try self.writer.writeAll(") -> ");
                try self.formatTypeExpr(node.return_type.*, indent);
                for (node.effects) |effect| {
                    try self.writer.print(" !{s}", .{effect.name});
                }
            },
        }
    }

    fn formatTypeList(
        self: *Printer,
        args: []const squid.TypeExpr,
        indent: usize,
        open_start: u32,
        close_start: u32,
    ) anyerror!void {
        if (!self.hasCommentInRange(open_start, close_start)) {
            try self.writer.writeByte('(');
            for (args, 0..) |arg, i| {
                if (i != 0) try self.writer.writeAll(", ");
                try self.formatTypeExpr(arg, indent);
            }
            try self.writer.writeByte(')');
            return;
        }

        try self.writer.writeAll("(\n");
        for (args, 0..) |arg, i| {
            try self.emitStandaloneCommentsBefore(typeExprSpan(arg).start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatTypeExpr(arg, indent + 4);
            try self.writer.writeByte(',');
            const next_limit = if (i + 1 < args.len)
                typeExprSpan(args[i + 1]).start
            else
                close_start;
            _ = try self.emitTrailingCommentIfAny(typeExprSpan(arg).end, next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(close_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte(')');
    }

    fn formatParamList(
        self: *Printer,
        params: []const squid.Param,
        indent: usize,
        open_start: u32,
        close_start: u32,
    ) anyerror!void {
        if (!self.hasCommentInRange(open_start, close_start)) {
            try self.writer.writeByte('(');
            for (params, 0..) |param, i| {
                if (i != 0) try self.writer.writeAll(", ");
                try self.formatParam(param, indent);
            }
            try self.writer.writeByte(')');
            return;
        }

        try self.writer.writeAll("(\n");
        for (params, 0..) |param, i| {
            try self.emitStandaloneCommentsBefore(param.name_span.start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatParam(param, indent + 4);
            try self.writer.writeByte(',');
            const next_limit = if (i + 1 < params.len)
                params[i + 1].name_span.start
            else
                close_start;
            _ = try self.emitTrailingCommentIfAny(paramEnd(param), next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(close_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte(')');
    }

    fn formatEnumTypeParamList(
        self: *Printer,
        params: []const squid.Ident,
        indent: usize,
        open_start: u32,
        close_start: u32,
    ) anyerror!void {
        if (!self.hasCommentInRange(open_start, close_start)) {
            try self.writer.writeByte('(');
            for (params, 0..) |param, i| {
                if (i != 0) try self.writer.writeAll(", ");
                try self.formatTypeParam(param);
            }
            try self.writer.writeByte(')');
            return;
        }

        try self.writer.writeAll("(\n");
        for (params, 0..) |param, i| {
            try self.emitStandaloneCommentsBefore(param.span.start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatTypeParam(param);
            try self.writer.writeByte(',');
            const next_limit = if (i + 1 < params.len)
                params[i + 1].span.start
            else
                close_start;
            _ = try self.emitTrailingCommentIfAny(param.span.end, next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(close_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte(')');
    }

    fn formatFnTypeParamList(
        self: *Printer,
        params: []const squid.Ident,
        indent: usize,
        open_start: u32,
        close_start: u32,
    ) anyerror!void {
        if (!self.hasCommentInRange(open_start, close_start)) {
            try self.writer.writeByte('<');
            for (params, 0..) |param, i| {
                if (i != 0) try self.writer.writeAll(", ");
                try self.formatTypeParam(param);
            }
            try self.writer.writeByte('>');
            return;
        }

        try self.writer.writeAll("<\n");
        for (params, 0..) |param, i| {
            try self.emitStandaloneCommentsBefore(param.span.start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatTypeParam(param);
            try self.writer.writeByte(',');
            const next_limit = if (i + 1 < params.len)
                params[i + 1].span.start
            else
                close_start;
            _ = try self.emitTrailingCommentIfAny(param.span.end, next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(close_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte('>');
    }

    fn formatTypeParam(self: *Printer, param: squid.Ident) anyerror!void {
        try self.writer.writeAll(param.name);
        if (param.constraints.len == 0) return;
        try self.writer.writeAll(": ");
        for (param.constraints, 0..) |constraint, i| {
            if (i != 0) try self.writer.writeAll(" + ");
            try self.writer.writeAll(constraint.name);
        }
    }

    fn formatExprList(
        self: *Printer,
        args: []const *const squid.Expr,
        indent: usize,
        open_start: u32,
        close_start: u32,
    ) anyerror!void {
        if (!self.hasCommentInRange(open_start, close_start)) {
            try self.writer.writeByte('(');
            for (args, 0..) |arg, i| {
                if (i != 0) try self.writer.writeAll(", ");
                try self.formatExpr(arg, indent, .none);
            }
            try self.writer.writeByte(')');
            return;
        }

        try self.writer.writeAll("(\n");
        for (args, 0..) |arg, i| {
            try self.emitStandaloneCommentsBefore(exprSpan(arg).start, indent + 4);
            try writeIndent(self.writer, indent + 4);
            try self.formatExpr(arg, indent + 4, .none);
            try self.writer.writeByte(',');
            const next_limit = if (i + 1 < args.len)
                exprSpan(args[i + 1]).start
            else
                close_start;
            _ = try self.emitTrailingCommentIfAny(exprSpan(arg).end, next_limit);
            try self.writer.writeByte('\n');
        }

        try self.emitStandaloneCommentsBefore(close_start, indent + 4);
        try writeIndent(self.writer, indent);
        try self.writer.writeByte(')');
    }

    fn formatParam(self: *Printer, param: squid.Param, indent: usize) anyerror!void {
        try self.writer.writeAll(param.name);
        try self.writer.writeAll(": ");
        try self.formatTypeExpr(param.type_ann, indent);
    }

    fn formatGroupedBinaryExprIfAny(self: *Printer, expr: *const squid.Expr, indent: usize) anyerror!bool {
        const node = switch (expr.*) {
            .binary => |node| node,
            else => return false,
        };
        const span = exprSpan(expr);
        if (!self.hasCommentInRange(span.start, span.end)) return false;
        if (!self.hasSimpleSurroundingParens(span)) return false;

        try self.writer.writeAll("(\n");
        try writeIndent(self.writer, indent + 4);
        try self.formatExpr(node.lhs, indent + 4, self.binaryParent(node.op, .left));
        try self.writer.writeByte(' ');
        try self.writer.writeAll(binaryOpText(node.op));
        if (try self.emitTrailingCommentIfAny(node.op_span.end, exprSpan(node.rhs).start)) {
            try self.writer.writeByte('\n');
            try writeIndent(self.writer, indent + 4);
            try self.formatExpr(node.rhs, indent + 4, self.binaryParent(node.op, .right));
        } else {
            try self.writer.writeByte(' ');
            try self.formatExpr(node.rhs, indent + 4, self.binaryParent(node.op, .right));
        }
        try self.writer.writeByte('\n');
        try writeIndent(self.writer, indent);
        try self.writer.writeByte(')');
        return true;
    }

    fn exprNeedsParens(self: *Printer, expr: *const squid.Expr, parent: ExprParent) bool {
        _ = self;
        const child_class = exprClass(expr);
        return switch (parent) {
            .none => false,
            .unary => child_class != .primary,
            .binary_multiplicative => |side| binaryExprNeedsParens(.multiplicative, child_class, side),
            .binary_additive => |side| binaryExprNeedsParens(.additive, child_class, side),
            .binary_shift => |side| binaryExprNeedsParens(.shift, child_class, side),
            .binary_bit_and => |side| binaryExprNeedsParens(.bit_and, child_class, side),
            .binary_bit_xor => |side| binaryExprNeedsParens(.bit_xor, child_class, side),
            .binary_bit_or => |side| binaryExprNeedsParens(.bit_or, child_class, side),
            .binary_comparison => binaryComparisonNeedsParens(child_class),
        };
    }

    fn binaryParent(self: *Printer, op: squid.BinaryOp, side: Side) ExprParent {
        _ = self;
        return switch (op) {
            .mul_, .div_, .rem_ => .{ .binary_multiplicative = side },
            .add, .sub => .{ .binary_additive = side },
            .shl_, .shr_, .lshr_ => .{ .binary_shift = side },
            .bit_and_ => .{ .binary_bit_and = side },
            .bit_xor_ => .{ .binary_bit_xor = side },
            .bit_or_ => .{ .binary_bit_or = side },
            .eq, .neq, .lt, .lte, .gt, .gte => .binary_comparison,
        };
    }

    fn emitStandaloneCommentsBefore(self: *Printer, limit: u32, indent: usize) anyerror!void {
        while (self.comment_index < self.comments.len and self.comments[self.comment_index].span.end <= limit) {
            try self.emitStandaloneComment(self.comments[self.comment_index], indent);
            self.comment_index += 1;
        }
    }

    fn emitStandaloneComment(self: *Printer, comment: Comment, indent: usize) anyerror!void {
        try writeIndent(self.writer, indent);
        try self.writer.writeAll(self.slice(comment.span));
        try self.writer.writeByte('\n');
    }

    fn emitTrailingCommentIfAny(self: *Printer, end: u32, limit: u32) anyerror!bool {
        if (self.comment_index >= self.comments.len) return false;
        const comment = self.comments[self.comment_index];
        if (comment.span.end > limit) return false;
        if (!self.sameLine(end, comment.span.start)) return false;

        try self.writer.writeByte(' ');
        try self.writer.writeAll(self.slice(comment.span));
        self.comment_index += 1;
        return true;
    }

    fn hasCommentInRange(self: *Printer, start: u32, end: u32) bool {
        var i = self.comment_index;
        while (i < self.comments.len) : (i += 1) {
            const comment = self.comments[i];
            if (comment.span.start >= end) break;
            if (comment.span.end > start) return true;
        }
        return false;
    }

    fn sameLine(self: *Printer, a: u32, b: u32) bool {
        return self.line_starts.lineIndex(a) == self.line_starts.lineIndex(b);
    }

    fn hasSimpleSurroundingParens(self: *Printer, span: squid.Span) bool {
        var i: usize = span.start;
        while (i > 0) {
            i -= 1;
            switch (self.source[i]) {
                ' ', '\t', '\n', '\r' => continue,
                '(' => break,
                else => return false,
            }
            break;
        } else return false;

        var j: usize = span.end;
        while (j < self.source.len) : (j += 1) {
            switch (self.source[j]) {
                ' ', '\t', '\n', '\r' => continue,
                ')' => return true,
                else => return false,
            }
        }
        return false;
    }

    fn slice(self: *Printer, span: squid.Span) []const u8 {
        return self.source[span.start..span.end];
    }

    fn findFnParamBounds(self: *Printer, node: squid.FnDecl) anyerror!struct { open: u32, close: u32 } {
        const open = try self.findByteForward(node.name_span.end, node.body.span.start, '(');
        const close = try self.findMatchingCloser(open, '(', ')');
        return .{ .open = open, .close = close };
    }

    fn findDelimitedAfter(
        self: *Printer,
        start: u32,
        limit: u32,
        open_ch: u8,
        close_ch: u8,
    ) anyerror!struct { open: u32, close: u32 } {
        const open = try self.findByteForward(start, limit, open_ch);
        const close = try self.findMatchingCloser(open, open_ch, close_ch);
        return .{ .open = open, .close = close };
    }

    fn findByteForward(self: *Printer, start: u32, limit: u32, needle: u8) anyerror!u32 {
        var i: usize = start;
        while (i < limit and i < self.source.len) : (i += 1) {
            if (self.source[i] == needle) return @intCast(i);
        }
        return error.UnexpectedFormatterShape;
    }

    fn findMatchingCloser(self: *Printer, open_start: u32, open_ch: u8, close_ch: u8) anyerror!u32 {
        var depth: usize = 0;
        var i: usize = open_start;
        while (i < self.source.len) : (i += 1) {
            const ch = self.source[i];
            if (ch == '"') {
                i = self.skipString(i);
                continue;
            }
            if (ch == '/' and i + 1 < self.source.len and self.source[i + 1] == '/') {
                i = self.skipComment(i);
                continue;
            }
            if (ch == open_ch) {
                depth += 1;
                continue;
            }
            if (ch == close_ch) {
                depth -= 1;
                if (depth == 0) return @intCast(i);
            }
        }
        return error.UnexpectedFormatterShape;
    }

    fn skipString(self: *Printer, start: usize) usize {
        var i = start + 1;
        while (i < self.source.len) : (i += 1) {
            const ch = self.source[i];
            if (ch == '\\') {
                if (i + 1 < self.source.len) i += 1;
                continue;
            }
            if (ch == '"' or ch == '\n' or ch == '\r') return i;
        }
        return self.source.len - 1;
    }

    fn skipComment(self: *Printer, start: usize) usize {
        var i = start;
        while (i < self.source.len and self.source[i] != '\n' and self.source[i] != '\r') : (i += 1) {}
        return if (i == 0) 0 else i - 1;
    }
};

fn exprClass(expr: *const squid.Expr) ExprClass {
    return switch (expr.*) {
        .binary => |node| switch (node.op) {
            .mul_, .div_, .rem_ => .multiplicative,
            .add, .sub => .additive,
            .shl_, .shr_, .lshr_ => .shift,
            .bit_and_ => .bit_and,
            .bit_xor_ => .bit_xor,
            .bit_or_ => .bit_or,
            .eq, .neq, .lt, .lte, .gt, .gte => .comparison,
        },
        .unary => .unary,
        else => .primary,
    };
}

fn binaryExprNeedsParens(parent_class: ExprClass, child_class: ExprClass, side: Side) bool {
    const parent_prec = @intFromEnum(parent_class);
    const child_prec = @intFromEnum(child_class);
    if (parent_prec > child_prec) return true;
    if (parent_prec < child_prec) return false;
    return side == .right;
}

fn binaryComparisonNeedsParens(child_class: ExprClass) bool {
    return child_class == .comparison;
}

fn declStart(decl: squid.Decl) u32 {
    return switch (decl) {
        .import => |node| node.span.start,
        .fn_ => |node| node.span.start,
        .extern_fn => |node| node.span.start,
        .enum_ => |node| node.span.start,
        .trait_ => |node| node.span.start,
        .impl => |node| node.span.start,
    };
}

fn firstVisibleDeclIndex(module: *const squid.Module) ?usize {
    for (module.decls, 0..) |decl, i| {
        if (!squid.isSyntheticDecl(decl)) return i;
    }
    return null;
}

fn nextVisibleDeclStart(module: *const squid.Module, start: usize) ?u32 {
    for (module.decls[start..]) |decl| {
        if (!squid.isSyntheticDecl(decl)) return declStart(decl);
    }
    return null;
}

fn stmtStart(stmt: squid.Stmt) u32 {
    return stmtSpan(stmt).start;
}

fn stmtSpan(stmt: squid.Stmt) squid.Span {
    return switch (stmt) {
        .let_ => |node| node.span,
        .return_ => |node| node.span,
        .defer_ => |node| node.span,
        .if_ => |node| node.span,
        .while_ => |node| node.span,
        .assign => |node| node.span,
        .expr => |node| node.span,
    };
}

fn exprSpan(expr: *const squid.Expr) squid.Span {
    return switch (expr.*) {
        .int_lit => |node| node.span,
        .float_lit => |node| node.span,
        .bool_lit => |node| node.span,
        .str_lit => |node| node.span,
        .ident => |node| node.span,
        .result_ref => |node| node.span,
        .lambda => |node| node.span,
        .binary => |node| node.span,
        .unary => |node| node.span,
        .call => |node| node.span,
        .qualified_call => |node| node.span,
        .variant_ctor => |node| node.span,
        .match_ => |node| node.span,
    };
}

fn elseBranchStart(branch: squid.ElseBranch) u32 {
    return switch (branch) {
        .block => |block| block.span.start,
        .if_ => |node| node.span.start,
    };
}

fn paramEnd(param: squid.Param) u32 {
    return typeExprSpan(param.type_ann).end;
}

fn typeExprSpan(type_expr: squid.TypeExpr) squid.Span {
    return switch (type_expr) {
        .ident => |node| node.span,
        .fn_ => |node| node.span,
    };
}

fn patternBindingStart(binding: squid.PatternBinding) u32 {
    return switch (binding) {
        .ident => |ident| ident.span.start,
        .wildcard => |span| span.start,
    };
}

fn patternBindingEnd(binding: squid.PatternBinding) u32 {
    return switch (binding) {
        .ident => |ident| ident.span.end,
        .wildcard => |span| span.end,
    };
}

fn binaryOpText(op: squid.BinaryOp) []const u8 {
    return switch (op) {
        .add => "+",
        .sub => "-",
        .mul_ => "*",
        .div_ => "/",
        .rem_ => "%",
        .bit_and_ => "&",
        .bit_or_ => "|",
        .bit_xor_ => "^",
        .shl_ => "<<",
        .shr_ => ">>",
        .lshr_ => ">>>",
        .eq => "==",
        .neq => "!=",
        .lt => "<",
        .lte => "<=",
        .gt => ">",
        .gte => ">=",
    };
}

fn unaryOpText(op: squid.UnaryOp) []const u8 {
    return switch (op) {
        .neg => "-",
        .bitnot => "~",
    };
}

fn contractKindText(kind: squid.ContractKind) []const u8 {
    return switch (kind) {
        .requires_ => "requires",
        .ensures_ => "ensures",
    };
}

fn writeIndent(writer: *Writer, indent: usize) !void {
    var i: usize = 0;
    while (i < indent) : (i += 1) try writer.writeByte(' ');
}
