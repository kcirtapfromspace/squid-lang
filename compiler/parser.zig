//! Tokens to syntax tree. One token of lookahead, and no symbol table.
//!
//! There are no semicolons. A line continues the statement above it when it is indented deeper than
//! where that statement starts and begins with `.` or an operator; inside parentheses and brackets
//! line ends mean nothing.
const std = @import("std");
const ast = @import("ast.zig");
const diag = @import("diag.zig");
const lexer = @import("lexer.zig");
const Allocator = std.mem.Allocator;
const Span = ast.Span;
const Name = ast.Name;
const Tag = lexer.Tag;
const Token = lexer.Token;
const Expr = ast.Expr;

const Error = error{ Syntax, OutOfMemory };

pub fn parse(arena: Allocator, diags: *diag.Diags, file: u32) error{OutOfMemory}!ast.Module {
    const source = diags.files.items[file].source;
    var lx: lexer.Lexer = .{ .arena = arena, .source = source, .file = file, .diags = diags, .end = @intCast(source.len) };
    try lx.run();
    var p: Parser = .{ .arena = arena, .source = source, .file = file, .diags = diags, .tokens = lx.tokens.items, .comments = lx.comments.items };
    if (!lx.torn) return p.module();
    // What follows a string that does not end reads as nonsense. One message is enough.
    const before = .{ diags.list.items.len, diags.errors };
    const m = try p.module();
    diags.list.shrinkRetainingCapacity(before[0]);
    diags.errors = before[1];
    return m;
}

const Parser = struct {
    arena: Allocator,
    source: []const u8,
    file: u32,
    diags: *diag.Diags,
    tokens: []const Token,
    comments: []const lexer.Comment,
    i: usize = 0,
    /// Column of the statement being read; see the note at the top. -1 inside parentheses.
    margin: i64 = 0,
    /// How deep we are inside expressions, blocks, types and patterns.
    depth: u32 = 0,
    else_ifs: u32 = 0,
    /// In the header of `if`, `for`, `while` or `match`, where `{` starts the body.
    header: bool = false,
    semicolons: bool = false,

    // ---- tokens

    fn tok(p: *const Parser) Token {
        return p.tokens[p.i];
    }

    fn peek(p: *const Parser, n: usize) Token {
        return p.tokens[@min(p.i + n, p.tokens.len - 1)];
    }

    fn is(p: *const Parser, tag: Tag) bool {
        return p.tok().tag == tag;
    }

    fn span(p: *const Parser, t: Token) Span {
        return .{ .file = p.file, .start = t.start, .end = t.end };
    }

    fn here(p: *const Parser) Span {
        return p.span(p.tok());
    }

    fn from(p: *const Parser, start: u32) Span {
        return .{ .file = p.file, .start = start, .end = if (p.i == 0) start else @max(start, p.tokens[p.i - 1].end) };
    }

    fn text(p: *const Parser, t: Token) []const u8 {
        return p.source[t.start..t.end];
    }

    fn next(p: *Parser) Token {
        const t = p.tok();
        if (p.i + 1 < p.tokens.len) p.i += 1;
        return t;
    }

    fn eat(p: *Parser, tag: Tag) bool {
        if (!p.is(tag)) return false;
        _ = p.next();
        return true;
    }

    fn fail(p: *Parser, code: []const u8, at: Span, comptime fmt: []const u8, args: anytype) Error {
        p.diags.err(code, at, fmt, args);
        return error.Syntax;
    }

    /// Words that are only special in one place, and names everywhere else.
    fn word(p: *const Parser, w: []const u8) bool {
        return p.is(.ident) and std.mem.eql(u8, p.text(p.tok()), w);
    }

    fn describe(p: *const Parser, t: Token) []const u8 {
        return if (t.tag == .eof) "the end of the file" else p.diags.print("`{s}`", .{p.text(t)[0..@min(40, p.text(t).len)]});
    }

    fn expect(p: *Parser, tag: Tag, comptime what: []const u8) Error!Token {
        if (p.is(tag)) return p.next();
        return p.fail("PRS_EXPECTED", p.here(), "expected {s}, found {s}", .{ what, p.describe(p.tok()) });
    }

    fn name(p: *Parser, comptime what: []const u8) Error!Name {
        const t = p.tok();
        if (t.tag != .ident) {
            if (@intFromEnum(t.tag) >= @intFromEnum(Tag.kw_import) and @intFromEnum(t.tag) <= @intFromEnum(Tag.kw_ensures))
                return p.fail("PRS_KEYWORD_AS_NAME", p.here(), "`{s}` is a keyword and cannot be " ++ what, .{p.text(t)});
            return p.fail("PRS_EXPECTED", p.here(), "expected " ++ what ++ ", found {s}", .{p.describe(t)});
        }
        _ = p.next();
        return .{ .text = p.text(t), .span = p.span(t) };
    }

    fn create(p: *Parser, value: anytype) Error!*const @TypeOf(value) {
        const ptr = try p.arena.create(@TypeOf(value));
        ptr.* = value;
        return ptr;
    }

    fn expr_(p: *Parser, start: u32, kind: Expr.Kind) Error!*const Expr {
        return p.create(Expr{ .span = p.from(start), .kind = kind });
    }

    /// The `///` lines right above a token.
    fn docAbove(p: *Parser, start: u32) Error![]const u8 {
        var lo: usize = 0;
        var hi = p.comments.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (p.comments[mid].start < start) lo = mid + 1 else hi = mid;
        }
        var first = lo;
        var below = start;
        while (first > 0 and p.comments[first - 1].doc and std.mem.count(u8, p.source[p.comments[first - 1].end..below], "\n") == 1 and
            std.mem.trim(u8, p.source[p.comments[first - 1].end..below], " \t\r\n").len == 0) : (first -= 1) below = p.comments[first - 1].start;
        var out: std.ArrayList(u8) = .empty;
        for (p.comments[first..lo]) |c| {
            if (out.items.len > 0) try out.append(p.arena, '\n');
            const line = p.source[c.start + 3 .. c.end];
            try out.appendSlice(p.arena, if (std.mem.startsWith(u8, line, " ")) line[1..] else line);
        }
        return out.items;
    }

    // ---- declarations

    fn module(p: *Parser) error{OutOfMemory}!ast.Module {
        var imports: std.ArrayList(ast.Import) = .empty;
        var decls: std.ArrayList(ast.Decl) = .empty;
        while (!p.is(.eof)) {
            const start = p.i;
            if (p.is(.kw_import)) {
                if (p.import()) |x| try imports.append(p.arena, x) else |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Syntax => p.recover(start),
                }
                continue;
            }
            if (p.decl()) |d| try decls.append(p.arena, d) else |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Syntax => p.recover(start),
            }
        }
        return .{ .imports = imports.items, .decls = decls.items };
    }

    /// After a mistake, go on at the next declaration in column 0.
    fn recover(p: *Parser, start: usize) void {
        p.header = false;
        p.margin = 0;
        if (p.i == start) _ = p.next();
        while (!p.is(.eof)) : (_ = p.next()) {
            const t = p.tok();
            if (t.first and t.col == 0) switch (t.tag) {
                .kw_import, .kw_pub, .kw_fn, .kw_struct, .kw_enum, .kw_const, .kw_trait, .kw_impl, .kw_extern, .kw_trusted, .kw_let => return,
                .ident => if (p.word("test")) return,
                else => {},
            };
        }
    }

    fn import(p: *Parser) Error!ast.Import {
        const start = p.next().start;
        const path_token = try p.expect(.string, "a path in quotes, such as \"std/fs\" or \"./flights\"");
        const path = p.inside(path_token);
        const base = if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
        const nm: Name = if (p.eat(.kw_as)) try p.name("a name for the import") else .{
            .text = if (std.mem.endsWith(u8, base, ".sq")) base[0 .. base.len - 3] else base,
            .span = p.span(path_token),
        };
        for (nm.text) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') {
            return p.fail("PRS_IMPORT_NAME", p.span(path_token), "`{s}` is not a name; write `import \"{s}\" as some_name`", .{ nm.text, path });
        };
        return .{ .path = path, .path_span = p.span(path_token), .name = nm, .span = p.from(start) };
    }

    fn decl(p: *Parser) Error!ast.Decl {
        const first = p.tok();
        p.margin = first.col;
        const doc = try p.docAbove(first.start);
        const is_pub = p.eat(.kw_pub);
        const t = p.tok();
        if (p.word("test")) {
            const at = p.next();
            const title = try p.expect(.string, "the test's name in quotes");
            var params: []const ast.Param = &.{};
            if (p.eat(.l_paren)) {
                params = try p.parameters(.r_paren, true);
                for (params) |param| if (param.ty == null) return p.fail("PRS_PARAM_TYPE", param.name.span, "the parameter `self` needs a type", .{});
                _ = try p.expect(.r_paren, "`)`");
            }
            var contracts: std.ArrayList(ast.Contract) = .empty;
            while (params.len != 0 and p.is(.kw_requires)) {
                const c = p.next();
                const save = p.header;
                p.header = true;
                defer p.header = save;
                const e = try p.expression();
                try contracts.append(p.arena, .{ .ensures = c.tag == .kw_ensures, .expr = e, .span = p.from(c.start) });
            }
            const body = try p.block();
            return .{ .span = p.from(first.start), .name = .{ .text = "test", .span = p.span(at) }, .is_pub = false, .doc = doc, .kind = .{ .test_ = .{ .title = p.inside(title), .params = params, .contracts = contracts.items, .body = body } } };
        }
        switch (t.tag) {
            .kw_fn, .kw_trusted, .kw_extern => return p.function(first.start, is_pub, doc, true),
            .kw_struct => {
                _ = p.next();
                const nm = try p.typeName();
                const params = try p.typeParams();
                _ = try p.expect(.l_brace, "`{`");
                var fields: std.ArrayList(ast.Field) = .empty;
                while (!p.is(.r_brace)) {
                    const fdoc = try p.docAbove(p.tok().start);
                    _ = p.eat(.kw_pub); // Fields are as visible as their struct.
                    const fname = try p.name("a field name");
                    _ = try p.expect(.colon, "`:` and the field's type");
                    const ty = try p.typeExpr();
                    const default = if (p.eat(.eq)) try p.inBrackets(expression) else null;
                    try fields.append(p.arena, .{ .name = fname, .ty = ty, .default = default, .doc = fdoc });
                    try p.separator(.r_brace, "fields");
                }
                _ = p.next();
                return .{ .span = p.from(first.start), .name = nm, .is_pub = is_pub, .doc = doc, .kind = .{ .struct_ = .{ .type_params = params, .fields = fields.items } } };
            },
            .kw_enum => {
                _ = p.next();
                const nm = try p.typeName();
                const params = try p.typeParams();
                _ = try p.expect(.l_brace, "`{`");
                var variants: std.ArrayList(ast.Variant) = .empty;
                while (!p.is(.r_brace)) {
                    const vdoc = try p.docAbove(p.tok().start);
                    const vname = try p.name("a variant name");
                    var payload: std.ArrayList(*const ast.TypeExpr) = .empty;
                    if (p.eat(.l_paren)) {
                        while (!p.is(.r_paren)) {
                            try payload.append(p.arena, try p.typeExpr());
                            if (!p.eat(.comma)) break;
                        }
                        _ = try p.expect(.r_paren, "`)`");
                    }
                    try variants.append(p.arena, .{ .name = vname, .payload = payload.items, .doc = vdoc });
                    try p.separator(.r_brace, "variants");
                }
                _ = p.next();
                return .{ .span = p.from(first.start), .name = nm, .is_pub = is_pub, .doc = doc, .kind = .{ .enum_ = .{ .type_params = params, .variants = variants.items } } };
            },
            .kw_const => {
                _ = p.next();
                const nm = try p.name("a name");
                const ty = if (p.eat(.colon)) try p.typeExpr() else null;
                _ = try p.expect(.eq, "`=`");
                const value = try p.expression();
                return .{ .span = p.from(first.start), .name = nm, .is_pub = is_pub, .doc = doc, .kind = .{ .const_ = .{ .ty = ty, .value = value } } };
            },
            .kw_trait => {
                _ = p.next();
                const nm = try p.typeName();
                return .{ .name = nm, .is_pub = is_pub, .doc = doc, .kind = .{ .trait_ = .{ .methods = try p.methods(false) } }, .span = p.from(first.start) };
            },
            .kw_impl => {
                _ = p.next();
                var trait = try p.name("a trait");
                var mod: ?Name = null;
                if (p.eat(.dot)) {
                    mod = trait;
                    trait = try p.name("a trait");
                }
                _ = try p.expect(.kw_for, "`for` and a type");
                const target = try p.typeExpr();
                return .{ .name = trait, .is_pub = is_pub, .doc = doc, .kind = .{ .impl_ = .{ .trait = trait, .trait_module = mod, .target = target, .methods = try p.methods(true) } }, .span = p.from(first.start) };
            },
            .kw_let => return p.fail("PRS_GLOBAL_LET", p.here(), "there are no global variables; use `const`, or pass the value in", .{}),
            else => return p.fail("PRS_EXPECTED_DECL", p.here(), "expected a declaration (`fn`, `struct`, `enum`, `const`, `trait`, `impl`, `test` or `import`), found {s}", .{p.describe(t)}),
        }
    }

    fn methods(p: *Parser, bodies: bool) Error![]const ast.Decl {
        _ = try p.expect(.l_brace, "`{`");
        var out: std.ArrayList(ast.Decl) = .empty;
        while (!p.is(.r_brace)) {
            const t = p.tok();
            p.margin = t.col;
            if (t.tag != .kw_fn) return p.fail("PRS_EXPECTED", p.here(), "expected `fn`, found {s}", .{p.describe(t)});
            try out.append(p.arena, try p.function(t.start, true, try p.docAbove(t.start), bodies));
        }
        _ = p.next();
        return out.items;
    }

    fn function(p: *Parser, start: u32, is_pub: bool, doc: []const u8, wants_body: bool) Error!ast.Decl {
        const trusted = p.eat(.kw_trusted);
        const is_extern = p.eat(.kw_extern);
        _ = try p.expect(.kw_fn, "`fn`");
        var nm = try p.name("a function name");
        var owner: ?Name = null;
        if (p.eat(.dot)) {
            owner = nm;
            nm = try p.name("a method name");
        }
        const type_params = try p.typeParams();
        _ = try p.expect(.l_paren, "`(`");
        const params = try p.parameters(.r_paren, true);
        _ = try p.expect(.r_paren, "`)`");
        const effects = try p.effectList();
        const effects_end = p.tokens[p.i - 1].end;
        const ret = if (p.eat(.arrow)) try p.typeExpr() else null;
        if (p.is(.bang)) return p.fail("PRS_EFFECT_PLACE", p.here(), "effects go between the parameters and `->`: `fn {s}(...) !io -> T`", .{nm.text});
        const sig_span = p.from(start);
        var lib: ?Name = null;
        var symbol: ?Name = null;
        if (is_extern) {
            if (!p.word("from")) return p.fail("PRS_EXPECTED", p.here(), "expected `from` and the C library's name, found {s}", .{p.describe(p.tok())});
            _ = p.next();
            const l = try p.expect(.string, "the C library's name in quotes");
            lib = .{ .text = p.inside(l), .span = p.span(l) };
            if (p.eat(.kw_as)) {
                const c = try p.expect(.string, "the name in C in quotes");
                symbol = .{ .text = p.inside(c), .span = p.span(c) };
            }
        }
        var contracts: std.ArrayList(ast.Contract) = .empty;
        while (p.is(.kw_requires) or p.is(.kw_ensures)) {
            const c = p.next();
            const save = p.header;
            p.header = true;
            defer p.header = save;
            const e = try p.expression();
            try contracts.append(p.arena, .{ .ensures = c.tag == .kw_ensures, .expr = e, .span = p.from(c.start) });
        }
        const proved = wants_body and !is_extern and p.word("proved");
        if (proved) _ = p.next();
        const body: ?*const ast.Block = if (wants_body and !is_extern) try p.block() else null;
        return .{ .span = p.from(start), .name = nm, .is_pub = is_pub, .doc = doc, .kind = .{ .fn_ = .{
            .owner = owner,
            .type_params = type_params,
            .params = params,
            .effects = effects,
            .ret = ret,
            .proved = proved,
            .contracts = contracts.items,
            .body = body,
            .trusted = trusted,
            .extern_lib = lib,
            .symbol = symbol,
            .sig_span = sig_span,
            .effects_end = effects_end,
        } } };
    }

    fn typeName(p: *Parser) Error!Name {
        const nm = try p.name("a type name");
        if (!std.ascii.isUpper(nm.text[0])) return p.fail("PRS_TYPE_NAME_CASE", nm.span, "type names start with a capital: `{c}{s}`", .{ std.ascii.toUpper(nm.text[0]), nm.text[1..] });
        return nm;
    }

    fn typeParams(p: *Parser) Error![]const ast.TypeParam {
        var out: std.ArrayList(ast.TypeParam) = .empty;
        const close: Tag = if (p.eat(.lt)) .gt else if (p.is(.l_paren) and p.peek(1).tag == .ident and std.ascii.isUpper(p.text(p.peek(1))[0]) and
            (p.peek(2).tag == .comma or p.peek(2).tag == .r_paren or (p.peek(2).tag == .colon and p.peek(0).tag == .l_paren and p.tokens[p.i - 2].tag != .kw_fn and p.tokens[p.i - 2].tag != .dot)) and
            (p.tokens[p.i - 2].tag == .kw_struct or p.tokens[p.i - 2].tag == .kw_enum))
        blk: {
            _ = p.next();
            break :blk .r_paren;
        } else return &.{};
        while (!p.is(close)) {
            const nm = try p.typeName();
            var bounds: std.ArrayList(ast.Bound) = .empty;
            if (p.eat(.colon)) while (true) {
                const first = try p.name("a trait");
                try bounds.append(p.arena, if (p.eat(.dot)) .{ .module = first, .name = try p.name("a trait") } else .{ .module = null, .name = first });
                if (!p.eat(.plus)) break;
            };
            try out.append(p.arena, .{ .name = nm, .bounds = bounds.items });
            if (!p.eat(.comma)) break;
        }
        if (!p.eat(close)) return p.fail("PRS_EXPECTED", p.here(), "expected the end of the type parameters, found {s}", .{p.describe(p.tok())});
        return out.items;
    }

    fn parameters(p: *Parser, close: Tag, need_types: bool) Error![]const ast.Param {
        var out: std.ArrayList(ast.Param) = .empty;
        while (!p.is(close)) {
            const is_mut = p.eat(.kw_mut);
            const nm = try p.name("a parameter name");
            var ty: ?*const ast.TypeExpr = null;
            if (p.eat(.colon)) {
                if (p.is(.kw_mut)) return p.fail("PRS_MUT_PLACE", p.here(), "`mut` goes before the name: `mut {s}: T`", .{nm.text});
                ty = try p.typeExpr();
            } else if (need_types and !std.mem.eql(u8, nm.text, "self")) return p.fail("PRS_PARAM_TYPE", nm.span, "the parameter `{s}` needs a type", .{nm.text});
            try out.append(p.arena, .{ .name = nm, .is_mut = is_mut, .ty = ty });
            if (!p.eat(.comma)) break;
        }
        return out.items;
    }

    fn effectList(p: *Parser) Error![]const ast.Effect {
        var out: std.ArrayList(ast.Effect) = .empty;
        while (p.is(.bang)) {
            const start = p.next().start;
            const nm = try p.name("an effect");
            try out.append(p.arena, .{ .text = nm.text, .span = p.from(start) });
        }
        return out.items;
    }

    fn separator(p: *Parser, close: Tag, comptime what: []const u8) Error!void {
        if (p.eat(.comma) or p.is(close)) return;
        // A line end separates as well as a comma does.
        if (p.tok().first) return;
        return p.fail("PRS_EXPECTED", p.here(), "expected `,` between " ++ what ++ ", found {s}", .{p.describe(p.tok())});
    }

    // ---- types

    fn typeExpr(p: *Parser) Error!*const ast.TypeExpr {
        try p.enter();
        defer p.depth -= 1;
        const start = p.tok().start;
        if (p.eat(.kw_fn)) {
            _ = try p.expect(.l_paren, "`(`");
            var params: std.ArrayList(ast.FnTypeParam) = .empty;
            while (!p.is(.r_paren)) {
                const is_mut = p.eat(.kw_mut);
                try params.append(p.arena, .{ .is_mut = is_mut, .ty = try p.typeExpr() });
                if (!p.eat(.comma)) break;
            }
            _ = try p.expect(.r_paren, "`)`");
            const effects = try p.effectList();
            const ret = if (p.eat(.arrow)) try p.typeExpr() else null;
            return p.create(ast.TypeExpr{ .span = p.from(start), .kind = .{ .fn_ = .{ .params = params.items, .effects = effects, .ret = ret } } });
        }
        if (p.is(.l_bracket)) {
            const at = p.here();
            _ = p.next();
            const margin = p.margin;
            const header = p.header;
            p.margin = -1;
            p.header = false;
            defer {
                p.margin = margin;
                p.header = header;
            }
            const elem = if (p.is(.r_bracket)) null else try p.typeExpr();
            if (elem == null or !p.eat(.semicolon)) return p.fail("PRS_TYPE", at, "write `Vec(T)` for a list, or `[T; 4]` for an array of four", .{});
            const len = try p.expression();
            _ = try p.expect(.r_bracket, "`]`");
            return p.create(ast.TypeExpr{ .span = p.from(start), .kind = .{ .array = .{ .elem = elem.?, .len = len } } });
        }
        if (p.is(.amp)) return p.fail("PRS_TYPE", p.here(), "there are no references: parameters are borrowed already, and `mut x: T` lets a function change the caller's variable", .{});
        var nm = try p.name("a type");
        var mod: ?Name = null;
        if (p.is(.dot) and !p.tok().first) {
            _ = p.next();
            mod = nm;
            nm = try p.name("a type");
        }
        var args: std.ArrayList(*const ast.TypeExpr) = .empty;
        if (p.is(.lt)) return p.fail("PRS_TYPE", p.here(), "type arguments go in parentheses: `{s}(T)`", .{nm.text});
        if (p.is(.l_paren) and !p.tok().first) {
            _ = p.next();
            while (!p.is(.r_paren)) {
                try args.append(p.arena, try p.typeExpr());
                if (!p.eat(.comma)) break;
            }
            _ = try p.expect(.r_paren, "`)`");
        }
        return p.create(ast.TypeExpr{ .span = p.from(start), .kind = .{ .named = .{ .module = mod, .name = nm, .args = args.items } } });
    }

    // ---- statements

    fn block(p: *Parser) Error!*const ast.Block {
        try p.enter();
        defer p.depth -= 1;
        const save_margin = p.margin;
        const save_header = p.header;
        defer {
            p.margin = save_margin;
            p.header = save_header;
        }
        p.header = false;
        const start = (try p.expect(.l_brace, "`{`")).start;
        var stmts: std.ArrayList(ast.Stmt) = .empty;
        var value: ?*const Expr = null;
        while (!p.is(.r_brace)) {
            if (p.is(.eof)) return p.fail("PRS_UNCLOSED_BLOCK", .{ .file = p.file, .start = start, .end = start + 1 }, "this `{{` is never closed", .{});
            if (value) |v| {
                try stmts.append(p.arena, .{ .span = v.span, .kind = .{ .expr = v } });
                value = null;
            }
            p.margin = p.tok().col;
            const s = try p.statement();
            if (s.kind == .expr) value = s.kind.expr else try stmts.append(p.arena, s);
            if (p.is(.semicolon)) {
                // Reported once a file, and read as the end of a line.
                const at = p.span(p.next());
                const ends = p.is(.eof) or p.tok().first or p.is(.r_brace);
                if (!p.semicolons) p.diags.add(.{ .severity = .@"error", .code = "PRS_SEMICOLON", .span = at, .message = "statements end with the line; there are no semicolons", .fix = if (ends) .{ .span = at, .text = "" } else null });
                p.semicolons = true;
                continue;
            }
            if (!p.is(.r_brace) and !p.is(.eof) and !p.tok().first) return p.fail("PRS_EXPECTED", p.here(), "expected the end of the statement, found {s}", .{p.describe(p.tok())});
        }
        _ = p.next();
        return p.create(ast.Block{ .stmts = stmts.items, .value = value, .span = p.from(start) });
    }

    fn statement(p: *Parser) Error!ast.Stmt {
        const t = p.tok();
        switch (t.tag) {
            .kw_let => {
                _ = p.next();
                if (p.is(.kw_mut)) return p.fail("PRS_LET_MUT", p.here(), "variables can always be changed; write `let x = ...`", .{});
                const pattern = try p.pattern_();
                const ty = if (p.eat(.colon)) try p.typeExpr() else null;
                _ = try p.expect(.eq, "`=` and a value");
                const value = try p.expression();
                const else_ = if (p.eat(.kw_else)) try p.block() else null;
                return .{ .span = p.from(t.start), .kind = .{ .let_ = .{ .pattern = pattern, .ty = ty, .value = value, .else_ = else_ } } };
            },
            .kw_while => {
                _ = p.next();
                const conds = try p.conditions();
                const inv = try p.invariants();
                return .{ .span = p.from(t.start), .kind = .{ .while_ = .{ .conds = conds, .invariants = inv, .body = try p.block() } } };
            },
            .kw_for => {
                _ = p.next();
                const first = try p.name("a name for the element");
                const second = if (p.eat(.comma)) try p.name("a name for the element") else null;
                _ = try p.expect(.kw_in, "`in`");
                const iter = blk: {
                    const save = p.header;
                    p.header = true;
                    defer p.header = save;
                    break :blk try p.rangeOr();
                };
                return .{ .span = p.from(t.start), .kind = .{ .for_ = .{ .first = first, .second = second, .iter = iter, .invariants = try p.invariants(), .body = try p.block() } } };
            },
            .kw_defer => {
                _ = p.next();
                const e = try p.statementExpr();
                return .{ .span = p.from(t.start), .kind = .{ .defer_ = e } };
            },
            else => {},
        }
        const e = try p.expression();
        const op: ?ast.BinOp = switch (p.tok().tag) {
            .eq => null,
            .plus_eq => .add,
            .minus_eq => .sub,
            .star_eq => .mul,
            .slash_eq => .div,
            .percent_eq => .rem,
            else => return .{ .span = e.span, .kind = .{ .expr = e } },
        };
        _ = p.next();
        const value = try p.expression();
        return .{ .span = p.from(t.start), .kind = .{ .assign = .{ .target = e, .op = op, .value = value } } };
    }

    /// An expression, or an assignment wrapped in a block: `=> x += 1`, `defer n = 0`.
    fn statementExpr(p: *Parser) Error!*const Expr {
        const s = try p.statement();
        if (s.kind == .expr) return s.kind.expr;
        const stmts = try p.arena.dupe(ast.Stmt, &.{s});
        return p.create(Expr{ .span = s.span, .kind = .{ .block = try p.create(ast.Block{ .stmts = stmts, .value = null, .span = s.span }) } });
    }

    fn invariants(p: *Parser) Error![]const *const Expr {
        var out: std.ArrayList(*const Expr) = .empty;
        const save = p.header;
        p.header = true;
        defer p.header = save;
        while (p.word("invariant")) {
            _ = p.next();
            try out.append(p.arena, try p.expression());
        }
        return out.items;
    }

    fn conditions(p: *Parser) Error![]const ast.Cond {
        const save = p.header;
        p.header = true;
        defer p.header = save;
        var out: std.ArrayList(ast.Cond) = .empty;
        var ands: std.ArrayList(Span) = .empty;
        while (true) {
            if (p.eat(.kw_let)) {
                const pat = try p.pattern_();
                _ = try p.expect(.eq, "`=`");
                try out.append(p.arena, .{ .pattern = pat, .expr = try p.binary(cond_level) });
            } else try out.append(p.arena, .{ .pattern = null, .expr = try p.binary(cond_level) });
            if (p.is(.pipe_pipe)) {
                for (out.items) |c| if (c.pattern != null) return p.fail("PRS_LET_OR", p.here(), "`||` cannot be mixed with `let` conditions; put parentheses around the `||` part", .{});
                // Plain conditions after all: read on with all of them on the left.
                var lhs = out.items[0].expr;
                var links: u32 = 0;
                for (out.items[1..], ands.items) |c, at| {
                    try p.link(&links);
                    lhs = try p.create(Expr{ .span = lhs.span.to(c.expr.span), .kind = .{ .binary = .{ .op = .and_, .op_span = at, .lhs = lhs, .rhs = c.expr } } });
                }
                out.shrinkRetainingCapacity(1);
                out.items[0].expr = try p.binaryFrom(lhs, 0);
            }
            if (!p.is(.amp_amp)) break;
            try ands.append(p.arena, p.span(p.next()));
        }
        // `if x = 3`: whoever comes from another language writes it once.
        if (p.is(.eq)) return p.fail("PRS_CONDITION_ASSIGN", p.here(), "`=` gives a variable a value; to compare, write `==`", .{});
        return out.items;
    }

    // ---- patterns

    fn pattern_(p: *Parser) Error!*const ast.Pattern {
        const start = p.tok().start;
        const first = try p.onePattern();
        if (!p.is(.pipe)) return first;
        var all: std.ArrayList(*const ast.Pattern) = .empty;
        try all.append(p.arena, first);
        while (p.eat(.pipe)) try all.append(p.arena, try p.onePattern());
        return p.create(ast.Pattern{ .span = p.from(start), .kind = .{ .or_ = all.items } });
    }

    fn onePattern(p: *Parser) Error!*const ast.Pattern {
        try p.enter();
        defer p.depth -= 1;
        const t = p.next();
        const at = p.span(t);
        switch (t.tag) {
            .minus => {
                const n = try p.expect(.int, "a number");
                return p.create(ast.Pattern{ .span = p.from(t.start), .kind = .{ .int = .{ .value = try p.intValue(n), .negative = true } } });
            },
            .int => return p.create(ast.Pattern{ .span = at, .kind = .{ .int = .{ .value = try p.intValue(t), .negative = false } } }),
            .kw_true, .kw_false => return p.create(ast.Pattern{ .span = at, .kind = .{ .bool_ = t.tag == .kw_true } }),
            .string => {
                const parts = try p.stringParts(t);
                if (parts.len > 1 or (parts.len == 1 and parts[0] == .expr)) return p.fail("PRS_PATTERN", at, "a pattern cannot interpolate", .{});
                return p.create(ast.Pattern{ .span = at, .kind = .{ .str = if (parts.len == 0) "" else parts[0].text } });
            },
            .dot => return p.variantPattern(t.start, null),
            .l_bracket => {
                var parts: [2]std.ArrayList(*const ast.Pattern) = .{ .empty, .empty };
                var rest = false;
                while (!p.is(.r_bracket)) {
                    if (p.is(.dot_dot)) {
                        if (rest) return p.fail("PRS_PATTERN", p.here(), "one `..` is enough: it stands for any number of elements", .{});
                        _ = p.next();
                        rest = true;
                    } else try parts[@intFromBool(rest)].append(p.arena, try p.pattern_());
                    if (!p.eat(.comma)) break;
                }
                _ = try p.expect(.r_bracket, "`,` or `]`");
                return p.create(ast.Pattern{ .span = p.from(t.start), .kind = .{ .list = .{ .front = parts[0].items, .back = parts[1].items, .rest = rest } } });
            },
            .ident => {
                const nm: Name = .{ .text = p.text(t), .span = at };
                if (std.mem.eql(u8, nm.text, "_")) return p.create(ast.Pattern{ .span = at, .kind = .wildcard });
                if (std.ascii.isUpper(nm.text[0])) {
                    if (p.eat(.dot)) return p.variantPattern(t.start, nm);
                    if (p.is(.l_brace)) return p.structPattern(t.start, nm);
                }
                if (p.is(.dot)) {
                    // `module.Enum.variant` or `module.Struct { ... }`
                    _ = p.next();
                    const inner = try p.name("a type");
                    if (p.eat(.dot)) return p.variantPattern(t.start, inner);
                    return p.structPattern(t.start, inner);
                }
                if (p.is(.l_paren)) return p.fail("PRS_PATTERN", at, "a variant pattern starts with a dot: `.{s}(...)`", .{nm.text});
                return p.create(ast.Pattern{ .span = at, .kind = .{ .bind = nm.text } });
            },
            else => return p.fail("PRS_PATTERN", at, "expected a pattern, found {s}", .{p.describe(t)}),
        }
    }

    fn variantPattern(p: *Parser, start: u32, enum_name: ?Name) Error!*const ast.Pattern {
        const nm = try p.name("a variant");
        var args: std.ArrayList(*const ast.Pattern) = .empty;
        if (p.eat(.l_paren)) {
            while (!p.is(.r_paren)) {
                try args.append(p.arena, try p.pattern_());
                if (!p.eat(.comma)) break;
            }
            _ = try p.expect(.r_paren, "`)`");
        }
        return p.create(ast.Pattern{ .span = p.from(start), .kind = .{ .variant = .{ .enum_name = enum_name, .name = nm, .args = args.items } } });
    }

    fn structPattern(p: *Parser, start: u32, nm: Name) Error!*const ast.Pattern {
        _ = try p.expect(.l_brace, "`{`");
        var fields: std.ArrayList(ast.FieldPattern) = .empty;
        var rest = false;
        while (!p.is(.r_brace)) {
            if (p.eat(.dot_dot)) {
                rest = true;
                break;
            }
            const f = try p.name("a field");
            const pat = if (p.eat(.colon)) try p.pattern_() else try p.create(ast.Pattern{ .span = f.span, .kind = .{ .bind = f.text } });
            try fields.append(p.arena, .{ .name = f, .pattern = pat });
            try p.separator(.r_brace, "fields");
        }
        _ = try p.expect(.r_brace, "`}`");
        return p.create(ast.Pattern{ .span = p.from(start), .kind = .{ .struct_ = .{ .name = nm, .fields = fields.items, .rest = rest } } });
    }

    // ---- expressions

    /// Inside brackets line ends do not matter and a struct literal is fine.
    fn inBrackets(p: *Parser, comptime f: fn (*Parser) Error!*const Expr) Error!*const Expr {
        const margin = p.margin;
        const header = p.header;
        p.margin = -1;
        p.header = false;
        defer {
            p.margin = margin;
            p.header = header;
        }
        return f(p);
    }

    fn expression(p: *Parser) Error!*const Expr {
        return p.binary(0);
    }

    fn rangeOr(p: *Parser) Error!*const Expr {
        const a = try p.expression();
        if (!p.eat(.dot_dot)) return a;
        const b = try p.expression();
        return p.create(Expr{ .span = a.span.to(b.span), .kind = .{ .range = .{ .from = a, .to = b } } });
    }

    /// `i`, `a..b`, `a..` or `..b`.
    fn subscript(p: *Parser) Error!*const Expr {
        const at = p.here();
        const a = if (p.is(.dot_dot)) try p.create(Expr{ .span = at, .kind = .{ .int = 0 } }) else try p.expression();
        const dots = p.here();
        if (!p.eat(.dot_dot)) return a;
        const open_end = p.is(.r_bracket);
        const b = if (open_end) try p.create(Expr{ .span = dots, .kind = .{ .int = 0 } }) else try p.expression();
        return p.create(Expr{ .span = a.span.to(b.span), .kind = .{ .range = .{ .open_end = open_end, .from = a, .to = b } } });
    }

    const Level = struct { op: ast.BinOp, prec: u8 };

    /// Above `&&`, which joins conditions.
    const cond_level = 4;

    fn level(tag: Tag) ?Level {
        return switch (tag) {
            .question_question => .{ .op = .coalesce, .prec = 1 },
            .pipe_pipe => .{ .op = .or_, .prec = 2 },
            .amp_amp => .{ .op = .and_, .prec = 3 },
            .eq_eq => .{ .op = .eq, .prec = 4 },
            .bang_eq => .{ .op = .ne, .prec = 4 },
            .lt => .{ .op = .lt, .prec = 4 },
            .lt_eq => .{ .op = .le, .prec = 4 },
            .gt => .{ .op = .gt, .prec = 4 },
            .gt_eq => .{ .op = .ge, .prec = 4 },
            .pipe => .{ .op = .bit_or, .prec = 5 },
            .caret => .{ .op = .bit_xor, .prec = 6 },
            .amp => .{ .op = .bit_and, .prec = 7 },
            .shl => .{ .op = .shl, .prec = 8 },
            .shr => .{ .op = .shr, .prec = 8 },
            .plus => .{ .op = .add, .prec = 9 },
            .minus => .{ .op = .sub, .prec = 9 },
            .star => .{ .op = .mul, .prec = 10 },
            .slash => .{ .op = .div, .prec = 10 },
            .percent => .{ .op = .rem, .prec = 10 },
            else => null,
        };
    }

    /// Whether the current token belongs to the statement being read.
    fn continues(p: *const Parser) bool {
        const t = p.tok();
        return !t.first or @as(i64, t.col) > p.margin;
    }

    fn binary(p: *Parser, min: u8) Error!*const Expr {
        return p.binaryFrom(try p.unary(), min);
    }

    fn binaryFrom(p: *Parser, first: *const Expr, min: u8) Error!*const Expr {
        var lhs = first;
        var links: u32 = 0;
        while (level(p.tok().tag)) |l| {
            if (l.prec < min or !p.continues()) break;
            try p.link(&links);
            // `??` groups to the right, and what follows may be `return`.
            const op = p.next();
            const rhs = try p.binary(if (l.op == .coalesce) l.prec else l.prec + 1);
            if (l.prec == 4) if (level(p.tok().tag)) |again| if (again.prec == 4 and p.continues()) {
                return p.fail("PRS_CHAINED_COMPARISON", p.here(), "comparisons do not chain; join them with `&&`", .{});
            };
            lhs = try p.create(Expr{ .span = lhs.span.to(rhs.span), .kind = .{ .binary = .{ .op = l.op, .op_span = p.span(op), .lhs = lhs, .rhs = rhs } } });
        }
        return lhs;
    }

    /// Everything that reads itself again passes here, so that no source can exhaust the stack.
    fn enter(p: *Parser) Error!void {
        p.depth += 1;
        if (p.depth > 256) return p.fail("PRS_TOO_DEEP", p.here(), "this is nested too deeply; give parts of it names", .{});
    }

    /// The same for what goes on and on at one level. C compilers give up not far above this.
    fn link(p: *Parser, n: *u32) Error!void {
        n.* += 1;
        if (n.* > 500) return p.fail("PRS_TOO_DEEP", p.here(), "this goes on for too long; give parts of it names", .{});
    }

    fn unary(p: *Parser) Error!*const Expr {
        try p.enter();
        defer p.depth -= 1;
        const t = p.tok();
        switch (t.tag) {
            .minus => {
                _ = p.next();
                const e = try p.unary();
                return p.expr_(t.start, .{ .neg = e });
            },
            .bang => {
                _ = p.next();
                const e = try p.unary();
                return p.expr_(t.start, .{ .not = e });
            },
            .tilde => {
                _ = p.next();
                const e = try p.unary();
                return p.expr_(t.start, .{ .bit_not = e });
            },
            .amp => return p.fail("PRS_REFERENCE", p.here(), "there are no references; pass the value itself, or `mut x` to let the function change it", .{}),
            else => return p.postfix(),
        }
    }

    fn postfix(p: *Parser) Error!*const Expr {
        const start = p.tok().start;
        var e = try p.primary();
        var links: u32 = 0;
        while (true) {
            const t = p.tok();
            try p.link(&links);
            switch (t.tag) {
                .dot => {
                    if (!p.continues()) break;
                    if (t.first and e.kind == .dot) {
                        const at = e.span.end;
                        p.diags.add(.{ .severity = .@"error", .code = "PRS_COMMA", .span = p.span(t), .message = "this reads on from the line above; put a comma between the two", .fix = .{ .span = .{ .file = p.file, .start = at, .end = at }, .text = "," } });
                        return error.Syntax;
                    }
                    _ = p.next();
                    if (p.is(.int)) return p.fail("PRS_TUPLE", p.here(), "there are no tuples; give the parts names with a struct", .{});
                    const nm = try p.name("a field or method");
                    e = try p.expr_(start, .{ .field = .{ .obj = e, .name = nm } });
                },
                .l_paren => {
                    if (t.first) break;
                    e = try p.expr_(start, .{ .call = .{ .callee = e, .args = try p.arguments() } });
                },
                .lt => {
                    if ((e.kind != .ident and e.kind != .field) or !lexer.startsTypes(p.tokens, p.i)) break;
                    _ = p.next();
                    var given: std.ArrayList(*const ast.TypeExpr) = .empty;
                    while (true) {
                        try given.append(p.arena, try p.typeExpr());
                        if (!p.eat(.comma)) break;
                    }
                    _ = try p.expect(.gt, "`,` or `>`");
                    e = try p.expr_(start, .{ .call = .{ .callee = e, .args = try p.arguments(), .types = given.items } });
                },
                .l_bracket => {
                    if (t.first) break;
                    _ = p.next();
                    const index = try p.inBrackets(subscript);
                    _ = try p.expect(.r_bracket, "`]`");
                    e = try p.expr_(start, .{ .index = .{ .obj = e, .index = index } });
                },
                .question => {
                    if (!p.continues()) break;
                    _ = p.next();
                    e = try p.expr_(start, .{ .try_ = e });
                },
                .l_brace => {
                    if (p.header or t.first or !isTypePath(e)) break;
                    e = try p.structLit(start, e);
                },
                else => break,
            }
        }
        return e;
    }

    fn isTypePath(e: *const Expr) bool {
        return switch (e.kind) {
            .ident => |s| std.ascii.isUpper(s[0]),
            .field => |f| f.obj.kind == .ident and std.ascii.isUpper(f.name.text[0]),
            else => false,
        };
    }

    fn arguments(p: *Parser) Error![]const ast.Arg {
        _ = p.next();
        const margin = p.margin;
        const header = p.header;
        p.margin = -1;
        p.header = false;
        defer {
            p.margin = margin;
            p.header = header;
        }
        var out: std.ArrayList(ast.Arg) = .empty;
        while (!p.is(.r_paren)) {
            const is_mut = p.eat(.kw_mut);
            try out.append(p.arena, .{ .is_mut = is_mut, .expr = try p.expression() });
            if (!p.eat(.comma)) break;
        }
        _ = try p.expect(.r_paren, "`,` or `)`");
        return out.items;
    }

    fn structLit(p: *Parser, start: u32, path: *const Expr) Error!*const Expr {
        _ = p.next();
        const margin = p.margin;
        p.margin = -1;
        defer p.margin = margin;
        var fields: std.ArrayList(ast.FieldInit) = .empty;
        while (!p.is(.r_brace)) {
            const nm = try p.name("a field");
            const value = if (p.eat(.colon)) try p.expression() else try p.create(Expr{ .span = nm.span, .kind = .{ .ident = nm.text } });
            try fields.append(p.arena, .{ .name = nm, .value = value });
            try p.separator(.r_brace, "fields");
        }
        _ = p.next();
        return p.expr_(start, .{ .struct_lit = .{ .path = path, .fields = fields.items } });
    }

    fn intValue(p: *Parser, t: Token) Error!u64 {
        const s = p.text(t);
        if (lexer.Lexer.byteAt(s)) |b| return b.value;
        return std.fmt.parseInt(u64, s, 0) catch |e| switch (e) {
            error.Overflow => p.fail("PRS_NUMBER_TOO_BIG", p.span(t), "`{s}` does not fit in 64 bits", .{s}),
            error.InvalidCharacter => p.fail("LEX_BAD_NUMBER", p.span(t), "`{s}` is not a number", .{s}),
        };
    }

    fn primary(p: *Parser) Error!*const Expr {
        const t = p.tok();
        switch (t.tag) {
            .int => {
                _ = p.next();
                if (lexer.Lexer.byteAt(p.text(t))) |b| return p.expr_(t.start, .{ .byte = b.value });
                return p.expr_(t.start, .{ .int = try p.intValue(t) });
            },
            .float => {
                _ = p.next();
                const v = std.fmt.parseFloat(f64, p.text(t)) catch return p.fail("LEX_BAD_NUMBER", p.span(t), "`{s}` is not a number", .{p.text(t)});
                if (!std.math.isFinite(v)) return p.fail("PRS_NUMBER_TOO_BIG", p.span(t), "`{s}` is too big for `f64`", .{p.text(t)});
                return p.expr_(t.start, .{ .float = v });
            },
            .kw_true, .kw_false => {
                _ = p.next();
                return p.expr_(t.start, .{ .bool_ = t.tag == .kw_true });
            },
            .string, .block_string => {
                _ = p.next();
                const parts = try p.stringParts(t);
                if (parts.len == 0) return p.expr_(t.start, .{ .str = "" });
                if (parts.len == 1 and parts[0] == .text) return p.expr_(t.start, .{ .str = parts[0].text });
                return p.expr_(t.start, .{ .interp = parts });
            },
            .ident => {
                _ = p.next();
                return p.expr_(t.start, .{ .ident = p.text(t) });
            },
            .dot => {
                _ = p.next();
                const nm = try p.name("a variant");
                const args = if (p.is(.l_paren) and !p.tok().first) try p.arguments() else null;
                return p.expr_(t.start, .{ .dot = .{ .name = nm, .args = args } });
            },
            .l_paren => {
                _ = p.next();
                if (p.is(.r_paren)) return p.fail("PRS_UNIT", p.span(p.tok()), "there is no `()`; a function that returns nothing just ends, and `.ok` alone is success without a value", .{});
                const e = try p.inBrackets(expression);
                if (p.is(.comma)) return p.fail("PRS_TUPLE", p.here(), "there are no tuples; give the parts names with a struct", .{});
                _ = try p.expect(.r_paren, "`)`");
                return p.create(Expr{ .span = p.from(t.start), .kind = e.kind });
            },
            .l_bracket => {
                _ = p.next();
                const margin = p.margin;
                const header = p.header;
                p.margin = -1;
                p.header = false;
                defer {
                    p.margin = margin;
                    p.header = header;
                }
                var out: std.ArrayList(*const Expr) = .empty;
                while (!p.is(.r_bracket)) {
                    try out.append(p.arena, try p.expression());
                    if (out.items.len == 1 and p.eat(.semicolon)) {
                        const len = try p.expression();
                        _ = try p.expect(.r_bracket, "`]`");
                        return p.expr_(t.start, .{ .repeat = .{ .value = out.items[0], .len = len } });
                    }
                    if (!p.eat(.comma)) break;
                }
                _ = try p.expect(.r_bracket, "`,` or `]`");
                return p.expr_(t.start, .{ .vec_lit = out.items });
            },
            .l_brace => {
                const b = try p.block();
                return p.expr_(t.start, .{ .block = b });
            },
            .pipe, .pipe_pipe => {
                _ = p.next();
                var params: []const ast.Param = &.{};
                if (t.tag == .pipe) {
                    params = try p.parameters(.pipe, false);
                    _ = try p.expect(.pipe, "`|`");
                }
                const ret = if (p.eat(.arrow)) try p.typeExpr() else null;
                const body = try p.statementExpr();
                return p.expr_(t.start, .{ .lambda = .{ .params = params, .ret = ret, .body = body } });
            },
            .kw_if => {
                _ = p.next();
                const conds = try p.conditions();
                const then = try p.block();
                var else_: ?*const Expr = null;
                if (p.is(.kw_else)) {
                    _ = p.next();
                    const at = p.tok().start;
                    if (p.is(.kw_if)) {
                        try p.link(&p.else_ifs);
                        else_ = try p.primary();
                        p.else_ifs -= 1;
                    } else {
                        const b = try p.block();
                        else_ = try p.expr_(at, .{ .block = b });
                    }
                }
                return p.expr_(t.start, .{ .if_ = .{ .conds = conds, .then = then, .else_ = else_ } });
            },
            .kw_match => {
                _ = p.next();
                const subject = blk: {
                    const save = p.header;
                    p.header = true;
                    defer p.header = save;
                    break :blk try p.expression();
                };
                _ = try p.expect(.l_brace, "`{`");
                const margin = p.margin;
                const header = p.header;
                p.header = false;
                defer {
                    p.margin = margin;
                    p.header = header;
                }
                var arms: std.ArrayList(ast.Arm) = .empty;
                while (!p.is(.r_brace)) {
                    const a = p.tok();
                    p.margin = a.col;
                    const pat = try p.pattern_();
                    const guard = if (p.eat(.kw_if)) try p.expression() else null;
                    _ = try p.expect(.fat_arrow, "`=>`");
                    const body = try p.statementExpr();
                    try arms.append(p.arena, .{ .pattern = pat, .guard = guard, .body = body, .span = p.from(a.start) });
                    try p.separator(.r_brace, "arms");
                }
                _ = p.next();
                return p.expr_(t.start, .{ .match_ = .{ .subject = subject, .arms = arms.items } });
            },
            .kw_return => {
                _ = p.next();
                const n = p.tok();
                const value = if (n.first or n.tag == .r_brace or n.tag == .comma or n.tag == .r_paren or n.tag == .eof) null else try p.expression();
                return p.expr_(t.start, .{ .return_ = value });
            },
            .kw_break => {
                _ = p.next();
                return p.expr_(t.start, .break_);
            },
            .kw_continue => {
                _ = p.next();
                return p.expr_(t.start, .continue_);
            },
            .kw_mut => return p.fail("PRS_MUT_PLACE", p.here(), "`mut` marks a parameter or an argument; variables can always be changed", .{}),
            else => return p.fail("PRS_EXPECTED_EXPR", p.here(), "expected an expression, found {s}", .{p.describe(t)}),
        }
    }

    // ---- strings

    /// A plain string without its quotes. One that is never closed has been reported.
    fn inside(p: *Parser, t: Token) []const u8 {
        const s = p.text(t);
        return if (s.len < 2) "" else s[1 .. s.len - 1];
    }

    fn stringParts(p: *Parser, t: Token) Error![]const ast.Part {
        const quotes: u32 = if (t.tag == .block_string) 3 else 1;
        var start = t.start + quotes;
        const end = t.end - quotes;
        if (end < start) return &.{};
        // Text over several lines loses the first line end, and the margin of its least indented line.
        var margin: usize = 0;
        if (t.tag == .block_string and start < end and p.source[start] == '\n') {
            start += 1;
            margin = std.math.maxInt(usize);
            var lines = std.mem.splitScalar(u8, p.source[start..end], '\n');
            while (lines.next()) |line| {
                const last = lines.peek() == null;
                const indent = line.len - std.mem.trimStart(u8, line, " ").len;
                if (indent < line.len or last) margin = @min(margin, indent);
            }
        }
        var parts: std.ArrayList(ast.Part) = .empty;
        var out: std.ArrayList(u8) = .empty;
        var i = start;
        var line_start = margin > 0;
        while (i < end) {
            if (line_start) {
                var n: usize = 0;
                while (n < margin and i < end and p.source[i] == ' ') : (n += 1) i += 1;
                line_start = false;
                continue;
            }
            const c = p.source[i];
            if (c == '\n') {
                try out.append(p.arena, c);
                i += 1;
                line_start = margin > 0;
            } else if (c == '\\' and i + 1 < end) {
                const at: Span = .{ .file = p.file, .start = i, .end = i + 2 };
                switch (p.source[i + 1]) {
                    'n' => try out.append(p.arena, '\n'),
                    't' => try out.append(p.arena, '\t'),
                    'r' => try out.append(p.arena, '\r'),
                    '0' => try out.append(p.arena, 0),
                    '"' => try out.append(p.arena, '"'),
                    '\\' => try out.append(p.arena, '\\'),
                    '$' => try out.append(p.arena, '$'),
                    '\n' => {},
                    'u' => {
                        const close = std.mem.indexOfScalarPos(u8, p.source[0..end], i, '}');
                        if (i + 2 >= end or p.source[i + 2] != '{' or close == null) return p.fail("LEX_BAD_ESCAPE", at, "write a character by number as `\\u{{1F980}}`", .{});
                        const code = std.fmt.parseInt(u21, p.source[i + 3 .. close.?], 16) catch return p.fail("LEX_BAD_ESCAPE", at, "this is not a hexadecimal number", .{});
                        var buf: [4]u8 = undefined;
                        const n = std.unicode.utf8Encode(code, &buf) catch return p.fail("LEX_BAD_ESCAPE", at, "there is no such character", .{});
                        try out.appendSlice(p.arena, buf[0..n]);
                        i = @intCast(close.? - 1);
                    },
                    else => return p.fail("LEX_BAD_ESCAPE", at, "unknown escape `{s}`; there are \\n \\t \\r \\0 \\\" \\\\ \\$ and \\u{{...}}", .{p.source[i .. i + 2]}),
                }
                i += 2;
            } else if (c == '$' and i + 1 < end and p.source[i + 1] == '{') {
                if (out.items.len > 0) {
                    try parts.append(p.arena, .{ .text = try p.arena.dupe(u8, out.items) });
                    out.clearRetainingCapacity();
                }
                var lx: lexer.Lexer = .{ .arena = p.arena, .source = p.source, .file = p.file, .diags = p.diags, .i = i, .end = end };
                const closed = lx.skipStringPiece();
                const j = lx.i;
                if (!closed) return p.fail("PRS_INTERPOLATION", .{ .file = p.file, .start = i, .end = i + 2 }, "this `${{` is never closed; write `\\$` for a plain dollar sign", .{});
                lx.i = i + 2;
                lx.end = j - 1;
                try lx.run();
                var sub: Parser = .{ .arena = p.arena, .source = p.source, .file = p.file, .diags = p.diags, .tokens = lx.tokens.items, .comments = &.{}, .margin = -1, .depth = p.depth + 1 };
                if (sub.is(.eof)) return p.fail("PRS_INTERPOLATION", .{ .file = p.file, .start = i, .end = j }, "there is nothing between the braces", .{});
                const e = try sub.expression();
                if (!sub.is(.eof)) return p.fail("PRS_INTERPOLATION", sub.here(), "expected `}}`, found {s}", .{sub.describe(sub.tok())});
                try parts.append(p.arena, .{ .expr = e });
                i = j;
            } else {
                try out.append(p.arena, c);
                i += 1;
            }
        }
        if (out.items.len > 0) try parts.append(p.arena, .{ .text = out.items });
        return parts.items;
    }
};
