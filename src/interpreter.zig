const std = @import("std");
const ast = @import("ast.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;

pub const RuntimeErrorKind = enum {
    undefined_identifier,
    undefined_function,
    not_callable,
    arity_mismatch,
    type_mismatch_arith,
    type_mismatch_cmp,
    type_mismatch_cond,
    type_mismatch_neg,
    integer_overflow,
    main_missing,
    main_signature_invalid,
    recursion_limit_exceeded,
    assign_to_undefined,
    field_access_unsupported,
    string_unsupported,
};

pub const RuntimeError = struct {
    kind: RuntimeErrorKind,
    span: Span,
};

pub const RunResult = union(enum) {
    ok: i64,
    runtime_error: RuntimeError,
};

pub const max_recursion_depth: u16 = 1024;

const Value = union(enum) {
    int: i64,
    bool: bool,
    unit,
};

const Outcome = union(enum) {
    value: Value,
    returning: Value,
    err: RuntimeError,
};

const Binding = struct {
    name: []const u8,
    value: Value,
};

/// One Frame per function call. Nested blocks within the function share the
/// frame and use save/restore on `bindings.items.len` to scope let-bindings.
const Frame = struct {
    bindings: std.ArrayListUnmanaged(Binding) = .empty,

    fn deinit(self: *Frame, allocator: Allocator) void {
        self.bindings.deinit(allocator);
    }

    fn lookup(self: *Frame, name: []const u8) ?Value {
        var i: usize = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            const b = self.bindings.items[i];
            if (std.mem.eql(u8, b.name, name)) return b.value;
        }
        return null;
    }

    fn bind(self: *Frame, allocator: Allocator, name: []const u8, value: Value) Allocator.Error!void {
        try self.bindings.append(allocator, .{ .name = name, .value = value });
    }

    /// Walks bindings in reverse so the most recent (shadowing) binding wins.
    fn assign(self: *Frame, name: []const u8, value: Value) bool {
        var i: usize = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, self.bindings.items[i].name, name)) {
                self.bindings.items[i].value = value;
                return true;
            }
        }
        return false;
    }
};

const Interpreter = struct {
    gpa: Allocator,
    module: *const ast.Module,
    depth: u16 = 0,

    fn lookupFn(self: *const Interpreter, name: []const u8) ?*const ast.FnDecl {
        for (self.module.decls) |*decl| {
            if (std.mem.eql(u8, decl.name, name)) return decl;
        }
        return null;
    }

    fn callFunction(
        self: *Interpreter,
        decl: *const ast.FnDecl,
        args: []const Value,
        call_span: Span,
    ) Allocator.Error!Outcome {
        if (args.len != decl.params.len) {
            return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
        }
        if (self.depth >= max_recursion_depth) {
            return .{ .err = .{ .kind = .recursion_limit_exceeded, .span = call_span } };
        }

        var frame: Frame = .{};
        defer frame.deinit(self.gpa);
        try frame.bindings.ensureTotalCapacity(self.gpa, decl.params.len);
        for (decl.params, args) |param, value| {
            frame.bindings.appendAssumeCapacity(.{ .name = param.name, .value = value });
        }

        self.depth += 1;
        defer self.depth -= 1;

        const outcome = try self.evalBlock(&frame, decl.body);
        return switch (outcome) {
            .returning => |v| .{ .value = v },
            .value => .{ .value = .unit }, // fell off the end
            .err => |e| .{ .err = e },
        };
    }

    fn evalBlock(self: *Interpreter, frame: *Frame, block: ast.Block) Allocator.Error!Outcome {
        const scope_mark = frame.bindings.items.len;
        defer frame.bindings.shrinkRetainingCapacity(scope_mark);

        for (block.stmts) |stmt| {
            const outcome = try self.evalStmt(frame, stmt);
            switch (outcome) {
                .value => continue,
                .returning, .err => return outcome,
            }
        }
        return .{ .value = .unit };
    }

    fn evalStmt(self: *Interpreter, frame: *Frame, stmt: ast.Stmt) Allocator.Error!Outcome {
        switch (stmt) {
            .let_ => |node| {
                const result = try self.evalExpr(frame, node.value);
                switch (result) {
                    .err, .returning => return result,
                    .value => |v| {
                        try frame.bind(self.gpa, node.name, v);
                        return .{ .value = .unit };
                    },
                }
            },
            .return_ => |node| {
                const result = try self.evalExpr(frame, node.value);
                return switch (result) {
                    .err, .returning => result,
                    .value => |v| .{ .returning = v },
                };
            },
            .if_ => |node| return try self.evalIf(frame, &node),
            .while_ => |node| {
                while (true) {
                    const cond_result = try self.evalExpr(frame, node.cond);
                    switch (cond_result) {
                        .err, .returning => return cond_result,
                        .value => |v| switch (v) {
                            .bool => |b| {
                                if (!b) return .{ .value = .unit };
                                const body_result = try self.evalBlock(frame, node.body);
                                switch (body_result) {
                                    .value => continue,
                                    .returning, .err => return body_result,
                                }
                            },
                            else => return .{ .err = .{
                                .kind = .type_mismatch_cond,
                                .span = exprSpan(node.cond),
                            } },
                        },
                    }
                }
            },
            .assign => |node| {
                const result = try self.evalExpr(frame, node.value);
                switch (result) {
                    .err, .returning => return result,
                    .value => |v| {
                        if (!frame.assign(node.target, v)) return .{ .err = .{
                            .kind = .assign_to_undefined,
                            .span = node.target_span,
                        } };
                        return .{ .value = .unit };
                    },
                }
            },
            .expr => |node| {
                const result = try self.evalExpr(frame, node.expr);
                return switch (result) {
                    .err, .returning => result,
                    .value => .{ .value = .unit },
                };
            },
        }
    }

    fn evalIf(self: *Interpreter, frame: *Frame, node: *const ast.IfStmt) Allocator.Error!Outcome {
        const cond_result = try self.evalExpr(frame, node.cond);
        switch (cond_result) {
            .err, .returning => return cond_result,
            .value => |v| switch (v) {
                .bool => |b| {
                    if (b) return try self.evalBlock(frame, node.then_block);
                    if (node.else_branch) |branch| switch (branch) {
                        .block => |block| return try self.evalBlock(frame, block),
                        .if_ => |nested| return try self.evalIf(frame, nested),
                    };
                    return .{ .value = .unit };
                },
                else => return .{ .err = .{
                    .kind = .type_mismatch_cond,
                    .span = exprSpan(node.cond),
                } },
            },
        }
    }

    fn evalExpr(self: *Interpreter, frame: *Frame, expr: *const ast.Expr) Allocator.Error!Outcome {
        switch (expr.*) {
            .int_lit => |node| return .{ .value = .{ .int = node.value } },
            .bool_lit => |node| return .{ .value = .{ .bool = node.value } },
            .str_lit => |node| return .{ .err = .{
                .kind = .string_unsupported,
                .span = node.span,
            } },
            .ident => |node| {
                if (frame.lookup(node.name)) |v| return .{ .value = v };
                return .{ .err = .{ .kind = .undefined_identifier, .span = node.span } };
            },
            .binary => |node| return try self.evalBinary(frame, node),
            .unary => |node| {
                const inner = try self.evalExpr(frame, node.operand);
                switch (inner) {
                    .err, .returning => return inner,
                    .value => |v| switch (v) {
                        .int => |n| {
                            const sub = @subWithOverflow(@as(i64, 0), n);
                            if (sub[1] != 0) return .{ .err = .{
                                .kind = .integer_overflow,
                                .span = node.span,
                            } };
                            return .{ .value = .{ .int = sub[0] } };
                        },
                        else => return .{ .err = .{
                            .kind = .type_mismatch_neg,
                            .span = node.span,
                        } },
                    },
                }
            },
            .call => |node| return try self.evalCall(frame, node),
            .field => |node| return .{ .err = .{
                .kind = .field_access_unsupported,
                .span = node.span,
            } },
        }
    }

    fn evalBinary(self: *Interpreter, frame: *Frame, node: ast.BinaryExpr) Allocator.Error!Outcome {
        const lhs_result = try self.evalExpr(frame, node.lhs);
        switch (lhs_result) {
            .err, .returning => return lhs_result,
            .value => {},
        }
        const rhs_result = try self.evalExpr(frame, node.rhs);
        switch (rhs_result) {
            .err, .returning => return rhs_result,
            .value => {},
        }
        const lhs = lhs_result.value;
        const rhs = rhs_result.value;

        switch (node.op) {
            .add, .sub => {
                if (lhs != .int or rhs != .int) {
                    return .{ .err = .{ .kind = .type_mismatch_arith, .span = node.span } };
                }
                const result = switch (node.op) {
                    .add => @addWithOverflow(lhs.int, rhs.int),
                    .sub => @subWithOverflow(lhs.int, rhs.int),
                    else => unreachable,
                };
                if (result[1] != 0) return .{ .err = .{
                    .kind = .integer_overflow,
                    .span = node.span,
                } };
                return .{ .value = .{ .int = result[0] } };
            },
            .lt, .lte, .gt, .gte => {
                if (lhs != .int or rhs != .int) {
                    return .{ .err = .{ .kind = .type_mismatch_cmp, .span = node.span } };
                }
                const a = lhs.int;
                const b = rhs.int;
                const r = switch (node.op) {
                    .lt => a < b,
                    .lte => a <= b,
                    .gt => a > b,
                    .gte => a >= b,
                    else => unreachable,
                };
                return .{ .value = .{ .bool = r } };
            },
            .eq, .neq => {
                const equal: bool = switch (lhs) {
                    .int => |a| switch (rhs) {
                        .int => |b| a == b,
                        else => return .{ .err = .{ .kind = .type_mismatch_cmp, .span = node.span } },
                    },
                    .bool => |a| switch (rhs) {
                        .bool => |b| a == b,
                        else => return .{ .err = .{ .kind = .type_mismatch_cmp, .span = node.span } },
                    },
                    .unit => return .{ .err = .{ .kind = .type_mismatch_cmp, .span = node.span } },
                };
                return .{ .value = .{ .bool = if (node.op == .eq) equal else !equal } };
            },
        }
    }

    fn evalCall(self: *Interpreter, frame: *Frame, node: ast.CallExpr) Allocator.Error!Outcome {
        const decl = self.lookupFn(node.callee.name) orelse {
            return .{ .err = .{ .kind = .undefined_function, .span = node.callee.span } };
        };

        // Stack-buffered for small arg lists; falls back to gpa for unusually large calls.
        var stack_buf: [8]Value = undefined;
        const arg_values: []Value = if (node.args.len <= stack_buf.len)
            stack_buf[0..node.args.len]
        else
            try self.gpa.alloc(Value, node.args.len);
        defer if (node.args.len > stack_buf.len) self.gpa.free(arg_values);

        for (node.args, 0..) |arg, i| {
            const result = try self.evalExpr(frame, arg);
            switch (result) {
                .err, .returning => return result,
                .value => |v| arg_values[i] = v,
            }
        }

        return try self.callFunction(decl, arg_values, node.span);
    }
};

fn exprSpan(expr: *const ast.Expr) Span {
    return switch (expr.*) {
        .int_lit => |n| n.span,
        .bool_lit => |n| n.span,
        .str_lit => |n| n.span,
        .ident => |n| n.span,
        .binary => |n| n.span,
        .unary => |n| n.span,
        .call => |n| n.span,
        .field => |n| n.span,
    };
}

/// Locates `main()` (arity 0, return i64), evaluates it, returns the i64.
/// `module` and any AST data borrowed by it must remain valid for the call.
pub fn run(gpa: Allocator, module: *const ast.Module) Allocator.Error!RunResult {
    var interp: Interpreter = .{ .gpa = gpa, .module = module };

    const main_decl = interp.lookupFn("main") orelse {
        return .{ .runtime_error = .{
            .kind = .main_missing,
            .span = .{ .start = 0, .end = 0 },
        } };
    };

    if (main_decl.params.len != 0 or !std.mem.eql(u8, main_decl.return_type.name, "i64")) {
        return .{ .runtime_error = .{
            .kind = .main_signature_invalid,
            .span = main_decl.span,
        } };
    }

    const outcome = try interp.callFunction(main_decl, &[_]Value{}, main_decl.span);
    return switch (outcome) {
        .err => |e| .{ .runtime_error = e },
        .returning => unreachable, // callFunction unwraps `returning`
        .value => |v| switch (v) {
            .int => |n| .{ .ok = n },
            else => .{ .runtime_error = .{
                .kind = .main_signature_invalid,
                .span = main_decl.span,
            } },
        },
    };
}
