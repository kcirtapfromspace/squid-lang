const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const import_driver = @import("import_driver.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;
const FileId = import_driver.FileId;
const FileSpan = import_driver.FileSpan;
const GraphContext = import_driver.GraphContext;

pub const Effect = enum {
    alloc,
    ffi,
    fs,
    io,
    net,
    panic,
    proc,
    rand,
    time,
};

pub const EffectSet = std.EnumSet(Effect);

pub const EffectErrorKind = enum {
    missing_effect,
    unknown_effect,
    duplicate_effect,
};

pub const EffectError = union(EffectErrorKind) {
    missing_effect: struct {
        effect: Effect,
        call_span: FileSpan,
        fn_name_span: FileSpan,
    },
    unknown_effect: struct {
        ref_span: FileSpan,
        fn_name_span: FileSpan,
    },
    duplicate_effect: struct {
        effect: Effect,
        ref_span: FileSpan,
        fn_name_span: FileSpan,
    },
};

pub const CheckResult = struct {
    errors: []const EffectError,
    arena: *std.heap.ArenaAllocator,
    gpa: Allocator,

    pub fn deinit(self: *CheckResult) void {
        self.arena.deinit();
        self.gpa.destroy(self.arena);
        self.* = undefined;
    }
};

pub const TypedContext = struct {
    lambda_construction: *const std.AutoArrayHashMapUnmanaged(*const ast.Expr, EffectSet),
    closure_call_effects: *const std.AutoArrayHashMapUnmanaged(*const ast.Expr, EffectSet),
    expr_types: ?*const anyopaque = null,
};

const FnInfo = struct {
    effects: EffectSet,
    decl_index: u32,
};

const Checker = struct {
    alloc: Allocator,
    module: *const ast.Module,
    graph: *const GraphContext,
    typed_ctx: ?*const TypedContext,
    errors: std.ArrayList(EffectError) = .empty,
    fn_table: std.StringHashMap(FnInfo),
    resolved_effects: []EffectSet,
    signature_errors: [][]const EffectError,

    fn init(alloc: Allocator, module: *const ast.Module, graph: *const GraphContext, typed_ctx: ?*const TypedContext) Allocator.Error!Checker {
        return .{
            .alloc = alloc,
            .module = module,
            .graph = graph,
            .typed_ctx = typed_ctx,
            .fn_table = std.StringHashMap(FnInfo).init(alloc),
            .resolved_effects = try alloc.alloc(EffectSet, module.decls.len),
            .signature_errors = try alloc.alloc([]const EffectError, module.decls.len),
        };
    }

    fn analyze(self: *Checker) Allocator.Error!void {
        for (self.module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .fn_ => |*fn_decl| {
                    var decl_signature_errors: std.ArrayList(EffectError) = .empty;
                    const effects = try self.resolveEffects(i, fn_decl, &decl_signature_errors);
                    self.resolved_effects[i] = effects;
                    self.signature_errors[i] = try decl_signature_errors.toOwnedSlice(self.alloc);

                    const gop = try self.fn_table.getOrPut(fn_decl.name);
                    if (!gop.found_existing) {
                        gop.value_ptr.* = .{
                            .effects = effects,
                            .decl_index = @intCast(i),
                        };
                    }
                },
                .extern_fn => |*extern_decl| {
                    var decl_signature_errors: std.ArrayList(EffectError) = .empty;
                    var effects = try self.resolveEffectRefs(i, extern_decl.name_span, extern_decl.effects, &decl_signature_errors);
                    if (!effects.contains(.ffi)) {
                        try decl_signature_errors.append(self.alloc, .{
                            .missing_effect = .{
                                .effect = .ffi,
                                .call_span = self.fileSpanForDecl(i, effectListSpan(extern_decl.effects) orelse extern_decl.name_span),
                                .fn_name_span = self.fileSpanForDecl(i, extern_decl.name_span),
                            },
                        });
                        effects.insert(.ffi);
                    }
                    self.resolved_effects[i] = effects;
                    self.signature_errors[i] = try decl_signature_errors.toOwnedSlice(self.alloc);

                    const gop = try self.fn_table.getOrPut(extern_decl.name);
                    if (!gop.found_existing) {
                        gop.value_ptr.* = .{
                            .effects = effects,
                            .decl_index = @intCast(i),
                        };
                    }
                },
                .enum_ => {
                    self.resolved_effects[i] = .empty;
                    self.signature_errors[i] = &.{};
                },
                .trait_ => |*trait_decl| {
                    var decl_signature_errors: std.ArrayList(EffectError) = .empty;
                    for (trait_decl.methods) |*method| {
                        _ = try self.resolveEffectRefs(i, method.name_span, method.effects, &decl_signature_errors);
                    }
                    self.resolved_effects[i] = .empty;
                    self.signature_errors[i] = try decl_signature_errors.toOwnedSlice(self.alloc);
                },
                .impl => |*impl_decl| {
                    var decl_signature_errors: std.ArrayList(EffectError) = .empty;
                    for (impl_decl.methods) |*method| {
                        _ = try self.resolveEffects(i, method, &decl_signature_errors);
                    }
                    self.resolved_effects[i] = .empty;
                    self.signature_errors[i] = try decl_signature_errors.toOwnedSlice(self.alloc);
                },
                .import => {
                    self.resolved_effects[i] = .empty;
                    self.signature_errors[i] = &.{};
                },
            }
        }

        for (self.module.decls, 0..) |decl, i| {
            for (self.signature_errors[i]) |effect_error| {
                try self.errors.append(self.alloc, effect_error);
            }
            switch (decl) {
                .fn_ => |fn_decl| try self.walkBlock(self.resolved_effects[i], fn_decl.name_span, self.fileOfDecl(i), fn_decl.body),
                .impl => |impl_decl| {
                    for (impl_decl.methods) |method| {
                        const effects = effectSetFromRefs(method.effects);
                        try self.walkBlock(effects, method.name_span, self.fileOfDecl(i), method.body);
                    }
                },
                .extern_fn, .enum_, .trait_, .import => {},
            }
        }
    }

    fn resolveEffects(
        self: *Checker,
        decl_index: usize,
        decl: *const ast.FnDecl,
        decl_errors: *std.ArrayList(EffectError),
    ) Allocator.Error!EffectSet {
        return self.resolveEffectRefs(decl_index, decl.name_span, decl.effects, decl_errors);
    }

    fn resolveEffectRefs(
        self: *Checker,
        decl_index: usize,
        fn_name_span: Span,
        effect_refs: []const ast.EffectRef,
        decl_errors: *std.ArrayList(EffectError),
    ) Allocator.Error!EffectSet {
        var resolved: EffectSet = .empty;

        for (effect_refs) |effect_ref| {
            const effect = std.meta.stringToEnum(Effect, effect_ref.name) orelse {
                try decl_errors.append(self.alloc, .{
                    .unknown_effect = .{
                        .ref_span = self.fileSpanForDecl(decl_index, effect_ref.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, fn_name_span),
                    },
                });
                continue;
            };

            if (resolved.contains(effect)) {
                try decl_errors.append(self.alloc, .{
                    .duplicate_effect = .{
                        .effect = effect,
                        .ref_span = self.fileSpanForDecl(decl_index, effect_ref.span),
                        .fn_name_span = self.fileSpanForDecl(decl_index, fn_name_span),
                    },
                });
                continue;
            }

            resolved.insert(effect);
        }

        return resolved;
    }

    fn walkBlock(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        caller_file: FileId,
        block: ast.Block,
    ) Allocator.Error!void {
        for (block.stmts) |stmt| {
            try self.walkStmt(caller_effects, fn_name_span, caller_file, stmt);
        }
    }

    fn walkStmt(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        caller_file: FileId,
        stmt: ast.Stmt,
    ) Allocator.Error!void {
        switch (stmt) {
            .let_ => |node| try self.walkExpr(caller_effects, fn_name_span, caller_file, node.value),
            .return_ => |node| try self.walkExpr(caller_effects, fn_name_span, caller_file, node.value),
            .defer_ => |node| try self.walkExpr(caller_effects, fn_name_span, caller_file, node.expr),
            .if_ => |node| {
                try self.walkExpr(caller_effects, fn_name_span, caller_file, node.cond);
                try self.walkBlock(caller_effects, fn_name_span, caller_file, node.then_block);
                if (node.else_branch) |branch| switch (branch) {
                    .block => |else_block| try self.walkBlock(caller_effects, fn_name_span, caller_file, else_block),
                    .if_ => |nested_if| try self.walkIf(caller_effects, fn_name_span, caller_file, nested_if),
                };
            },
            .while_ => |node| {
                try self.walkExpr(caller_effects, fn_name_span, caller_file, node.cond);
                try self.walkBlock(caller_effects, fn_name_span, caller_file, node.body);
            },
            .assign => |node| try self.walkExpr(caller_effects, fn_name_span, caller_file, node.value),
            .expr => |node| try self.walkExpr(caller_effects, fn_name_span, caller_file, node.expr),
        }
    }

    fn walkIf(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        caller_file: FileId,
        node: *const ast.IfStmt,
    ) Allocator.Error!void {
        try self.walkExpr(caller_effects, fn_name_span, caller_file, node.cond);
        try self.walkBlock(caller_effects, fn_name_span, caller_file, node.then_block);
        if (node.else_branch) |branch| switch (branch) {
            .block => |else_block| try self.walkBlock(caller_effects, fn_name_span, caller_file, else_block),
            .if_ => |nested_if| try self.walkIf(caller_effects, fn_name_span, caller_file, nested_if),
        };
    }

    fn walkExpr(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        caller_file: FileId,
        expr: *const ast.Expr,
    ) Allocator.Error!void {
        switch (expr.*) {
            .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => {},
            .lambda => {
                if (self.typed_ctx) |ctx| {
                    if (ctx.lambda_construction.get(expr)) |effects| {
                        try self.checkEffectSet(caller_effects, fn_name_span, caller_file, exprSpan(expr), effects);
                    }
                }
            },
            .binary => |node| {
                try self.walkExpr(caller_effects, fn_name_span, caller_file, node.lhs);
                try self.walkExpr(caller_effects, fn_name_span, caller_file, node.rhs);
            },
            .unary => |node| try self.walkExpr(caller_effects, fn_name_span, caller_file, node.operand),
            .call => |node| {
                if (self.typed_ctx) |ctx| {
                    if (ctx.closure_call_effects.get(expr)) |effects| {
                        try self.checkEffectSet(caller_effects, fn_name_span, caller_file, node.span, effects);
                    } else {
                        try self.checkCall(caller_effects, fn_name_span, caller_file, node);
                    }
                } else {
                    try self.checkCall(caller_effects, fn_name_span, caller_file, node);
                }
                for (node.args) |arg| {
                    try self.walkExpr(caller_effects, fn_name_span, caller_file, arg);
                }
            },
            .qualified_call => |node| {
                if (self.typed_ctx) |ctx| {
                    if (ctx.closure_call_effects.get(expr)) |effects| {
                        try self.checkEffectSet(caller_effects, fn_name_span, caller_file, node.span, effects);
                    }
                }
                for (node.args) |arg| {
                    try self.walkExpr(caller_effects, fn_name_span, caller_file, arg);
                }
            },
            .variant_ctor => |node| {
                for (node.args) |arg| {
                    try self.walkExpr(caller_effects, fn_name_span, caller_file, arg);
                }
            },
            .match_ => |node| {
                try self.walkExpr(caller_effects, fn_name_span, caller_file, node.scrutinee);
                for (node.arms) |arm| {
                    try self.walkArmBody(caller_effects, fn_name_span, caller_file, arm.body);
                }
            },
        }
    }

    fn walkArmBody(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        caller_file: FileId,
        body: ast.ArmBody,
    ) Allocator.Error!void {
        switch (body) {
            .expr => |expr| try self.walkExpr(caller_effects, fn_name_span, caller_file, expr),
            .block => |block| {
                try self.walkBlock(caller_effects, fn_name_span, caller_file, .{
                    .stmts = block.stmts,
                    .span = block.span,
                });
                try self.walkExpr(caller_effects, fn_name_span, caller_file, block.value);
            },
        }
    }

    fn checkCall(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        caller_file: FileId,
        call: ast.CallExpr,
    ) Allocator.Error!void {
        const callee_effects = self.lookupEffects(call.callee.name, caller_file) orelse return;
        try self.checkEffectSet(caller_effects, fn_name_span, caller_file, call.span, callee_effects);
    }

    fn checkEffectSet(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        caller_file: FileId,
        call_span: Span,
        callee_effects: EffectSet,
    ) Allocator.Error!void {
        var missing = callee_effects.differenceWith(caller_effects);
        var iter = missing.iterator();
        while (iter.next()) |effect| {
            try self.errors.append(self.alloc, .{
                .missing_effect = .{
                    .effect = effect,
                    .call_span = .{ .span = call_span, .file = caller_file },
                    .fn_name_span = .{ .span = fn_name_span, .file = caller_file },
                },
            });
        }
    }

    fn lookupEffects(self: *const Checker, name: []const u8, visible_from_file: FileId) ?EffectSet {
        if (self.fn_table.get(name)) |fn_info| {
            if (!declVisibleFrom(self.module, self.graph, fn_info.decl_index, visible_from_file)) return null;
            return fn_info.effects;
        }
        if (builtins.lookup(name)) |builtin| {
            return builtin.effects;
        }
        return null;
    }

    fn fileOfDecl(self: *const Checker, decl_index: usize) FileId {
        if (decl_index >= self.graph.decl_files.len) return 0;
        return self.graph.decl_files[decl_index];
    }

    fn fileSpanForDecl(self: *const Checker, decl_index: usize, span: Span) FileSpan {
        return .{ .span = span, .file = self.fileOfDecl(decl_index) };
    }
};

const ExprEffectCollector = struct {
    alloc: Allocator,
    module: *const ast.Module,
    graph: *const GraphContext,
    visible_from_file: FileId,
    typed_ctx: ?*const TypedContext,
    fn_table: std.StringHashMap(EffectSet),

    fn init(alloc: Allocator, module: *const ast.Module, graph: *const GraphContext, visible_from_file: FileId, typed_ctx: ?*const TypedContext) ExprEffectCollector {
        return .{
            .alloc = alloc,
            .module = module,
            .graph = graph,
            .visible_from_file = visible_from_file,
            .typed_ctx = typed_ctx,
            .fn_table = std.StringHashMap(EffectSet).init(alloc),
        };
    }

    fn buildFnTable(self: *ExprEffectCollector) Allocator.Error!void {
        for (self.module.decls, 0..) |*decl, decl_index| {
            switch (decl.*) {
                .fn_ => |*fn_decl| {
                    if (!declVisibleFrom(self.module, self.graph, @intCast(decl_index), self.visible_from_file)) continue;
                    var effects: EffectSet = .empty;
                    for (fn_decl.effects) |effect_ref| {
                        if (std.meta.stringToEnum(Effect, effect_ref.name)) |effect| {
                            effects.insert(effect);
                        }
                    }
                    if (!self.fn_table.contains(fn_decl.name)) {
                        try self.fn_table.put(fn_decl.name, effects);
                    }
                },
                .extern_fn => |*extern_decl| {
                    if (!declVisibleFrom(self.module, self.graph, @intCast(decl_index), self.visible_from_file)) continue;
                    var effects: EffectSet = .empty;
                    for (extern_decl.effects) |effect_ref| {
                        if (std.meta.stringToEnum(Effect, effect_ref.name)) |effect| {
                            effects.insert(effect);
                        }
                    }
                    if (!self.fn_table.contains(extern_decl.name)) {
                        try self.fn_table.put(extern_decl.name, effects);
                    }
                },
                .enum_, .trait_, .impl, .import => {},
            }
        }
    }

    fn collectExpr(self: *ExprEffectCollector, expr: *const ast.Expr) Allocator.Error!EffectSet {
        var effects: EffectSet = .empty;
        switch (expr.*) {
            .int_lit, .float_lit, .bool_lit, .str_lit, .ident, .result_ref => {},
            .lambda => {
                if (self.typed_ctx) |ctx| {
                    if (ctx.lambda_construction.get(expr)) |construction_effects| {
                        effects.setUnion(construction_effects);
                    }
                }
            },
            .binary => |node| {
                effects.setUnion(try self.collectExpr(node.lhs));
                effects.setUnion(try self.collectExpr(node.rhs));
            },
            .unary => |node| effects.setUnion(try self.collectExpr(node.operand)),
            .call => |node| {
                if (self.typed_ctx != null and self.typed_ctx.?.closure_call_effects.get(expr) != null) {
                    effects.setUnion(self.typed_ctx.?.closure_call_effects.get(expr).?);
                } else if (self.lookupEffects(node.callee.name)) |callee_effects| {
                    effects.setUnion(callee_effects);
                }
                for (node.args) |arg| {
                    effects.setUnion(try self.collectExpr(arg));
                }
            },
            .qualified_call => |node| {
                if (self.typed_ctx != null and self.typed_ctx.?.closure_call_effects.get(expr) != null) {
                    effects.setUnion(self.typed_ctx.?.closure_call_effects.get(expr).?);
                }
                for (node.args) |arg| {
                    effects.setUnion(try self.collectExpr(arg));
                }
            },
            .variant_ctor => |node| {
                for (node.args) |arg| {
                    effects.setUnion(try self.collectExpr(arg));
                }
            },
            .match_ => |node| {
                effects.setUnion(try self.collectExpr(node.scrutinee));
                for (node.arms) |arm| {
                    effects.setUnion(try self.collectArmBody(arm.body));
                }
            },
        }
        return effects;
    }

    fn collectArmBody(self: *ExprEffectCollector, body: ast.ArmBody) Allocator.Error!EffectSet {
        return switch (body) {
            .expr => |expr| try self.collectExpr(expr),
            .block => |block| blk: {
                var effects: EffectSet = .empty;
                for (block.stmts) |stmt| {
                    effects.setUnion(try self.collectStmt(stmt));
                }
                effects.setUnion(try self.collectExpr(block.value));
                break :blk effects;
            },
        };
    }

    fn collectStmt(self: *ExprEffectCollector, stmt: ast.Stmt) Allocator.Error!EffectSet {
        var effects: EffectSet = .empty;
        switch (stmt) {
            .let_ => |node| effects.setUnion(try self.collectExpr(node.value)),
            .return_ => |node| effects.setUnion(try self.collectExpr(node.value)),
            .defer_ => |node| effects.setUnion(try self.collectExpr(node.expr)),
            .if_ => |node| {
                effects.setUnion(try self.collectExpr(node.cond));
                effects.setUnion(try self.collectBlock(node.then_block));
                if (node.else_branch) |branch| switch (branch) {
                    .block => |else_block| effects.setUnion(try self.collectBlock(else_block)),
                    .if_ => |nested| effects.setUnion(try self.collectIf(nested)),
                };
            },
            .while_ => |node| {
                effects.setUnion(try self.collectExpr(node.cond));
                effects.setUnion(try self.collectBlock(node.body));
            },
            .assign => |node| effects.setUnion(try self.collectExpr(node.value)),
            .expr => |node| effects.setUnion(try self.collectExpr(node.expr)),
        }
        return effects;
    }

    fn collectBlock(self: *ExprEffectCollector, block: ast.Block) Allocator.Error!EffectSet {
        var effects: EffectSet = .empty;
        for (block.stmts) |stmt| {
            effects.setUnion(try self.collectStmt(stmt));
        }
        return effects;
    }

    fn collectIf(self: *ExprEffectCollector, node: *const ast.IfStmt) Allocator.Error!EffectSet {
        var effects: EffectSet = .empty;
        effects.setUnion(try self.collectExpr(node.cond));
        effects.setUnion(try self.collectBlock(node.then_block));
        if (node.else_branch) |branch| switch (branch) {
            .block => |else_block| effects.setUnion(try self.collectBlock(else_block)),
            .if_ => |nested| effects.setUnion(try self.collectIf(nested)),
        };
        return effects;
    }

    fn lookupEffects(self: *const ExprEffectCollector, name: []const u8) ?EffectSet {
        if (self.fn_table.get(name)) |effects| return effects;
        if (builtins.lookup(name)) |builtin| return builtin.effects;
        return null;
    }
};

pub fn collectEffectsInExpr(
    alloc: Allocator,
    module: *const ast.Module,
    graph: *const GraphContext,
    visible_from_file: FileId,
    expr: *const ast.Expr,
) Allocator.Error!EffectSet {
    return collectEffectsInExprWithContext(alloc, module, graph, visible_from_file, expr, null);
}

pub fn collectEffectsInExprWithContext(
    alloc: Allocator,
    module: *const ast.Module,
    graph: *const GraphContext,
    visible_from_file: FileId,
    expr: *const ast.Expr,
    typed_ctx: ?*const TypedContext,
) Allocator.Error!EffectSet {
    var collector = ExprEffectCollector.init(alloc, module, graph, visible_from_file, typed_ctx);
    try collector.buildFnTable();
    return collector.collectExpr(expr);
}

pub fn collectEffectsInLambdaBody(
    alloc: Allocator,
    module: *const ast.Module,
    graph: *const GraphContext,
    visible_from_file: FileId,
    body: ast.LambdaBody,
    typed_ctx: ?*const TypedContext,
) Allocator.Error!EffectSet {
    var collector = ExprEffectCollector.init(alloc, module, graph, visible_from_file, typed_ctx);
    try collector.buildFnTable();
    return switch (body) {
        .expr => |expr| try collector.collectExpr(expr),
        .block => |block| blk: {
            var effects: EffectSet = .empty;
            for (block.stmts) |stmt| effects.setUnion(try collector.collectStmt(stmt));
            effects.setUnion(try collector.collectExpr(block.value));
            break :blk effects;
        },
    };
}

pub fn check(gpa: Allocator, module: *const ast.Module) Allocator.Error!CheckResult {
    return checkWithGraph(gpa, module, null, null);
}

pub fn checkGraph(gpa: Allocator, module: *const ast.Module, graph: *const GraphContext) Allocator.Error!CheckResult {
    return checkWithGraph(gpa, module, graph, null);
}

pub fn checkGraphWithTypedContext(gpa: Allocator, module: *const ast.Module, graph: *const GraphContext, typed_ctx: ?*const TypedContext) Allocator.Error!CheckResult {
    return checkWithGraph(gpa, module, graph, typed_ctx);
}

fn checkWithGraph(gpa: Allocator, module: *const ast.Module, maybe_graph: ?*const GraphContext, typed_ctx: ?*const TypedContext) Allocator.Error!CheckResult {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();

    const alloc = arena.allocator();
    var default_graph: GraphContext = undefined;
    const graph = maybe_graph orelse blk: {
        const decl_files = try alloc.alloc(FileId, module.decls.len);
        @memset(decl_files, 0);
        const file_imports = try alloc.alloc([]const FileId, 1);
        file_imports[0] = &.{};
        const file_import_decls = try alloc.alloc([]const import_driver.ImportDeclRef, 1);
        file_import_decls[0] = &.{};
        default_graph = .{
            .files = &.{},
            .decl_files = decl_files,
            .file_imports = file_imports,
            .file_import_decls = file_import_decls,
        };
        break :blk &default_graph;
    };
    var checker = try Checker.init(alloc, module, graph, typed_ctx);
    try checker.analyze();

    return .{
        .errors = try checker.errors.toOwnedSlice(alloc),
        .arena = arena,
        .gpa = gpa,
    };
}

fn declVisibleFrom(module: *const ast.Module, graph: *const GraphContext, decl_index: u32, visible_from_file: FileId) bool {
    const decl = module.decls[decl_index];
    if (ast.isSyntheticDecl(decl)) return true;
    const decl_file = if (decl_index < graph.decl_files.len) graph.decl_files[decl_index] else 0;
    if (decl_file == visible_from_file) return true;
    if (visible_from_file >= graph.file_imports.len) return false;
    for (graph.file_imports[visible_from_file]) |imported_file| {
        if (decl_file == imported_file) return true;
    }
    return false;
}

fn effectSetFromRefs(refs: []const ast.EffectRef) EffectSet {
    var effects: EffectSet = .empty;
    for (refs) |effect_ref| {
        if (std.meta.stringToEnum(Effect, effect_ref.name)) |effect| {
            effects.insert(effect);
        }
    }
    return effects;
}

fn effectListSpan(refs: []const ast.EffectRef) ?Span {
    if (refs.len == 0) return null;
    return .{
        .start = refs[0].span.start,
        .end = refs[refs.len - 1].span.end,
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
