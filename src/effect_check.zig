const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;

pub const Effect = enum {
    alloc,
    fs,
    io,
    net,
    panic,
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
        call_span: Span,
        fn_name_span: Span,
    },
    unknown_effect: struct {
        ref_span: Span,
        fn_name_span: Span,
    },
    duplicate_effect: struct {
        effect: Effect,
        ref_span: Span,
        fn_name_span: Span,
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

const FnInfo = struct {
    effects: EffectSet,
    decl: *const ast.FnDecl,
};

const Checker = struct {
    alloc: Allocator,
    module: *const ast.Module,
    errors: std.ArrayList(EffectError) = .empty,
    fn_table: std.StringHashMap(FnInfo),
    resolved_effects: []EffectSet,
    signature_errors: [][]const EffectError,

    fn init(alloc: Allocator, module: *const ast.Module) Allocator.Error!Checker {
        return .{
            .alloc = alloc,
            .module = module,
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
                    const effects = try self.resolveEffects(fn_decl, &decl_signature_errors);
                    self.resolved_effects[i] = effects;
                    self.signature_errors[i] = try decl_signature_errors.toOwnedSlice(self.alloc);

                    const gop = try self.fn_table.getOrPut(fn_decl.name);
                    if (!gop.found_existing) {
                        gop.value_ptr.* = .{
                            .effects = effects,
                            .decl = fn_decl,
                        };
                    }
                },
                .enum_ => {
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
                .fn_ => |fn_decl| try self.walkBlock(self.resolved_effects[i], fn_decl.name_span, fn_decl.body),
                .enum_ => {},
            }
        }
    }

    fn resolveEffects(
        self: *Checker,
        decl: *const ast.FnDecl,
        decl_errors: *std.ArrayList(EffectError),
    ) Allocator.Error!EffectSet {
        var resolved: EffectSet = .empty;

        for (decl.effects) |effect_ref| {
            const effect = std.meta.stringToEnum(Effect, effect_ref.name) orelse {
                try decl_errors.append(self.alloc, .{
                    .unknown_effect = .{
                        .ref_span = effect_ref.span,
                        .fn_name_span = decl.name_span,
                    },
                });
                continue;
            };

            if (resolved.contains(effect)) {
                try decl_errors.append(self.alloc, .{
                    .duplicate_effect = .{
                        .effect = effect,
                        .ref_span = effect_ref.span,
                        .fn_name_span = decl.name_span,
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
        block: ast.Block,
    ) Allocator.Error!void {
        for (block.stmts) |stmt| {
            try self.walkStmt(caller_effects, fn_name_span, stmt);
        }
    }

    fn walkStmt(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        stmt: ast.Stmt,
    ) Allocator.Error!void {
        switch (stmt) {
            .let_ => |node| try self.walkExpr(caller_effects, fn_name_span, node.value),
            .return_ => |node| try self.walkExpr(caller_effects, fn_name_span, node.value),
            .defer_ => |node| try self.walkExpr(caller_effects, fn_name_span, node.expr),
            .if_ => |node| {
                try self.walkExpr(caller_effects, fn_name_span, node.cond);
                try self.walkBlock(caller_effects, fn_name_span, node.then_block);
                if (node.else_branch) |branch| switch (branch) {
                    .block => |else_block| try self.walkBlock(caller_effects, fn_name_span, else_block),
                    .if_ => |nested_if| try self.walkIf(caller_effects, fn_name_span, nested_if),
                };
            },
            .while_ => |node| {
                try self.walkExpr(caller_effects, fn_name_span, node.cond);
                try self.walkBlock(caller_effects, fn_name_span, node.body);
            },
            .assign => |node| try self.walkExpr(caller_effects, fn_name_span, node.value),
            .expr => |node| try self.walkExpr(caller_effects, fn_name_span, node.expr),
        }
    }

    fn walkIf(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        node: *const ast.IfStmt,
    ) Allocator.Error!void {
        try self.walkExpr(caller_effects, fn_name_span, node.cond);
        try self.walkBlock(caller_effects, fn_name_span, node.then_block);
        if (node.else_branch) |branch| switch (branch) {
            .block => |else_block| try self.walkBlock(caller_effects, fn_name_span, else_block),
            .if_ => |nested_if| try self.walkIf(caller_effects, fn_name_span, nested_if),
        };
    }

    fn walkExpr(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        expr: *const ast.Expr,
    ) Allocator.Error!void {
        switch (expr.*) {
            .int_lit, .bool_lit, .str_lit, .ident, .result_ref => {},
            .binary => |node| {
                try self.walkExpr(caller_effects, fn_name_span, node.lhs);
                try self.walkExpr(caller_effects, fn_name_span, node.rhs);
            },
            .unary => |node| try self.walkExpr(caller_effects, fn_name_span, node.operand),
            .call => |node| {
                try self.checkCall(caller_effects, fn_name_span, node);
                for (node.args) |arg| {
                    try self.walkExpr(caller_effects, fn_name_span, arg);
                }
            },
            .variant_ctor => |node| {
                for (node.args) |arg| {
                    try self.walkExpr(caller_effects, fn_name_span, arg);
                }
            },
            .match_ => |node| {
                try self.walkExpr(caller_effects, fn_name_span, node.scrutinee);
                for (node.arms) |arm| {
                    try self.walkArmBody(caller_effects, fn_name_span, arm.body);
                }
            },
        }
    }

    fn walkArmBody(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        body: ast.ArmBody,
    ) Allocator.Error!void {
        switch (body) {
            .expr => |expr| try self.walkExpr(caller_effects, fn_name_span, expr),
            .block => |block| {
                try self.walkBlock(caller_effects, fn_name_span, .{
                    .stmts = block.stmts,
                    .span = block.span,
                });
                try self.walkExpr(caller_effects, fn_name_span, block.value);
            },
        }
    }

    fn checkCall(
        self: *Checker,
        caller_effects: EffectSet,
        fn_name_span: Span,
        call: ast.CallExpr,
    ) Allocator.Error!void {
        const callee_effects = self.lookupEffects(call.callee.name) orelse return;
        var missing = callee_effects.differenceWith(caller_effects);
        var iter = missing.iterator();
        while (iter.next()) |effect| {
            try self.errors.append(self.alloc, .{
                .missing_effect = .{
                    .effect = effect,
                    .call_span = call.span,
                    .fn_name_span = fn_name_span,
                },
            });
        }
    }

    fn lookupEffects(self: *const Checker, name: []const u8) ?EffectSet {
        if (self.fn_table.get(name)) |fn_info| {
            return fn_info.effects;
        }
        if (builtins.lookup(name)) |builtin| {
            return builtin.effects;
        }
        return null;
    }
};

const ExprEffectCollector = struct {
    alloc: Allocator,
    module: *const ast.Module,
    fn_table: std.StringHashMap(EffectSet),

    fn init(alloc: Allocator, module: *const ast.Module) ExprEffectCollector {
        return .{
            .alloc = alloc,
            .module = module,
            .fn_table = std.StringHashMap(EffectSet).init(alloc),
        };
    }

    fn buildFnTable(self: *ExprEffectCollector) Allocator.Error!void {
        for (self.module.decls) |*decl| {
            switch (decl.*) {
                .fn_ => |*fn_decl| {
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
                .enum_ => {},
            }
        }
    }

    fn collectExpr(self: *ExprEffectCollector, expr: *const ast.Expr) Allocator.Error!EffectSet {
        var effects: EffectSet = .empty;
        switch (expr.*) {
            .int_lit, .bool_lit, .str_lit, .ident, .result_ref => {},
            .binary => |node| {
                effects.setUnion(try self.collectExpr(node.lhs));
                effects.setUnion(try self.collectExpr(node.rhs));
            },
            .unary => |node| effects.setUnion(try self.collectExpr(node.operand)),
            .call => |node| {
                if (self.lookupEffects(node.callee.name)) |callee_effects| {
                    effects.setUnion(callee_effects);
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
    expr: *const ast.Expr,
) Allocator.Error!EffectSet {
    var collector = ExprEffectCollector.init(alloc, module);
    try collector.buildFnTable();
    return collector.collectExpr(expr);
}

pub fn check(gpa: Allocator, module: *const ast.Module) Allocator.Error!CheckResult {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();

    const alloc = arena.allocator();
    var checker = try Checker.init(alloc, module);
    try checker.analyze();

    return .{
        .errors = try checker.errors.toOwnedSlice(alloc),
        .arena = arena,
        .gpa = gpa,
    };
}
