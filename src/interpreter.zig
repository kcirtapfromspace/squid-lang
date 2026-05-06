const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const import_driver = @import("import_driver.zig");
const type_check = @import("type_check.zig");
const Span = @import("token.zig").Span;

const Io = std.Io;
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
    non_exhaustive_match,
    contract_violation,
    ffi_not_supported_in_interpreter,
    builtin_not_supported,
    str_oob_at,
    str_oob_slice,
    alloc_failed,
    divide_by_zero,
    division_overflow,
    shift_out_of_range,
    str_split_empty_sep,
    spawn_process_empty_argv,
    spawn_process_failed,
};

pub const RuntimeError = struct {
    kind: RuntimeErrorKind,
    span: import_driver.FileSpan,
    contract_kind: ?ast.ContractKind = null,
    builtin_name: ?[]const u8 = null,
    index: i64 = 0,
    start_index: i64 = 0,
    end_index: i64 = 0,
    len: i64 = 0,
};

pub const RunResult = union(enum) {
    ok: i64,
    runtime_error: RuntimeError,
};

pub const max_recursion_depth: u16 = 1024;

const EnumVariantValue = struct {
    decl_index: u32,
    variant_index: u32,
    payloads: []const Value,
};

const VecHeader = struct {
    allocator: Allocator,
    items: std.ArrayListUnmanaged(Value) = .empty,
};

const HashMapKeyKind = enum {
    i64_,
    u64_,
    str_,
};

const HashMapEntry = struct {
    key: Value,
    value: Value,
};

const HashMapHeader = struct {
    allocator: Allocator,
    key_kind: HashMapKeyKind,
    entries: std.ArrayListUnmanaged(HashMapEntry) = .empty,
};

const ClosureCaptureValue = struct {
    name: []const u8,
    value: Value,
};

const ClosureValue = struct {
    expr: *const ast.Expr,
    captures: []const ClosureCaptureValue,
    decl_index: ?u32,
};

const Value = union(enum) {
    int: i64,
    uint: u64,
    float: f64,
    bool: bool,
    str: []const u8,
    ptr: i64,
    allocator: Allocator,
    enum_variant: EnumVariantValue,
    vec: *VecHeader,
    hashmap: *HashMapHeader,
    closure: ClosureValue,
    unit,
};

const Outcome = union(enum) {
    value: Value,
    returning: Value,
    err: RuntimeError,
};

const ArgValuesResult = union(enum) {
    values: []Value,
    outcome: Outcome,
};

const Binding = struct {
    name: []const u8,
    value: Value,
};

const StdlibIndices = struct {
    result_decl_index: u32,
    fs_error_decl_index: u32,
    option_decl_index: u32,
    num_error_decl_index: u32,
};

/// One pending `defer EXPR`. `binding_mark` is the `bindings.items.len` recorded
/// at registration time so we can restore the frame to its lexical scope before
/// firing, isolating outer-scope defers from inner-scope shadows.
const DeferEntry = struct {
    expr: *const ast.Expr,
    binding_mark: u32,
};

/// One Frame per function call. Nested blocks within the function share the
/// frame and use save/restore on `bindings.items.len` to scope let-bindings.
const Frame = struct {
    bindings: std.ArrayListUnmanaged(Binding) = .empty,
    defers: std.ArrayListUnmanaged(DeferEntry) = .empty,
    decl_index: ?u32 = null,

    fn deinit(self: *Frame, allocator: Allocator) void {
        self.defers.deinit(allocator);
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
    value_alloc: Allocator,
    module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,
    io: Io,
    stdlib: StdlibIndices,
    depth: u16 = 0,
    active_fn_decl_index: ?u32 = null,
    active_type_args: []const *const type_check.Type = &.{},

    fn lookupFn(self: *const Interpreter, name: []const u8) ?struct { decl: *const ast.FnDecl, decl_index: u32 } {
        for (self.module.decls, 0..) |*decl, decl_index| {
            switch (decl.*) {
                .fn_ => |*fn_decl| if (std.mem.eql(u8, fn_decl.name, name)) {
                    return .{ .decl = fn_decl, .decl_index = @intCast(decl_index) };
                },
                .extern_fn, .enum_, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn lookupExternFn(self: *const Interpreter, name: []const u8) ?struct { decl: *const ast.ExternFnDecl, decl_index: u32 } {
        for (self.module.decls, 0..) |*decl, decl_index| {
            switch (decl.*) {
                .extern_fn => |*extern_decl| if (std.mem.eql(u8, extern_decl.name, name)) {
                    return .{ .decl = extern_decl, .decl_index = @intCast(decl_index) };
                },
                .fn_, .enum_, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn lookupEnum(self: *const Interpreter, name: []const u8) ?struct {
        decl: *const ast.EnumDecl,
        decl_index: u32,
    } {
        for (self.module.decls, 0..) |*decl, decl_index| {
            switch (decl.*) {
                .enum_ => |*enum_decl| if (std.mem.eql(u8, enum_decl.name, name)) {
                    return .{ .decl = enum_decl, .decl_index = @intCast(decl_index) };
                },
                .fn_, .extern_fn, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn fileSpanForDecl(self: *const Interpreter, decl_index: u32, span: Span) import_driver.FileSpan {
        const file = if (decl_index < self.check_result.decl_files.len) self.check_result.decl_files[decl_index] else 0;
        return .{ .span = span, .file = file };
    }

    fn fileSpanForFrame(self: *const Interpreter, frame: *const Frame, span: Span) import_driver.FileSpan {
        if (frame.decl_index) |decl_index| return self.fileSpanForDecl(decl_index, span);
        return .{ .span = span, .file = 0 };
    }

    fn lookupVariantIndex(self: *const Interpreter, decl: *const ast.EnumDecl, name: []const u8) ?usize {
        _ = self;
        for (decl.variants, 0..) |variant, i| {
            if (std.mem.eql(u8, variant.name, name)) return i;
        }
        return null;
    }

    fn callFunction(
        self: *Interpreter,
        decl: *const ast.FnDecl,
        decl_index: u32,
        args: []const Value,
        call_span: Span,
    ) anyerror!Outcome {
        if (args.len != decl.params.len) {
            return .{ .err = .{ .kind = .arity_mismatch, .span = self.fileSpanForDecl(decl_index, call_span) } };
        }
        if (self.depth >= max_recursion_depth) {
            return .{ .err = .{ .kind = .recursion_limit_exceeded, .span = self.fileSpanForDecl(decl_index, call_span) } };
        }

        var frame: Frame = .{ .decl_index = decl_index };
        defer frame.deinit(self.gpa);
        try frame.bindings.ensureTotalCapacity(self.gpa, decl.params.len);
        for (decl.params, args) |param, value| {
            frame.bindings.appendAssumeCapacity(.{ .name = param.name, .value = value });
        }

        var args_frame: Frame = .{ .decl_index = decl_index };
        defer args_frame.deinit(self.gpa);
        try args_frame.bindings.appendSlice(self.gpa, frame.bindings.items);

        self.depth += 1;
        defer self.depth -= 1;

        if (try self.evalContracts(&args_frame, decl.contracts, .requires_)) |err| {
            return .{ .err = err };
        }

        const outcome = try self.evalFnBody(&frame, decl.body);
        return switch (outcome) {
            .returning => |v| blk: {
                var ensures_frame: Frame = .{ .decl_index = decl_index };
                defer ensures_frame.deinit(self.gpa);
                try ensures_frame.bindings.appendSlice(self.gpa, args_frame.bindings.items);
                try ensures_frame.bind(self.gpa, "result", v);
                if (try self.evalContracts(&ensures_frame, decl.contracts, .ensures_)) |err| {
                    break :blk .{ .err = err };
                }
                if (try self.fireDefers(&frame, 0, frame.defers.items.len)) |err| {
                    break :blk .{ .err = err };
                }
                break :blk .{ .value = v };
            },
            .value => blk: {
                if (try self.fireDefers(&frame, 0, frame.defers.items.len)) |err| {
                    break :blk .{ .err = err };
                }
                break :blk .{ .value = .unit }; // fell off the end
            },
            .err => |e| .{ .err = e },
        };
    }

    fn evalContracts(
        self: *Interpreter,
        frame: *Frame,
        contracts: []const ast.ContractClause,
        kind: ast.ContractKind,
    ) anyerror!?RuntimeError {
        for (contracts) |clause| {
            if (clause.kind != kind) continue;
            const result = try self.evalExpr(frame, clause.expr);
            switch (result) {
                .err => |e| return e,
                .returning => unreachable,
                .value => |v| switch (v) {
                    .bool => |b| if (!b) return RuntimeError{
                        .kind = .contract_violation,
                        .span = self.fileSpanForFrame(frame, exprSpan(clause.expr)),
                        .contract_kind = kind,
                    },
                    else => return RuntimeError{
                        .kind = .type_mismatch_cond,
                        .span = self.fileSpanForFrame(frame, exprSpan(clause.expr)),
                    },
                },
            }
        }
        return null;
    }

    fn evalFnBody(self: *Interpreter, frame: *Frame, body: ast.Block) anyerror!Outcome {
        for (body.stmts) |stmt| {
            const outcome = try self.evalStmt(frame, stmt);
            switch (outcome) {
                .value => continue,
                .returning, .err => return outcome,
            }
        }
        return .{ .value = .unit };
    }

    fn evalBlock(self: *Interpreter, frame: *Frame, block: ast.Block) anyerror!Outcome {
        const scope_mark = frame.bindings.items.len;
        const defer_mark = frame.defers.items.len;

        for (block.stmts) |stmt| {
            const outcome = try self.evalStmt(frame, stmt);
            switch (outcome) {
                .value => continue,
                .returning => return outcome,
                .err => |err| {
                    frame.defers.shrinkRetainingCapacity(defer_mark);
                    frame.bindings.shrinkRetainingCapacity(scope_mark);
                    return .{ .err = err };
                },
            }
        }

        if (try self.fireDefers(frame, defer_mark, frame.defers.items.len)) |err| {
            frame.defers.shrinkRetainingCapacity(defer_mark);
            frame.bindings.shrinkRetainingCapacity(scope_mark);
            return .{ .err = err };
        }
        frame.defers.shrinkRetainingCapacity(defer_mark);
        frame.bindings.shrinkRetainingCapacity(scope_mark);
        return .{ .value = .unit };
    }

    fn fireDefers(
        self: *Interpreter,
        frame: *Frame,
        start: usize,
        end: usize,
    ) anyerror!?RuntimeError {
        var i = end;
        while (i > start) {
            i -= 1;
            const entry = frame.defers.items[i];
            // Restore the binding stack to the defer's registration scope so
            // outer-scope defers don't see inner-scope `let` shadows that are
            // still in `frame.bindings` (defers fire after blocks have already
            // returned `.returning` without shrinking).
            const saved_len = frame.bindings.items.len;
            frame.bindings.items.len = entry.binding_mark;
            const result = try self.evalExpr(frame, entry.expr);
            frame.bindings.items.len = saved_len;
            switch (result) {
                .value => {},
                .returning => unreachable,
                .err => |err| return err,
            }
        }
        return null;
    }

    fn evalStmt(self: *Interpreter, frame: *Frame, stmt: ast.Stmt) anyerror!Outcome {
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
            .defer_ => |node| {
                try frame.defers.append(self.gpa, .{
                    .expr = node.expr,
                    .binding_mark = @intCast(frame.bindings.items.len),
                });
                return .{ .value = .unit };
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
                                .span = self.fileSpanForFrame(frame, exprSpan(node.cond)),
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
                            .span = self.fileSpanForFrame(frame, node.target_span),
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

    fn evalIf(self: *Interpreter, frame: *Frame, node: *const ast.IfStmt) anyerror!Outcome {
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
                    .span = self.fileSpanForFrame(frame, exprSpan(node.cond)),
                } },
            },
        }
    }

    fn evalExpr(self: *Interpreter, frame: *Frame, expr: *const ast.Expr) anyerror!Outcome {
        switch (expr.*) {
            .int_lit => |node| return .{ .value = if (node.is_unsigned) .{ .uint = node.value } else .{ .int = @intCast(node.value) } },
            .float_lit => |node| return .{ .value = .{ .float = node.value } },
            .bool_lit => |node| return .{ .value = .{ .bool = node.value } },
            .str_lit => |node| return .{ .value = .{ .str = node.value } },
            .ident => |node| {
                if (frame.lookup(node.name)) |v| return .{ .value = v };
                return .{ .err = .{ .kind = .undefined_identifier, .span = self.fileSpanForFrame(frame, node.span) } };
            },
            .result_ref => |node| {
                if (frame.lookup("result")) |v| return .{ .value = v };
                return .{ .err = .{ .kind = .undefined_identifier, .span = self.fileSpanForFrame(frame, node.span) } };
            },
            .lambda => |node| return try self.evalLambda(frame, expr, node),
            .binary => |node| return try self.evalBinary(frame, node),
            .unary => |node| {
                const inner = try self.evalExpr(frame, node.operand);
                switch (inner) {
                    .err, .returning => return inner,
                    .value => |v| switch (v) {
                        .int => |n| {
                            return switch (node.op) {
                                .neg => blk: {
                                    const sub = @subWithOverflow(@as(i64, 0), n);
                                    if (sub[1] != 0) return .{ .err = .{
                                        .kind = .integer_overflow,
                                        .span = self.fileSpanForFrame(frame, node.span),
                                    } };
                                    break :blk .{ .value = .{ .int = sub[0] } };
                                },
                                .bitnot => .{ .value = .{ .int = ~n } },
                            };
                        },
                        .uint => |n| switch (node.op) {
                            .bitnot => return .{ .value = .{ .uint = ~n } },
                            .neg => return .{ .err = .{
                                .kind = .type_mismatch_neg,
                                .span = self.fileSpanForFrame(frame, node.span),
                            } },
                        },
                        .float => |n| switch (node.op) {
                            .neg => return .{ .value = .{ .float = -n } },
                            .bitnot => return .{ .err = .{
                                .kind = .type_mismatch_neg,
                                .span = self.fileSpanForFrame(frame, node.span),
                            } },
                        },
                        else => return .{ .err = .{
                            .kind = .type_mismatch_neg,
                            .span = self.fileSpanForFrame(frame, node.span),
                        } },
                    },
                }
            },
            .call => |node| return try self.evalCall(frame, expr, node),
            .qualified_call => |node| return try self.evalQualifiedCall(frame, expr, node),
            .variant_ctor => |node| return try self.evalVariantCtor(frame, node),
            .match_ => |node| return try self.evalMatch(frame, node),
        }
    }

    fn evalLambda(self: *Interpreter, frame: *Frame, expr_ptr: *const ast.Expr, node: ast.LambdaExpr) anyerror!Outcome {
        const info = self.check_result.lambda_construction.get(expr_ptr) orelse {
            return .{ .err = .{ .kind = .not_callable, .span = self.fileSpanForFrame(frame, node.span) } };
        };
        const captures = try self.value_alloc.alloc(ClosureCaptureValue, info.captures.len);
        for (info.captures, 0..) |capture, i| {
            const value = frame.lookup(capture.name) orelse {
                return .{ .err = .{ .kind = .undefined_identifier, .span = self.fileSpanForFrame(frame, node.span) } };
            };
            captures[i] = .{ .name = capture.name, .value = value };
        }
        return .{ .value = .{ .closure = .{
            .expr = expr_ptr,
            .captures = captures,
            .decl_index = frame.decl_index,
        } } };
    }

    fn evalBinary(self: *Interpreter, frame: *Frame, node: ast.BinaryExpr) anyerror!Outcome {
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
            .add, .sub, .mul_ => {
                if (std.meta.activeTag(lhs) != std.meta.activeTag(rhs) or (lhs != .int and lhs != .uint and lhs != .float)) {
                    return .{ .err = .{ .kind = .type_mismatch_arith, .span = self.fileSpanForFrame(frame, node.span) } };
                }
                switch (lhs) {
                    .int => {
                        const result = switch (node.op) {
                            .add => @addWithOverflow(lhs.int, rhs.int),
                            .sub => @subWithOverflow(lhs.int, rhs.int),
                            .mul_ => @mulWithOverflow(lhs.int, rhs.int),
                            else => unreachable,
                        };
                        if (result[1] != 0) return .{ .err = .{
                            .kind = .integer_overflow,
                            .span = self.fileSpanForFrame(frame, node.span),
                        } };
                        return .{ .value = .{ .int = result[0] } };
                    },
                    .uint => {
                        const result = switch (node.op) {
                            .add => @addWithOverflow(lhs.uint, rhs.uint),
                            .sub => @subWithOverflow(lhs.uint, rhs.uint),
                            .mul_ => @mulWithOverflow(lhs.uint, rhs.uint),
                            else => unreachable,
                        };
                        if (result[1] != 0) return .{ .err = .{
                            .kind = .integer_overflow,
                            .span = self.fileSpanForFrame(frame, node.span),
                        } };
                        return .{ .value = .{ .uint = result[0] } };
                    },
                    .float => {
                        const value = switch (node.op) {
                            .add => lhs.float + rhs.float,
                            .sub => lhs.float - rhs.float,
                            .mul_ => lhs.float * rhs.float,
                            else => unreachable,
                        };
                        return .{ .value = .{ .float = value } };
                    },
                    else => unreachable,
                }
            },
            .div_, .rem_ => {
                if (std.meta.activeTag(lhs) != std.meta.activeTag(rhs) or (lhs != .int and lhs != .uint and lhs != .float)) {
                    return .{ .err = .{ .kind = .type_mismatch_arith, .span = self.fileSpanForFrame(frame, node.span) } };
                }
                if (lhs == .float and node.op == .rem_) {
                    return .{ .err = .{ .kind = .type_mismatch_arith, .span = self.fileSpanForFrame(frame, node.span) } };
                }
                switch (lhs) {
                    .int => {
                        const a = lhs.int;
                        const b = rhs.int;
                        if (b == 0) return .{ .err = .{
                            .kind = .divide_by_zero,
                            .span = self.fileSpanForFrame(frame, node.span),
                        } };
                        if (a == std.math.minInt(i64) and b == -1) return .{ .err = .{
                            .kind = .division_overflow,
                            .span = self.fileSpanForFrame(frame, node.span),
                        } };
                        const value = switch (node.op) {
                            .div_ => @divTrunc(a, b),
                            .rem_ => @rem(a, b),
                            else => unreachable,
                        };
                        return .{ .value = .{ .int = value } };
                    },
                    .uint => {
                        const a = lhs.uint;
                        const b = rhs.uint;
                        if (b == 0) return .{ .err = .{
                            .kind = .divide_by_zero,
                            .span = self.fileSpanForFrame(frame, node.span),
                        } };
                        const value = switch (node.op) {
                            .div_ => @divTrunc(a, b),
                            .rem_ => @rem(a, b),
                            else => unreachable,
                        };
                        return .{ .value = .{ .uint = value } };
                    },
                    .float => return .{ .value = .{ .float = lhs.float / rhs.float } },
                    else => unreachable,
                }
            },
            .bit_and_, .bit_or_, .bit_xor_ => {
                if (std.meta.activeTag(lhs) != std.meta.activeTag(rhs) or (lhs != .int and lhs != .uint)) {
                    return .{ .err = .{ .kind = .type_mismatch_arith, .span = self.fileSpanForFrame(frame, node.span) } };
                }
                return switch (lhs) {
                    .int => .{ .value = .{ .int = switch (node.op) {
                        .bit_and_ => lhs.int & rhs.int,
                        .bit_or_ => lhs.int | rhs.int,
                        .bit_xor_ => lhs.int ^ rhs.int,
                        else => unreachable,
                    } } },
                    .uint => .{ .value = .{ .uint = switch (node.op) {
                        .bit_and_ => lhs.uint & rhs.uint,
                        .bit_or_ => lhs.uint | rhs.uint,
                        .bit_xor_ => lhs.uint ^ rhs.uint,
                        else => unreachable,
                    } } },
                    else => unreachable,
                };
            },
            .shl_, .shr_, .lshr_ => {
                if (std.meta.activeTag(lhs) != std.meta.activeTag(rhs) or (lhs != .int and lhs != .uint)) {
                    return .{ .err = .{ .kind = .type_mismatch_arith, .span = self.fileSpanForFrame(frame, node.span) } };
                }
                return switch (lhs) {
                    .int => blk: {
                        if (rhs.int < 0 or rhs.int >= 64) return .{ .err = .{
                            .kind = .shift_out_of_range,
                            .span = self.fileSpanForFrame(frame, node.span),
                        } };
                        const amount: std.math.Log2Int(i64) = @intCast(rhs.int);
                        const value = switch (node.op) {
                            .shl_ => lhs.int << amount,
                            .shr_ => lhs.int >> amount,
                            .lshr_ => @as(i64, @bitCast(@as(u64, @bitCast(lhs.int)) >> amount)),
                            else => unreachable,
                        };
                        break :blk .{ .value = .{ .int = value } };
                    },
                    .uint => blk: {
                        if (rhs.uint >= 64) return .{ .err = .{
                            .kind = .shift_out_of_range,
                            .span = self.fileSpanForFrame(frame, node.span),
                        } };
                        const amount: std.math.Log2Int(u64) = @intCast(rhs.uint);
                        const value = switch (node.op) {
                            .shl_ => lhs.uint << amount,
                            .shr_, .lshr_ => lhs.uint >> amount,
                            else => unreachable,
                        };
                        break :blk .{ .value = .{ .uint = value } };
                    },
                    else => unreachable,
                };
            },
            .lt, .lte, .gt, .gte => {
                if (std.meta.activeTag(lhs) != std.meta.activeTag(rhs) or (lhs != .int and lhs != .uint and lhs != .float)) {
                    return .{ .err = .{ .kind = .type_mismatch_cmp, .span = self.fileSpanForFrame(frame, node.span) } };
                }
                const r = switch (lhs) {
                    .int => switch (node.op) {
                        .lt => lhs.int < rhs.int,
                        .lte => lhs.int <= rhs.int,
                        .gt => lhs.int > rhs.int,
                        .gte => lhs.int >= rhs.int,
                        else => unreachable,
                    },
                    .uint => switch (node.op) {
                        .lt => lhs.uint < rhs.uint,
                        .lte => lhs.uint <= rhs.uint,
                        .gt => lhs.uint > rhs.uint,
                        .gte => lhs.uint >= rhs.uint,
                        else => unreachable,
                    },
                    .float => switch (node.op) {
                        .lt => lhs.float < rhs.float,
                        .lte => lhs.float <= rhs.float,
                        .gt => lhs.float > rhs.float,
                        .gte => lhs.float >= rhs.float,
                        else => unreachable,
                    },
                    else => unreachable,
                };
                return .{ .value = .{ .bool = r } };
            },
            .eq, .neq => {
                const equal = valueEqual(lhs, rhs) orelse {
                    return .{ .err = .{ .kind = .type_mismatch_cmp, .span = self.fileSpanForFrame(frame, node.span) } };
                };
                return .{ .value = .{ .bool = if (node.op == .eq) equal else !equal } };
            },
        }
    }

    fn evalCall(self: *Interpreter, frame: *Frame, call_expr_ptr: *const ast.Expr, node: ast.CallExpr) anyerror!Outcome {
        if (frame.lookup(node.callee.name)) |callee_value| {
            if (callee_value == .closure) {
                const arg_result = try self.evalCallArgs(frame, node.args);
                switch (arg_result) {
                    .outcome => |outcome| return outcome,
                    .values => |arg_values| {
                        defer self.freeArgValues(arg_values);
                        return try self.callClosure(callee_value.closure, arg_values, self.fileSpanForFrame(frame, node.span));
                    },
                }
            }
        }

        if (self.check_result.impl_call_instantiations.get(call_expr_ptr) != null) {
            return try self.evalImplCall(frame, call_expr_ptr, node.args, node.span);
        }

        const decl_info = self.lookupFn(node.callee.name);
        const extern_info = self.lookupExternFn(node.callee.name);
        if (decl_info == null and extern_info == null and builtins.lookup(node.callee.name) == null) {
            return .{ .err = .{ .kind = .undefined_function, .span = self.fileSpanForFrame(frame, node.callee.span) } };
        }

        const arg_result = try self.evalCallArgs(frame, node.args);
        const arg_values = switch (arg_result) {
            .outcome => |outcome| return outcome,
            .values => |values| values,
        };
        defer self.freeArgValues(arg_values);

        if (extern_info != null) {
            return .{ .err = .{ .kind = .ffi_not_supported_in_interpreter, .span = self.fileSpanForFrame(frame, node.span) } };
        }

        if (decl_info) |fn_info| {
            const previous_decl = self.active_fn_decl_index;
            const previous_args = self.active_type_args;
            if (self.check_result.fn_call_instantiations.get(call_expr_ptr)) |inst| {
                // Substitute against the OUTER active context BEFORE switching to callee — otherwise
                // outer<T>'s T in inst.type_args resolves against inner's empty context and survives
                // as a type-param into HashMap key-kind / size lookups, panicking later.
                const substituted = try self.substituteTypeArgs(inst.type_args);
                self.active_fn_decl_index = inst.callee_decl_index;
                self.active_type_args = substituted;
            }
            defer {
                self.active_fn_decl_index = previous_decl;
                self.active_type_args = previous_args;
            }
            return try self.callFunction(fn_info.decl, fn_info.decl_index, arg_values, node.span);
        }
        return try self.evalBuiltin(call_expr_ptr, node.callee.name, arg_values, self.fileSpanForFrame(frame, node.span));
    }

    fn evalQualifiedCall(
        self: *Interpreter,
        frame: *Frame,
        call_expr_ptr: *const ast.Expr,
        node: ast.QualifiedCallExpr,
    ) anyerror!Outcome {
        return self.evalImplCall(frame, call_expr_ptr, node.args, node.span);
    }

    fn evalImplCall(
        self: *Interpreter,
        frame: *Frame,
        call_expr_ptr: *const ast.Expr,
        args: []const *const ast.Expr,
        call_span: Span,
    ) anyerror!Outcome {
        const inst = self.check_result.impl_call_instantiations.get(call_expr_ptr) orelse {
            return .{ .err = .{ .kind = .undefined_function, .span = self.fileSpanForFrame(frame, call_span) } };
        };
        const arg_result = try self.evalCallArgs(frame, args);
        const arg_values = switch (arg_result) {
            .outcome => |outcome| return outcome,
            .values => |values| values,
        };
        defer self.freeArgValues(arg_values);

        const impl_decl_index = if (inst.key) |key|
            key.impl_decl_index
        else blk: {
            const receiver_type = try self.substituteType(inst.receiver_type);
            break :blk self.lookupImplDeclIndex(inst.trait_decl_index, receiver_type) orelse {
                return .{ .err = .{ .kind = .undefined_function, .span = self.fileSpanForFrame(frame, call_span) } };
            };
        };
        const impl_decl = switch (self.module.decls[impl_decl_index]) {
            .impl => |*decl| decl,
            else => unreachable,
        };
        const method = self.lookupImplMethod(impl_decl, inst.method_name) orelse {
            return .{ .err = .{ .kind = .undefined_function, .span = self.fileSpanForFrame(frame, call_span) } };
        };

        if (self.isSyntheticStrHash(impl_decl, method)) {
            if (arg_values.len != 1 or arg_values[0] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = self.fileSpanForFrame(frame, call_span) } };
            }
            return .{ .value = .{ .int = @bitCast(strHash(arg_values[0].str)) } };
        }

        return self.callFunction(method, impl_decl_index, arg_values, call_span);
    }

    fn evalCallArgs(self: *Interpreter, frame: *Frame, args: []const *const ast.Expr) anyerror!ArgValuesResult {
        const arg_values = try self.gpa.alloc(Value, args.len);
        errdefer self.gpa.free(arg_values);

        for (args, 0..) |arg, i| {
            const result = try self.evalExpr(frame, arg);
            switch (result) {
                .err, .returning => {
                    self.gpa.free(arg_values);
                    return .{ .outcome = result };
                },
                .value => |v| arg_values[i] = v,
            }
        }
        return .{ .values = arg_values };
    }

    fn freeArgValues(self: *Interpreter, arg_values: []Value) void {
        self.gpa.free(arg_values);
    }

    fn callClosure(
        self: *Interpreter,
        closure: ClosureValue,
        args: []const Value,
        call_span: import_driver.FileSpan,
    ) anyerror!Outcome {
        const lambda = switch (closure.expr.*) {
            .lambda => |node| node,
            else => unreachable,
        };
        if (args.len != lambda.params.len) {
            return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
        }
        if (self.depth >= max_recursion_depth) {
            return .{ .err = .{ .kind = .recursion_limit_exceeded, .span = call_span } };
        }

        var frame: Frame = .{ .decl_index = closure.decl_index };
        defer frame.deinit(self.gpa);
        try frame.bindings.ensureTotalCapacity(self.gpa, closure.captures.len + lambda.params.len);
        for (closure.captures) |capture| {
            frame.bindings.appendAssumeCapacity(.{ .name = capture.name, .value = capture.value });
        }
        for (lambda.params, args) |param, value| {
            frame.bindings.appendAssumeCapacity(.{ .name = param.name, .value = value });
        }

        self.depth += 1;
        defer self.depth -= 1;

        const outcome = try self.evalLambdaBody(&frame, lambda.body);
        return switch (outcome) {
            .returning => |v| blk: {
                if (try self.fireDefers(&frame, 0, frame.defers.items.len)) |err| break :blk .{ .err = err };
                break :blk .{ .value = v };
            },
            .value => |v| blk: {
                if (try self.fireDefers(&frame, 0, frame.defers.items.len)) |err| break :blk .{ .err = err };
                break :blk .{ .value = v };
            },
            .err => |err| .{ .err = err },
        };
    }

    fn evalLambdaBody(self: *Interpreter, frame: *Frame, body: ast.LambdaBody) anyerror!Outcome {
        return switch (body) {
            .expr => |expr| try self.evalExpr(frame, expr),
            .block => |block| blk: {
                const scope_mark = frame.bindings.items.len;
                const defer_mark = frame.defers.items.len;
                for (block.stmts) |stmt| {
                    const outcome = try self.evalStmt(frame, stmt);
                    switch (outcome) {
                        .value => continue,
                        .returning => |v| {
                            frame.defers.shrinkRetainingCapacity(defer_mark);
                            frame.bindings.shrinkRetainingCapacity(scope_mark);
                            break :blk .{ .returning = v };
                        },
                        .err => |err| {
                            frame.defers.shrinkRetainingCapacity(defer_mark);
                            frame.bindings.shrinkRetainingCapacity(scope_mark);
                            break :blk .{ .err = err };
                        },
                    }
                }
                const value = try self.evalExpr(frame, block.value);
                frame.defers.shrinkRetainingCapacity(defer_mark);
                frame.bindings.shrinkRetainingCapacity(scope_mark);
                break :blk value;
            },
        };
    }

    fn evalBuiltin(
        self: *Interpreter,
        call_expr_ptr: *const ast.Expr,
        name: []const u8,
        args: []const Value,
        call_span: import_driver.FileSpan,
    ) anyerror!Outcome {
        if (std.mem.eql(u8, name, "c_allocator")) {
            if (args.len != 0) return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            return .{ .value = .{ .allocator = self.gpa } };
        }

        if (std.mem.eql(u8, name, "null_ptr")) {
            if (args.len != 0) return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            return .{ .value = .{ .ptr = 0 } };
        }

        if (std.mem.eql(u8, name, "ptr_eq")) {
            if (args.len != 2 or args[0] != .ptr or args[1] != .ptr) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .bool = args[0].ptr == args[1].ptr } };
        }

        if (std.mem.eql(u8, name, "ptr_is_null")) {
            if (args.len != 1 or args[0] != .ptr) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .bool = args[0].ptr == 0 } };
        }

        if (std.mem.eql(u8, name, "closure_free")) {
            if (args.len != 2 or args[0] != .allocator or args[1] != .closure) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .unit };
        }

        if (std.mem.eql(u8, name, "print")) {
            if (args.len != 1 or args[0] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            var stdout_buf: [4096]u8 = undefined;
            var stdout_writer = Io.File.stdout().writer(self.io, &stdout_buf);
            const stdout = &stdout_writer.interface;
            try stdout.writeAll(args[0].str);
            try stdout.writeByte('\n');
            try stdout.flush();
            return .{ .value = .unit };
        }

        if (std.mem.eql(u8, name, "now")) {
            if (args.len != 0) return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            const timestamp = Io.Timestamp.now(self.io, .awake);
            return .{ .value = .{ .int = @intCast(timestamp.nanoseconds) } };
        }

        if (std.mem.eql(u8, name, "u64_to_i64")) {
            if (args.len != 1 or args[0] != .uint) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .int = @bitCast(args[0].uint) } };
        }

        if (std.mem.eql(u8, name, "i64_to_u64")) {
            if (args.len != 1 or args[0] != .int) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .uint = @bitCast(args[0].int) } };
        }

        if (std.mem.eql(u8, name, "int_to_float")) {
            if (args.len != 1 or args[0] != .int) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .float = @floatFromInt(args[0].int) } };
        }

        if (std.mem.eql(u8, name, "float_to_int")) {
            if (args.len != 1 or args[0] != .float) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = try self.floatToIntResult(args[0].float) };
        }

        if (std.mem.eql(u8, name, "f64_inf")) {
            if (args.len != 0) return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            return .{ .value = .{ .float = std.math.inf(f64) } };
        }

        if (std.mem.eql(u8, name, "f64_neg_inf")) {
            if (args.len != 0) return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            return .{ .value = .{ .float = -std.math.inf(f64) } };
        }

        if (std.mem.eql(u8, name, "f64_nan")) {
            if (args.len != 0) return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            return .{ .value = .{ .float = std.math.nan(f64) } };
        }

        if (std.mem.eql(u8, name, "str_len")) {
            if (args.len != 1 or args[0] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .int = @intCast(args[0].str.len) } };
        }

        if (std.mem.eql(u8, name, "str_at")) {
            if (args.len != 2 or args[0] != .str or args[1] != .int) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const s = args[0].str;
            const index = args[1].int;
            const len: i64 = @intCast(s.len);
            if (index < 0 or index >= len) {
                return .{ .err = .{
                    .kind = .str_oob_at,
                    .span = call_span,
                    .index = index,
                    .len = len,
                } };
            }
            return .{ .value = .{ .int = s[@intCast(index)] } };
        }

        if (std.mem.eql(u8, name, "str_codepoint_at")) {
            if (args.len != 2 or args[0] != .str or args[1] != .int) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            if (decodeUtf8At(args[0].str, args[1].int)) |decoded| {
                return .{ .value = try self.makeOption(.{ .int = decoded.codepoint }) };
            }
            return .{ .value = try self.makeOption(null) };
        }

        if (std.mem.eql(u8, name, "str_codepoint_byte_count")) {
            if (args.len != 2 or args[0] != .str or args[1] != .int) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            if (decodeUtf8At(args[0].str, args[1].int)) |decoded| {
                return .{ .value = .{ .int = @intCast(decoded.width) } };
            }
            return .{ .value = .{ .int = 0 } };
        }

        if (std.mem.eql(u8, name, "str_is_valid_utf8")) {
            if (args.len != 1 or args[0] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .bool = utf8CodepointCount(args[0].str) != null } };
        }

        if (std.mem.eql(u8, name, "str_codepoint_count")) {
            if (args.len != 1 or args[0] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .int = utf8CodepointCount(args[0].str) orelse 0 } };
        }

        if (std.mem.eql(u8, name, "int_to_str")) {
            if (args.len != 2 or args[0] != .allocator or args[1] != .int) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const bytes = std.fmt.allocPrint(args[0].allocator, "{d}", .{args[1].int}) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            return .{ .value = .{ .str = bytes } };
        }

        if (std.mem.eql(u8, name, "str_concat")) {
            if (args.len != 3 or args[0] != .allocator or args[1] != .str or args[2] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const a = args[0].allocator;
            const x = args[1].str;
            const y = args[2].str;
            const bytes = a.alloc(u8, x.len + y.len) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            @memcpy(bytes[0..x.len], x);
            @memcpy(bytes[x.len..], y);
            return .{ .value = .{ .str = bytes } };
        }

        if (std.mem.eql(u8, name, "str_slice")) {
            if (args.len != 4 or args[0] != .allocator or args[1] != .str or args[2] != .int or args[3] != .int) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const a = args[0].allocator;
            const s = args[1].str;
            const start = args[2].int;
            const end = args[3].int;
            const len: i64 = @intCast(s.len);
            if (start < 0 or end > len or start > end) {
                return .{ .err = .{
                    .kind = .str_oob_slice,
                    .span = call_span,
                    .start_index = start,
                    .end_index = end,
                    .len = len,
                } };
            }
            const bytes = a.dupe(u8, s[@intCast(start)..@intCast(end)]) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            return .{ .value = .{ .str = bytes } };
        }

        if (std.mem.eql(u8, name, "str_free")) {
            if (args.len != 2 or args[0] != .allocator or args[1] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            if (args[1].str.len != 0) args[0].allocator.free(args[1].str);
            return .{ .value = .unit };
        }

        if (std.mem.eql(u8, name, "str_starts_with")) {
            if (args.len != 2 or args[0] != .str or args[1] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .bool = std.mem.startsWith(u8, args[0].str, args[1].str) } };
        }

        if (std.mem.eql(u8, name, "str_ends_with")) {
            if (args.len != 2 or args[0] != .str or args[1] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .bool = std.mem.endsWith(u8, args[0].str, args[1].str) } };
        }

        if (std.mem.eql(u8, name, "str_index_of")) {
            if (args.len != 2 or args[0] != .str or args[1] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            if (indexOfBytes(args[0].str, args[1].str)) |i| {
                return .{ .value = try self.makeOption(.{ .int = @intCast(i) }) };
            }
            return .{ .value = try self.makeOption(null) };
        }

        if (std.mem.eql(u8, name, "str_split")) {
            if (args.len != 3 or args[0] != .allocator or args[1] != .str or args[2] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const a = args[0].allocator;
            const src = args[1].str;
            const sep = args[2].str;
            if (sep.len == 0) {
                return .{ .err = .{ .kind = .str_split_empty_sep, .span = call_span } };
            }
            const header = a.create(VecHeader) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            header.* = .{ .allocator = a };

            var start: usize = 0;
            while (true) {
                const piece_end = if (indexOfBytes(src[start..], sep)) |rel| start + rel else src.len;
                header.items.append(a, .{ .str = src[start..piece_end] }) catch |err| switch (err) {
                    error.OutOfMemory => {
                        header.items.deinit(a);
                        a.destroy(header);
                        return .{ .err = .{ .kind = .alloc_failed, .span = call_span } };
                    },
                };
                if (piece_end == src.len) break;
                start = piece_end + sep.len;
            }
            return .{ .value = .{ .vec = header } };
        }

        if (std.mem.eql(u8, name, "str_to_int")) {
            if (args.len != 1 or args[0] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = switch (parseStrictI64(args[0].str)) {
                .ok => |value| try self.makeResultOkI64(value),
                .err => |variant_index| try self.makeResultErrNumError(variant_index),
            } };
        }

        if (std.mem.eql(u8, name, "str_to_float")) {
            if (args.len != 1 or args[0] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = switch (parseStrictF64(args[0].str)) {
                .ok => |value| try self.makeResultOkF64(value),
                .err => |variant_index| try self.makeResultErrNumError(variant_index),
            } };
        }

        if (std.mem.eql(u8, name, "read_file")) {
            if (args.len != 2 or args[0] != .allocator or args[1] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const bytes = std.Io.Dir.cwd().readFileAlloc(
                self.io,
                args[1].str,
                args[0].allocator,
                .limited(std.math.maxInt(usize)),
            ) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
                else => return .{ .value = try self.makeResultErrFsError(fsErrorTag(err)) },
            };
            const payloads = try self.value_alloc.alloc(Value, 1);
            payloads[0] = .{ .str = bytes };
            return .{ .value = .{ .enum_variant = .{
                .decl_index = self.stdlib.result_decl_index,
                .variant_index = 0,
                .payloads = payloads,
            } } };
        }

        if (std.mem.eql(u8, name, "write_file")) {
            if (args.len != 3 or args[0] != .allocator or args[1] != .str or args[2] != .str) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            _ = args[0].allocator;
            std.Io.Dir.cwd().writeFile(self.io, .{
                .sub_path = args[1].str,
                .data = args[2].str,
            }) catch |err| {
                return .{ .value = try self.makeResultErrFsError(fsErrorTag(err)) };
            };
            return .{ .value = try self.makeResultOkUnit() };
        }

        if (std.mem.eql(u8, name, "spawn_process")) {
            if (args.len != 2 or args[0] != .allocator or args[1] != .vec) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const items = args[1].vec.items.items;
            if (items.len == 0) {
                return .{ .err = .{ .kind = .spawn_process_empty_argv, .span = call_span } };
            }
            const a = args[0].allocator;
            const argv = a.alloc([]const u8, items.len) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            defer a.free(argv);

            for (items, 0..) |item, i| {
                if (item != .str) {
                    return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
                }
                if (std.mem.indexOfScalar(u8, item.str, 0) != null) {
                    return .{ .err = .{ .kind = .spawn_process_failed, .span = call_span } };
                }
                argv[i] = item.str;
            }

            var child = std.process.spawn(self.io, .{
                .argv = argv,
                .stdin = .inherit,
                .stdout = .inherit,
                .stderr = .inherit,
            }) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
                else => return .{ .err = .{ .kind = .spawn_process_failed, .span = call_span } },
            };
            defer child.kill(self.io);
            const term = child.wait(self.io) catch {
                return .{ .err = .{ .kind = .spawn_process_failed, .span = call_span } };
            };
            return .{ .value = .{ .int = exitCodeFromTerm(term) } };
        }

        if (std.mem.eql(u8, name, "vec_new")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 1 or args[0] != .allocator) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const header = args[0].allocator.create(VecHeader) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            header.* = .{ .allocator = args[0].allocator };
            return .{ .value = .{ .vec = header } };
        }

        if (std.mem.eql(u8, name, "vec_push")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 2 or args[0] != .vec) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            args[0].vec.items.append(args[0].vec.allocator, args[1]) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            return .{ .value = .unit };
        }

        if (std.mem.eql(u8, name, "vec_get")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 2 or args[0] != .vec or args[1] != .int) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const i = args[1].int;
            if (i < 0 or i >= args[0].vec.items.items.len) {
                return .{ .value = try self.makeOption(null) };
            }
            return .{ .value = try self.makeOption(args[0].vec.items.items[@intCast(i)]) };
        }

        if (std.mem.eql(u8, name, "vec_len")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 1 or args[0] != .vec) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .int = @intCast(args[0].vec.items.items.len) } };
        }

        if (std.mem.eql(u8, name, "vec_free")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 1 or args[0] != .vec) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const header = args[0].vec;
            header.items.deinit(header.allocator);
            header.allocator.destroy(header);
            return .{ .value = .unit };
        }

        if (std.mem.eql(u8, name, "hashmap_new")) {
            const type_args = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 1 or args[0] != .allocator) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const header = args[0].allocator.create(HashMapHeader) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            header.* = .{
                .allocator = args[0].allocator,
                .key_kind = keyKindFromType(type_args[0]),
            };
            return .{ .value = .{ .hashmap = header } };
        }

        if (std.mem.eql(u8, name, "hashmap_insert")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 3 or args[0] != .hashmap or !hashMapKeyMatches(args[0].hashmap.key_kind, args[1])) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const header = args[0].hashmap;
            for (header.entries.items) |*entry| {
                if (hashMapKeysEqual(entry.key, args[1])) {
                    entry.value = args[2];
                    return .{ .value = .unit };
                }
            }
            header.entries.append(header.allocator, .{ .key = args[1], .value = args[2] }) catch |err| switch (err) {
                error.OutOfMemory => return .{ .err = .{ .kind = .alloc_failed, .span = call_span } },
            };
            return .{ .value = .unit };
        }

        if (std.mem.eql(u8, name, "hashmap_get")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 2 or args[0] != .hashmap or !hashMapKeyMatches(args[0].hashmap.key_kind, args[1])) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            for (args[0].hashmap.entries.items) |entry| {
                if (hashMapKeysEqual(entry.key, args[1])) {
                    return .{ .value = try self.makeOption(entry.value) };
                }
            }
            return .{ .value = try self.makeOption(null) };
        }

        if (std.mem.eql(u8, name, "hashmap_len")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 1 or args[0] != .hashmap) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            return .{ .value = .{ .int = @intCast(args[0].hashmap.entries.items.len) } };
        }

        if (std.mem.eql(u8, name, "hashmap_free")) {
            _ = try self.collectionBuiltinTypeArgs(call_expr_ptr);
            if (args.len != 1 or args[0] != .hashmap) {
                return .{ .err = .{ .kind = .arity_mismatch, .span = call_span } };
            }
            const header = args[0].hashmap;
            header.entries.deinit(header.allocator);
            header.allocator.destroy(header);
            return .{ .value = .unit };
        }

        if (std.mem.eql(u8, name, "get")) {
            return .{ .err = .{
                .kind = .builtin_not_supported,
                .span = call_span,
                .builtin_name = name,
            } };
        }

        return .{ .err = .{ .kind = .undefined_function, .span = call_span } };
    }

    fn evalVariantCtor(self: *Interpreter, frame: *Frame, node: ast.VariantCtorExpr) anyerror!Outcome {
        const enum_info = self.lookupEnum(node.enum_name) orelse {
            return .{ .err = .{ .kind = .undefined_identifier, .span = self.fileSpanForFrame(frame, node.enum_name_span) } };
        };
        const variant_index = self.lookupVariantIndex(enum_info.decl, node.variant_name) orelse {
            return .{ .err = .{ .kind = .undefined_identifier, .span = self.fileSpanForFrame(frame, node.variant_name_span) } };
        };

        var payloads = try self.value_alloc.alloc(Value, node.args.len);
        for (node.args, 0..) |arg, i| {
            const result = try self.evalExpr(frame, arg);
            switch (result) {
                .err, .returning => return result,
                .value => |value| payloads[i] = value,
            }
        }

        return .{ .value = .{
            .enum_variant = .{
                .decl_index = enum_info.decl_index,
                .variant_index = @intCast(variant_index),
                .payloads = payloads,
            },
        } };
    }

    fn evalMatch(self: *Interpreter, frame: *Frame, node: ast.MatchExpr) anyerror!Outcome {
        const scrutinee_result = try self.evalExpr(frame, node.scrutinee);
        switch (scrutinee_result) {
            .err, .returning => return scrutinee_result,
            .value => |scrutinee| {
                for (node.arms) |arm| {
                    const scope_mark = frame.bindings.items.len;
                    defer frame.bindings.shrinkRetainingCapacity(scope_mark);
                    const matched = try self.matchPattern(frame, scrutinee, arm.pattern);
                    if (matched) {
                        return try self.evalArmBody(frame, arm.body);
                    }
                }
            },
        }

        return .{ .err = .{ .kind = .non_exhaustive_match, .span = self.fileSpanForFrame(frame, node.span) } };
    }

    fn evalArmBody(self: *Interpreter, frame: *Frame, body: ast.ArmBody) anyerror!Outcome {
        return switch (body) {
            .expr => |expr| try self.evalExpr(frame, expr),
            .block => |block| blk: {
                const scope_mark = frame.bindings.items.len;
                const defer_mark = frame.defers.items.len;

                for (block.stmts) |stmt| {
                    const outcome = try self.evalStmt(frame, stmt);
                    switch (outcome) {
                        .value => continue,
                        .returning => break :blk outcome,
                        .err => |err| {
                            frame.defers.shrinkRetainingCapacity(defer_mark);
                            frame.bindings.shrinkRetainingCapacity(scope_mark);
                            break :blk .{ .err = err };
                        },
                    }
                }

                const value = try self.evalExpr(frame, block.value);
                switch (value) {
                    .value => {},
                    .returning => break :blk value,
                    .err => |err| {
                        frame.defers.shrinkRetainingCapacity(defer_mark);
                        frame.bindings.shrinkRetainingCapacity(scope_mark);
                        break :blk .{ .err = err };
                    },
                }
                if (try self.fireDefers(frame, defer_mark, frame.defers.items.len)) |err| {
                    frame.defers.shrinkRetainingCapacity(defer_mark);
                    frame.bindings.shrinkRetainingCapacity(scope_mark);
                    break :blk .{ .err = err };
                }
                frame.defers.shrinkRetainingCapacity(defer_mark);
                frame.bindings.shrinkRetainingCapacity(scope_mark);
                break :blk value;
            },
        };
    }

    fn matchPattern(self: *Interpreter, frame: *Frame, value: Value, pattern: ast.Pattern) Allocator.Error!bool {
        switch (pattern) {
            .wildcard => return true,
            .variant => |variant_pattern| {
                if (value != .enum_variant) return false;
                const variant_value = value.enum_variant;
                const enum_info = self.lookupEnum(variant_pattern.enum_name) orelse return false;
                if (enum_info.decl_index != variant_value.decl_index) return false;
                const variant_index = self.lookupVariantIndex(enum_info.decl, variant_pattern.variant_name) orelse return false;
                if (variant_index != variant_value.variant_index) return false;
                if (variant_pattern.bindings.len != variant_value.payloads.len) return false;

                for (variant_pattern.bindings, variant_value.payloads) |binding, payload| {
                    switch (binding) {
                        .ident => |ident| try frame.bind(self.gpa, ident.name, payload),
                        .wildcard => {},
                    }
                }

                return true;
            },
        }
    }

    fn makeOption(self: *Interpreter, value: ?Value) Allocator.Error!Value {
        if (value) |some_value| {
            const payloads = try self.value_alloc.alloc(Value, 1);
            payloads[0] = some_value;
            return .{ .enum_variant = .{
                .decl_index = self.stdlib.option_decl_index,
                .variant_index = 0,
                .payloads = payloads,
            } };
        }
        return .{ .enum_variant = .{
            .decl_index = self.stdlib.option_decl_index,
            .variant_index = 1,
            .payloads = &.{},
        } };
    }

    fn makeResultOkI64(self: *Interpreter, value: i64) Allocator.Error!Value {
        const payloads = try self.value_alloc.alloc(Value, 1);
        payloads[0] = .{ .int = value };
        return .{ .enum_variant = .{
            .decl_index = self.stdlib.result_decl_index,
            .variant_index = 0,
            .payloads = payloads,
        } };
    }

    fn makeResultOkF64(self: *Interpreter, value: f64) Allocator.Error!Value {
        const payloads = try self.value_alloc.alloc(Value, 1);
        payloads[0] = .{ .float = value };
        return .{ .enum_variant = .{
            .decl_index = self.stdlib.result_decl_index,
            .variant_index = 0,
            .payloads = payloads,
        } };
    }

    fn floatToIntResult(self: *Interpreter, value: f64) Allocator.Error!Value {
        if (std.math.isNan(value)) return self.makeResultErrNumError(0);
        if (value >= @as(f64, 9223372036854775808.0)) return self.makeResultErrNumError(1);
        if (value < @as(f64, -9223372036854775808.0)) return self.makeResultErrNumError(2);
        return self.makeResultOkI64(@intFromFloat(@trunc(value)));
    }

    fn makeResultErrNumError(self: *Interpreter, variant_index: u32) Allocator.Error!Value {
        const num_value = Value{ .enum_variant = .{
            .decl_index = self.stdlib.num_error_decl_index,
            .variant_index = variant_index,
            .payloads = &.{},
        } };
        const payloads = try self.value_alloc.alloc(Value, 1);
        payloads[0] = num_value;
        return .{ .enum_variant = .{
            .decl_index = self.stdlib.result_decl_index,
            .variant_index = 1,
            .payloads = payloads,
        } };
    }

    fn makeResultOkUnit(self: *Interpreter) Allocator.Error!Value {
        const payloads = try self.value_alloc.alloc(Value, 1);
        payloads[0] = .unit;
        return .{ .enum_variant = .{
            .decl_index = self.stdlib.result_decl_index,
            .variant_index = 0,
            .payloads = payloads,
        } };
    }

    fn makeResultErrFsError(self: *Interpreter, variant_index: u32) Allocator.Error!Value {
        const fs_value = Value{ .enum_variant = .{
            .decl_index = self.stdlib.fs_error_decl_index,
            .variant_index = variant_index,
            .payloads = &.{},
        } };
        const payloads = try self.value_alloc.alloc(Value, 1);
        payloads[0] = fs_value;
        return .{ .enum_variant = .{
            .decl_index = self.stdlib.result_decl_index,
            .variant_index = 1,
            .payloads = payloads,
        } };
    }

    fn collectionBuiltinTypeArgs(self: *Interpreter, call_expr_ptr: *const ast.Expr) Allocator.Error![]const *const type_check.Type {
        const inst = self.check_result.builtin_call_instantiations.get(call_expr_ptr) orelse return &.{};
        return self.substituteTypeArgs(inst.type_args);
    }

    fn substituteTypeArgs(self: *Interpreter, type_args: []const *const type_check.Type) Allocator.Error![]const *const type_check.Type {
        const active_decl = self.active_fn_decl_index orelse return type_args;
        var out = try self.value_alloc.alloc(*const type_check.Type, type_args.len);
        for (type_args, 0..) |arg, i| {
            out[i] = try type_check.instantiate(self.value_alloc, .fn_, active_decl, self.active_type_args, arg);
        }
        return out;
    }

    fn substituteType(self: *Interpreter, ty: *const type_check.Type) Allocator.Error!*const type_check.Type {
        const active_decl = self.active_fn_decl_index orelse return ty;
        return type_check.instantiate(self.value_alloc, .fn_, active_decl, self.active_type_args, ty);
    }

    fn lookupImplDeclIndex(self: *const Interpreter, trait_decl_index: u32, receiver_type: *const type_check.Type) ?u32 {
        const trait_name = switch (self.module.decls[trait_decl_index]) {
            .trait_ => |decl| decl.name,
            else => return null,
        };
        for (self.module.decls, 0..) |decl, i| {
            const impl_decl = switch (decl) {
                .impl => |node| node,
                else => continue,
            };
            if (!std.mem.eql(u8, impl_decl.trait_name, trait_name)) continue;
            if (self.typeExprMatchesType(impl_decl.type_expr, receiver_type)) return @intCast(i);
        }
        return null;
    }

    fn lookupImplMethod(self: *const Interpreter, impl_decl: *const ast.ImplDecl, method_name: []const u8) ?*const ast.FnDecl {
        _ = self;
        for (impl_decl.methods) |*method| {
            if (std.mem.eql(u8, method.name, method_name)) return method;
        }
        return null;
    }

    fn typeExprMatchesType(self: *const Interpreter, type_expr: ast.TypeExpr, ty: *const type_check.Type) bool {
        return switch (type_expr) {
            .fn_ => false,
            .ident => |ident| self.identTypeExprMatchesType(ident, ty),
        };
    }

    fn identTypeExprMatchesType(self: *const Interpreter, ident: ast.IdentTypeExpr, ty: *const type_check.Type) bool {
        if (std.mem.eql(u8, ident.name, "i64")) return ty.* == .i64_;
        if (std.mem.eql(u8, ident.name, "u64")) return ty.* == .u64_;
        if (std.mem.eql(u8, ident.name, "f64")) return ty.* == .f64_;
        if (std.mem.eql(u8, ident.name, "bool")) return ty.* == .bool_;
        if (std.mem.eql(u8, ident.name, "str")) return ty.* == .str_;
        if (std.mem.eql(u8, ident.name, "unit")) return ty.* == .unit_;
        if (std.mem.eql(u8, ident.name, "allocator")) return ty.* == .allocator_;
        if (std.mem.eql(u8, ident.name, "Vec")) return switch (ty.*) {
            .builtin_vec => |vec_ty| ident.args.len == 1 and self.typeExprMatchesType(ident.args[0], vec_ty.elem),
            else => false,
        };
        if (std.mem.eql(u8, ident.name, "HashMap")) return switch (ty.*) {
            .builtin_hashmap => |map_ty| ident.args.len == 2 and
                self.typeExprMatchesType(ident.args[0], map_ty.key) and
                self.typeExprMatchesType(ident.args[1], map_ty.value),
            else => false,
        };
        return switch (ty.*) {
            .enum_ => |enum_ty| blk: {
                const enum_decl = switch (self.module.decls[enum_ty.decl_index]) {
                    .enum_ => |decl| decl,
                    else => break :blk false,
                };
                if (!std.mem.eql(u8, enum_decl.name, ident.name)) break :blk false;
                if (ident.args.len != enum_ty.type_args.len) break :blk false;
                for (ident.args, enum_ty.type_args) |arg_expr, arg_ty| {
                    if (!self.typeExprMatchesType(arg_expr, arg_ty)) break :blk false;
                }
                break :blk true;
            },
            else => false,
        };
    }

    fn isSyntheticStrHash(self: *const Interpreter, impl_decl: *const ast.ImplDecl, method: *const ast.FnDecl) bool {
        _ = self;
        return impl_decl.synthetic and
            std.mem.eql(u8, impl_decl.trait_name, "Hash") and
            std.mem.eql(u8, method.name, "hash") and
            typeExprIsName(impl_decl.type_expr, "str");
    }
};

fn typeExprIsName(type_expr: ast.TypeExpr, name: []const u8) bool {
    return switch (type_expr) {
        .ident => |ident| ident.args.len == 0 and std.mem.eql(u8, ident.name, name),
        .fn_ => false,
    };
}

fn strHash(bytes: []const u8) u64 {
    var hash: u64 = 14695981039346656037;
    for (bytes) |b| {
        hash ^= b;
        hash *%= 1099511628211;
    }
    return hash;
}

fn valueEqual(lhs: Value, rhs: Value) ?bool {
    return switch (lhs) {
        .int => |a| switch (rhs) {
            .int => |b| a == b,
            else => null,
        },
        .uint => |a| switch (rhs) {
            .uint => |b| a == b,
            else => null,
        },
        .float => |a| switch (rhs) {
            .float => |b| a == b,
            else => null,
        },
        .bool => |a| switch (rhs) {
            .bool => |b| a == b,
            else => null,
        },
        .str => |a| switch (rhs) {
            .str => |b| std.mem.eql(u8, a, b),
            else => null,
        },
        .ptr => null,
        .allocator => |a| switch (rhs) {
            .allocator => |b| a.ptr == b.ptr and a.vtable == b.vtable,
            else => null,
        },
        .enum_variant => |a| switch (rhs) {
            .enum_variant => |b| blk: {
                if (a.decl_index != b.decl_index) break :blk null;
                if (a.variant_index != b.variant_index) break :blk false;
                if (a.payloads.len != b.payloads.len) break :blk false;
                for (a.payloads, b.payloads) |lhs_payload, rhs_payload| {
                    const payload_equal = valueEqual(lhs_payload, rhs_payload) orelse break :blk null;
                    if (!payload_equal) break :blk false;
                }
                break :blk true;
            },
            else => null,
        },
        .vec, .hashmap, .closure => null,
        .unit => null,
    };
}

fn keyKindFromType(ty: *const type_check.Type) HashMapKeyKind {
    return switch (ty.*) {
        .i64_ => .i64_,
        .u64_ => .u64_,
        .str_ => .str_,
        else => unreachable,
    };
}

fn hashMapKeyMatches(kind: HashMapKeyKind, value: Value) bool {
    return switch (kind) {
        .i64_ => value == .int,
        .u64_ => value == .uint,
        .str_ => value == .str,
    };
}

fn hashMapKeysEqual(a: Value, b: Value) bool {
    return switch (a) {
        .int => |x| b == .int and x == b.int,
        .uint => |x| b == .uint and x == b.uint,
        .str => |x| b == .str and std.mem.eql(u8, x, b.str),
        else => false,
    };
}

fn indexOfBytes(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0) return 0;
    if (needle.len > haystack.len) return null;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.mem.eql(u8, haystack[i .. i + needle.len], needle)) return i;
    }
    return null;
}

const Utf8Decode = struct {
    codepoint: i64,
    width: usize,
};

fn isUtf8Continuation(byte: u8) bool {
    return (byte & 0xC0) == 0x80;
}

fn decodeUtf8At(bytes: []const u8, byte_idx: i64) ?Utf8Decode {
    if (byte_idx < 0) return null;
    const i: usize = @intCast(byte_idx);
    if (i >= bytes.len) return null;

    const b0 = bytes[i];
    if (b0 <= 0x7F) {
        return .{ .codepoint = @intCast(b0), .width = 1 };
    }

    if ((b0 & 0xE0) == 0xC0) {
        if (bytes.len - i < 2) return null;
        const b1 = bytes[i + 1];
        if (!isUtf8Continuation(b1)) return null;
        const codepoint: u32 = (@as(u32, b0 & 0x1F) << 6) | @as(u32, b1 & 0x3F);
        if (codepoint < 0x80) return null;
        return .{ .codepoint = @intCast(codepoint), .width = 2 };
    }

    if ((b0 & 0xF0) == 0xE0) {
        if (bytes.len - i < 3) return null;
        const b1 = bytes[i + 1];
        const b2 = bytes[i + 2];
        if (!isUtf8Continuation(b1) or !isUtf8Continuation(b2)) return null;
        const codepoint: u32 =
            (@as(u32, b0 & 0x0F) << 12) | (@as(u32, b1 & 0x3F) << 6) | @as(u32, b2 & 0x3F);
        if (codepoint < 0x800 or (codepoint >= 0xD800 and codepoint <= 0xDFFF)) return null;
        return .{ .codepoint = @intCast(codepoint), .width = 3 };
    }

    if ((b0 & 0xF8) == 0xF0) {
        if (bytes.len - i < 4) return null;
        const b1 = bytes[i + 1];
        const b2 = bytes[i + 2];
        const b3 = bytes[i + 3];
        if (!isUtf8Continuation(b1) or !isUtf8Continuation(b2) or !isUtf8Continuation(b3)) return null;
        const codepoint: u32 =
            (@as(u32, b0 & 0x07) << 18) | (@as(u32, b1 & 0x3F) << 12) | (@as(u32, b2 & 0x3F) << 6) | @as(u32, b3 & 0x3F);
        if (codepoint < 0x10000 or codepoint > 0x10FFFF) return null;
        return .{ .codepoint = @intCast(codepoint), .width = 4 };
    }

    return null;
}

fn utf8CodepointCount(bytes: []const u8) ?i64 {
    var i: usize = 0;
    var count: i64 = 0;
    while (i < bytes.len) {
        const decoded = decodeUtf8At(bytes, @intCast(i)) orelse return null;
        i += decoded.width;
        count += 1;
    }
    return count;
}

const ParseIntResult = union(enum) {
    ok: i64,
    err: u32,
};

const ParseFloatResult = union(enum) {
    ok: f64,
    err: u32,
};

fn parseStrictI64(bytes: []const u8) ParseIntResult {
    if (bytes.len == 0) return .{ .err = 0 };

    var i: usize = 0;
    var negative = false;
    if (bytes[0] == '-' or bytes[0] == '+') {
        negative = bytes[0] == '-';
        i = 1;
        if (i == bytes.len) return .{ .err = 0 };
    }

    const positive_limit: u64 = @intCast(std.math.maxInt(i64));
    const limit = if (negative) positive_limit + 1 else positive_limit;
    var acc: u64 = 0;
    while (i < bytes.len) : (i += 1) {
        const b = bytes[i];
        if (b < '0' or b > '9') return .{ .err = 0 };
        const digit: u64 = @intCast(b - '0');
        if (acc > (limit - digit) / 10) return .{ .err = if (negative) 2 else 1 };
        acc = acc * 10 + digit;
    }

    if (negative) {
        if (acc == limit) return .{ .ok = std.math.minInt(i64) };
        return .{ .ok = -@as(i64, @intCast(acc)) };
    }
    return .{ .ok = @intCast(acc) };
}

fn parseStrictF64(bytes: []const u8) ParseFloatResult {
    if (bytes.len == 0) return .{ .err = 0 };

    var i: usize = 0;
    var negative = false;
    if (bytes[0] == '-' or bytes[0] == '+') {
        negative = bytes[0] == '-';
        i = 1;
        if (i == bytes.len) return .{ .err = 0 };
    }

    var int_digits: usize = 0;
    var mantissa_nonzero = false;
    while (i < bytes.len and isAsciiDigit(bytes[i])) : (i += 1) {
        int_digits += 1;
        mantissa_nonzero = mantissa_nonzero or bytes[i] != '0';
    }
    if (int_digits == 0) return .{ .err = 0 };

    if (i < bytes.len and bytes[i] == '.') {
        i += 1;
        const frac_start = i;
        while (i < bytes.len and isAsciiDigit(bytes[i])) : (i += 1) {
            mantissa_nonzero = mantissa_nonzero or bytes[i] != '0';
        }
        if (i == frac_start) return .{ .err = 0 };
    }

    var has_negative_exponent = false;
    if (i < bytes.len and (bytes[i] == 'e' or bytes[i] == 'E')) {
        i += 1;
        if (i < bytes.len and (bytes[i] == '+' or bytes[i] == '-')) {
            has_negative_exponent = bytes[i] == '-';
            i += 1;
        }
        const exp_start = i;
        while (i < bytes.len and isAsciiDigit(bytes[i])) : (i += 1) {}
        if (i == exp_start) return .{ .err = 0 };
    }

    if (i != bytes.len) return .{ .err = 0 };
    const value = std.fmt.parseFloat(f64, bytes) catch return .{ .err = 0 };
    if (std.math.isNan(value)) return .{ .err = 0 };
    if (!std.math.isFinite(value)) return .{ .err = if (negative) 2 else 1 };
    if (value == 0.0 and mantissa_nonzero and has_negative_exponent) return .{ .err = 2 };
    return .{ .ok = value };
}

fn isAsciiDigit(b: u8) bool {
    return b >= '0' and b <= '9';
}

fn fsErrorTag(err: anyerror) u32 {
    return switch (err) {
        error.FileNotFound => 0,
        error.AccessDenied, error.PermissionDenied => 1,
        error.IsDir => 2,
        error.NotDir => 3,
        error.NameTooLong => 4,
        error.OutOfMemory, error.SystemResources => 5,
        error.InputOutput => 6,
        error.ProcessFdQuotaExceeded => 7,
        error.SystemFdQuotaExceeded => 8,
        error.SymLinkLoop => 9,
        error.NoSpaceLeft => 10,
        error.DeviceBusy => 11,
        error.FileTooBig => 12,
        error.NoDevice => 13,
        error.PathAlreadyExists => 14,
        else => 15,
    };
}

fn exitCodeFromTerm(term: std.process.Child.Term) i64 {
    return switch (term) {
        .exited => |code| @intCast(code),
        .signal => |signal| 128 + @as(i64, @intFromEnum(signal)),
        else => -1,
    };
}

fn exprSpan(expr: *const ast.Expr) Span {
    return switch (expr.*) {
        .int_lit => |n| n.span,
        .float_lit => |n| n.span,
        .bool_lit => |n| n.span,
        .str_lit => |n| n.span,
        .ident => |n| n.span,
        .result_ref => |n| n.span,
        .lambda => |n| n.span,
        .binary => |n| n.span,
        .unary => |n| n.span,
        .call => |n| n.span,
        .qualified_call => |n| n.span,
        .variant_ctor => |n| n.span,
        .match_ => |n| n.span,
    };
}

/// Locates `main()` (arity 0, return i64), evaluates it, returns the i64.
/// `module` and any AST data borrowed by it must remain valid for the call.
pub fn run(gpa: Allocator, module: *const ast.Module, check_result: *const type_check.StaticCheckResult) anyerror!RunResult {
    return runWithIo(.failing, gpa, module, check_result);
}

pub fn runWithIo(
    io: Io,
    gpa: Allocator,
    module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,
) anyerror!RunResult {
    const value_arena = try gpa.create(std.heap.ArenaAllocator);
    defer gpa.destroy(value_arena);
    value_arena.* = std.heap.ArenaAllocator.init(gpa);
    defer value_arena.deinit();

    var interp: Interpreter = .{
        .gpa = gpa,
        .value_alloc = value_arena.allocator(),
        .module = module,
        .check_result = check_result,
        .io = io,
        .stdlib = findStdlibIndices(module),
    };

    const main_info = interp.lookupFn("main") orelse {
        return .{ .runtime_error = .{
            .kind = .main_missing,
            .span = .{ .span = .{ .start = 0, .end = 0 }, .file = 0 },
        } };
    };
    const main_decl = main_info.decl;

    const main_returns_i64 = switch (main_decl.return_type) {
        .ident => |ty| std.mem.eql(u8, ty.name, "i64") and ty.args.len == 0,
        .fn_ => false,
    };
    if (main_decl.params.len != 0 or
        main_decl.type_params.len != 0 or
        !main_returns_i64)
    {
        return .{ .runtime_error = .{
            .kind = .main_signature_invalid,
            .span = .{ .span = main_decl.span, .file = 0 },
        } };
    }

    const outcome = try interp.callFunction(main_decl, main_info.decl_index, &[_]Value{}, main_decl.span);
    return switch (outcome) {
        .err => |e| .{ .runtime_error = e },
        .returning => unreachable, // callFunction unwraps `returning`
        .value => |v| switch (v) {
            .int => |n| .{ .ok = n },
            else => .{ .runtime_error = .{
                .kind = .main_signature_invalid,
                .span = .{ .span = main_decl.span, .file = 0 },
            } },
        },
    };
}

fn findStdlibIndices(module: *const ast.Module) StdlibIndices {
    var result_decl_index: ?u32 = null;
    var fs_error_decl_index: ?u32 = null;
    var option_decl_index: ?u32 = null;
    var num_error_decl_index: ?u32 = null;
    for (module.decls, 0..) |decl, i| {
        switch (decl) {
            .enum_ => |enum_decl| {
                if (!enum_decl.synthetic) continue;
                if (std.mem.eql(u8, enum_decl.name, "Result")) result_decl_index = @intCast(i);
                if (std.mem.eql(u8, enum_decl.name, "FsError")) fs_error_decl_index = @intCast(i);
                if (std.mem.eql(u8, enum_decl.name, "Option")) option_decl_index = @intCast(i);
                if (std.mem.eql(u8, enum_decl.name, "NumError")) num_error_decl_index = @intCast(i);
            },
            .fn_, .extern_fn, .trait_, .impl, .import => {},
        }
    }
    return .{
        .result_decl_index = result_decl_index orelse unreachable,
        .fs_error_decl_index = fs_error_decl_index orelse unreachable,
        .option_decl_index = option_decl_index orelse unreachable,
        .num_error_decl_index = num_error_decl_index orelse unreachable,
    };
}
