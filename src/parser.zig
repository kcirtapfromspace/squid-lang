const std = @import("std");
const ast = @import("ast.zig");
const token_mod = @import("token.zig");

const Allocator = std.mem.Allocator;
const Token = token_mod.Token;
const TokenKind = token_mod.TokenKind;
const Span = token_mod.Span;

pub const ParseErrorKind = enum {
    unexpected_token,
    expected_ident,
    expected_callee_ident,
    expected_lparen,
    expected_rparen,
    expected_lbrace,
    expected_rbrace,
    expected_arrow,
    expected_type,
    expected_expression,
    expected_statement_terminator,
    expected_top_level_decl,
    expected_eq,
    expected_return_value,
    integer_too_large,
};

pub const ParseError = struct {
    kind: ParseErrorKind,
    span: Span,
};

pub const ParseResult = struct {
    module: ast.Module,
    errors: []const ParseError,
    arena: *std.heap.ArenaAllocator,
    gpa: Allocator,

    pub fn deinit(self: *ParseResult) void {
        self.arena.deinit();
        self.gpa.destroy(self.arena);
        self.* = undefined;
    }
};

pub fn parse(
    gpa: Allocator,
    source: []const u8,
    tokens: []const Token,
) Allocator.Error!ParseResult {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();

    var parser = Parser{
        .source = source,
        .tokens = tokens,
        .alloc = arena.allocator(),
    };

    const module = try parser.parseModule();
    const errors = try parser.errors.toOwnedSlice(parser.alloc);

    return .{
        .module = module,
        .errors = errors,
        .arena = arena,
        .gpa = gpa,
    };
}

const Parser = struct {
    source: []const u8,
    tokens: []const Token,
    alloc: Allocator,
    index: usize = 0,
    paren_depth: usize = 0,
    errors: std.ArrayList(ParseError) = .empty,

    fn parseModule(self: *Parser) Allocator.Error!ast.Module {
        var decls: std.ArrayList(ast.FnDecl) = .empty;

        self.consumeNewlines();
        while (!self.atRaw(.eof)) {
            const start_index = self.index;
            if (!self.atRaw(.kw_fn)) {
                try self.addError(.expected_top_level_decl, self.currentRaw().span);
                self.recoverToTopLevel();
                if (self.index == start_index and !self.atRaw(.eof)) {
                    _ = self.advanceRaw();
                }
                self.consumeNewlines();
                continue;
            }

            const decl = try self.parseFnDecl();
            try decls.append(self.alloc, decl);
            self.consumeNewlines();

            if (self.index == start_index and !self.atRaw(.eof)) {
                _ = self.advanceRaw();
            }
        }

        return .{ .decls = try decls.toOwnedSlice(self.alloc) };
    }

    fn parseFnDecl(self: *Parser) Allocator.Error!ast.FnDecl {
        const fn_token = self.advanceRaw();

        const name = try self.parseRequiredIdentOrDummy(.expected_ident);

        var params: []const ast.Param = &.{};
        if (self.match(.lparen)) {
            params = try self.parseParamList();
        } else {
            try self.addError(.expected_lparen, self.currentRaw().span);
            self.recoverFnHeader();
        }

        const effects = try self.parseEffects();

        if (!self.match(.arrow)) {
            try self.addError(.expected_arrow, self.currentRaw().span);
        }

        const return_type = try self.parseTypeOrDummy();
        const body = try self.parseBlock();

        return .{
            .name = name.name,
            .name_span = name.span,
            .params = params,
            .effects = effects,
            .return_type = return_type,
            .body = body,
            .span = spanFromTo(fn_token.span, body.span),
        };
    }

    fn parseParamList(self: *Parser) Allocator.Error![]const ast.Param {
        var params: std.ArrayList(ast.Param) = .empty;

        self.paren_depth += 1;
        defer self.paren_depth -= 1;

        self.skipNewlinesInParens();
        while (!self.at(.eof) and !self.at(.rparen)) {
            if (try self.parseParam()) |param| {
                try params.append(self.alloc, param);
            }

            self.skipNewlinesInParens();
            if (self.match(.comma)) {
                self.skipNewlinesInParens();
                continue;
            }
            if (self.at(.rparen)) break;

            try self.addError(.unexpected_token, self.current().span);
            self.recoverInParenList();
            self.skipNewlinesInParens();
            if (self.match(.comma)) {
                self.skipNewlinesInParens();
                continue;
            }
            break;
        }

        if (!self.match(.rparen)) {
            try self.addError(.expected_rparen, self.currentRaw().span);
            self.recoverFnHeader();
        }

        return params.toOwnedSlice(self.alloc);
    }

    fn parseParam(self: *Parser) Allocator.Error!?ast.Param {
        if (!self.at(.ident)) {
            try self.addError(.expected_ident, self.current().span);
            self.recoverInParenList();
            return null;
        }

        const name_token = self.advance();
        if (!self.match(.colon)) {
            try self.addError(.unexpected_token, self.current().span);
            self.recoverInParenList();
            return null;
        }

        if (!self.at(.ident)) {
            try self.addError(.expected_type, self.current().span);
            self.recoverInParenList();
            return null;
        }

        const type_ann = try self.parseType();
        return .{
            .name = self.sliceForSpan(name_token.span),
            .name_span = name_token.span,
            .type_ann = type_ann,
        };
    }

    fn parseEffects(self: *Parser) Allocator.Error![]const ast.EffectRef {
        var effects: std.ArrayList(ast.EffectRef) = .empty;

        while (self.atRaw(.bang)) {
            const bang = self.advanceRaw();
            if (!self.atRaw(.ident)) {
                try self.addError(.expected_ident, self.currentRaw().span);
                if (!self.atRaw(.arrow) and !self.atRaw(.bang) and !self.atRaw(.lbrace) and !self.atRaw(.newline) and !self.atRaw(.eof)) {
                    _ = self.advanceRaw();
                }
                continue;
            }

            const ident = self.advanceRaw();
            try effects.append(self.alloc, .{
                .name = self.sliceForSpan(ident.span),
                .span = .{ .start = bang.span.start, .end = ident.span.end },
            });
        }

        return effects.toOwnedSlice(self.alloc);
    }

    fn parseType(self: *Parser) Allocator.Error!ast.TypeExpr {
        const ident = self.advance();
        return .{
            .name = self.sliceForSpan(ident.span),
            .span = ident.span,
        };
    }

    fn parseTypeOrDummy(self: *Parser) Allocator.Error!ast.TypeExpr {
        if (self.atRaw(.ident)) {
            const ident = self.advanceRaw();
            return .{
                .name = self.sliceForSpan(ident.span),
                .span = ident.span,
            };
        }

        const span = self.currentRaw().span;
        try self.addError(.expected_type, span);
        return .{
            .name = self.emptySliceAt(span),
            .span = span,
        };
    }

    fn parseBlock(self: *Parser) Allocator.Error!ast.Block {
        if (!self.atRaw(.lbrace)) {
            const span = self.currentRaw().span;
            try self.addError(.expected_lbrace, span);
            return .{
                .stmts = &.{},
                .span = span,
            };
        }
        const lbrace = self.advanceRaw();

        var stmts: std.ArrayList(ast.Stmt) = .empty;

        self.consumeNewlines();
        while (!self.atRaw(.eof) and !self.atRaw(.rbrace)) {
            const start_index = self.index;
            if (try self.parseStmt()) |stmt| {
                try stmts.append(self.alloc, stmt);
                try self.consumeStatementTerminator();
            } else {
                if (!self.isStatementSync(self.currentRaw().kind) and !self.atRaw(.eof)) {
                    _ = self.advanceRaw();
                }
                if (self.atRaw(.newline)) self.consumeNewlines();
            }

            if (self.index == start_index and !self.atRaw(.eof)) {
                _ = self.advanceRaw();
            }
        }

        const rbrace = blk: {
            if (self.atRaw(.rbrace)) break :blk self.advanceRaw();
            const span = self.currentRaw().span;
            try self.addError(.expected_rbrace, span);
            break :blk Token{ .kind = .rbrace, .span = span };
        };

        return .{
            .stmts = try stmts.toOwnedSlice(self.alloc),
            .span = spanFromTo(lbrace.span, rbrace.span),
        };
    }

    fn parseStmt(self: *Parser) Allocator.Error!?ast.Stmt {
        return switch (self.currentRaw().kind) {
            .kw_let => try self.parseLetStmt(),
            .kw_return => try self.parseReturnStmt(),
            .kw_if => .{ .if_ = try self.parseIfStmtValue() },
            .kw_while => .{ .while_ = try self.parseWhileStmtValue() },
            .ident => if (self.peekRawKind(1) == .eq) try self.parseAssignStmt() else try self.parseExprStmt(),
            else => try self.parseExprStmt(),
        };
    }

    fn parseLetStmt(self: *Parser) Allocator.Error!?ast.Stmt {
        const let_token = self.advanceRaw();
        const name = try self.parseRequiredIdentOrDummy(.expected_ident);

        if (!self.matchRaw(.eq)) {
            try self.addError(.expected_eq, self.currentRaw().span);
        }

        const value = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span);
        return .{
            .let_ = .{
                .name = name.name,
                .name_span = name.span,
                .value = value,
                .span = spanFromTo(let_token.span, exprSpan(value)),
            },
        };
    }

    fn parseAssignStmt(self: *Parser) Allocator.Error!?ast.Stmt {
        const target_token = self.advanceRaw();

        if (!self.matchRaw(.eq)) {
            try self.addError(.expected_eq, self.currentRaw().span);
        }

        const value = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span);
        return .{
            .assign = .{
                .target = self.sliceForSpan(target_token.span),
                .target_span = target_token.span,
                .value = value,
                .span = spanFromTo(target_token.span, exprSpan(value)),
            },
        };
    }

    fn parseReturnStmt(self: *Parser) Allocator.Error!?ast.Stmt {
        const return_token = self.advanceRaw();

        if (self.atRaw(.newline) or self.atRaw(.rbrace) or self.atRaw(.eof)) {
            try self.addError(.expected_return_value, self.currentRaw().span);
            const dummy = try self.dummyExpr(self.currentRaw().span);
            return .{
                .return_ = .{
                    .value = dummy,
                    .span = spanFromTo(return_token.span, exprSpan(dummy)),
                },
            };
        }

        const value = (try self.parseExpression()) orelse blk: {
            try self.addError(.expected_return_value, self.currentRaw().span);
            break :blk try self.dummyExpr(self.currentRaw().span);
        };

        return .{
            .return_ = .{
                .value = value,
                .span = spanFromTo(return_token.span, exprSpan(value)),
            },
        };
    }

    fn parseIfStmtValue(self: *Parser) Allocator.Error!ast.IfStmt {
        const if_token = self.advanceRaw();
        const cond = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span);
        const then_block = try self.parseBlock();

        var else_branch: ?ast.ElseBranch = null;
        const restore_index = self.index;
        self.consumeNewlines();
        if (self.atRaw(.kw_else)) {
            _ = self.advanceRaw();
            if (self.atRaw(.kw_if)) {
                const nested = try self.parseIfStmtValue();
                const nested_ptr = try self.allocIfStmt(nested);
                else_branch = .{ .if_ = nested_ptr };
            } else {
                else_branch = .{ .block = try self.parseBlock() };
            }
        } else {
            self.index = restore_index;
        }

        const end_span = if (else_branch) |branch| switch (branch) {
            .block => |block| block.span,
            .if_ => |nested| nested.span,
        } else then_block.span;

        return .{
            .cond = cond,
            .then_block = then_block,
            .else_branch = else_branch,
            .span = spanFromTo(if_token.span, end_span),
        };
    }

    fn parseWhileStmtValue(self: *Parser) Allocator.Error!ast.WhileStmt {
        const while_token = self.advanceRaw();
        const cond = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span);
        const body = try self.parseBlock();

        return .{
            .cond = cond,
            .body = body,
            .span = spanFromTo(while_token.span, body.span),
        };
    }

    fn parseExprStmt(self: *Parser) Allocator.Error!?ast.Stmt {
        const expr = (try self.parseExpression()) orelse return null;
        return .{
            .expr = .{
                .expr = expr,
                .span = exprSpan(expr),
            },
        };
    }

    fn parseExpression(self: *Parser) Allocator.Error!?*const ast.Expr {
        return self.parseComparison();
    }

    fn parseComparison(self: *Parser) Allocator.Error!?*const ast.Expr {
        var lhs = (try self.parseAdditive()) orelse return null;

        if (comparisonOp(self.currentKind())) |op| {
            const op_token = self.advance();
            const rhs = (try self.parseAdditive()) orelse try self.dummyExpr(self.current().span);
            lhs = try self.allocExpr(.{
                .binary = .{
                    .op = op,
                    .op_span = op_token.span,
                    .lhs = lhs,
                    .rhs = rhs,
                    .span = spanFromTo(exprSpan(lhs), exprSpan(rhs)),
                },
            });

            while (comparisonOp(self.currentKind()) != null) {
                const extra_op = self.advance();
                try self.addError(.unexpected_token, extra_op.span);
                _ = (try self.parseAdditive()) orelse try self.dummyExpr(self.current().span);
            }
        }

        return lhs;
    }

    fn parseAdditive(self: *Parser) Allocator.Error!?*const ast.Expr {
        var lhs = (try self.parseUnary()) orelse return null;

        while (true) {
            const op = switch (self.currentKind()) {
                .plus => ast.BinaryOp.add,
                .minus => ast.BinaryOp.sub,
                else => break,
            };

            const op_token = self.advance();
            const rhs = (try self.parseUnary()) orelse try self.dummyExpr(self.current().span);
            lhs = try self.allocExpr(.{
                .binary = .{
                    .op = op,
                    .op_span = op_token.span,
                    .lhs = lhs,
                    .rhs = rhs,
                    .span = spanFromTo(exprSpan(lhs), exprSpan(rhs)),
                },
            });
        }

        return lhs;
    }

    fn parseUnary(self: *Parser) Allocator.Error!?*const ast.Expr {
        if (self.currentKind() == .minus) {
            const op_token = self.advance();
            const operand = (try self.parseUnary()) orelse try self.dummyExpr(self.current().span);
            return self.allocExpr(.{
                .unary = .{
                    .op = .neg,
                    .op_span = op_token.span,
                    .operand = operand,
                    .span = spanFromTo(op_token.span, exprSpan(operand)),
                },
            });
        }

        return self.parsePostfix();
    }

    fn parsePostfix(self: *Parser) Allocator.Error!?*const ast.Expr {
        var expr = (try self.parsePrimary()) orelse return null;

        while (true) {
            switch (self.currentKind()) {
                .dot => {
                    _ = self.advance();
                    if (!self.at(.ident)) {
                        try self.addError(.expected_ident, self.current().span);
                        continue;
                    }

                    const field_token = self.advance();
                    expr = try self.allocExpr(.{
                        .field = .{
                            .receiver = expr,
                            .name = self.sliceForSpan(field_token.span),
                            .name_span = field_token.span,
                            .span = spanFromTo(exprSpan(expr), field_token.span),
                        },
                    });
                },
                .lparen => {
                    const lparen = self.advance();
                    const args_result = try self.parseArgListAfterLparen();
                    if (asIdent(expr)) |callee| {
                        expr = try self.allocExpr(.{
                            .call = .{
                                .callee = callee,
                                .args = args_result.args,
                                .span = .{
                                    .start = callee.span.start,
                                    .end = args_result.end_span.end,
                                },
                            },
                        });
                    } else {
                        try self.addError(.expected_callee_ident, lparen.span);
                    }
                },
                else => break,
            }
        }

        return expr;
    }

    fn parseArgListAfterLparen(self: *Parser) Allocator.Error!struct {
        args: []const *const ast.Expr,
        end_span: Span,
    } {
        var args: std.ArrayList(*const ast.Expr) = .empty;

        self.paren_depth += 1;
        defer self.paren_depth -= 1;

        self.skipNewlinesInParens();
        while (!self.at(.eof) and !self.at(.rparen)) {
            if (try self.parseExpression()) |arg| {
                try args.append(self.alloc, arg);
            } else {
                try self.addError(.expected_expression, self.current().span);
                self.recoverInParenList();
            }

            self.skipNewlinesInParens();
            if (self.match(.comma)) {
                self.skipNewlinesInParens();
                continue;
            }
            if (self.at(.rparen)) break;

            try self.addError(.unexpected_token, self.current().span);
            self.recoverInParenList();
            self.skipNewlinesInParens();
            if (self.match(.comma)) {
                self.skipNewlinesInParens();
                continue;
            }
            break;
        }

        const end_span = if (self.match(.rparen))
            self.lastTokenSpan()
        else blk: {
            const span = self.currentRaw().span;
            try self.addError(.expected_rparen, span);
            break :blk span;
        };

        return .{
            .args = try args.toOwnedSlice(self.alloc),
            .end_span = end_span,
        };
    }

    fn parsePrimary(self: *Parser) Allocator.Error!?*const ast.Expr {
        return switch (self.currentKind()) {
            .int_lit => {
                const token = self.advance();
                const text = self.sliceForSpan(token.span);
                const unsigned = std.fmt.parseUnsigned(u64, text, 10) catch {
                    try self.addError(.integer_too_large, token.span);
                    return self.dummyExpr(token.span);
                };
                if (unsigned > std.math.maxInt(i64)) {
                    try self.addError(.integer_too_large, token.span);
                    return self.dummyExpr(token.span);
                }
                return self.allocExpr(.{
                    .int_lit = .{
                        .value = @intCast(unsigned),
                        .span = token.span,
                    },
                });
            },
            .kw_true => {
                const token = self.advance();
                return self.allocExpr(.{ .bool_lit = .{ .value = true, .span = token.span } });
            },
            .kw_false => {
                const token = self.advance();
                return self.allocExpr(.{ .bool_lit = .{ .value = false, .span = token.span } });
            },
            .str_lit => {
                const token = self.advance();
                return self.allocExpr(.{
                    .str_lit = .{
                        .raw = self.sliceForSpan(token.span),
                        .span = token.span,
                    },
                });
            },
            .ident => {
                const token = self.advance();
                return self.allocExpr(.{
                    .ident = .{
                        .name = self.sliceForSpan(token.span),
                        .span = token.span,
                    },
                });
            },
            .lparen => {
                _ = self.advance();
                self.paren_depth += 1;
                const inner = (try self.parseExpression()) orelse try self.dummyExpr(self.current().span);
                self.skipNewlinesInParens();
                if (!self.match(.rparen)) {
                    try self.addError(.expected_rparen, self.currentRaw().span);
                }
                self.paren_depth -= 1;
                return inner;
            },
            else => {
                try self.addError(.expected_expression, self.current().span);
                return null;
            },
        };
    }

    fn parseRequiredIdentOrDummy(self: *Parser, kind: ParseErrorKind) Allocator.Error!ast.Ident {
        if (self.atRaw(.ident)) {
            const ident = self.advanceRaw();
            return .{
                .name = self.sliceForSpan(ident.span),
                .span = ident.span,
            };
        }

        const span = self.currentRaw().span;
        try self.addError(kind, span);
        return .{
            .name = self.emptySliceAt(span),
            .span = span,
        };
    }

    fn allocExpr(self: *Parser, expr: ast.Expr) Allocator.Error!*const ast.Expr {
        const ptr = try self.alloc.create(ast.Expr);
        ptr.* = expr;
        return ptr;
    }

    fn allocIfStmt(self: *Parser, if_stmt: ast.IfStmt) Allocator.Error!*const ast.IfStmt {
        const ptr = try self.alloc.create(ast.IfStmt);
        ptr.* = if_stmt;
        return ptr;
    }

    fn dummyExpr(self: *Parser, span: Span) Allocator.Error!*const ast.Expr {
        return self.allocExpr(.{
            .int_lit = .{
                .value = 0,
                .span = span,
            },
        });
    }

    fn consumeStatementTerminator(self: *Parser) Allocator.Error!void {
        if (self.atRaw(.newline)) {
            self.consumeNewlines();
            return;
        }
        if (self.atRaw(.rbrace) or self.atRaw(.eof)) return;

        try self.addError(.expected_statement_terminator, self.currentRaw().span);
        self.recoverToStatementEnd();
        if (self.atRaw(.newline)) self.consumeNewlines();
    }

    fn recoverToStatementEnd(self: *Parser) void {
        while (true) {
            const kind = self.currentRaw().kind;
            switch (kind) {
                .eof, .newline, .rbrace => return,
                .comma, .rparen => {
                    if (!self.atRaw(.eof)) _ = self.advanceRaw();
                    return;
                },
                else => _ = self.advanceRaw(),
            }
        }
    }

    fn recoverInParenList(self: *Parser) void {
        while (true) {
            const kind = self.currentRaw().kind;
            switch (kind) {
                .eof, .comma, .rparen, .newline => return,
                else => _ = self.advanceRaw(),
            }
        }
    }

    fn recoverFnHeader(self: *Parser) void {
        while (true) {
            const kind = self.currentRaw().kind;
            switch (kind) {
                .eof, .arrow, .lbrace, .newline => return,
                else => _ = self.advanceRaw(),
            }
        }
    }

    fn recoverToTopLevel(self: *Parser) void {
        while (true) {
            const kind = self.currentRaw().kind;
            switch (kind) {
                .eof, .newline, .kw_fn => return,
                else => _ = self.advanceRaw(),
            }
        }
    }

    fn addError(self: *Parser, kind: ParseErrorKind, span: Span) Allocator.Error!void {
        try self.errors.append(self.alloc, .{
            .kind = kind,
            .span = span,
        });
    }

    fn current(self: *Parser) Token {
        self.skipNewlinesInParens();
        return self.currentRaw();
    }

    fn currentKind(self: *Parser) TokenKind {
        return self.current().kind;
    }

    fn currentRaw(self: *Parser) Token {
        return self.tokens[self.clampedIndex(self.index)];
    }

    fn lastTokenSpan(self: *Parser) Span {
        if (self.index == 0) return self.tokens[0].span;
        return self.tokens[self.clampedIndex(self.index - 1)].span;
    }

    fn at(self: *Parser, kind: TokenKind) bool {
        return self.currentKind() == kind;
    }

    fn atRaw(self: *Parser, kind: TokenKind) bool {
        return self.currentRaw().kind == kind;
    }

    fn advance(self: *Parser) Token {
        self.skipNewlinesInParens();
        return self.advanceRaw();
    }

    fn advanceRaw(self: *Parser) Token {
        const idx = self.clampedIndex(self.index);
        const token = self.tokens[idx];
        if (self.index + 1 < self.tokens.len) self.index += 1;
        return token;
    }

    fn match(self: *Parser, kind: TokenKind) bool {
        if (!self.at(kind)) return false;
        _ = self.advance();
        return true;
    }

    fn matchRaw(self: *Parser, kind: TokenKind) bool {
        if (!self.atRaw(kind)) return false;
        _ = self.advanceRaw();
        return true;
    }

    fn consumeNewlines(self: *Parser) void {
        while (self.atRaw(.newline)) _ = self.advanceRaw();
    }

    fn skipNewlinesInParens(self: *Parser) void {
        if (self.paren_depth == 0) return;
        while (self.atRaw(.newline)) _ = self.advanceRaw();
    }

    fn peekRawKind(self: *Parser, offset: usize) TokenKind {
        const idx = self.clampedIndex(self.index + offset);
        return self.tokens[idx].kind;
    }

    fn clampedIndex(self: *Parser, idx: usize) usize {
        if (self.tokens.len == 0) return 0;
        return @min(idx, self.tokens.len - 1);
    }

    fn isStatementSync(_: *Parser, kind: TokenKind) bool {
        return kind == .newline or kind == .rbrace or kind == .eof;
    }

    fn sliceForSpan(self: *Parser, span: Span) []const u8 {
        const start: usize = @intCast(span.start);
        const end: usize = @intCast(span.end);
        return self.source[start..end];
    }

    fn emptySliceAt(self: *Parser, span: Span) []const u8 {
        const start: usize = @min(@as(usize, @intCast(span.start)), self.source.len);
        return self.source[start..start];
    }
};

fn comparisonOp(kind: TokenKind) ?ast.BinaryOp {
    return switch (kind) {
        .eqeq => .eq,
        .bangeq => .neq,
        .lt => .lt,
        .lteq => .lte,
        .gt => .gt,
        .gteq => .gte,
        else => null,
    };
}

fn spanFromTo(start: Span, end: Span) Span {
    return .{
        .start = start.start,
        .end = end.end,
    };
}

fn exprSpan(expr: *const ast.Expr) Span {
    return switch (expr.*) {
        .int_lit => |node| node.span,
        .bool_lit => |node| node.span,
        .str_lit => |node| node.span,
        .ident => |node| node.span,
        .binary => |node| node.span,
        .unary => |node| node.span,
        .call => |node| node.span,
        .field => |node| node.span,
    };
}

fn asIdent(expr: *const ast.Expr) ?ast.Ident {
    return switch (expr.*) {
        .ident => |ident| ident,
        else => null,
    };
}
