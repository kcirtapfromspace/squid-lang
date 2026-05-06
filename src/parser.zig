const std = @import("std");
const ast = @import("ast.zig");
const stdlib_decls = @import("stdlib_decls.zig");
const token_mod = @import("token.zig");

const Allocator = std.mem.Allocator;
const Token = token_mod.Token;
const TokenKind = token_mod.TokenKind;
const Span = token_mod.Span;

pub const ParseErrorKind = enum {
    unexpected_token,
    expected_ident,
    expected_callee_ident,
    expected_ident_before_dot,
    expected_lparen,
    expected_rparen,
    expected_rangle,
    expected_lbrace,
    expected_rbrace,
    expected_arrow,
    expected_fat_arrow,
    expected_type,
    expected_expression,
    expected_statement_terminator,
    expected_top_level_decl,
    expected_import_path,
    expected_eq,
    expected_return_value,
    integer_too_large,
    float_literal_not_finite,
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
    return parseInner(gpa, source, tokens, true);
}

pub fn parseFile(
    gpa: Allocator,
    source: []const u8,
    tokens: []const Token,
) Allocator.Error!ParseResult {
    return parseInner(gpa, source, tokens, false);
}

fn parseInner(
    gpa: Allocator,
    source: []const u8,
    tokens: []const Token,
    include_stdlib: bool,
) Allocator.Error!ParseResult {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();

    var parser = Parser{
        .source = source,
        .tokens = tokens,
        .alloc = arena.allocator(),
        .include_stdlib = include_stdlib,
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
    include_stdlib: bool,
    index: usize = 0,
    paren_depth: usize = 0,
    errors: std.ArrayList(ParseError) = .empty,

    fn parseModule(self: *Parser) Allocator.Error!ast.Module {
        var decls: std.ArrayList(ast.Decl) = .empty;
        if (self.include_stdlib) {
            try decls.appendSlice(self.alloc, try stdlib_decls.synthesizeStdlibDecls(self.alloc));
        }

        var seen_non_import_decl = false;
        self.consumeNewlines();
        while (!self.atRaw(.eof)) {
            const start_index = self.index;
            switch (self.currentRaw().kind) {
                .kw_import => {
                    if (seen_non_import_decl) {
                        try self.addError(.expected_top_level_decl, self.currentRaw().span);
                        self.recoverToTopLevel();
                    } else {
                        try decls.append(self.alloc, .{ .import = try self.parseImportDecl() });
                    }
                },
                .kw_extern => {
                    seen_non_import_decl = true;
                    try decls.append(self.alloc, .{ .extern_fn = try self.parseExternFnDecl() });
                },
                .kw_fn => {
                    seen_non_import_decl = true;
                    try decls.append(self.alloc, .{ .fn_ = try self.parseFnDecl() });
                },
                .kw_enum => {
                    seen_non_import_decl = true;
                    try decls.append(self.alloc, .{ .enum_ = try self.parseEnumDecl() });
                },
                .kw_trait => {
                    seen_non_import_decl = true;
                    try decls.append(self.alloc, .{ .trait_ = try self.parseTraitDecl() });
                },
                .kw_impl => {
                    seen_non_import_decl = true;
                    try decls.append(self.alloc, .{ .impl = try self.parseImplDecl() });
                },
                else => {
                    try self.addError(.expected_top_level_decl, self.currentRaw().span);
                    self.recoverToTopLevel();
                    if (self.index == start_index and !self.atRaw(.eof)) {
                        _ = self.advanceRaw();
                    }
                },
            }
            self.consumeNewlines();
        }

        return .{ .decls = try decls.toOwnedSlice(self.alloc) };
    }

    fn parseImportDecl(self: *Parser) Allocator.Error!ast.ImportDecl {
        const import_token = self.advanceRaw();
        if (!self.atRaw(.str_lit)) {
            const span = self.currentRaw().span;
            try self.addError(.expected_import_path, span);
            return .{
                .path = self.emptySliceAt(span),
                .path_span = span,
                .span = spanFromTo(import_token.span, span),
            };
        }

        const path_token = self.advanceRaw();
        return .{
            .path = try self.decodeStringLiteral(path_token.span),
            .path_span = path_token.span,
            .span = spanFromTo(import_token.span, path_token.span),
        };
    }

    fn parseExternFnDecl(self: *Parser) Allocator.Error!ast.ExternFnDecl {
        const extern_token = self.advanceRaw();
        if (!self.matchRaw(.kw_fn)) {
            try self.addError(.unexpected_token, self.currentRaw().span);
        }

        const name = try self.parseRequiredIdentOrDummy(.expected_ident);

        var params: []const ast.Param = &.{};
        if (self.matchRaw(.lparen)) {
            params = try self.parseParamList();
        } else {
            try self.addError(.expected_lparen, self.currentRaw().span);
            self.recoverFnHeader();
        }

        if (!self.matchRaw(.arrow)) {
            try self.addError(.expected_arrow, self.currentRaw().span);
        }

        const return_type = try self.parseTypeOrDummy();
        const effects = try self.parseEffects();

        if (!self.matchRaw(.kw_from)) {
            try self.addError(.unexpected_token, self.currentRaw().span);
        }

        var library: []const u8 = &.{};
        var library_span = self.currentRaw().span;
        if (!self.atRaw(.str_lit)) {
            try self.addError(.expected_import_path, self.currentRaw().span);
        } else {
            const library_token = self.advanceRaw();
            library_span = library_token.span;
            library = try self.decodeStringLiteral(library_token.span);
            if (library.len == 0) {
                try self.addError(.expected_import_path, library_token.span);
            }
        }

        return .{
            .name = name.name,
            .name_span = name.span,
            .params = params,
            .return_type = return_type,
            .effects = effects,
            .library = library,
            .library_span = library_span,
            .span = spanFromTo(extern_token.span, library_span),
        };
    }

    fn parseFnDecl(self: *Parser) Allocator.Error!ast.FnDecl {
        const fn_token = self.advanceRaw();
        const name = try self.parseRequiredIdentOrDummy(.expected_ident);

        var type_params: []const ast.Ident = &.{};
        if (self.matchRaw(.lt)) {
            type_params = try self.parseTypeParamListAfterLangle();
        }

        var params: []const ast.Param = &.{};
        if (self.matchRaw(.lparen)) {
            params = try self.parseParamList();
        } else {
            try self.addError(.expected_lparen, self.currentRaw().span);
            self.recoverFnHeader();
        }

        const effects = try self.parseEffects();

        if (!self.matchRaw(.arrow)) {
            try self.addError(.expected_arrow, self.currentRaw().span);
        }

        const return_type = try self.parseTypeOrDummy();
        const contracts = try self.parseContracts();
        const body = try self.parseBlock();

        return .{
            .name = name.name,
            .name_span = name.span,
            .type_params = type_params,
            .params = params,
            .effects = effects,
            .return_type = return_type,
            .contracts = contracts,
            .body = body,
            .span = spanFromTo(fn_token.span, body.span),
            .synthetic = false,
        };
    }

    fn parseContracts(self: *Parser) Allocator.Error![]const ast.ContractClause {
        var contracts: std.ArrayList(ast.ContractClause) = .empty;

        self.consumeNewlines();
        while (true) {
            const kind: ast.ContractKind = switch (self.currentRaw().kind) {
                .kw_requires => .requires_,
                .kw_ensures => .ensures_,
                else => break,
            };
            const keyword = self.advanceRaw();

            const expr = (try self.parseExpression()) orelse blk: {
                break :blk try self.dummyExpr(self.currentRaw().span);
            };
            try contracts.append(self.alloc, .{
                .kind = kind,
                .expr = expr,
                .span = spanFromTo(keyword.span, exprSpan(expr)),
            });

            self.consumeNewlines();
        }

        return contracts.toOwnedSlice(self.alloc);
    }

    fn parseEnumDecl(self: *Parser) Allocator.Error!ast.EnumDecl {
        const enum_token = self.advanceRaw();
        const name = try self.parseRequiredIdentOrDummy(.expected_ident);

        var type_params: []const ast.Ident = &.{};
        if (self.matchRaw(.lparen)) {
            type_params = try self.parseIdentListAfterLparen();
        }

        const body = try self.parseEnumBody();
        return .{
            .name = name.name,
            .name_span = name.span,
            .type_params = type_params,
            .variants = body.variants,
            .span = spanFromTo(enum_token.span, body.span),
            .synthetic = false,
        };
    }

    fn parseTraitDecl(self: *Parser) Allocator.Error!ast.TraitDecl {
        const trait_token = self.advanceRaw();
        const name = try self.parseRequiredIdentOrDummy(.expected_ident);
        const body = try self.parseTraitBody();
        return .{
            .name = name.name,
            .name_span = name.span,
            .methods = body.methods,
            .span = spanFromTo(trait_token.span, body.span),
            .synthetic = false,
        };
    }

    fn parseTraitBody(self: *Parser) Allocator.Error!struct {
        methods: []const ast.TraitMethodSig,
        span: Span,
    } {
        if (!self.atRaw(.lbrace)) {
            const span = self.currentRaw().span;
            try self.addError(.expected_lbrace, span);
            return .{ .methods = &.{}, .span = span };
        }
        _ = self.advanceRaw();

        var methods: std.ArrayList(ast.TraitMethodSig) = .empty;
        self.consumeNewlines();
        while (!self.atRaw(.eof) and !self.atRaw(.rbrace)) {
            const start_index = self.index;
            if (self.atRaw(.kw_fn)) {
                try methods.append(self.alloc, try self.parseTraitMethodSig());
            } else {
                try self.addError(.unexpected_token, self.currentRaw().span);
                self.recoverInBraceList();
            }

            self.consumeNewlines();
            if (self.matchRaw(.comma)) {
                self.consumeNewlines();
                continue;
            }
            if (self.atRaw(.rbrace)) break;
            if (self.atRaw(.newline)) {
                self.consumeNewlines();
                continue;
            }

            if (self.index == start_index and !self.atRaw(.eof)) {
                _ = self.advanceRaw();
            }
            self.consumeNewlines();
        }

        const rbrace = if (self.atRaw(.rbrace))
            self.advanceRaw()
        else blk: {
            const span = self.currentRaw().span;
            try self.addError(.expected_rbrace, span);
            break :blk Token{ .kind = .rbrace, .span = span };
        };

        return .{
            .methods = try methods.toOwnedSlice(self.alloc),
            .span = rbrace.span,
        };
    }

    fn parseTraitMethodSig(self: *Parser) Allocator.Error!ast.TraitMethodSig {
        const fn_token = self.advanceRaw();
        const name = try self.parseRequiredIdentOrDummy(.expected_ident);

        var type_params: []const ast.Ident = &.{};
        if (self.matchRaw(.lt)) {
            type_params = try self.parseTypeParamListAfterLangle();
        }

        var params: []const ast.Param = &.{};
        if (self.matchRaw(.lparen)) {
            params = try self.parseParamList();
        } else {
            try self.addError(.expected_lparen, self.currentRaw().span);
            self.recoverFnHeader();
        }

        const effects = try self.parseEffects();

        if (!self.matchRaw(.arrow)) {
            try self.addError(.expected_arrow, self.currentRaw().span);
        }

        const return_type = try self.parseTypeOrDummy();
        return .{
            .name = name.name,
            .name_span = name.span,
            .type_params = type_params,
            .params = params,
            .effects = effects,
            .return_type = return_type,
            .span = spanFromTo(fn_token.span, typeExprSpan(return_type)),
        };
    }

    fn parseImplDecl(self: *Parser) Allocator.Error!ast.ImplDecl {
        const impl_token = self.advanceRaw();
        if (self.atRaw(.lt)) {
            try self.addError(.unexpected_token, self.currentRaw().span);
            self.recoverToTopLevel();
            const span = spanFromTo(impl_token.span, self.currentRaw().span);
            return .{
                .trait_name = self.emptySliceAt(impl_token.span),
                .trait_name_span = impl_token.span,
                .type_expr = self.dummyTypeExpr(impl_token.span),
                .methods = &.{},
                .span = span,
                .synthetic = false,
            };
        }

        const trait_name = try self.parseRequiredIdentOrDummy(.expected_ident);
        if (!self.matchRaw(.kw_for)) {
            try self.addError(.unexpected_token, self.currentRaw().span);
        }
        const type_expr = try self.parseTypeOrDummy();
        const body = try self.parseImplBody();
        return .{
            .trait_name = trait_name.name,
            .trait_name_span = trait_name.span,
            .type_expr = type_expr,
            .methods = body.methods,
            .span = spanFromTo(impl_token.span, body.span),
            .synthetic = false,
        };
    }

    fn parseImplBody(self: *Parser) Allocator.Error!struct {
        methods: []const ast.FnDecl,
        span: Span,
    } {
        if (!self.atRaw(.lbrace)) {
            const span = self.currentRaw().span;
            try self.addError(.expected_lbrace, span);
            return .{ .methods = &.{}, .span = span };
        }
        _ = self.advanceRaw();

        var methods: std.ArrayList(ast.FnDecl) = .empty;
        self.consumeNewlines();
        while (!self.atRaw(.eof) and !self.atRaw(.rbrace)) {
            const start_index = self.index;
            if (self.atRaw(.kw_fn)) {
                try methods.append(self.alloc, try self.parseFnDecl());
            } else {
                try self.addError(.unexpected_token, self.currentRaw().span);
                self.recoverInBraceList();
            }

            self.consumeNewlines();
            if (self.atRaw(.rbrace)) break;
            if (self.atRaw(.newline)) {
                self.consumeNewlines();
                continue;
            }

            if (self.index == start_index and !self.atRaw(.eof)) {
                _ = self.advanceRaw();
            }
            self.consumeNewlines();
        }

        const rbrace = if (self.atRaw(.rbrace))
            self.advanceRaw()
        else blk: {
            const span = self.currentRaw().span;
            try self.addError(.expected_rbrace, span);
            break :blk Token{ .kind = .rbrace, .span = span };
        };

        return .{
            .methods = try methods.toOwnedSlice(self.alloc),
            .span = rbrace.span,
        };
    }

    fn parseEnumBody(self: *Parser) Allocator.Error!struct {
        variants: []const ast.EnumVariant,
        span: Span,
    } {
        if (!self.atRaw(.lbrace)) {
            const span = self.currentRaw().span;
            try self.addError(.expected_lbrace, span);
            return .{ .variants = &.{}, .span = span };
        }
        _ = self.advanceRaw();

        var variants: std.ArrayList(ast.EnumVariant) = .empty;
        self.consumeNewlines();
        while (!self.atRaw(.eof) and !self.atRaw(.rbrace)) {
            const start_index = self.index;
            if (try self.parseEnumVariant()) |variant| {
                try variants.append(self.alloc, variant);
            } else {
                self.recoverInBraceList();
            }

            self.consumeNewlines();
            if (self.matchRaw(.comma)) {
                self.consumeNewlines();
                continue;
            }
            if (self.atRaw(.rbrace)) break;
            if (self.atRaw(.newline)) {
                self.consumeNewlines();
                continue;
            }

            try self.addError(.unexpected_token, self.currentRaw().span);
            self.recoverInBraceList();

            if (self.index == start_index and !self.atRaw(.eof)) {
                _ = self.advanceRaw();
            }
            self.consumeNewlines();
        }

        const rbrace = if (self.atRaw(.rbrace))
            self.advanceRaw()
        else blk: {
            const span = self.currentRaw().span;
            try self.addError(.expected_rbrace, span);
            break :blk Token{ .kind = .rbrace, .span = span };
        };

        return .{
            .variants = try variants.toOwnedSlice(self.alloc),
            .span = rbrace.span,
        };
    }

    fn parseEnumVariant(self: *Parser) Allocator.Error!?ast.EnumVariant {
        if (!self.atRaw(.ident)) {
            try self.addError(.expected_ident, self.currentRaw().span);
            return null;
        }

        const name_token = self.advanceRaw();
        var payload_types: []const ast.TypeExpr = &.{};
        var end_span = name_token.span;
        if (self.matchRaw(.lparen)) {
            const list = try self.parseTypeListAfterLparen();
            payload_types = list.items;
            end_span = list.end_span;
        }

        return .{
            .name = self.sliceForSpan(name_token.span),
            .name_span = name_token.span,
            .payload_types = payload_types,
            .span = spanFromTo(name_token.span, end_span),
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

        const type_ann = try self.parseTypeOrDummy();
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
        var args: []const ast.TypeExpr = &.{};
        var end_span = ident.span;
        if (self.match(.lparen)) {
            const list = try self.parseTypeListAfterLparen();
            args = list.items;
            end_span = list.end_span;
        }

        return .{ .ident = .{
            .name = self.sliceForSpan(ident.span),
            .name_span = ident.span,
            .args = args,
            .span = spanFromTo(ident.span, end_span),
        } };
    }

    fn parseFnType(self: *Parser) Allocator.Error!ast.TypeExpr {
        const fn_token = self.advanceRaw();
        if (!self.matchRaw(.lparen)) {
            try self.addError(.expected_lparen, self.currentRaw().span);
        }
        const params_result = try self.parseTypeListAfterLparen();

        if (!self.matchRaw(.arrow)) {
            try self.addError(.expected_arrow, self.currentRaw().span);
        }

        const return_ptr = try self.alloc.create(ast.TypeExpr);
        return_ptr.* = try self.parseTypeOrDummy();
        const effects = try self.parseEffects();
        const end_span = if (effects.len != 0) effects[effects.len - 1].span else typeExprSpan(return_ptr.*);

        return .{ .fn_ = .{
            .params = params_result.items,
            .return_type = return_ptr,
            .effects = effects,
            .span = spanFromTo(fn_token.span, end_span),
        } };
    }

    fn parseTypeOrDummy(self: *Parser) Allocator.Error!ast.TypeExpr {
        if (self.atRaw(.kw_fn)) {
            return self.parseFnType();
        }
        if (self.atRaw(.ident)) {
            return self.parseType();
        }

        const span = self.currentRaw().span;
        try self.addError(.expected_type, span);
        return .{ .ident = .{
            .name = self.emptySliceAt(span),
            .name_span = span,
            .args = &.{},
            .span = span,
        } };
    }

    fn dummyTypeExpr(self: *Parser, span: Span) ast.TypeExpr {
        return .{ .ident = .{
            .name = self.emptySliceAt(span),
            .name_span = span,
            .args = &.{},
            .span = span,
        } };
    }

    fn parseTypeListAfterLparen(self: *Parser) Allocator.Error!struct {
        items: []const ast.TypeExpr,
        end_span: Span,
    } {
        var items: std.ArrayList(ast.TypeExpr) = .empty;

        self.paren_depth += 1;
        defer self.paren_depth -= 1;

        self.skipNewlinesInParens();
        while (!self.at(.eof) and !self.at(.rparen)) {
            try items.append(self.alloc, try self.parseTypeOrDummy());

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
            .items = try items.toOwnedSlice(self.alloc),
            .end_span = end_span,
        };
    }

    fn parseIdentListAfterLparen(self: *Parser) Allocator.Error![]const ast.Ident {
        var items: std.ArrayList(ast.Ident) = .empty;

        self.paren_depth += 1;
        defer self.paren_depth -= 1;

        self.skipNewlinesInParens();
        while (!self.at(.eof) and !self.at(.rparen)) {
            if (!self.at(.ident)) {
                try self.addError(.expected_ident, self.current().span);
                self.recoverInParenList();
                break;
            }

            const token = self.advance();
            try items.append(self.alloc, .{
                .name = self.sliceForSpan(token.span),
                .span = token.span,
            });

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
        }

        return items.toOwnedSlice(self.alloc);
    }

    fn parseTypeParamListAfterLangle(self: *Parser) Allocator.Error![]const ast.Ident {
        var items: std.ArrayList(ast.Ident) = .empty;

        self.paren_depth += 1;
        defer self.paren_depth -= 1;

        self.skipNewlinesInParens();
        if (self.at(.gt)) {
            try self.addError(.expected_ident, self.current().span);
        }

        while (!self.at(.eof) and !self.at(.gt)) {
            if (!self.at(.ident)) {
                try self.addError(.expected_ident, self.current().span);
                self.recoverInAngleList();
                break;
            }

            const token = self.advance();
            var constraints: []const ast.Ident = &.{};
            if (self.match(.colon)) {
                constraints = try self.parseTypeParamConstraints();
            }
            try items.append(self.alloc, .{
                .name = self.sliceForSpan(token.span),
                .span = token.span,
                .constraints = constraints,
            });

            self.skipNewlinesInParens();
            if (self.match(.comma)) {
                self.skipNewlinesInParens();
                continue;
            }
            if (self.at(.gt)) break;

            try self.addError(.unexpected_token, self.current().span);
            self.recoverInAngleList();
            self.skipNewlinesInParens();
            if (self.match(.comma)) {
                self.skipNewlinesInParens();
                continue;
            }
            break;
        }

        if (!self.match(.gt)) {
            try self.addError(.expected_rangle, self.currentRaw().span);
        }

        return items.toOwnedSlice(self.alloc);
    }

    fn parseTypeParamConstraints(self: *Parser) Allocator.Error![]const ast.Ident {
        var items: std.ArrayList(ast.Ident) = .empty;

        while (!self.at(.eof) and !self.at(.comma) and !self.at(.gt) and !self.at(.rparen)) {
            if (!self.at(.ident)) {
                try self.addError(.expected_ident, self.current().span);
                self.recoverInAngleList();
                break;
            }

            const token = self.advance();
            try items.append(self.alloc, .{
                .name = self.sliceForSpan(token.span),
                .span = token.span,
            });

            self.skipNewlinesInParens();
            if (self.match(.plus)) {
                self.skipNewlinesInParens();
                continue;
            }
            break;
        }

        return items.toOwnedSlice(self.alloc);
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

        const rbrace = if (self.atRaw(.rbrace))
            self.advanceRaw()
        else blk: {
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
            .kw_defer => try self.parseDeferStmt(),
            .kw_if => .{ .if_ = try self.parseIfStmtValue() },
            .kw_while => .{ .while_ = try self.parseWhileStmtValue() },
            .ident => if (self.peekRawKind(1) == .eq) try self.parseAssignStmt() else try self.parseExprStmt(),
            else => try self.parseExprStmt(),
        };
    }

    fn parseLetStmt(self: *Parser) Allocator.Error!?ast.Stmt {
        const let_token = self.advanceRaw();
        const name = try self.parseRequiredIdentOrDummy(.expected_ident);

        var type_ann: ?ast.TypeExpr = null;
        if (self.matchRaw(.colon)) {
            type_ann = try self.parseTypeOrDummy();
        }

        if (!self.matchRaw(.eq)) {
            try self.addError(.expected_eq, self.currentRaw().span);
        }

        const value = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span);
        return .{
            .let_ = .{
                .name = name.name,
                .name_span = name.span,
                .type_ann = type_ann,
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

    fn parseDeferStmt(self: *Parser) Allocator.Error!?ast.Stmt {
        const defer_token = self.advanceRaw();
        const expr = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span);
        return .{
            .defer_ = .{
                .expr = expr,
                .span = spanFromTo(defer_token.span, exprSpan(expr)),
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
        var lhs = (try self.parseBitOr()) orelse return null;

        if (comparisonOp(self.currentKind())) |op| {
            const op_token = self.advance();
            const rhs = (try self.parseBitOr()) orelse try self.dummyExpr(self.current().span);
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
                _ = (try self.parseBitOr()) orelse try self.dummyExpr(self.current().span);
            }
        }

        return lhs;
    }

    fn parseBitOr(self: *Parser) Allocator.Error!?*const ast.Expr {
        var lhs = (try self.parseBitXor()) orelse return null;

        while (true) {
            const op = switch (self.currentKind()) {
                .pipe => ast.BinaryOp.bit_or_,
                else => break,
            };

            const op_token = self.advance();
            const rhs = (try self.parseBitXor()) orelse try self.dummyExpr(self.current().span);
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

    fn parseBitXor(self: *Parser) Allocator.Error!?*const ast.Expr {
        var lhs = (try self.parseBitAnd()) orelse return null;

        while (true) {
            const op = switch (self.currentKind()) {
                .caret => ast.BinaryOp.bit_xor_,
                else => break,
            };

            const op_token = self.advance();
            const rhs = (try self.parseBitAnd()) orelse try self.dummyExpr(self.current().span);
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

    fn parseBitAnd(self: *Parser) Allocator.Error!?*const ast.Expr {
        var lhs = (try self.parseShift()) orelse return null;

        while (true) {
            const op = switch (self.currentKind()) {
                .amp => ast.BinaryOp.bit_and_,
                else => break,
            };

            const op_token = self.advance();
            const rhs = (try self.parseShift()) orelse try self.dummyExpr(self.current().span);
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

    fn parseShift(self: *Parser) Allocator.Error!?*const ast.Expr {
        var lhs = (try self.parseAdditive()) orelse return null;

        while (true) {
            const op = switch (self.currentKind()) {
                .lshift => ast.BinaryOp.shl_,
                .rshift => ast.BinaryOp.shr_,
                .rshift_logical => ast.BinaryOp.lshr_,
                else => break,
            };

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
        }

        return lhs;
    }

    fn parseAdditive(self: *Parser) Allocator.Error!?*const ast.Expr {
        var lhs = (try self.parseMultiplicative()) orelse return null;

        while (true) {
            const op = switch (self.currentKind()) {
                .plus => ast.BinaryOp.add,
                .minus => ast.BinaryOp.sub,
                else => break,
            };

            const op_token = self.advance();
            const rhs = (try self.parseMultiplicative()) orelse try self.dummyExpr(self.current().span);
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

    fn parseMultiplicative(self: *Parser) Allocator.Error!?*const ast.Expr {
        var lhs = (try self.parseUnary()) orelse return null;

        while (true) {
            const op = switch (self.currentKind()) {
                .star => ast.BinaryOp.mul_,
                .slash => ast.BinaryOp.div_,
                .percent => ast.BinaryOp.rem_,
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
        const op = switch (self.currentKind()) {
            .minus => ast.UnaryOp.neg,
            .tilde => ast.UnaryOp.bitnot,
            else => return self.parsePostfix(),
        };
        {
            const op_token = self.advance();
            const operand = (try self.parseUnary()) orelse try self.dummyExpr(self.current().span);
            return self.allocExpr(.{
                .unary = .{
                    .op = op,
                    .op_span = op_token.span,
                    .operand = operand,
                    .span = spanFromTo(op_token.span, exprSpan(operand)),
                },
            });
        }
    }

    fn parsePostfix(self: *Parser) Allocator.Error!?*const ast.Expr {
        var expr = (try self.parsePrimary()) orelse return null;

        while (true) {
            switch (self.currentKind()) {
                .dot => {
                    const dot = self.advance();
                    const receiver = asIdent(expr) orelse {
                        try self.addError(.expected_ident_before_dot, dot.span);
                        if (self.at(.ident)) _ = self.advance();
                        continue;
                    };

                    if (!self.at(.ident)) {
                        try self.addError(.expected_ident, self.current().span);
                        continue;
                    }

                    const variant_token = self.advance();
                    var args: []const *const ast.Expr = &.{};
                    var end_span = variant_token.span;
                    if (self.match(.lparen)) {
                        const args_result = try self.parseArgListAfterLparen();
                        args = args_result.args;
                        end_span = args_result.end_span;
                    }

                    expr = try self.allocExpr(.{
                        .variant_ctor = .{
                            .enum_name = receiver.name,
                            .enum_name_span = receiver.span,
                            .variant_name = self.sliceForSpan(variant_token.span),
                            .variant_name_span = variant_token.span,
                            .args = args,
                            .span = spanFromTo(receiver.span, end_span),
                        },
                    });
                },
                .colon_colon => {
                    const receiver = asIdent(expr) orelse {
                        try self.addError(.expected_callee_ident, self.current().span);
                        _ = self.advance();
                        continue;
                    };
                    _ = self.advance();

                    if (!self.at(.ident)) {
                        try self.addError(.expected_ident, self.current().span);
                        continue;
                    }
                    const method_token = self.advance();
                    const method_ident: ast.Ident = .{
                        .name = self.sliceForSpan(method_token.span),
                        .span = method_token.span,
                    };
                    if (!self.match(.lparen)) {
                        try self.addError(.expected_lparen, self.currentRaw().span);
                        continue;
                    }
                    const args_result = try self.parseArgListAfterLparen();

                    expr = try self.allocExpr(.{
                        .qualified_call = .{
                            .trait_name = receiver,
                            .method_name = method_ident,
                            .args = args_result.args,
                            .span = spanFromTo(receiver.span, args_result.end_span),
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

    fn parseMatchExpr(self: *Parser) Allocator.Error!*const ast.Expr {
        const match_token = self.advanceRaw();
        const scrutinee = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span);
        const body = try self.parseMatchBody();

        return self.allocExpr(.{
            .match_ = .{
                .scrutinee = scrutinee,
                .arms = body.arms,
                .span = spanFromTo(match_token.span, body.end_span),
            },
        });
    }

    fn parseMatchBody(self: *Parser) Allocator.Error!struct {
        arms: []const ast.MatchArm,
        end_span: Span,
    } {
        if (!self.atRaw(.lbrace)) {
            const span = self.currentRaw().span;
            try self.addError(.expected_lbrace, span);
            return .{ .arms = &.{}, .end_span = span };
        }
        _ = self.advanceRaw();

        var arms: std.ArrayList(ast.MatchArm) = .empty;
        self.consumeNewlines();
        while (!self.atRaw(.eof) and !self.atRaw(.rbrace)) {
            const start_index = self.index;
            const pattern = try self.parsePattern();

            if (!self.matchRaw(.fat_arrow)) {
                try self.addError(.expected_fat_arrow, self.currentRaw().span);
            }

            const body = try self.parseMatchArmBody();
            try arms.append(self.alloc, .{
                .pattern = pattern,
                .body = body,
                .span = spanFromTo(patternSpan(pattern), armBodySpan(body)),
            });

            self.consumeNewlines();
            if (self.matchRaw(.comma)) {
                self.consumeNewlines();
                continue;
            }
            if (self.atRaw(.rbrace)) break;
            if (self.atRaw(.newline)) {
                self.consumeNewlines();
                continue;
            }

            try self.addError(.unexpected_token, self.currentRaw().span);
            self.recoverInBraceList();

            if (self.index == start_index and !self.atRaw(.eof)) {
                _ = self.advanceRaw();
            }
            self.consumeNewlines();
        }

        const rbrace = if (self.atRaw(.rbrace))
            self.advanceRaw()
        else blk: {
            const span = self.currentRaw().span;
            try self.addError(.expected_rbrace, span);
            break :blk Token{ .kind = .rbrace, .span = span };
        };

        return .{
            .arms = try arms.toOwnedSlice(self.alloc),
            .end_span = rbrace.span,
        };
    }

    fn parseMatchArmBody(self: *Parser) Allocator.Error!ast.ArmBody {
        if (self.atRaw(.lbrace)) {
            return .{ .block = try self.parseBlockArmBody() };
        }
        return .{ .expr = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span) };
    }

    fn parseBlockArmBody(self: *Parser) Allocator.Error!ast.BlockArmBody {
        const lbrace = self.advanceRaw();
        var stmts: std.ArrayList(ast.Stmt) = .empty;

        self.consumeNewlines();
        while (!self.atRaw(.eof) and !self.atRaw(.rbrace)) {
            if (!self.isBlockArmStmtStart()) break;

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

        self.consumeNewlines();
        const value = if (!self.atRaw(.rbrace) and !self.atRaw(.eof))
            (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span)
        else blk: {
            try self.addError(.expected_expression, self.currentRaw().span);
            break :blk try self.dummyExpr(self.currentRaw().span);
        };

        self.consumeNewlines();
        const rbrace = if (self.atRaw(.rbrace))
            self.advanceRaw()
        else blk: {
            const span = self.currentRaw().span;
            try self.addError(.expected_rbrace, span);
            break :blk Token{ .kind = .rbrace, .span = span };
        };

        return .{
            .stmts = try stmts.toOwnedSlice(self.alloc),
            .value = value,
            .span = spanFromTo(lbrace.span, rbrace.span),
        };
    }

    fn parsePattern(self: *Parser) Allocator.Error!ast.Pattern {
        if (!self.atRaw(.ident)) {
            const span = self.currentRaw().span;
            try self.addError(.expected_ident, span);
            return .{ .wildcard = .{ .span = span } };
        }

        const enum_token = self.advanceRaw();
        const enum_name = self.sliceForSpan(enum_token.span);
        if (std.mem.eql(u8, enum_name, "_") and !self.atRaw(.dot)) {
            return .{ .wildcard = .{ .span = enum_token.span } };
        }

        if (!self.matchRaw(.dot)) {
            try self.addError(.unexpected_token, self.currentRaw().span);
            return .{ .wildcard = .{ .span = enum_token.span } };
        }
        if (!self.atRaw(.ident)) {
            const span = self.currentRaw().span;
            try self.addError(.expected_ident, span);
            return .{ .wildcard = .{ .span = spanFromTo(enum_token.span, span) } };
        }

        const variant_token = self.advanceRaw();
        var bindings: []const ast.PatternBinding = &.{};
        var end_span = variant_token.span;
        if (self.matchRaw(.lparen)) {
            const list = try self.parsePatternBindingListAfterLparen();
            bindings = list.items;
            end_span = list.end_span;
        }

        return .{
            .variant = .{
                .enum_name = enum_name,
                .enum_name_span = enum_token.span,
                .variant_name = self.sliceForSpan(variant_token.span),
                .variant_name_span = variant_token.span,
                .bindings = bindings,
                .span = spanFromTo(enum_token.span, end_span),
            },
        };
    }

    fn parsePatternBindingListAfterLparen(self: *Parser) Allocator.Error!struct {
        items: []const ast.PatternBinding,
        end_span: Span,
    } {
        var items: std.ArrayList(ast.PatternBinding) = .empty;

        self.paren_depth += 1;
        defer self.paren_depth -= 1;

        self.skipNewlinesInParens();
        while (!self.at(.eof) and !self.at(.rparen)) {
            if (!self.at(.ident)) {
                try self.addError(.expected_ident, self.current().span);
                self.recoverInParenList();
                break;
            }

            const token = self.advance();
            const text = self.sliceForSpan(token.span);
            if (std.mem.eql(u8, text, "_")) {
                try items.append(self.alloc, .{ .wildcard = token.span });
            } else {
                try items.append(self.alloc, .{
                    .ident = .{
                        .name = text,
                        .span = token.span,
                    },
                });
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
            .items = try items.toOwnedSlice(self.alloc),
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
                        .value = unsigned,
                        .is_unsigned = false,
                        .span = token.span,
                    },
                });
            },
            .int_lit_unsigned => {
                const token = self.advance();
                const text = self.sliceForSpan(token.span);
                const digits = text[0 .. text.len - 1];
                const unsigned = std.fmt.parseUnsigned(u64, digits, 10) catch {
                    try self.addError(.integer_too_large, token.span);
                    return self.dummyExpr(token.span);
                };
                return self.allocExpr(.{
                    .int_lit = .{
                        .value = unsigned,
                        .is_unsigned = true,
                        .span = token.span,
                    },
                });
            },
            .float_lit => {
                const token = self.advance();
                const text = self.sliceForSpan(token.span);
                const value = std.fmt.parseFloat(f64, text) catch {
                    try self.addError(.unexpected_token, token.span);
                    return self.dummyExpr(token.span);
                };
                if (!std.math.isFinite(value)) {
                    try self.addError(.float_literal_not_finite, token.span);
                    return self.dummyExpr(token.span);
                }
                return self.allocExpr(.{
                    .float_lit = .{
                        .value = value,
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
                        .value = try self.decodeStringLiteral(token.span),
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
            .kw_result => {
                const token = self.advance();
                return self.allocExpr(.{ .result_ref = .{ .span = token.span } });
            },
            .kw_match => return self.parseMatchExpr(),
            .pipe => return self.parseLambdaExpr(),
            .lparen => {
                _ = self.advance();
                self.paren_depth += 1;
                defer self.paren_depth -= 1;

                const inner = (try self.parseExpression()) orelse try self.dummyExpr(self.current().span);
                self.skipNewlinesInParens();
                if (!self.match(.rparen)) {
                    try self.addError(.expected_rparen, self.currentRaw().span);
                }
                return inner;
            },
            else => {
                try self.addError(.expected_expression, self.current().span);
                return null;
            },
        };
    }

    fn parseLambdaExpr(self: *Parser) Allocator.Error!*const ast.Expr {
        const first_pipe = self.advance();
        var params: std.ArrayList(ast.Param) = .empty;

        self.skipNewlinesInParens();
        while (!self.at(.eof) and !self.at(.pipe)) {
            if (try self.parseParam()) |param| {
                try params.append(self.alloc, param);
            }

            self.skipNewlinesInParens();
            if (self.match(.comma)) {
                self.skipNewlinesInParens();
                continue;
            }
            if (self.at(.pipe)) break;

            try self.addError(.unexpected_token, self.current().span);
            while (!self.at(.eof) and !self.at(.pipe) and !self.at(.comma) and !self.at(.newline)) {
                _ = self.advance();
            }
            if (self.match(.comma)) continue;
            break;
        }

        const second_pipe = if (self.at(.pipe))
            self.advance()
        else blk: {
            const span = self.currentRaw().span;
            try self.addError(.unexpected_token, span);
            break :blk Token{ .kind = .pipe, .span = span };
        };

        const body: ast.LambdaBody = if (self.atRaw(.lbrace))
            .{ .block = try self.parseBlockArmBody() }
        else
            .{ .expr = (try self.parseExpression()) orelse try self.dummyExpr(self.currentRaw().span) };
        const end_span = lambdaBodySpan(body);

        return self.allocExpr(.{ .lambda = .{
            .params = try params.toOwnedSlice(self.alloc),
            .body = body,
            .span = spanFromTo(first_pipe.span, end_span),
            .name_span = spanFromTo(first_pipe.span, second_pipe.span),
        } });
    }

    fn decodeStringLiteral(self: *Parser, literal_span: Span) Allocator.Error![]const u8 {
        const raw = self.sliceForSpan(literal_span);
        if (raw.len < 2) return self.emptySliceAt(literal_span);

        var bytes: std.ArrayList(u8) = .empty;
        var i: usize = 1;
        while (i + 1 < raw.len) {
            const ch = raw[i];
            if (ch == '\\' and i + 2 < raw.len) {
                const esc = raw[i + 1];
                const decoded: u8 = switch (esc) {
                    'n' => '\n',
                    't' => '\t',
                    '\\' => '\\',
                    '"' => '"',
                    else => esc,
                };
                try bytes.append(self.alloc, decoded);
                i += 2;
                continue;
            }

            try bytes.append(self.alloc, ch);
            i += 1;
        }

        return bytes.toOwnedSlice(self.alloc);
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

    fn recoverInAngleList(self: *Parser) void {
        while (true) {
            const kind = self.currentRaw().kind;
            switch (kind) {
                .eof, .comma, .gt, .newline => return,
                else => _ = self.advanceRaw(),
            }
        }
    }

    fn recoverInBraceList(self: *Parser) void {
        while (true) {
            const kind = self.currentRaw().kind;
            switch (kind) {
                .eof, .comma, .rbrace, .newline => return,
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
                .eof, .newline, .kw_fn, .kw_enum, .kw_trait, .kw_impl => return,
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
        const tok = self.tokens[idx];
        if (self.index + 1 < self.tokens.len) self.index += 1;
        return tok;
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

    fn isBlockArmStmtStart(self: *Parser) bool {
        return switch (self.currentRaw().kind) {
            .kw_let, .kw_return, .kw_defer, .kw_if, .kw_while => true,
            .ident => self.peekRawKind(1) == .eq,
            else => false,
        };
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

fn patternSpan(pattern: ast.Pattern) Span {
    return switch (pattern) {
        .wildcard => |node| node.span,
        .variant => |node| node.span,
    };
}

fn armBodySpan(body: ast.ArmBody) Span {
    return switch (body) {
        .expr => |expr| exprSpan(expr),
        .block => |block| block.span,
    };
}

fn lambdaBodySpan(body: ast.LambdaBody) Span {
    return switch (body) {
        .expr => |expr| exprSpan(expr),
        .block => |block| block.span,
    };
}

fn typeExprSpan(type_expr: ast.TypeExpr) Span {
    return switch (type_expr) {
        .ident => |node| node.span,
        .fn_ => |node| node.span,
    };
}

fn asIdent(expr: *const ast.Expr) ?ast.Ident {
    return switch (expr.*) {
        .ident => |ident| ident,
        else => null,
    };
}
