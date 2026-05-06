const std = @import("std");
const ast = @import("ast.zig");
const builtins = @import("builtins.zig");
const codegen_error = @import("codegen_error.zig");
const effect_check = @import("effect_check.zig");
const import_driver = @import("import_driver.zig");
const type_check = @import("type_check.zig");
const Span = @import("token.zig").Span;

const Allocator = std.mem.Allocator;
const Type = type_check.Type;

pub const CodegenErrorKind = codegen_error.CodegenErrorKind;
pub const CodegenError = codegen_error.CodegenError;

var last_error: ?CodegenError = null;

pub fn lastError() ?CodegenError {
    return last_error;
}

pub fn compile(
    gpa: Allocator,
    files: []const import_driver.ParsedFile,
    module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,
    output_path: []const u8,
) !void {
    last_error = null;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();

    var cg = try Codegen.init(gpa, arena_state.allocator(), files, module, check_result);
    try cg.compileModule(output_path);
}

const TypeUse = enum {
    value,
    return_,
};

const TypeParamContext = struct {
    decl_index: u32,
    names: []const ast.Ident,
    args: []const *const Type,
    self_type: ?*const Type = null,
};

const Binding = struct {
    name: []const u8,
    ty: *const Type,
    c_name: []const u8,
};

const DeferEntry = struct {
    expr: *const ast.Expr,
    binding_mark: u32,
};

const FnInfo = struct {
    decl_index: u32,
    decl: *const ast.FnDecl,
    param_types: []const *const Type,
    return_type: *const Type,
    symbol: []const u8,
};

const ExternInfo = struct {
    decl_index: u32,
    decl: *const ast.ExternFnDecl,
    param_types: []const *const Type,
    return_type: *const Type,
    symbol: []const u8,
};

const VariantLayout = struct {
    payload_types: []const *const Type,
    payload_offsets: []const u32,
};

const EnumLayout = struct {
    ty: *const Type,
    name: []const u8,
    payload_words: u32,
    variants: []const VariantLayout,
};

const TypeCacheEntry = struct {
    ty: *const Type,
    layout: EnumLayout,
};

const EnumKey = struct {
    decl_index: u32,
    type_args: []const *const Type,
};

const FnKey = struct {
    decl_index: u32,
    type_args: []const *const Type,
};

const FnInstantiation = struct {
    key: FnKey,
    info: FnInfo,
};

const ImplKey = struct {
    impl_decl_index: u32,
    method_name: []const u8,
    type_args: []const *const Type,
};

const ImplInstantiation = struct {
    key: ImplKey,
    info: FnInfo,
};

const ExprValue = struct {
    code: []const u8,
    ty: *const Type,
};

const FunctionBody = struct {
    symbol: []const u8,
    code: []const u8,
};

const LambdaEnvDef = struct {
    name: []const u8,
    code: []const u8,
};

const StringLiteral = struct {
    bytes: []const u8,
};

const BlockResult = struct {
    terminated: bool,
};

const max_instantiation_depth: usize = 64;

const Codegen = struct {
    gpa: Allocator,
    arena: Allocator,
    files: []const import_driver.ParsedFile,
    ast_module: *const ast.Module,
    check_result: *const type_check.StaticCheckResult,

    i64_type: *const Type,
    u64_type: *const Type,
    f64_type: *const Type,
    bool_type: *const Type,
    str_type: *const Type,
    ptr_type: *const Type,
    allocator_type: *const Type,
    unit_type: *const Type,
    err_type: *const Type,

    writer: ?*std.Io.Writer = null,
    indent: usize = 0,
    current_return_type: ?*const Type = null,
    pending_ensures: []const ast.ContractClause = &.{},
    result_slot: ?Binding = null,
    use_arg_snapshots: bool = false,
    bindings: std.ArrayList(Binding) = .empty,
    arg_snapshots: std.ArrayList(Binding) = .empty,
    defer_stack: std.ArrayListUnmanaged(DeferEntry) = .empty,
    fn_table: std.StringHashMap(FnInfo),
    extern_table: std.StringHashMap(ExternInfo),
    fn_table_generic: std.ArrayList(FnInstantiation) = .empty,
    impl_table: std.ArrayList(ImplInstantiation) = .empty,
    type_cache: std.ArrayList(TypeCacheEntry) = .empty,
    in_flight_enums: std.ArrayList(EnumKey) = .empty,
    in_flight_fns: std.ArrayList(FnKey) = .empty,
    in_flight_impls: std.ArrayList(ImplKey) = .empty,
    active_fn_decl_index: ?u32 = null,
    active_type_args: []const *const Type = &.{},
    current_decl: ?*const ast.FnDecl = null,
    current_decl_index: ?u32 = null,
    string_literals: std.ArrayList(StringLiteral) = .empty,
    bodies: std.ArrayList(FunctionBody) = .empty,
    lambda_env_defs: std.ArrayList(LambdaEnvDef) = .empty,
    lambda_counter: u32 = 0,
    temp_index: u32 = 0,

    fn init(
        gpa: Allocator,
        arena: Allocator,
        files: []const import_driver.ParsedFile,
        ast_module: *const ast.Module,
        check_result: *const type_check.StaticCheckResult,
    ) !Codegen {
        var cg = Codegen{
            .gpa = gpa,
            .arena = arena,
            .files = files,
            .ast_module = ast_module,
            .check_result = check_result,
            .i64_type = undefined,
            .u64_type = undefined,
            .f64_type = undefined,
            .bool_type = undefined,
            .str_type = undefined,
            .ptr_type = undefined,
            .allocator_type = undefined,
            .unit_type = undefined,
            .err_type = undefined,
            .fn_table = std.StringHashMap(FnInfo).init(arena),
            .extern_table = std.StringHashMap(ExternInfo).init(arena),
        };
        cg.i64_type = try cg.allocType(.i64_);
        cg.u64_type = try cg.allocType(.u64_);
        cg.f64_type = try cg.allocType(.f64_);
        cg.bool_type = try cg.allocType(.bool_);
        cg.str_type = try cg.allocType(.str_);
        cg.ptr_type = try cg.allocType(.ptr_);
        cg.allocator_type = try cg.allocType(.allocator_);
        cg.unit_type = try cg.allocType(.unit_);
        cg.err_type = try cg.allocType(.err_);
        return cg;
    }

    fn compileModule(self: *Codegen, output_path: []const u8) !void {
        try self.declareUserFns();
        try self.materializeKnownEnumLayouts();

        for (self.ast_module.decls) |*decl| {
            switch (decl.*) {
                .fn_ => |*fn_decl| {
                    if (fn_decl.type_params.len != 0) continue;
                    try self.lowerFn(fn_decl);
                },
                .impl => |*impl_decl| {
                    for (impl_decl.methods) |*method| {
                        if (method.type_params.len != 0) continue;
                        const impl_index = self.findImplDeclIndex(impl_decl) orelse unreachable;
                        _ = try self.instantiateImplMethod(@intCast(impl_index), method.name, &.{});
                    }
                },
                .extern_fn, .enum_, .trait_, .import => {},
            }
        }

        var out: std.Io.Writer.Allocating = .init(self.gpa);
        defer out.deinit();
        try self.writeFinalC(&out.writer);
        const bytes = try out.toOwnedSlice();
        defer self.gpa.free(bytes);
        try self.writeOutputFile(output_path, bytes);
        try self.emitLinkSidecar(output_path);
    }

    fn declareUserFns(self: *Codegen) !void {
        for (self.ast_module.decls) |*decl| {
            switch (decl.*) {
                .extern_fn => |*extern_decl| {
                    var param_types = try self.arena.alloc(*const Type, extern_decl.params.len);
                    for (extern_decl.params, 0..) |param, i| {
                        param_types[i] = try self.resolveTypeExpr(param.type_ann, null);
                    }
                    const return_type = try self.resolveTypeExpr(extern_decl.return_type, null);
                    try self.extern_table.put(extern_decl.name, .{
                        .decl_index = @intCast(self.findExternDeclIndex(extern_decl) orelse unreachable),
                        .decl = extern_decl,
                        .param_types = param_types,
                        .return_type = return_type,
                        .symbol = extern_decl.name,
                    });
                    continue;
                },
                else => {},
            }
            const fn_decl = switch (decl.*) {
                .fn_ => |*f| f,
                .enum_, .trait_, .impl, .import => continue,
                .extern_fn => unreachable,
            };
            if (fn_decl.type_params.len != 0) continue;

            var param_types = try self.arena.alloc(*const Type, fn_decl.params.len);
            for (fn_decl.params, 0..) |param, i| {
                param_types[i] = try self.resolveTypeExpr(param.type_ann, null);
                _ = try self.cType(param_types[i], .value);
            }
            const return_type = try self.resolveTypeExpr(fn_decl.return_type, null);
            _ = try self.cType(return_type, .return_);
            const symbol = try self.mangleFnName(fn_decl.name, &.{});
            try self.fn_table.put(fn_decl.name, .{
                .decl_index = @intCast(self.findFnDeclIndex(fn_decl) orelse unreachable),
                .decl = fn_decl,
                .param_types = param_types,
                .return_type = return_type,
                .symbol = symbol,
            });
        }
    }

    fn materializeKnownEnumLayouts(self: *Codegen) !void {
        for (self.check_result.enum_instantiation_sites.items) |site| {
            var args = try self.arena.alloc(*const Type, site.type_args.len);
            for (site.type_args, 0..) |arg, i| args[i] = try self.substitute(arg);
            var concrete = true;
            for (args) |arg| {
                if (containsTypeParam(arg)) concrete = false;
            }
            if (!concrete) continue;
            const ty = try self.allocEnumType(site.enum_decl_index, args);
            _ = try self.layoutEnum(ty);
        }
    }

    fn lowerFn(self: *Codegen, decl: *const ast.FnDecl) !void {
        const info = self.fn_table.get(decl.name) orelse unreachable;
        try self.lowerFnWithInfo(decl, info);
    }

    fn lowerFnWithInfo(self: *Codegen, decl: *const ast.FnDecl, fn_info: FnInfo) !void {
        var body: std.Io.Writer.Allocating = .init(self.arena);
        const saved_writer = self.writer;
        const saved_indent = self.indent;
        self.writer = &body.writer;
        self.indent = 0;
        defer {
            self.writer = saved_writer;
            self.indent = saved_indent;
        }

        self.current_decl = decl;
        self.current_decl_index = fn_info.decl_index;
        self.current_return_type = fn_info.return_type;
        self.pending_ensures = decl.contracts;
        self.result_slot = null;
        self.bindings.clearRetainingCapacity();
        self.arg_snapshots.clearRetainingCapacity();
        self.defer_stack.clearRetainingCapacity();

        try self.writeFnSignature(fn_info, true);
        try self.w().writeAll(" {\n");
        self.indent += 1;

        var local_index: u32 = 0;
        for (decl.params, fn_info.param_types) |param, param_ty| {
            if (isUnit(param_ty)) continue;
            const param_name = try self.paramCName(param.name, local_index);
            local_index += 1;
            const snap_name = try self.tempName("arg");
            try self.line("{s} {s} = {s};", .{ try self.cType(param_ty, .value), snap_name, param_name });
            try self.bindings.append(self.arena, .{ .name = param.name, .ty = param_ty, .c_name = param_name });
            try self.arg_snapshots.append(self.arena, .{ .name = param.name, .ty = param_ty, .c_name = snap_name });
        }

        for (decl.contracts, 0..) |clause, i| {
            if (clause.kind != .requires_) continue;
            const previous = self.use_arg_snapshots;
            self.use_arg_snapshots = true;
            const cond = try self.lowerExpr(clause.expr);
            self.use_arg_snapshots = previous;
            try self.emitContractCheck(cond.code, 0, exprSpan(clause.expr), "req", @intCast(i));
        }

        const result = try self.lowerBlock(decl.body);
        if (!result.terminated) {
            if (isUnit(fn_info.return_type)) {
                try self.line("return;", .{});
            } else {
                try self.line("__builtin_unreachable();", .{});
            }
        }

        self.indent -= 1;
        try self.w().writeAll("}\n\n");

        const code = try body.toOwnedSlice();
        try self.bodies.append(self.arena, .{ .symbol = fn_info.symbol, .code = code });

        self.current_decl = null;
        self.current_decl_index = null;
        self.current_return_type = null;
        self.pending_ensures = &.{};
        self.result_slot = null;
        self.use_arg_snapshots = false;
        self.bindings.clearRetainingCapacity();
        self.arg_snapshots.clearRetainingCapacity();
        self.defer_stack.clearRetainingCapacity();
    }

    fn lowerBlock(self: *Codegen, block: ast.Block) anyerror!BlockResult {
        const mark = self.bindings.items.len;
        defer self.bindings.shrinkRetainingCapacity(mark);
        const defer_mark = self.defer_stack.items.len;
        defer self.defer_stack.shrinkRetainingCapacity(defer_mark);

        for (block.stmts) |stmt| {
            const result = try self.lowerStmt(stmt);
            if (result.terminated) return result;
        }

        try self.lowerDefersFrom(defer_mark);
        return .{ .terminated = false };
    }

    fn lowerStmt(self: *Codegen, stmt: ast.Stmt) !BlockResult {
        switch (stmt) {
            .let_ => |node| {
                const value = try self.lowerExpr(node.value);
                const ty = try self.substitute(self.check_result.typeOf(node.value) orelse self.err_type);
                if (!isUnit(ty)) {
                    const name = try self.localCName(node.name);
                    try self.line("{s} {s} = {s};", .{ try self.cType(ty, .value), name, value.code });
                    try self.bindings.append(self.arena, .{ .name = node.name, .ty = ty, .c_name = name });
                }
                return .{ .terminated = false };
            },
            .assign => |node| {
                const slot = self.lookupLive(node.target) orelse unreachable;
                const value = try self.lowerExpr(node.value);
                if (!isUnit(slot.ty)) try self.line("{s} = {s};", .{ slot.c_name, value.code });
                return .{ .terminated = false };
            },
            .return_ => |node| {
                try self.lowerReturn(node);
                return .{ .terminated = true };
            },
            .defer_ => |node| {
                try self.defer_stack.append(self.arena, .{
                    .expr = node.expr,
                    .binding_mark = @intCast(self.bindings.items.len),
                });
                return .{ .terminated = false };
            },
            .if_ => |node| return try self.lowerIf(node),
            .while_ => |node| {
                try self.lowerWhile(node);
                return .{ .terminated = false };
            },
            .expr => |node| {
                try self.discardExpr(try self.lowerExpr(node.expr));
                return .{ .terminated = false };
            },
        }
    }

    fn lowerReturn(self: *Codegen, node: ast.ReturnStmt) !void {
        const return_type = self.current_return_type orelse unreachable;
        try self.line("{{", .{});
        self.indent += 1;
        var ret_code: []const u8 = "";
        if (!isUnit(return_type)) {
            const value = try self.lowerExpr(node.value);
            const ret_name = try self.tempName("ret");
            try self.line("{s} {s} = {s};", .{ try self.cType(return_type, .value), ret_name, value.code });
            ret_code = ret_name;
        } else {
            try self.discardExpr(try self.lowerExpr(node.value));
        }

        const previous_result = self.result_slot;
        const previous_snapshots = self.use_arg_snapshots;
        if (self.pending_ensures.len != 0) {
            // Run ensures for every explicit return, including unit-returning fns.
            // Unit functions still bind a `result` slot so contract predicates that
            // reference `result` (rare but legal) typecheck. The interpreter and LLVM
            // backend both run ensures unconditionally on explicit returns.
            if (!isUnit(return_type)) {
                try self.line("{s} result = {s};", .{ try self.cType(return_type, .value), ret_code });
                self.result_slot = .{ .name = "result", .ty = return_type, .c_name = "result" };
            } else {
                self.result_slot = .{ .name = "result", .ty = return_type, .c_name = "(void)0" };
            }
            self.use_arg_snapshots = true;
            for (self.pending_ensures, 0..) |clause, i| {
                if (clause.kind != .ensures_) continue;
                const cond = try self.lowerExpr(clause.expr);
                try self.emitContractCheck(cond.code, 1, exprSpan(clause.expr), "ens", @intCast(i));
            }
        }
        self.result_slot = previous_result;
        self.use_arg_snapshots = previous_snapshots;

        try self.lowerDefersFrom(0);
        if (isUnit(return_type)) {
            try self.line("return;", .{});
        } else {
            try self.line("return {s};", .{ret_code});
        }
        self.indent -= 1;
        try self.line("}}", .{});
    }

    fn lowerDefersFrom(self: *Codegen, start: usize) !void {
        var i = self.defer_stack.items.len;
        while (i > start) {
            i -= 1;
            const entry = self.defer_stack.items[i];
            const saved_len = self.bindings.items.len;
            self.bindings.items.len = entry.binding_mark;
            try self.discardExpr(try self.lowerExpr(entry.expr));
            self.bindings.items.len = saved_len;
        }
    }

    fn lowerIf(self: *Codegen, node: ast.IfStmt) !BlockResult {
        const cond = try self.lowerExpr(node.cond);
        try self.line("if ({s}) {{", .{cond.code});
        self.indent += 1;
        const then_result = try self.lowerBlock(node.then_block);
        self.indent -= 1;
        try self.line("}}", .{});

        var else_terminated = false;
        if (node.else_branch) |branch| {
            try self.line("else {{", .{});
            self.indent += 1;
            const else_result = switch (branch) {
                .block => |block| try self.lowerBlock(block),
                .if_ => |nested| try self.lowerIf(nested.*),
            };
            else_terminated = else_result.terminated;
            self.indent -= 1;
            try self.line("}}", .{});
        }
        return .{ .terminated = then_result.terminated and node.else_branch != null and else_terminated };
    }

    fn lowerWhile(self: *Codegen, node: ast.WhileStmt) !void {
        try self.line("while (1) {{", .{});
        self.indent += 1;
        const cond = try self.lowerExpr(node.cond);
        try self.line("if (!({s})) break;", .{cond.code});
        try self.line("{{", .{});
        self.indent += 1;
        _ = try self.lowerBlock(node.body);
        self.indent -= 1;
        try self.line("}}", .{});
        self.indent -= 1;
        try self.line("}}", .{});
    }

    fn lowerExpr(self: *Codegen, expr: *const ast.Expr) anyerror!ExprValue {
        return switch (expr.*) {
            .int_lit => |node| blk: {
                if (node.is_unsigned) {
                    break :blk .{
                        .code = try std.fmt.allocPrint(self.arena, "UINT64_C({d})", .{node.value}),
                        .ty = self.u64_type,
                    };
                }
                break :blk .{
                    .code = try std.fmt.allocPrint(self.arena, "INT64_C({d})", .{node.value}),
                    .ty = self.i64_type,
                };
            },
            .float_lit => |node| .{ .code = try self.floatLiteralCode(node.value), .ty = self.f64_type },
            .bool_lit => |node| .{ .code = if (node.value) "1" else "0", .ty = self.bool_type },
            .str_lit => |node| try self.lowerStrLiteral(node.value),
            .ident => |node| try self.lowerIdent(node.name),
            .result_ref => try self.lowerResultRef(),
            .lambda => |node| try self.lowerLambda(expr, node),
            .binary => |node| try self.lowerBinary(node),
            .unary => |node| try self.lowerUnary(node),
            .call => |node| try self.lowerCall(expr, node),
            .qualified_call => |node| try self.lowerQualifiedCall(expr, node),
            .variant_ctor => |node| try self.lowerVariantCtor(expr, node),
            .match_ => |node| try self.lowerMatch(expr, node),
        };
    }

    fn lowerLambda(self: *Codegen, expr: *const ast.Expr, node: ast.LambdaExpr) !ExprValue {
        const info = self.check_result.lambda_construction.get(expr) orelse unreachable;
        const fn_ty = switch (info.fn_type.*) {
            .fn_ => |fn_ty| fn_ty,
            else => unreachable,
        };
        const id = self.lambda_counter;
        self.lambda_counter += 1;
        const symbol = try std.fmt.allocPrint(self.arena, "sq_lambda_{d}", .{id});
        const env_name = try std.fmt.allocPrint(self.arena, "SquidLambdaEnv_{d}", .{id});

        try self.emitLambdaEnvDef(env_name, info.captures);
        try self.emitLambdaThunk(symbol, env_name, node, fn_ty, info.captures);

        if (info.captures.len == 0) {
            return .{
                .code = try std.fmt.allocPrint(self.arena, "(SquidClosure){{ (void (*)()){s}, NULL }}", .{symbol}),
                .ty = info.fn_type,
            };
        }

        const allocator_binding = self.findAllocatorForLambda(info.captures) orelse {
            return self.fail(.{ .builtin_not_supported = .{ .name = "lambda_allocator", .span = self.fileSpanForCurrentDecl(node.span) } });
        };
        const env_var = try self.tempName("lambda_env");
        try self.line("{s}* {s} = ({s}*){s}->alloc((int64_t)sizeof({s}));", .{ env_name, env_var, env_name, allocator_binding.c_name, env_name });
        try self.line("if ({s} == NULL) squid_alloc_failed({d}, {d});", .{ env_var, node.span.start, node.span.end });
        for (info.captures, 0..) |capture, i| {
            const captured = self.lookupLive(capture.name) orelse unreachable;
            try self.line("{s}->f_{d} = {s};", .{ env_var, i, captured.c_name });
        }
        const closure_var = try self.tempName("closure");
        try self.line("SquidClosure {s} = (SquidClosure){{ (void (*)()){s}, {s} }};", .{ closure_var, symbol, env_var });
        return .{ .code = closure_var, .ty = info.fn_type };
    }

    fn emitLambdaEnvDef(self: *Codegen, env_name: []const u8, captures: []const type_check.LambdaCapture) !void {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        try out.writer.print("typedef struct {s} {{\n", .{env_name});
        if (captures.len == 0) {
            try out.writer.writeAll("    int8_t _unused;\n");
        } else {
            for (captures, 0..) |capture, i| {
                try out.writer.print("    {s} f_{d};\n", .{ try self.cType(capture.ty, .value), i });
            }
        }
        try out.writer.print("}} {s};\n", .{env_name});
        try self.lambda_env_defs.append(self.arena, .{ .name = env_name, .code = try out.toOwnedSlice() });
    }

    fn emitLambdaThunk(
        self: *Codegen,
        symbol: []const u8,
        env_name: []const u8,
        node: ast.LambdaExpr,
        fn_ty: type_check.FnType,
        captures: []const type_check.LambdaCapture,
    ) !void {
        var body: std.Io.Writer.Allocating = .init(self.arena);
        const saved_writer = self.writer;
        const saved_indent = self.indent;
        const saved_return = self.current_return_type;
        const saved_pending = self.pending_ensures;
        const saved_result = self.result_slot;
        const saved_bindings = self.bindings;
        const saved_arg_snapshots = self.arg_snapshots;
        const saved_defer_stack = self.defer_stack;
        self.writer = &body.writer;
        self.indent = 0;
        self.current_return_type = fn_ty.return_type;
        self.pending_ensures = &.{};
        self.result_slot = null;
        self.bindings = .empty;
        self.arg_snapshots = .empty;
        self.defer_stack = .empty;
        defer {
            self.writer = saved_writer;
            self.indent = saved_indent;
            self.current_return_type = saved_return;
            self.pending_ensures = saved_pending;
            self.result_slot = saved_result;
            self.bindings = saved_bindings;
            self.arg_snapshots = saved_arg_snapshots;
            self.defer_stack = saved_defer_stack;
        }

        try self.w().print("static {s} {s}(void* env_raw", .{ try self.cType(fn_ty.return_type, .return_), symbol });
        for (node.params, fn_ty.params, 0..) |_, param_ty, i| {
            if (isUnit(param_ty)) continue;
            try self.w().print(", {s} lp_{d}", .{ try self.cType(param_ty, .value), i });
        }
        try self.w().writeAll(") {\n");
        self.indent += 1;
        try self.line("{s}* env = ({s}*)env_raw;", .{ env_name, env_name });

        for (captures, 0..) |capture, i| {
            const local = try self.localCName(capture.name);
            try self.line("{s} {s} = env->f_{d};", .{ try self.cType(capture.ty, .value), local, i });
            try self.bindings.append(self.arena, .{ .name = capture.name, .ty = capture.ty, .c_name = local });
        }
        for (node.params, fn_ty.params, 0..) |param, param_ty, i| {
            if (isUnit(param_ty)) continue;
            const local = try std.fmt.allocPrint(self.arena, "lp_{d}", .{i});
            try self.bindings.append(self.arena, .{ .name = param.name, .ty = param_ty, .c_name = local });
        }

        switch (node.body) {
            .expr => |body_expr| {
                if (isUnit(fn_ty.return_type)) {
                    try self.discardExpr(try self.lowerExpr(body_expr));
                    try self.line("return;", .{});
                } else {
                    const value = try self.lowerExpr(body_expr);
                    try self.line("return {s};", .{value.code});
                }
            },
            .block => |block| {
                const result = try self.lowerLambdaBlockBody(block, fn_ty.return_type);
                if (!result.terminated) {
                    if (isUnit(fn_ty.return_type)) try self.line("return;", .{}) else try self.line("__builtin_unreachable();", .{});
                }
            },
        }

        self.indent -= 1;
        try self.w().writeAll("}\n\n");
        try self.bodies.append(self.arena, .{ .symbol = symbol, .code = try body.toOwnedSlice() });
    }

    fn lowerLambdaBlockBody(self: *Codegen, block: ast.BlockArmBody, return_type: *const Type) !BlockResult {
        const scope_mark = self.bindings.items.len;
        defer self.bindings.shrinkRetainingCapacity(scope_mark);
        const defer_mark = self.defer_stack.items.len;
        defer self.defer_stack.shrinkRetainingCapacity(defer_mark);

        for (block.stmts) |stmt| {
            const result = try self.lowerStmt(stmt);
            if (result.terminated) return result;
        }
        if (isUnit(return_type)) {
            try self.discardExpr(try self.lowerExpr(block.value));
            try self.lowerDefersFrom(defer_mark);
            try self.line("return;", .{});
        } else {
            const value = try self.lowerExpr(block.value);
            const ret_name = try self.tempName("lambda_ret");
            try self.line("{s} {s} = {s};", .{ try self.cType(return_type, .value), ret_name, value.code });
            try self.lowerDefersFrom(defer_mark);
            try self.line("return {s};", .{ret_name});
        }
        return .{ .terminated = true };
    }

    fn findAllocatorForLambda(self: *Codegen, captures: []const type_check.LambdaCapture) ?Binding {
        // Reverse-scan kept as fallback for nested-thunk env-alloc sites; see
        // mirror in src/codegen_llvm.zig:findAllocatorForLambda for rationale.
        for (captures) |capture| {
            if (!capture.synthetic) continue;
            if (self.lookupLive(capture.name)) |binding| return binding;
        }
        var i = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            if (type_check.equal(self.bindings.items[i].ty, self.allocator_type)) return self.bindings.items[i];
        }
        return null;
    }

    fn lowerIdent(self: *Codegen, name: []const u8) !ExprValue {
        const binding = self.lookup(name) orelse unreachable;
        return .{ .code = binding.c_name, .ty = binding.ty };
    }

    fn lowerResultRef(self: *Codegen) !ExprValue {
        const binding = self.result_slot orelse unreachable;
        return .{ .code = binding.c_name, .ty = binding.ty };
    }

    fn lowerBinary(self: *Codegen, node: ast.BinaryExpr) !ExprValue {
        if (node.op == .eq or node.op == .neq) {
            const ty = try self.substitute(self.check_result.typeOf(node.lhs) orelse self.err_type);
            if (!(try self.equalitySupported(ty))) {
                return self.failEqualityUnsupported(ty, node.span);
            }
        }

        var lhs = try self.lowerExpr(node.lhs);
        lhs = try self.materialize(lhs, "lhs");
        var rhs = try self.lowerExpr(node.rhs);
        rhs = try self.materialize(rhs, "rhs");
        const lhs_ty = try self.substitute(lhs.ty);
        const is_unsigned = lhs_ty.* == .u64_;
        const result_ty = switch (node.op) {
            .lt, .lte, .gt, .gte, .eq, .neq => self.bool_type,
            else => lhs_ty,
        };

        if (lhs_ty.* == .f64_) {
            return switch (node.op) {
                .add, .sub, .mul_, .div_ => blk: {
                    const op = switch (node.op) {
                        .add => "+",
                        .sub => "-",
                        .mul_ => "*",
                        .div_ => "/",
                        else => unreachable,
                    };
                    break :blk self.simpleTemp(lhs_ty, "fop", "({s} {s} {s})", .{ lhs.code, op, rhs.code });
                },
                .lt, .lte, .gt, .gte => blk: {
                    const op = switch (node.op) {
                        .lt => "<",
                        .lte => "<=",
                        .gt => ">",
                        .gte => ">=",
                        else => unreachable,
                    };
                    break :blk self.simpleTemp(result_ty, "fcmp", "({s} {s} {s})", .{ lhs.code, op, rhs.code });
                },
                .eq => self.simpleTemp(result_ty, "feq", "({s} == {s})", .{ lhs.code, rhs.code }),
                .neq => self.simpleTemp(result_ty, "fneq", "({s} != {s} || {s} != {s} || {s} != {s})", .{ lhs.code, lhs.code, rhs.code, rhs.code, lhs.code, rhs.code }),
                .rem_, .bit_and_, .bit_or_, .bit_xor_, .shl_, .shr_, .lshr_ => unreachable,
            };
        }

        switch (node.op) {
            .add, .sub, .mul_ => {
                const out = try self.tempName("ovf");
                if (is_unsigned) {
                    const builtin = switch (node.op) {
                        .add => "__builtin_uaddll_overflow",
                        .sub => "__builtin_usubll_overflow",
                        .mul_ => "__builtin_umulll_overflow",
                        else => unreachable,
                    };
                    const tmp = try self.tempName("ovf_tmp");
                    try self.line("uint64_t {s};", .{out});
                    try self.line("unsigned long long {s};", .{tmp});
                    try self.line("if ({s}((unsigned long long){s}, (unsigned long long){s}, &{s})) squid_integer_overflow({d}, {d});", .{
                        builtin,
                        lhs.code,
                        rhs.code,
                        tmp,
                        node.span.start,
                        node.span.end,
                    });
                    try self.line("{s} = (uint64_t){s};", .{ out, tmp });
                } else {
                    const builtin = switch (node.op) {
                        .add => "__builtin_add_overflow",
                        .sub => "__builtin_sub_overflow",
                        .mul_ => "__builtin_mul_overflow",
                        else => unreachable,
                    };
                    try self.line("int64_t {s};", .{out});
                    try self.line("if ({s}({s}, {s}, &{s})) squid_integer_overflow({d}, {d});", .{
                        builtin,
                        lhs.code,
                        rhs.code,
                        out,
                        node.span.start,
                        node.span.end,
                    });
                }
                return .{ .code = out, .ty = lhs_ty };
            },
            .div_, .rem_ => {
                const out = try self.tempName("div");
                try self.line("if ({s} == 0) squid_divide_by_zero({d}, {d});", .{ rhs.code, node.span.start, node.span.end });
                if (!is_unsigned) {
                    try self.line("if ({s} == INT64_MIN && {s} == -1) squid_division_overflow({d}, {d});", .{ lhs.code, rhs.code, node.span.start, node.span.end });
                }
                try self.line("{s} {s} = {s} {s} {s};", .{ try self.cType(lhs_ty, .value), out, lhs.code, if (node.op == .div_) "/" else "%", rhs.code });
                return .{ .code = out, .ty = lhs_ty };
            },
            .bit_and_, .bit_or_, .bit_xor_ => {
                const op = switch (node.op) {
                    .bit_and_ => "&",
                    .bit_or_ => "|",
                    .bit_xor_ => "^",
                    else => unreachable,
                };
                return self.simpleTemp(lhs_ty, "bit", "({s} {s} {s})", .{ lhs.code, op, rhs.code });
            },
            .shl_, .shr_, .lshr_ => {
                const out = try self.tempName("shift");
                if (is_unsigned) {
                    try self.line("if ({s} >= UINT64_C(64)) squid_shift_out_of_range({d}, {d});", .{ rhs.code, node.span.start, node.span.end });
                } else {
                    try self.line("if ({s} < 0 || {s} >= 64) squid_shift_out_of_range({d}, {d});", .{ rhs.code, rhs.code, node.span.start, node.span.end });
                }
                if (node.op == .shl_) {
                    if (is_unsigned) {
                        try self.line("uint64_t {s} = {s} << {s};", .{ out, lhs.code, rhs.code });
                    } else {
                        try self.line("int64_t {s} = (int64_t)((uint64_t){s} << {s});", .{ out, lhs.code, rhs.code });
                    }
                } else if (node.op == .lshr_) {
                    if (is_unsigned) {
                        try self.line("uint64_t {s} = {s} >> {s};", .{ out, lhs.code, rhs.code });
                    } else {
                        const bits = try self.tempName("shift_bits");
                        try self.line("uint64_t {s} = ((uint64_t){s}) >> {s};", .{ bits, lhs.code, rhs.code });
                        try self.line("int64_t {s};", .{out});
                        try self.line("memcpy(&{s}, &{s}, sizeof({s}));", .{ out, bits, out });
                    }
                } else {
                    if (is_unsigned) {
                        try self.line("uint64_t {s} = {s} >> {s};", .{ out, lhs.code, rhs.code });
                    } else {
                        try self.line("int64_t {s} = {s} >> {s};", .{ out, lhs.code, rhs.code });
                    }
                }
                return .{ .code = out, .ty = lhs_ty };
            },
            .lt, .lte, .gt, .gte => {
                const op = switch (node.op) {
                    .lt => "<",
                    .lte => "<=",
                    .gt => ">",
                    .gte => ">=",
                    else => unreachable,
                };
                return self.simpleTemp(result_ty, "cmp", "({s} {s} {s})", .{ lhs.code, op, rhs.code });
            },
            .eq, .neq => {
                const ty = try self.substitute(self.check_result.typeOf(node.lhs) orelse self.err_type);
                if (!(try self.equalitySupported(ty))) {
                    return self.failEqualityUnsupported(ty, node.span);
                }
                var eq = try self.emitEquality(ty, lhs, rhs);
                if (node.op == .neq) {
                    eq = try self.simpleTemp(self.bool_type, "neq", "(!{s})", .{eq.code});
                }
                return eq;
            },
        }
    }

    fn lowerUnary(self: *Codegen, node: ast.UnaryExpr) !ExprValue {
        var value = try self.lowerExpr(node.operand);
        value = try self.materialize(value, "un");
        const value_ty = try self.substitute(value.ty);
        return switch (node.op) {
            .neg => blk: {
                if (value_ty.* == .f64_) {
                    break :blk try self.simpleTemp(value_ty, "fneg", "(-{s})", .{value.code});
                }
                const out = try self.tempName("neg");
                try self.line("int64_t {s};", .{out});
                try self.line("if (__builtin_sub_overflow((int64_t)0, {s}, &{s})) squid_integer_overflow({d}, {d});", .{
                    value.code,
                    out,
                    node.span.start,
                    node.span.end,
                });
                break :blk .{ .code = out, .ty = self.i64_type };
            },
            .bitnot => self.simpleTemp(value_ty, "bitnot", "(~{s})", .{value.code}),
        };
    }

    fn lowerCall(self: *Codegen, expr: *const ast.Expr, node: ast.CallExpr) !ExprValue {
        var args = try self.arena.alloc(ExprValue, node.args.len);
        for (node.args, 0..) |arg, i| {
            args[i] = try self.lowerExpr(arg);
            args[i] = try self.materialize(args[i], "arg");
        }

        if (self.check_result.closure_call_effects.get(expr) != null) {
            if (self.lookup(node.callee.name)) |_| {
                const callee = try self.lowerIdent(node.callee.name);
                return try self.emitClosureCall(callee, args);
            }
        }

        if (self.check_result.fn_call_instantiations.get(expr)) |instantiation| {
            var type_args = try self.arena.alloc(*const Type, instantiation.type_args.len);
            for (instantiation.type_args, 0..) |arg, i| type_args[i] = try self.substitute(arg);
            const fn_info = try self.instantiateFn(instantiation.callee_decl_index, type_args);
            return try self.emitUserCall(fn_info, args);
        }

        if (self.check_result.impl_call_instantiations.get(expr) != null) {
            return self.lowerImplCall(expr, args);
        }

        if (self.fn_table.get(node.callee.name)) |fn_info| {
            return try self.emitUserCall(fn_info, args);
        }

        if (self.extern_table.get(node.callee.name)) |extern_info| {
            return try self.emitExternCall(extern_info, args);
        }

        if (builtins.lookup(node.callee.name)) |_| {
            return try self.lowerBuiltinCall(expr, node, args);
        }

        unreachable;
    }

    fn lowerQualifiedCall(self: *Codegen, expr: *const ast.Expr, node: ast.QualifiedCallExpr) !ExprValue {
        var args = try self.arena.alloc(ExprValue, node.args.len);
        for (node.args, 0..) |arg, i| {
            args[i] = try self.lowerExpr(arg);
            args[i] = try self.materialize(args[i], "arg");
        }
        return self.lowerImplCall(expr, args);
    }

    fn lowerImplCall(self: *Codegen, expr: *const ast.Expr, args: []const ExprValue) !ExprValue {
        const inst = self.check_result.impl_call_instantiations.get(expr) orelse unreachable;
        const impl_decl_index = if (inst.key) |key|
            key.impl_decl_index
        else blk: {
            const receiver_type = try self.substitute(inst.receiver_type);
            break :blk (try self.findImplDeclIndexForTraitAndType(inst.trait_decl_index, receiver_type)) orelse unreachable;
        };
        const info = try self.instantiateImplMethod(impl_decl_index, inst.method_name, &.{});
        return self.emitUserCall(info, args);
    }

    fn emitUserCall(self: *Codegen, fn_info: FnInfo, args: []const ExprValue) !ExprValue {
        const call_args = try self.callArgs(args);
        if (isUnit(fn_info.return_type)) {
            try self.line("{s}({s});", .{ fn_info.symbol, call_args });
            return .{ .code = "0", .ty = self.unit_type };
        }
        return .{
            .code = try std.fmt.allocPrint(self.arena, "{s}({s})", .{ fn_info.symbol, call_args }),
            .ty = fn_info.return_type,
        };
    }

    fn emitExternCall(self: *Codegen, extern_info: ExternInfo, args: []const ExprValue) !ExprValue {
        const call_args = try self.externCallArgs(args);
        if (isUnit(extern_info.return_type)) {
            try self.line("{s}({s});", .{ extern_info.symbol, call_args });
            return .{ .code = "0", .ty = self.unit_type };
        }
        if (type_check.equal(extern_info.return_type, self.bool_type)) {
            const out = try self.tempName("ffi_bool");
            try self.line("int8_t {s} = ({s}({s}) != 0);", .{ out, extern_info.symbol, call_args });
            return .{ .code = out, .ty = self.bool_type };
        }
        return .{
            .code = try std.fmt.allocPrint(self.arena, "{s}({s})", .{ extern_info.symbol, call_args }),
            .ty = extern_info.return_type,
        };
    }

    fn externCallArgs(self: *Codegen, args: []const ExprValue) ![]const u8 {
        var out = std.Io.Writer.Allocating.init(self.arena);
        var wrote = false;
        for (args) |arg| {
            const concrete = try self.substitute(arg.ty);
            if (concrete.* == .str_) {
                if (wrote) try out.writer.writeAll(", ");
                try out.writer.print("{s}.ptr, {s}.len", .{ arg.code, arg.code });
                wrote = true;
                continue;
            }
            if (isUnit(concrete)) continue;
            if (wrote) try out.writer.writeAll(", ");
            try out.writer.writeAll(arg.code);
            wrote = true;
        }
        return out.toOwnedSlice();
    }

    fn emitClosureCall(self: *Codegen, callee: ExprValue, args: []const ExprValue) !ExprValue {
        const fn_ty = switch ((try self.substitute(callee.ty)).*) {
            .fn_ => |fn_ty| fn_ty,
            else => unreachable,
        };
        var cast = std.Io.Writer.Allocating.init(self.arena);
        try cast.writer.print("(({s} (*)(void*", .{try self.cType(fn_ty.return_type, .return_)});
        for (fn_ty.params) |param_ty| {
            if (isUnit(param_ty)) continue;
            try cast.writer.print(", {s}", .{try self.cType(param_ty, .value)});
        }
        try cast.writer.print(")){s}.fn_ptr)", .{callee.code});
        const cast_code = try cast.toOwnedSlice();

        var call_args = std.Io.Writer.Allocating.init(self.arena);
        try call_args.writer.print("{s}.env_ptr", .{callee.code});
        for (args) |arg| {
            if (isUnit(arg.ty)) continue;
            try call_args.writer.print(", {s}", .{arg.code});
        }
        const arg_code = try call_args.toOwnedSlice();

        if (isUnit(fn_ty.return_type)) {
            try self.line("{s}({s});", .{ cast_code, arg_code });
            return .{ .code = "0", .ty = self.unit_type };
        }
        return .{
            .code = try std.fmt.allocPrint(self.arena, "{s}({s})", .{ cast_code, arg_code }),
            .ty = fn_ty.return_type,
        };
    }

    fn lowerBuiltinCall(self: *Codegen, expr: *const ast.Expr, node: ast.CallExpr, args: []const ExprValue) !ExprValue {
        const name = node.callee.name;
        if (std.mem.eql(u8, name, "c_allocator")) {
            return .{ .code = "squid_c_allocator()", .ty = self.allocator_type };
        }
        if (std.mem.eql(u8, name, "null_ptr")) {
            return .{ .code = "NULL", .ty = self.ptr_type };
        }
        if (std.mem.eql(u8, name, "ptr_eq")) {
            return self.simpleTemp(self.bool_type, "ptr_eq", "({s} == {s})", .{ args[0].code, args[1].code });
        }
        if (std.mem.eql(u8, name, "ptr_is_null")) {
            return self.simpleTemp(self.bool_type, "ptr_null", "({s} == NULL)", .{args[0].code});
        }
        if (std.mem.eql(u8, name, "closure_free")) {
            if (args.len >= 2) {
                try self.line("if ({s}.env_ptr != NULL) {s}->free({s}.env_ptr);", .{ args[1].code, args[0].code, args[1].code });
            }
            return .{ .code = "0", .ty = self.unit_type };
        }
        if (std.mem.eql(u8, name, "print")) {
            const s = try self.materialize(args[0], "str");
            try self.line("squid_print({s}.ptr, {s}.len);", .{ s.code, s.code });
            return .{ .code = "0", .ty = self.unit_type };
        }
        if (std.mem.eql(u8, name, "now")) {
            return .{ .code = "squid_now()", .ty = self.i64_type };
        }
        if (std.mem.eql(u8, name, "u64_to_i64")) {
            const out = try self.tempName("u64_to_i64");
            try self.line("int64_t {s};", .{out});
            try self.line("memcpy(&{s}, &{s}, sizeof({s}));", .{ out, args[0].code, out });
            return .{ .code = out, .ty = self.i64_type };
        }
        if (std.mem.eql(u8, name, "i64_to_u64")) {
            const out = try self.tempName("i64_to_u64");
            try self.line("uint64_t {s};", .{out});
            try self.line("memcpy(&{s}, &{s}, sizeof({s}));", .{ out, args[0].code, out });
            return .{ .code = out, .ty = self.u64_type };
        }
        if (std.mem.eql(u8, name, "int_to_float")) {
            return self.simpleTemp(self.f64_type, "int_to_float", "((double){s})", .{args[0].code});
        }
        if (std.mem.eql(u8, name, "float_to_int")) {
            return try self.lowerFloatToIntResult(expr, args[0]);
        }
        if (std.mem.eql(u8, name, "f64_inf")) {
            return .{ .code = "squid_float_inf()", .ty = self.f64_type };
        }
        if (std.mem.eql(u8, name, "f64_neg_inf")) {
            return .{ .code = "squid_float_neg_inf()", .ty = self.f64_type };
        }
        if (std.mem.eql(u8, name, "f64_nan")) {
            return .{ .code = "squid_float_nan()", .ty = self.f64_type };
        }
        if (std.mem.eql(u8, name, "str_len")) {
            const s = try self.materialize(args[0], "str");
            return .{ .code = try std.fmt.allocPrint(self.arena, "squid_str_len({s}.ptr, {s}.len)", .{ s.code, s.code }), .ty = self.i64_type };
        }
        if (std.mem.eql(u8, name, "str_at")) {
            const s = try self.materialize(args[0], "str");
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_str_at({s}.ptr, {s}.len, {s}, {d}, {d})", .{ s.code, s.code, args[1].code, node.span.start, node.span.end }),
                .ty = self.i64_type,
            };
        }
        if (std.mem.eql(u8, name, "str_codepoint_at")) {
            const s = try self.materialize(args[0], "str");
            const result_ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
            const out = try self.declareZeroed(result_ty, "codepoint");
            const out_present = try self.tempName("present");
            const codepoint = try self.tempName("codepoint");
            try self.line("int32_t {s} = 0;", .{out_present});
            try self.line("int64_t {s} = squid_str_codepoint_at({s}.ptr, {s}.len, {s}, &{s});", .{ codepoint, s.code, s.code, args[1].code, out_present });
            try self.line("if ({s} != 0) {{", .{out_present});
            self.indent += 1;
            try self.emitVariantAssign(out, result_ty, 0, &.{.{ .code = codepoint, .ty = self.i64_type }});
            self.indent -= 1;
            try self.line("}} else {{", .{});
            self.indent += 1;
            try self.emitVariantAssign(out, result_ty, 1, &.{});
            self.indent -= 1;
            try self.line("}}", .{});
            return .{ .code = out, .ty = result_ty };
        }
        if (std.mem.eql(u8, name, "str_codepoint_byte_count")) {
            const s = try self.materialize(args[0], "str");
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_str_codepoint_byte_count({s}.ptr, {s}.len, {s})", .{ s.code, s.code, args[1].code }),
                .ty = self.i64_type,
            };
        }
        if (std.mem.eql(u8, name, "str_is_valid_utf8")) {
            const s = try self.materialize(args[0], "str");
            return self.simpleTemp(self.bool_type, "utf8valid", "(squid_str_is_valid_utf8({s}.ptr, {s}.len) != 0)", .{ s.code, s.code });
        }
        if (std.mem.eql(u8, name, "str_codepoint_count")) {
            const s = try self.materialize(args[0], "str");
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_str_codepoint_count({s}.ptr, {s}.len)", .{ s.code, s.code }),
                .ty = self.i64_type,
            };
        }
        if (std.mem.eql(u8, name, "int_to_str")) {
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_int_to_str({s}, {s}, {d}, {d})", .{ args[0].code, args[1].code, node.span.start, node.span.end }),
                .ty = self.str_type,
            };
        }
        if (std.mem.eql(u8, name, "str_concat")) {
            const x = try self.materialize(args[1], "str");
            const y = try self.materialize(args[2], "str");
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_str_concat({s}, {s}.ptr, {s}.len, {s}.ptr, {s}.len, {d}, {d})", .{
                    args[0].code, x.code, x.code, y.code, y.code, node.span.start, node.span.end,
                }),
                .ty = self.str_type,
            };
        }
        if (std.mem.eql(u8, name, "str_slice")) {
            const s = try self.materialize(args[1], "str");
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_str_slice({s}, {s}.ptr, {s}.len, {s}, {s}, {d}, {d})", .{
                    args[0].code, s.code, s.code, args[2].code, args[3].code, node.span.start, node.span.end,
                }),
                .ty = self.str_type,
            };
        }
        if (std.mem.eql(u8, name, "str_free")) {
            const s = try self.materialize(args[1], "str");
            try self.line("squid_str_free({s}, {s}.ptr, {s}.len);", .{ args[0].code, s.code, s.code });
            return .{ .code = "0", .ty = self.unit_type };
        }
        if (std.mem.eql(u8, name, "str_starts_with") or std.mem.eql(u8, name, "str_ends_with")) {
            const s = try self.materialize(args[0], "str");
            const p = try self.materialize(args[1], "str");
            const fn_name = if (std.mem.eql(u8, name, "str_starts_with")) "squid_str_starts_with" else "squid_str_ends_with";
            return self.simpleTemp(self.bool_type, "strpred", "({s}({s}.ptr, {s}.len, {s}.ptr, {s}.len) != 0)", .{ fn_name, s.code, s.code, p.code, p.code });
        }
        if (std.mem.eql(u8, name, "str_index_of")) {
            const s = try self.materialize(args[0], "str");
            const n = try self.materialize(args[1], "str");
            const idx = try self.tempName("idx");
            try self.line("int64_t {s} = squid_str_index_of({s}.ptr, {s}.len, {s}.ptr, {s}.len);", .{ idx, s.code, s.code, n.code, n.code });
            const result_ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
            const out = try self.declareZeroed(result_ty, "str_index");
            try self.line("if ({s} >= 0) {{", .{idx});
            self.indent += 1;
            try self.emitVariantAssign(out, result_ty, 0, &.{.{ .code = idx, .ty = self.i64_type }});
            self.indent -= 1;
            try self.line("}} else {{", .{});
            self.indent += 1;
            try self.emitVariantAssign(out, result_ty, 1, &.{});
            self.indent -= 1;
            try self.line("}}", .{});
            return .{ .code = out, .ty = result_ty };
        }
        if (std.mem.eql(u8, name, "str_split")) {
            const src = try self.materialize(args[1], "str");
            const sep = try self.materialize(args[2], "str");
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_str_split({s}, {s}.ptr, {s}.len, {s}.ptr, {s}.len, {d}, {d})", .{
                    args[0].code, src.code, src.code, sep.code, sep.code, node.span.start, node.span.end,
                }),
                .ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable),
            };
        }
        if (std.mem.eql(u8, name, "str_to_int")) {
            const s = try self.materialize(args[0], "str");
            const result_ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
            const num_error_type = result_ty.enum_.type_args[1];
            const out = try self.declareZeroed(result_ty, "str_to_int");
            const out_tag = try self.tempName("tag");
            const parsed = try self.tempName("parsed");
            try self.line("int32_t {s} = -1;", .{out_tag});
            try self.line("int64_t {s} = squid_str_to_int({s}.ptr, {s}.len, &{s});", .{ parsed, s.code, s.code, out_tag });
            try self.line("if ({s} >= 0) {{", .{out_tag});
            self.indent += 1;
            const num = try self.declareZeroed(num_error_type, "numerr");
            try self.emitVariantAssignDynamicTag(num, num_error_type, out_tag);
            try self.emitVariantAssign(out, result_ty, 1, &.{.{ .code = num, .ty = num_error_type }});
            self.indent -= 1;
            try self.line("}} else {{", .{});
            self.indent += 1;
            try self.emitVariantAssign(out, result_ty, 0, &.{.{ .code = parsed, .ty = self.i64_type }});
            self.indent -= 1;
            try self.line("}}", .{});
            return .{ .code = out, .ty = result_ty };
        }
        if (std.mem.eql(u8, name, "str_to_float")) {
            const s = try self.materialize(args[0], "str");
            const result_ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
            const num_error_type = result_ty.enum_.type_args[1];
            const out = try self.declareZeroed(result_ty, "str_to_float");
            const out_tag = try self.tempName("tag");
            const parsed = try self.tempName("parsed");
            try self.line("int32_t {s} = -1;", .{out_tag});
            try self.line("double {s} = squid_str_to_float({s}.ptr, {s}.len, &{s});", .{ parsed, s.code, s.code, out_tag });
            try self.line("if ({s} >= 0) {{", .{out_tag});
            self.indent += 1;
            const num = try self.declareZeroed(num_error_type, "numerr");
            try self.emitVariantAssignDynamicTag(num, num_error_type, out_tag);
            try self.emitVariantAssign(out, result_ty, 1, &.{.{ .code = num, .ty = num_error_type }});
            self.indent -= 1;
            try self.line("}} else {{", .{});
            self.indent += 1;
            try self.emitVariantAssign(out, result_ty, 0, &.{.{ .code = parsed, .ty = self.f64_type }});
            self.indent -= 1;
            try self.line("}}", .{});
            return .{ .code = out, .ty = result_ty };
        }
        if (std.mem.eql(u8, name, "read_file")) {
            const path = try self.materialize(args[1], "str");
            return try self.lowerReadFileLike(expr, args[0].code, path, null, node.span);
        }
        if (std.mem.eql(u8, name, "write_file")) {
            const path = try self.materialize(args[1], "str");
            const contents = try self.materialize(args[2], "str");
            return try self.lowerReadFileLike(expr, args[0].code, path, contents, node.span);
        }
        if (std.mem.eql(u8, name, "spawn_process")) {
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_spawn_process({s}, {s}, {d}, {d})", .{ args[0].code, args[1].code, node.span.start, node.span.end }),
                .ty = self.i64_type,
            };
        }
        if (std.mem.eql(u8, name, "vec_new")) {
            const type_args = try self.collectionBuiltinTypeArgs(expr);
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_vec_new({s}, {d}, {d}, {d})", .{
                    args[0].code, try self.abiSizeBytes(type_args[0]), node.span.start, node.span.end,
                }),
                .ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable),
            };
        }
        if (std.mem.eql(u8, name, "vec_push")) {
            _ = try self.collectionBuiltinTypeArgs(expr);
            const elem_ptr = try self.valuePointer(self.check_result.typeOf(node.args[1]) orelse self.err_type, args[1], "vec_elem");
            try self.line("squid_vec_push({s}, {s}, {d}, {d});", .{ args[0].code, elem_ptr, node.span.start, node.span.end });
            return .{ .code = "0", .ty = self.unit_type };
        }
        if (std.mem.eql(u8, name, "vec_get")) {
            const type_args = try self.collectionBuiltinTypeArgs(expr);
            return try self.lowerCollectionGet(expr, type_args[0], "squid_vec_get", &.{ args[0].code, args[1].code }, node.span);
        }
        if (std.mem.eql(u8, name, "vec_len")) {
            _ = try self.collectionBuiltinTypeArgs(expr);
            return .{ .code = try std.fmt.allocPrint(self.arena, "squid_vec_len({s})", .{args[0].code}), .ty = self.i64_type };
        }
        if (std.mem.eql(u8, name, "vec_free")) {
            _ = try self.collectionBuiltinTypeArgs(expr);
            try self.line("squid_vec_free({s});", .{args[0].code});
            return .{ .code = "0", .ty = self.unit_type };
        }
        if (std.mem.eql(u8, name, "hashmap_new")) {
            const type_args = try self.collectionBuiltinTypeArgs(expr);
            return .{
                .code = try std.fmt.allocPrint(self.arena, "squid_hashmap_new({s}, {d}, {d}, {d}, {d}, {d})", .{
                    args[0].code,
                    try self.abiSizeBytes(type_args[0]),
                    try self.abiSizeBytes(type_args[1]),
                    hashMapKeyKind(type_args[0]),
                    node.span.start,
                    node.span.end,
                }),
                .ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable),
            };
        }
        if (std.mem.eql(u8, name, "hashmap_insert")) {
            _ = try self.collectionBuiltinTypeArgs(expr);
            const key_ptr = try self.valuePointer(self.check_result.typeOf(node.args[1]) orelse self.err_type, args[1], "map_key");
            const value_ptr = try self.valuePointer(self.check_result.typeOf(node.args[2]) orelse self.err_type, args[2], "map_value");
            try self.line("squid_hashmap_insert({s}, {s}, {s}, {d}, {d});", .{ args[0].code, key_ptr, value_ptr, node.span.start, node.span.end });
            return .{ .code = "0", .ty = self.unit_type };
        }
        if (std.mem.eql(u8, name, "hashmap_get")) {
            const type_args = try self.collectionBuiltinTypeArgs(expr);
            const key_ptr = try self.valuePointer(type_args[0], args[1], "map_key");
            return try self.lowerCollectionGet(expr, type_args[1], "squid_hashmap_get", &.{ args[0].code, key_ptr }, node.span);
        }
        if (std.mem.eql(u8, name, "hashmap_len")) {
            _ = try self.collectionBuiltinTypeArgs(expr);
            return .{ .code = try std.fmt.allocPrint(self.arena, "squid_hashmap_len({s})", .{args[0].code}), .ty = self.i64_type };
        }
        if (std.mem.eql(u8, name, "hashmap_free")) {
            _ = try self.collectionBuiltinTypeArgs(expr);
            try self.line("squid_hashmap_free({s});", .{args[0].code});
            return .{ .code = "0", .ty = self.unit_type };
        }
        unreachable;
    }

    fn lowerFloatToIntResult(self: *Codegen, expr: *const ast.Expr, arg: ExprValue) !ExprValue {
        const value = try self.materialize(arg, "float_to_int_arg");
        const result_ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const num_error_type = result_ty.enum_.type_args[1];
        const out = try self.declareZeroed(result_ty, "float_to_int");

        try self.line("if ({s} != {s}) {{", .{ value.code, value.code });
        self.indent += 1;
        const nan_err = try self.declareZeroed(num_error_type, "numerr");
        try self.emitVariantAssign(nan_err, num_error_type, 0, &.{});
        try self.emitVariantAssign(out, result_ty, 1, &.{.{ .code = nan_err, .ty = num_error_type }});
        self.indent -= 1;

        try self.line("}} else if ({s} >= 9223372036854775808.0) {{", .{value.code});
        self.indent += 1;
        const overflow_err = try self.declareZeroed(num_error_type, "numerr");
        try self.emitVariantAssign(overflow_err, num_error_type, 1, &.{});
        try self.emitVariantAssign(out, result_ty, 1, &.{.{ .code = overflow_err, .ty = num_error_type }});
        self.indent -= 1;

        try self.line("}} else if ({s} < -9223372036854775808.0) {{", .{value.code});
        self.indent += 1;
        const underflow_err = try self.declareZeroed(num_error_type, "numerr");
        try self.emitVariantAssign(underflow_err, num_error_type, 2, &.{});
        try self.emitVariantAssign(out, result_ty, 1, &.{.{ .code = underflow_err, .ty = num_error_type }});
        self.indent -= 1;

        try self.line("}} else {{", .{});
        self.indent += 1;
        const parsed = try self.tempName("parsed_int");
        try self.line("int64_t {s} = (int64_t){s};", .{ parsed, value.code });
        try self.emitVariantAssign(out, result_ty, 0, &.{.{ .code = parsed, .ty = self.i64_type }});
        self.indent -= 1;
        try self.line("}}", .{});

        return .{ .code = out, .ty = result_ty };
    }

    fn lowerReadFileLike(
        self: *Codegen,
        expr: *const ast.Expr,
        allocator_value: []const u8,
        path: ExprValue,
        contents: ?ExprValue,
        span: Span,
    ) !ExprValue {
        const result_ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const fs_error_type = result_ty.enum_.type_args[1];
        const out = try self.declareZeroed(result_ty, if (contents == null) "read" else "write");
        const out_tag = try self.tempName("fs_tag");
        try self.line("int32_t {s} = -1;", .{out_tag});
        if (contents) |c| {
            _ = c;
            try self.line("squid_write_file({s}, {s}.ptr, {s}.len, {s}.ptr, {s}.len, &{s}, {d}, {d});", .{
                allocator_value,
                path.code,
                path.code,
                contents.?.code,
                contents.?.code,
                out_tag,
                span.start,
                span.end,
            });
        } else {
            const contents_name = try self.tempName("contents");
            try self.line("SquidStr {s} = squid_read_file({s}, {s}.ptr, {s}.len, &{s}, {d}, {d});", .{
                contents_name,
                allocator_value,
                path.code,
                path.code,
                out_tag,
                span.start,
                span.end,
            });
            try self.line("if ({s} < 0) {{", .{out_tag});
            self.indent += 1;
            try self.emitVariantAssign(out, result_ty, 0, &.{.{ .code = contents_name, .ty = self.str_type }});
            self.indent -= 1;
            try self.line("}} else {{", .{});
            self.indent += 1;
            const fs = try self.declareZeroed(fs_error_type, "fserr");
            try self.emitVariantAssignDynamicTag(fs, fs_error_type, out_tag);
            try self.emitVariantAssign(out, result_ty, 1, &.{.{ .code = fs, .ty = fs_error_type }});
            self.indent -= 1;
            try self.line("}}", .{});
            return .{ .code = out, .ty = result_ty };
        }

        try self.line("if ({s} < 0) {{", .{out_tag});
        self.indent += 1;
        try self.emitVariantAssign(out, result_ty, 0, &.{.{ .code = "0", .ty = self.unit_type }});
        self.indent -= 1;
        try self.line("}} else {{", .{});
        self.indent += 1;
        const fs = try self.declareZeroed(fs_error_type, "fserr");
        try self.emitVariantAssignDynamicTag(fs, fs_error_type, out_tag);
        try self.emitVariantAssign(out, result_ty, 1, &.{.{ .code = fs, .ty = fs_error_type }});
        self.indent -= 1;
        try self.line("}}", .{});
        return .{ .code = out, .ty = result_ty };
    }

    fn lowerCollectionGet(
        self: *Codegen,
        expr: *const ast.Expr,
        payload_ty: *const Type,
        runtime_name: []const u8,
        prefix_args: []const []const u8,
        span: Span,
    ) !ExprValue {
        _ = span;
        const result_ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const out = try self.declareZeroed(result_ty, "collection_lookup");
        const payload_out = if ((try self.abiSizeBytes(payload_ty)) == 0) "NULL" else try self.declareZeroed(payload_ty, "payload");
        const payload_arg = if ((try self.abiSizeBytes(payload_ty)) == 0)
            "NULL"
        else
            try std.fmt.allocPrint(self.arena, "&{s}", .{payload_out});
        const found = try self.tempName("found");
        const args = try self.joinArgsWithExtra(prefix_args, payload_arg);
        try self.line("int32_t {s} = {s}({s});", .{ found, runtime_name, args });
        try self.line("if ({s}) {{", .{found});
        self.indent += 1;
        const payload = if ((try self.abiSizeBytes(payload_ty)) == 0)
            ExprValue{ .code = "0", .ty = payload_ty }
        else
            ExprValue{ .code = payload_out, .ty = payload_ty };
        try self.emitVariantAssign(out, result_ty, 0, &.{payload});
        self.indent -= 1;
        try self.line("}} else {{", .{});
        self.indent += 1;
        try self.emitVariantAssign(out, result_ty, 1, &.{});
        self.indent -= 1;
        try self.line("}}", .{});
        return .{ .code = out, .ty = result_ty };
    }

    fn lowerVariantCtor(self: *Codegen, expr: *const ast.Expr, node: ast.VariantCtorExpr) !ExprValue {
        const ty = try self.substitute(self.check_result.typeOf(expr) orelse unreachable);
        const variant_index = self.lookupVariantIndex(ty.enum_.decl_index, node.variant_name) orelse unreachable;
        var payloads = try self.arena.alloc(ExprValue, node.args.len);
        for (node.args, 0..) |arg, i| {
            payloads[i] = try self.lowerExpr(arg);
            payloads[i] = try self.materialize(payloads[i], "variant_arg");
        }
        const out = try self.declareZeroed(ty, "variant");
        try self.emitVariantAssign(out, ty, @intCast(variant_index), payloads);
        return .{ .code = out, .ty = ty };
    }

    fn lowerMatch(self: *Codegen, expr: *const ast.Expr, node: ast.MatchExpr) !ExprValue {
        const scrutinee_type = try self.substitute(self.check_result.typeOf(node.scrutinee) orelse unreachable);
        const layout = try self.layoutEnum(scrutinee_type);
        const result_type = try self.substitute(self.check_result.typeOf(expr) orelse self.unit_type);
        var scrutinee = try self.lowerExpr(node.scrutinee);
        scrutinee = try self.materialize(scrutinee, "scrut");
        const result_name = if (isUnit(result_type)) "0" else try self.declareZeroed(result_type, "match");

        try self.line("switch ({s}.tag) {{", .{scrutinee.code});
        self.indent += 1;
        var has_wildcard = false;
        for (node.arms) |arm| {
            switch (arm.pattern) {
                .variant => |pat| {
                    const variant_index = self.lookupVariantIndex(scrutinee_type.enum_.decl_index, pat.variant_name) orelse unreachable;
                    try self.line("case {d}: {{", .{variant_index});
                },
                .wildcard => {
                    has_wildcard = true;
                    try self.line("default: {{", .{});
                },
            }
            self.indent += 1;
            const mark = self.bindings.items.len;
            defer self.bindings.shrinkRetainingCapacity(mark);

            if (arm.pattern == .variant) {
                const pat = arm.pattern.variant;
                const variant_index = self.lookupVariantIndex(scrutinee_type.enum_.decl_index, pat.variant_name) orelse unreachable;
                const variant = layout.variants[variant_index];
                for (pat.bindings, 0..) |binding, binding_index| {
                    if (binding != .ident) continue;
                    const binding_ty = variant.payload_types[binding_index];
                    if (isUnit(binding_ty)) continue;
                    const name = try self.localCName(binding.ident.name);
                    try self.line("{s} {s};", .{ try self.cType(binding_ty, .value), name });
                    try self.line("memcpy(&{s}, &{s}.payload[{d}], sizeof({s}));", .{
                        name,
                        scrutinee.code,
                        variant.payload_offsets[binding_index],
                        name,
                    });
                    try self.bindings.append(self.arena, .{ .name = binding.ident.name, .ty = binding_ty, .c_name = name });
                }
            }

            const arm_result = try self.lowerArmBody(arm.body, result_type);
            if (!arm_result.terminated) {
                if (!isUnit(result_type)) try self.line("{s} = {s};", .{ result_name, arm_result.value.code });
                try self.line("break;", .{});
            }
            self.indent -= 1;
            try self.line("}}", .{});
        }
        if (!has_wildcard) {
            try self.line("default: __builtin_unreachable();", .{});
        }
        self.indent -= 1;
        try self.line("}}", .{});
        return .{ .code = result_name, .ty = result_type };
    }

    const ArmResult = struct {
        terminated: bool,
        value: ExprValue,
    };

    fn lowerArmBody(self: *Codegen, body: ast.ArmBody, result_type: *const Type) !ArmResult {
        return switch (body) {
            .expr => |arm_expr| blk: {
                const value = try self.lowerExpr(arm_expr);
                if (isUnit(result_type)) try self.discardExpr(value);
                break :blk .{ .terminated = false, .value = value };
            },
            .block => |block| try self.lowerBlockArmBody(block, result_type),
        };
    }

    fn lowerBlockArmBody(self: *Codegen, block: ast.BlockArmBody, result_type: *const Type) !ArmResult {
        const mark = self.bindings.items.len;
        defer self.bindings.shrinkRetainingCapacity(mark);
        const defer_mark = self.defer_stack.items.len;
        defer self.defer_stack.shrinkRetainingCapacity(defer_mark);

        for (block.stmts) |stmt| {
            const result = try self.lowerStmt(stmt);
            if (result.terminated) return .{ .terminated = true, .value = .{ .code = "0", .ty = result_type } };
        }

        var value = try self.lowerExpr(block.value);
        value = try self.materialize(value, "arm");
        try self.lowerDefersFrom(defer_mark);
        return .{ .terminated = false, .value = value };
    }

    fn lowerStrLiteral(self: *Codegen, bytes: []const u8) !ExprValue {
        const idx = self.string_literals.items.len;
        const stored = try self.arena.dupe(u8, bytes);
        try self.string_literals.append(self.arena, .{ .bytes = stored });
        return .{
            .code = try std.fmt.allocPrint(self.arena, "(SquidStr){{ (const char*)sql_{d}, INT64_C({d}) }}", .{ idx, bytes.len }),
            .ty = self.str_type,
        };
    }

    fn floatLiteralCode(self: *Codegen, value: f64) ![]const u8 {
        if (value == 0.0) return "0.0";
        const text = try std.fmt.allocPrint(self.arena, "{d}", .{value});
        if (std.mem.indexOfScalar(u8, text, '.') != null or
            std.mem.indexOfScalar(u8, text, 'e') != null or
            std.mem.indexOfScalar(u8, text, 'E') != null)
        {
            return text;
        }
        return std.fmt.allocPrint(self.arena, "{s}.0", .{text});
    }

    fn emitEquality(self: *Codegen, ty: *const Type, lhs: ExprValue, rhs: ExprValue) anyerror!ExprValue {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_, .u64_, .f64_, .bool_, .allocator_ => self.simpleTemp(self.bool_type, "eq", "({s} == {s})", .{ lhs.code, rhs.code }),
            .str_ => {
                const l = try self.materialize(lhs, "eqs");
                const r = try self.materialize(rhs, "eqs");
                return self.simpleTemp(self.bool_type, "streq", "(squid_str_eq({s}.ptr, {s}.len, {s}.ptr, {s}.len) != 0)", .{ l.code, l.code, r.code, r.code });
            },
            .enum_ => try self.emitEnumEquality(concrete, lhs, rhs),
            .ptr_, .unit_, .builtin_vec, .builtin_hashmap, .fn_, .type_param, .self_marker, .err_ => unreachable,
        };
    }

    fn emitEnumEquality(self: *Codegen, ty: *const Type, lhs: ExprValue, rhs: ExprValue) !ExprValue {
        const layout = try self.layoutEnum(ty);
        const l = try self.materialize(lhs, "eql");
        const r = try self.materialize(rhs, "eqr");
        const result = try self.tempName("eq");
        try self.line("int8_t {s} = 0;", .{result});
        try self.line("if ({s}.tag == {s}.tag) {{", .{ l.code, r.code });
        self.indent += 1;
        try self.line("switch ({s}.tag) {{", .{l.code});
        self.indent += 1;
        for (layout.variants, 0..) |variant, i| {
            try self.line("case {d}: {{", .{i});
            self.indent += 1;
            const all_eq = try self.tempName("payloads_eq");
            try self.line("int8_t {s} = 1;", .{all_eq});
            for (variant.payload_types, 0..) |payload_ty, payload_i| {
                if (isUnit(payload_ty)) continue;
                const lhs_payload = try self.declareZeroed(payload_ty, "lhs_payload");
                const rhs_payload = try self.declareZeroed(payload_ty, "rhs_payload");
                try self.line("memcpy(&{s}, &{s}.payload[{d}], sizeof({s}));", .{ lhs_payload, l.code, variant.payload_offsets[payload_i], lhs_payload });
                try self.line("memcpy(&{s}, &{s}.payload[{d}], sizeof({s}));", .{ rhs_payload, r.code, variant.payload_offsets[payload_i], rhs_payload });
                const payload_eq = try self.emitEquality(payload_ty, .{ .code = lhs_payload, .ty = payload_ty }, .{ .code = rhs_payload, .ty = payload_ty });
                try self.line("{s} = (int8_t)({s} && {s});", .{ all_eq, all_eq, payload_eq.code });
            }
            try self.line("{s} = {s};", .{ result, all_eq });
            try self.line("break;", .{});
            self.indent -= 1;
            try self.line("}}", .{});
        }
        try self.line("default: break;", .{});
        self.indent -= 1;
        try self.line("}}", .{});
        self.indent -= 1;
        try self.line("}}", .{});
        return .{ .code = result, .ty = self.bool_type };
    }

    fn emitContractCheck(self: *Codegen, cond: []const u8, kind: u32, span: Span, prefix: []const u8, index: u32) !void {
        _ = prefix;
        _ = index;
        try self.line("if (!({s})) squid_contract_violation({d}, {d}, {d});", .{ cond, kind, span.start, span.end });
    }

    fn emitVariantAssign(self: *Codegen, target: []const u8, enum_type: *const Type, variant_index: u32, payloads: []const ExprValue) !void {
        const layout = try self.layoutEnum(enum_type);
        try self.line("memset(&{s}, 0, sizeof({s}));", .{ target, target });
        try self.line("{s}.tag = {d};", .{ target, variant_index });
        const variant = layout.variants[variant_index];
        for (payloads, 0..) |payload, i| {
            if ((try self.typeWordSize(variant.payload_types[i])) == 0) continue;
            const materialized = try self.materialize(payload, "payload");
            try self.line("memcpy(&{s}.payload[{d}], &{s}, sizeof({s}));", .{
                target,
                variant.payload_offsets[i],
                materialized.code,
                materialized.code,
            });
        }
    }

    fn emitVariantAssignDynamicTag(self: *Codegen, target: []const u8, enum_type: *const Type, tag_code: []const u8) !void {
        _ = try self.layoutEnum(enum_type);
        try self.line("memset(&{s}, 0, sizeof({s}));", .{ target, target });
        try self.line("{s}.tag = {s};", .{ target, tag_code });
    }

    fn collectionBuiltinTypeArgs(self: *Codegen, expr: *const ast.Expr) ![]const *const Type {
        const inst = self.check_result.builtin_call_instantiations.get(expr) orelse unreachable;
        return self.substituteTypeArgs(inst.type_args);
    }

    fn substituteTypeArgs(self: *Codegen, type_args: []const *const Type) ![]const *const Type {
        var out = try self.arena.alloc(*const Type, type_args.len);
        for (type_args, 0..) |arg, i| out[i] = try self.substitute(arg);
        return out;
    }

    fn valuePointer(self: *Codegen, ty: *const Type, value: ExprValue, prefix: []const u8) ![]const u8 {
        const concrete = try self.substitute(ty);
        if ((try self.abiSizeBytes(concrete)) == 0) return "NULL";
        const materialized = try self.materialize(.{ .code = value.code, .ty = concrete }, prefix);
        return try std.fmt.allocPrint(self.arena, "&{s}", .{materialized.code});
    }

    fn materialize(self: *Codegen, value: ExprValue, prefix: []const u8) !ExprValue {
        const concrete = try self.substitute(value.ty);
        if (isUnit(concrete)) return .{ .code = "0", .ty = concrete };
        if (isPlainIdent(value.code)) return .{ .code = value.code, .ty = concrete };
        const name = try self.tempName(prefix);
        try self.line("{s} {s} = {s};", .{ try self.cType(concrete, .value), name, value.code });
        return .{ .code = name, .ty = concrete };
    }

    fn discardExpr(self: *Codegen, value: ExprValue) !void {
        const concrete = try self.substitute(value.ty);
        if (isUnit(concrete)) return;
        try self.line("(void){s};", .{value.code});
    }

    fn simpleTemp(self: *Codegen, ty: *const Type, prefix: []const u8, comptime fmt: []const u8, args: anytype) !ExprValue {
        const name = try self.tempName(prefix);
        const expr = try std.fmt.allocPrint(self.arena, fmt, args);
        try self.line("{s} {s} = {s};", .{ try self.cType(ty, .value), name, expr });
        return .{ .code = name, .ty = ty };
    }

    fn declareZeroed(self: *Codegen, ty: *const Type, prefix: []const u8) ![]const u8 {
        const concrete = try self.substitute(ty);
        const name = try self.tempName(prefix);
        if (!isUnit(concrete)) {
            try self.line("{s} {s};", .{ try self.cType(concrete, .value), name });
            try self.line("memset(&{s}, 0, sizeof({s}));", .{ name, name });
        }
        return name;
    }

    fn callArgs(self: *Codegen, args: []const ExprValue) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        for (args, 0..) |arg, i| {
            if (isUnit(arg.ty)) continue;
            if (i != 0 and out.written().len != 0) try out.writer.writeAll(", ");
            try out.writer.writeAll(arg.code);
        }
        return out.toOwnedSlice();
    }

    fn joinArgsWithExtra(self: *Codegen, args: []const []const u8, extra: []const u8) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        for (args, 0..) |arg, i| {
            if (i != 0) try out.writer.writeAll(", ");
            try out.writer.writeAll(arg);
        }
        if (args.len != 0) try out.writer.writeAll(", ");
        try out.writer.writeAll(extra);
        return out.toOwnedSlice();
    }

    fn instantiateFn(self: *Codegen, decl_index: u32, type_args: []const *const Type) !FnInfo {
        const key: FnKey = .{ .decl_index = decl_index, .type_args = type_args };
        if (self.findFnInstantiation(key)) |entry| return entry.info;

        if (self.in_flight_fns.items.len >= max_instantiation_depth) {
            const decl = self.fnDecl(decl_index);
            return self.fail(.{
                .infinite_instantiation = .{
                    .fn_name = decl.name,
                    .span = self.fileSpanForDecl(decl_index, decl.name_span),
                    .depth = @intCast(max_instantiation_depth),
                    .chain = try self.instantiationChainNames(),
                },
            });
        }

        const decl = self.fnDecl(decl_index);
        const ctx: TypeParamContext = .{
            .decl_index = decl_index,
            .names = decl.type_params,
            .args = type_args,
        };

        var param_types = try self.arena.alloc(*const Type, decl.params.len);
        for (decl.params, 0..) |param, i| {
            param_types[i] = try self.resolveTypeExpr(param.type_ann, ctx);
            _ = try self.cType(param_types[i], .value);
        }
        const return_type = try self.resolveTypeExpr(decl.return_type, ctx);
        _ = try self.cType(return_type, .return_);
        const symbol = try self.mangleFnName(decl.name, type_args);
        const info: FnInfo = .{
            .decl_index = decl_index,
            .decl = decl,
            .param_types = param_types,
            .return_type = return_type,
            .symbol = symbol,
        };
        try self.fn_table_generic.append(self.arena, .{
            .key = .{
                .decl_index = decl_index,
                .type_args = try self.arena.dupe(*const Type, type_args),
            },
            .info = info,
        });

        try self.in_flight_fns.append(self.arena, key);
        defer _ = self.in_flight_fns.pop();

        const saved_active_decl = self.active_fn_decl_index;
        const saved_active_args = self.active_type_args;
        const saved_current_decl = self.current_decl;
        const saved_current_decl_index = self.current_decl_index;
        const saved_current_return_type = self.current_return_type;
        const saved_pending_ensures = self.pending_ensures;
        const saved_result_slot = self.result_slot;
        const saved_use_arg_snapshots = self.use_arg_snapshots;
        const saved_bindings = self.bindings;
        const saved_arg_snapshots = self.arg_snapshots;
        const saved_defer_stack = self.defer_stack;

        self.active_fn_decl_index = decl_index;
        self.active_type_args = type_args;
        self.bindings = .empty;
        self.arg_snapshots = .empty;
        self.defer_stack = .empty;
        defer {
            self.active_fn_decl_index = saved_active_decl;
            self.active_type_args = saved_active_args;
            self.current_decl = saved_current_decl;
            self.current_decl_index = saved_current_decl_index;
            self.current_return_type = saved_current_return_type;
            self.pending_ensures = saved_pending_ensures;
            self.result_slot = saved_result_slot;
            self.use_arg_snapshots = saved_use_arg_snapshots;
            self.bindings = saved_bindings;
            self.arg_snapshots = saved_arg_snapshots;
            self.defer_stack = saved_defer_stack;
        }

        try self.lowerFnWithInfo(decl, info);
        return info;
    }

    fn instantiateImplMethod(
        self: *Codegen,
        impl_decl_index: u32,
        method_name: []const u8,
        type_args: []const *const Type,
    ) !FnInfo {
        const key: ImplKey = .{ .impl_decl_index = impl_decl_index, .method_name = method_name, .type_args = type_args };
        if (self.findImplInstantiation(key)) |entry| return entry.info;

        const impl_decl = self.implDecl(impl_decl_index);
        const method = self.implMethod(impl_decl, method_name) orelse unreachable;
        const impl_type = try self.resolveTypeExpr(impl_decl.type_expr, null);
        const ctx: TypeParamContext = .{
            .decl_index = impl_decl_index,
            .names = method.type_params,
            .args = type_args,
            .self_type = impl_type,
        };

        var param_types = try self.arena.alloc(*const Type, method.params.len);
        for (method.params, 0..) |param, i| {
            param_types[i] = try self.resolveTypeExpr(param.type_ann, ctx);
            _ = try self.cType(param_types[i], .value);
        }
        const return_type = try self.resolveTypeExpr(method.return_type, ctx);
        _ = try self.cType(return_type, .return_);
        const symbol = try self.mangleImplName(impl_decl, impl_type, method.name, type_args);
        const info: FnInfo = .{
            .decl_index = impl_decl_index,
            .decl = method,
            .param_types = param_types,
            .return_type = return_type,
            .symbol = symbol,
        };
        try self.impl_table.append(self.arena, .{
            .key = .{
                .impl_decl_index = impl_decl_index,
                .method_name = method_name,
                .type_args = try self.arena.dupe(*const Type, type_args),
            },
            .info = info,
        });

        if (self.in_flight_impls.items.len >= max_instantiation_depth) {
            return self.fail(.{
                .infinite_instantiation = .{
                    .fn_name = method.name,
                    .span = self.fileSpanForDecl(impl_decl_index, method.name_span),
                    .depth = @intCast(max_instantiation_depth),
                    .chain = try self.instantiationChainNames(),
                },
            });
        }

        try self.in_flight_impls.append(self.arena, key);
        defer _ = self.in_flight_impls.pop();

        const saved_active_decl = self.active_fn_decl_index;
        const saved_active_args = self.active_type_args;
        const saved_current_decl = self.current_decl;
        const saved_current_decl_index = self.current_decl_index;
        const saved_current_return_type = self.current_return_type;
        const saved_pending_ensures = self.pending_ensures;
        const saved_result_slot = self.result_slot;
        const saved_use_arg_snapshots = self.use_arg_snapshots;
        const saved_bindings = self.bindings;
        const saved_arg_snapshots = self.arg_snapshots;
        const saved_defer_stack = self.defer_stack;

        self.active_fn_decl_index = null;
        self.active_type_args = &.{};
        self.bindings = .empty;
        self.arg_snapshots = .empty;
        self.defer_stack = .empty;
        defer {
            self.active_fn_decl_index = saved_active_decl;
            self.active_type_args = saved_active_args;
            self.current_decl = saved_current_decl;
            self.current_decl_index = saved_current_decl_index;
            self.current_return_type = saved_current_return_type;
            self.pending_ensures = saved_pending_ensures;
            self.result_slot = saved_result_slot;
            self.use_arg_snapshots = saved_use_arg_snapshots;
            self.bindings = saved_bindings;
            self.arg_snapshots = saved_arg_snapshots;
            self.defer_stack = saved_defer_stack;
        }

        if (self.isSyntheticStrHashImpl(impl_decl, method)) {
            try self.lowerSyntheticStrHashImpl(info);
        } else {
            try self.lowerFnWithInfo(method, info);
        }
        return info;
    }

    fn lowerSyntheticStrHashImpl(self: *Codegen, fn_info: FnInfo) !void {
        var body: std.Io.Writer.Allocating = .init(self.arena);
        const saved_writer = self.writer;
        const saved_indent = self.indent;
        self.writer = &body.writer;
        self.indent = 0;
        defer {
            self.writer = saved_writer;
            self.indent = saved_indent;
        }

        try self.writeFnSignature(fn_info, true);
        try self.w().writeAll(" {\n");
        self.indent += 1;
        try self.line("return squid_str_hash(sqp_0_self.ptr, sqp_0_self.len);", .{});
        self.indent -= 1;
        try self.w().writeAll("}\n\n");

        const code = try body.toOwnedSlice();
        try self.bodies.append(self.arena, .{ .symbol = fn_info.symbol, .code = code });
    }

    fn isSyntheticStrHashImpl(self: *Codegen, impl_decl: *const ast.ImplDecl, method: *const ast.FnDecl) bool {
        _ = self;
        return impl_decl.synthetic and
            method.synthetic and
            std.mem.eql(u8, impl_decl.trait_name, "Hash") and
            std.mem.eql(u8, method.name, "hash") and
            typeExprIsName(impl_decl.type_expr, "str");
    }

    fn cType(self: *Codegen, ty: *const Type, use: TypeUse) anyerror![]const u8 {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_ => "int64_t",
            .u64_ => "uint64_t",
            .f64_ => "double",
            .bool_ => "int8_t",
            .str_ => "SquidStr",
            .ptr_ => "void*",
            .allocator_ => "SquidAllocator*",
            .fn_ => "SquidClosure",
            .unit_ => if (use == .return_) "void" else "int8_t",
            .builtin_vec => "SquidVecHeader*",
            .builtin_hashmap => "SquidHashMapHeader*",
            .enum_ => (try self.layoutEnum(concrete)).name,
            .type_param => |type_param| {
                if (type_param.owner == .fn_ and self.active_fn_decl_index != null and type_param.decl_index == self.active_fn_decl_index.?) {
                    return self.cType(self.active_type_args[type_param.param_index], use);
                }
                unreachable;
            },
            .self_marker, .err_ => unreachable,
        };
    }

    fn cExternValueType(self: *Codegen, ty: *const Type) anyerror![]const u8 {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_ => "int64_t",
            .u64_ => "uint64_t",
            .f64_ => "double",
            .bool_ => "int8_t",
            .ptr_ => "void*",
            .str_ => "const char*",
            else => unreachable,
        };
    }

    fn cExternReturnType(self: *Codegen, ty: *const Type) anyerror![]const u8 {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_ => "int64_t",
            .u64_ => "uint64_t",
            .f64_ => "double",
            .bool_ => "int8_t",
            .ptr_ => "void*",
            .unit_ => "void",
            else => unreachable,
        };
    }

    fn layoutEnum(self: *Codegen, ty: *const Type) !EnumLayout {
        for (self.type_cache.items) |entry| {
            if (type_check.equal(entry.ty, ty)) return entry.layout;
        }

        const enum_ty = ty.enum_;
        const key: EnumKey = .{ .decl_index = enum_ty.decl_index, .type_args = enum_ty.type_args };
        for (self.in_flight_enums.items) |in_flight| {
            if (self.enumKeyEqual(in_flight, key)) {
                const enum_decl = self.enumDecl(enum_ty.decl_index);
                return self.fail(.{ .recursive_enum = .{ .enum_name = enum_decl.name, .span = self.fileSpanForDecl(enum_ty.decl_index, enum_decl.name_span) } });
            }
        }

        try self.in_flight_enums.append(self.arena, key);
        defer _ = self.in_flight_enums.pop();

        const enum_decl = self.enumDecl(enum_ty.decl_index);
        const name = try self.mangleTypeName(ty);
        const ctx: TypeParamContext = .{
            .decl_index = enum_ty.decl_index,
            .names = enum_decl.type_params,
            .args = enum_ty.type_args,
        };

        var variants = try self.arena.alloc(VariantLayout, enum_decl.variants.len);
        var max_words: u32 = 0;
        for (enum_decl.variants, 0..) |variant, variant_i| {
            var payload_types = try self.arena.alloc(*const Type, variant.payload_types.len);
            var offsets = try self.arena.alloc(u32, variant.payload_types.len);
            var words: u32 = 0;
            for (variant.payload_types, 0..) |payload_expr, payload_i| {
                const payload_ty = try self.resolveTypeExpr(payload_expr, ctx);
                payload_types[payload_i] = payload_ty;
                offsets[payload_i] = words;
                _ = try self.cType(payload_ty, .value);
                words += try self.typeWordSize(payload_ty);
            }
            max_words = @max(max_words, words);
            variants[variant_i] = .{ .payload_types = payload_types, .payload_offsets = offsets };
        }

        const layout: EnumLayout = .{
            .ty = ty,
            .name = name,
            .payload_words = max_words,
            .variants = variants,
        };
        try self.type_cache.append(self.arena, .{ .ty = ty, .layout = layout });
        return layout;
    }

    fn typeWordSize(self: *Codegen, ty: *const Type) anyerror!u32 {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_, .u64_, .f64_, .bool_, .ptr_, .allocator_ => 1,
            .str_ => 2,
            .builtin_vec, .builtin_hashmap => 1,
            .fn_ => 2,
            .unit_ => 0,
            .enum_ => blk: {
                const layout = try self.layoutEnum(concrete);
                break :blk 1 + layout.payload_words;
            },
            .type_param, .self_marker, .err_ => unreachable,
        };
    }

    fn abiSizeBytes(self: *Codegen, ty: *const Type) anyerror!u32 {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_, .u64_, .f64_, .ptr_, .allocator_, .builtin_vec, .builtin_hashmap => 8,
            .bool_ => 1,
            .str_, .fn_ => 16,
            .unit_ => 0,
            .enum_ => 8 * try self.typeWordSize(concrete),
            .type_param, .self_marker, .err_ => unreachable,
        };
    }

    fn resolveTypeExpr(self: *Codegen, type_expr: ast.TypeExpr, context: ?TypeParamContext) anyerror!*const Type {
        switch (type_expr) {
            .fn_ => |fn_expr| {
                var params = try self.arena.alloc(*const Type, fn_expr.params.len);
                for (fn_expr.params, 0..) |param_expr, i| {
                    params[i] = try self.resolveTypeExpr(param_expr, context);
                }
                var effects: effect_check.EffectSet = .empty;
                for (fn_expr.effects) |effect_ref| {
                    if (std.meta.stringToEnum(effect_check.Effect, effect_ref.name)) |effect| effects.insert(effect);
                }
                return self.allocType(.{ .fn_ = .{
                    .params = params,
                    .return_type = try self.resolveTypeExpr(fn_expr.return_type.*, context),
                    .effects = effects,
                } });
            },
            .ident => |ident_expr| return self.resolveIdentTypeExpr(ident_expr, context),
        }
    }

    fn resolveIdentTypeExpr(self: *Codegen, type_expr: ast.IdentTypeExpr, context: ?TypeParamContext) anyerror!*const Type {
        if (std.mem.eql(u8, type_expr.name, "Self")) {
            if (context) |ctx| {
                if (ctx.self_type) |self_type| return self_type;
            }
            unreachable;
        }
        if (context) |ctx| {
            for (ctx.names, 0..) |param, i| {
                if (std.mem.eql(u8, param.name, type_expr.name)) return ctx.args[i];
            }
        }

        if (std.mem.eql(u8, type_expr.name, "i64")) return self.i64_type;
        if (std.mem.eql(u8, type_expr.name, "u64")) return self.u64_type;
        if (std.mem.eql(u8, type_expr.name, "f64")) return self.f64_type;
        if (std.mem.eql(u8, type_expr.name, "bool")) return self.bool_type;
        if (std.mem.eql(u8, type_expr.name, "str")) return self.str_type;
        if (std.mem.eql(u8, type_expr.name, "ptr")) return self.ptr_type;
        if (std.mem.eql(u8, type_expr.name, "allocator")) return self.allocator_type;
        if (std.mem.eql(u8, type_expr.name, "unit")) return self.unit_type;
        if (std.mem.eql(u8, type_expr.name, "Vec")) {
            return self.allocType(.{ .builtin_vec = .{ .elem = try self.resolveTypeExpr(type_expr.args[0], context) } });
        }
        if (std.mem.eql(u8, type_expr.name, "HashMap")) {
            return self.allocType(.{ .builtin_hashmap = .{
                .key = try self.resolveTypeExpr(type_expr.args[0], context),
                .value = try self.resolveTypeExpr(type_expr.args[1], context),
            } });
        }

        const decl_index = self.findEnumDeclIndex(type_expr.name) orelse unreachable;
        var type_args = try self.arena.alloc(*const Type, type_expr.args.len);
        for (type_expr.args, 0..) |arg_expr, i| type_args[i] = try self.resolveTypeExpr(arg_expr, context);
        return self.allocEnumType(decl_index, type_args);
    }

    fn substitute(self: *Codegen, ty: *const Type) !*const Type {
        const active_decl = self.active_fn_decl_index orelse return ty;
        return type_check.instantiate(self.arena, .fn_, active_decl, self.active_type_args, ty);
    }

    fn equalitySupported(self: *Codegen, ty: *const Type) !bool {
        var stack: std.ArrayList(EnumKey) = .empty;
        return self.equalitySupportedInner(ty, &stack);
    }

    fn equalitySupportedInner(self: *Codegen, ty: *const Type, stack: *std.ArrayList(EnumKey)) !bool {
        const concrete = try self.substitute(ty);
        return switch (concrete.*) {
            .i64_, .u64_, .f64_, .bool_, .str_, .allocator_ => true,
            .ptr_, .unit_, .builtin_vec, .builtin_hashmap, .fn_, .self_marker, .err_ => false,
            .type_param => false,
            .enum_ => |enum_ty| blk: {
                const key: EnumKey = .{ .decl_index = enum_ty.decl_index, .type_args = enum_ty.type_args };
                for (stack.items) |entry| {
                    if (self.enumKeyEqual(entry, key)) break :blk false;
                }
                try stack.append(self.arena, key);
                defer _ = stack.pop();

                const enum_decl = self.enumDecl(enum_ty.decl_index);
                const ctx: TypeParamContext = .{
                    .decl_index = enum_ty.decl_index,
                    .names = enum_decl.type_params,
                    .args = enum_ty.type_args,
                };
                for (enum_decl.variants) |variant| {
                    for (variant.payload_types) |payload_expr| {
                        const payload_ty = try self.resolveTypeExpr(payload_expr, ctx);
                        if (!(try self.equalitySupportedInner(payload_ty, stack))) break :blk false;
                    }
                }
                break :blk true;
            },
        };
    }

    fn failEqualityUnsupported(self: *Codegen, ty: *const Type, span: Span) anyerror {
        const decl = self.current_decl orelse if (self.active_fn_decl_index) |idx| self.fnDecl(idx) else unreachable;
        return self.fail(.{ .eq_unsupported_at_instantiation = .{
            .instantiated_type = try self.typeStringGpa(ty),
            .span = self.fileSpanForCurrentDecl(span),
            .fn_name = decl.name,
            .type_args = try self.typeArgsStringsGpa(self.active_type_args),
        } });
    }

    fn typeStringGpa(self: *Codegen, ty: *const Type) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.gpa);
        errdefer out.deinit();
        try type_check.formatType(ty, self.ast_module, &out.writer);
        return out.toOwnedSlice();
    }

    fn typeArgsStringsGpa(self: *Codegen, type_args: []const *const Type) ![]const []const u8 {
        const items = try self.gpa.alloc([]const u8, type_args.len);
        for (type_args, 0..) |arg, i| items[i] = try self.typeStringGpa(arg);
        return items;
    }

    fn instantiationChainNames(self: *Codegen) ![]const []const u8 {
        const names = try self.gpa.alloc([]const u8, self.in_flight_fns.items.len);
        for (self.in_flight_fns.items, 0..) |key, i| names[i] = self.fnDecl(key.decl_index).name;
        return names;
    }

    fn writeFinalC(self: *Codegen, out_writer: *std.Io.Writer) !void {
        try out_writer.writeAll("#include \"squid_runtime.h\"\n");
        try out_writer.writeAll("#include <limits.h>\n");
        try out_writer.writeAll("#include <stddef.h>\n");
        try out_writer.writeAll("#include <string.h>\n\n");

        for (self.type_cache.items) |entry| {
            const struct_name = if (std.mem.startsWith(u8, entry.layout.name, "sqt_"))
                try std.fmt.allocPrint(self.arena, "sqe_{s}", .{entry.layout.name["sqt_".len..]})
            else
                try std.fmt.allocPrint(self.arena, "sqe_{s}", .{entry.layout.name});
            if (entry.layout.payload_words == 0) {
                try out_writer.print("typedef struct {s} {{ int32_t tag; }} {s};\n", .{
                    struct_name,
                    entry.layout.name,
                });
            } else {
                try out_writer.print("typedef struct {s} {{ int32_t tag; int64_t payload[{d}]; }} {s};\n", .{
                    struct_name,
                    entry.layout.payload_words,
                    entry.layout.name,
                });
            }
        }
        if (self.type_cache.items.len != 0) try out_writer.writeByte('\n');

        for (self.lambda_env_defs.items) |def| try out_writer.writeAll(def.code);
        if (self.lambda_env_defs.items.len != 0) try out_writer.writeByte('\n');

        var extern_iter = self.extern_table.iterator();
        while (extern_iter.next()) |entry| try self.writeExternPrototype(out_writer, entry.value_ptr.*);
        if (self.extern_table.count() != 0) try out_writer.writeByte('\n');

        for (self.ast_module.decls) |decl| {
            switch (decl) {
                .fn_ => |fn_decl| {
                    if (fn_decl.type_params.len != 0) continue;
                    const info = self.fn_table.get(fn_decl.name) orelse unreachable;
                    try self.writePrototype(out_writer, info);
                },
                .extern_fn, .enum_, .trait_, .impl, .import => {},
            }
        }
        for (self.fn_table_generic.items) |inst| try self.writePrototype(out_writer, inst.info);
        for (self.impl_table.items) |inst| try self.writePrototype(out_writer, inst.info);
        if (self.fn_table.count() != 0 or self.fn_table_generic.items.len != 0 or self.impl_table.items.len != 0) try out_writer.writeByte('\n');

        for (self.string_literals.items, 0..) |lit, i| {
            // Empty literals get a 1-byte placeholder (length is still 0 in the SquidStr).
            // C99 forbids zero-length arrays.
            const arr_len = if (lit.bytes.len == 0) @as(usize, 1) else lit.bytes.len;
            try out_writer.print("static const uint8_t sql_{d}[{d}] = {{", .{ i, arr_len });
            if (lit.bytes.len == 0) {
                try out_writer.writeAll("0x00");
            } else {
                for (lit.bytes, 0..) |byte, j| {
                    if (j != 0) try out_writer.writeAll(", ");
                    try out_writer.print("0x{x:0>2}", .{byte});
                }
            }
            try out_writer.writeAll("};\n");
        }
        if (self.string_literals.items.len != 0) try out_writer.writeByte('\n');

        for (self.bodies.items) |body| try out_writer.writeAll(body.code);
    }

    fn writePrototype(self: *Codegen, out_writer: *std.Io.Writer, info: FnInfo) !void {
        if (!std.mem.eql(u8, info.symbol, "sq_main")) try out_writer.writeAll("static ");
        try out_writer.print("{s} {s}(", .{ try self.cType(info.return_type, .return_), info.symbol });
        var wrote = false;
        for (info.param_types) |ty| {
            if (isUnit(ty)) continue;
            if (wrote) try out_writer.writeAll(", ");
            try out_writer.writeAll(try self.cType(ty, .value));
            wrote = true;
        }
        if (!wrote) try out_writer.writeAll("void");
        try out_writer.writeAll(");\n");
    }

    fn writeExternPrototype(self: *Codegen, out_writer: *std.Io.Writer, info: ExternInfo) !void {
        try out_writer.print("extern {s} {s}(", .{ try self.cExternReturnType(info.return_type), info.symbol });
        var wrote = false;
        for (info.param_types) |ty| {
            const concrete = try self.substitute(ty);
            if (concrete.* == .str_) {
                if (wrote) try out_writer.writeAll(", ");
                try out_writer.writeAll("const char*, int64_t");
                wrote = true;
                continue;
            }
            if (wrote) try out_writer.writeAll(", ");
            try out_writer.writeAll(try self.cExternValueType(concrete));
            wrote = true;
        }
        if (!wrote) try out_writer.writeAll("void");
        try out_writer.writeAll(");\n");
    }

    fn writeFnSignature(self: *Codegen, info: FnInfo, include_names: bool) !void {
        if (!std.mem.eql(u8, info.symbol, "sq_main")) try self.w().writeAll("static ");
        try self.w().print("{s} {s}(", .{ try self.cType(info.return_type, .return_), info.symbol });
        var wrote = false;
        var local_index: u32 = 0;
        for (info.decl.params, info.param_types) |param, ty| {
            if (isUnit(ty)) continue;
            if (wrote) try self.w().writeAll(", ");
            try self.w().writeAll(try self.cType(ty, .value));
            if (include_names) {
                const name = try self.paramCName(param.name, local_index);
                try self.w().print(" {s}", .{name});
            }
            local_index += 1;
            wrote = true;
        }
        if (!wrote) try self.w().writeAll("void");
        try self.w().writeAll(")");
    }

    fn writeOutputFile(self: *Codegen, output_path: []const u8, bytes: []const u8) !void {
        const path_z = try self.arena.dupeZ(u8, output_path);
        const file = std.c.fopen(path_z, "wb") orelse return error.CEmitOpenFailed;
        defer _ = std.c.fclose(file);
        if (bytes.len == 0) return;
        const written = std.c.fwrite(bytes.ptr, 1, bytes.len, file);
        if (written != bytes.len) return error.CEmitWriteFailed;
    }

    fn w(self: *Codegen) *std.Io.Writer {
        return self.writer orelse unreachable;
    }

    fn line(self: *Codegen, comptime fmt: []const u8, args: anytype) !void {
        var i: usize = 0;
        while (i < self.indent) : (i += 1) try self.w().writeAll("    ");
        try self.w().print(fmt, args);
        try self.w().writeByte('\n');
    }

    fn tempName(self: *Codegen, prefix: []const u8) ![]const u8 {
        const name = try std.fmt.allocPrint(self.arena, "__squid_{s}_{d}", .{ prefix, self.temp_index });
        self.temp_index += 1;
        return name;
    }

    fn localCName(self: *Codegen, name: []const u8) ![]const u8 {
        const c_name = try std.fmt.allocPrint(self.arena, "sqv_{d}_{s}", .{ self.temp_index, name });
        self.temp_index += 1;
        return c_name;
    }

    fn paramCName(self: *Codegen, name: []const u8, index: u32) ![]const u8 {
        return std.fmt.allocPrint(self.arena, "sqp_{d}_{s}", .{ index, name });
    }

    fn mangleFnName(self: *Codegen, name: []const u8, type_args: []const *const Type) ![]const u8 {
        if (std.mem.eql(u8, name, "main") and type_args.len == 0) return self.arena.dupe(u8, "sq_main");

        var out: std.Io.Writer.Allocating = .init(self.arena);
        try out.writer.writeAll("sq");
        try self.writeMangleSegment(&out.writer, name);
        for (type_args) |arg| {
            const payload = try self.typeManglePayload(arg);
            try self.writeMangleSegment(&out.writer, payload);
        }
        return out.toOwnedSlice();
    }

    fn mangleImplName(
        self: *Codegen,
        impl_decl: *const ast.ImplDecl,
        impl_type: *const Type,
        method_name: []const u8,
        type_args: []const *const Type,
    ) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        try out.writer.writeAll("sq_impl");
        try self.writeMangleSegment(&out.writer, impl_decl.trait_name);
        try self.writeMangleSegment(&out.writer, try self.typeManglePayload(impl_type));
        try self.writeMangleSegment(&out.writer, method_name);
        for (type_args) |arg| {
            try self.writeMangleSegment(&out.writer, try self.typeManglePayload(arg));
        }
        return out.toOwnedSlice();
    }

    fn mangleTypeName(self: *Codegen, ty: *const Type) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        try out.writer.writeAll("sqt_");
        try out.writer.writeAll(try self.typeManglePayload(ty));
        return out.toOwnedSlice();
    }

    fn typeManglePayload(self: *Codegen, ty: *const Type) anyerror![]const u8 {
        var out: std.Io.Writer.Allocating = .init(self.arena);
        try self.writeTypeManglePayload(&out.writer, ty);
        return out.toOwnedSlice();
    }

    fn writeTypeManglePayload(self: *Codegen, out_writer: *std.Io.Writer, ty: *const Type) anyerror!void {
        const concrete = try self.substitute(ty);
        switch (concrete.*) {
            .i64_ => try out_writer.writeAll("i64"),
            .u64_ => try out_writer.writeAll("u64"),
            .f64_ => try out_writer.writeAll("f64"),
            .bool_ => try out_writer.writeAll("bool"),
            .str_ => try out_writer.writeAll("str"),
            .ptr_ => try out_writer.writeAll("ptr"),
            .allocator_ => try out_writer.writeAll("allocator"),
            .unit_ => try out_writer.writeAll("unit"),
            .enum_ => |enum_ty| {
                const enum_name = self.enumDecl(enum_ty.decl_index).name;
                try out_writer.print("{d}_{s}", .{ enum_name.len, enum_name });
                for (enum_ty.type_args) |arg| {
                    const payload = try self.typeManglePayload(arg);
                    try self.writeMangleSegment(out_writer, payload);
                }
            },
            .builtin_vec => |vec_ty| {
                try out_writer.writeAll("3_Vec");
                const payload = try self.typeManglePayload(vec_ty.elem);
                try self.writeMangleSegment(out_writer, payload);
            },
            .builtin_hashmap => |map_ty| {
                try out_writer.writeAll("7_HashMap");
                const key = try self.typeManglePayload(map_ty.key);
                const value = try self.typeManglePayload(map_ty.value);
                try self.writeMangleSegment(out_writer, key);
                try self.writeMangleSegment(out_writer, value);
            },
            .fn_ => |fn_ty| {
                try out_writer.writeAll("2_fn");
                for (fn_ty.params) |param| {
                    const payload = try self.typeManglePayload(param);
                    try self.writeMangleSegment(out_writer, payload);
                }
                const ret = try self.typeManglePayload(fn_ty.return_type);
                try self.writeMangleSegment(out_writer, ret);
                var effects = fn_ty.effects.iterator();
                while (effects.next()) |effect| {
                    try self.writeMangleSegment(out_writer, @tagName(effect));
                }
            },
            .type_param, .self_marker, .err_ => unreachable,
        }
    }

    fn writeMangleSegment(_: *Codegen, out_writer: *std.Io.Writer, text: []const u8) !void {
        try out_writer.print("_{d}_{s}", .{ text.len, text });
    }

    fn lookup(self: *Codegen, name: []const u8) ?Binding {
        if (self.use_arg_snapshots) {
            var i = self.arg_snapshots.items.len;
            while (i > 0) {
                i -= 1;
                if (std.mem.eql(u8, self.arg_snapshots.items[i].name, name)) return self.arg_snapshots.items[i];
            }
        }
        return self.lookupLive(name);
    }

    fn lookupLive(self: *Codegen, name: []const u8) ?Binding {
        var i = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, self.bindings.items[i].name, name)) return self.bindings.items[i];
        }
        return null;
    }

    fn findFnInstantiation(self: *Codegen, key: FnKey) ?FnInstantiation {
        for (self.fn_table_generic.items) |entry| {
            if (self.fnKeyEqual(entry.key, key)) return entry;
        }
        return null;
    }

    fn fnKeyEqual(self: *Codegen, a: FnKey, b: FnKey) bool {
        _ = self;
        if (a.decl_index != b.decl_index) return false;
        if (a.type_args.len != b.type_args.len) return false;
        for (a.type_args, b.type_args) |lhs, rhs| {
            if (!type_check.equal(lhs, rhs)) return false;
        }
        return true;
    }

    fn findImplInstantiation(self: *Codegen, key: ImplKey) ?ImplInstantiation {
        for (self.impl_table.items) |entry| {
            if (self.implKeyEqual(entry.key, key)) return entry;
        }
        return null;
    }

    fn implKeyEqual(self: *Codegen, a: ImplKey, b: ImplKey) bool {
        _ = self;
        if (a.impl_decl_index != b.impl_decl_index) return false;
        if (!std.mem.eql(u8, a.method_name, b.method_name)) return false;
        if (a.type_args.len != b.type_args.len) return false;
        for (a.type_args, b.type_args) |lhs, rhs| {
            if (!type_check.equal(lhs, rhs)) return false;
        }
        return true;
    }

    fn enumKeyEqual(self: *Codegen, a: EnumKey, b: EnumKey) bool {
        _ = self;
        if (a.decl_index != b.decl_index) return false;
        if (a.type_args.len != b.type_args.len) return false;
        for (a.type_args, b.type_args) |lhs, rhs| {
            if (!type_check.equal(lhs, rhs)) return false;
        }
        return true;
    }

    fn fnDecl(self: *Codegen, decl_index: u32) *const ast.FnDecl {
        return switch (self.ast_module.decls[decl_index]) {
            .fn_ => |*decl| decl,
            else => unreachable,
        };
    }

    fn implDecl(self: *Codegen, decl_index: u32) *const ast.ImplDecl {
        return switch (self.ast_module.decls[decl_index]) {
            .impl => |*decl| decl,
            else => unreachable,
        };
    }

    fn implMethod(self: *Codegen, impl_decl: *const ast.ImplDecl, method_name: []const u8) ?*const ast.FnDecl {
        _ = self;
        for (impl_decl.methods) |*method| {
            if (std.mem.eql(u8, method.name, method_name)) return method;
        }
        return null;
    }

    fn enumDecl(self: *Codegen, decl_index: u32) *const ast.EnumDecl {
        return switch (self.ast_module.decls[decl_index]) {
            .enum_ => |*decl| decl,
            else => unreachable,
        };
    }

    fn findEnumDeclIndex(self: *Codegen, name: []const u8) ?u32 {
        for (self.ast_module.decls, 0..) |decl, i| {
            switch (decl) {
                .enum_ => |enum_decl| if (std.mem.eql(u8, enum_decl.name, name)) return @intCast(i),
                .fn_, .extern_fn, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn findImplDeclIndex(self: *Codegen, target: *const ast.ImplDecl) ?u32 {
        for (self.ast_module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .impl => |*impl_decl| if (impl_decl == target) return @intCast(i),
                .fn_, .extern_fn, .enum_, .trait_, .import => {},
            }
        }
        return null;
    }

    fn findImplDeclIndexForTraitAndType(self: *Codegen, trait_decl_index: u32, receiver_type: *const Type) !?u32 {
        const trait_name = switch (self.ast_module.decls[trait_decl_index]) {
            .trait_ => |decl| decl.name,
            else => return null,
        };
        for (self.ast_module.decls, 0..) |decl, i| {
            const impl_decl = switch (decl) {
                .impl => |node| node,
                else => continue,
            };
            if (!std.mem.eql(u8, impl_decl.trait_name, trait_name)) continue;
            const impl_type = try self.resolveTypeExpr(impl_decl.type_expr, null);
            if (type_check.equal(impl_type, receiver_type)) return @intCast(i);
        }
        return null;
    }

    fn findFnDeclIndex(self: *Codegen, target: *const ast.FnDecl) ?u32 {
        for (self.ast_module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .fn_ => |*fn_decl| if (fn_decl == target) return @intCast(i),
                .extern_fn, .enum_, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn findExternDeclIndex(self: *Codegen, target: *const ast.ExternFnDecl) ?u32 {
        for (self.ast_module.decls, 0..) |*decl, i| {
            switch (decl.*) {
                .extern_fn => |*extern_decl| if (extern_decl == target) return @intCast(i),
                .fn_, .enum_, .trait_, .impl, .import => {},
            }
        }
        return null;
    }

    fn emitLinkSidecar(self: *Codegen, output_path: []const u8) !void {
        const sidecar_path = try std.fmt.allocPrint(self.arena, "{s}.link.txt", .{output_path});
        var seen = std.StringHashMap(void).init(self.arena);
        var libs = std.ArrayList([]const u8).empty;
        for (self.ast_module.decls) |decl| {
            switch (decl) {
                .extern_fn => |extern_decl| {
                    if (std.mem.eql(u8, extern_decl.library, "c")) continue;
                    const gop = try seen.getOrPut(extern_decl.library);
                    if (!gop.found_existing) try libs.append(self.arena, extern_decl.library);
                },
                .fn_, .enum_, .trait_, .impl, .import => {},
            }
        }
        std.mem.sort([]const u8, libs.items, {}, struct {
            fn lessThan(_: void, lhs: []const u8, rhs: []const u8) bool {
                return std.mem.lessThan(u8, lhs, rhs);
            }
        }.lessThan);
        var out = std.Io.Writer.Allocating.init(self.arena);
        for (libs.items) |lib| {
            try out.writer.print("-l{s}\n", .{lib});
        }
        const bytes = try out.toOwnedSlice();
        try self.writeOutputFile(sidecar_path, bytes);
    }

    fn lookupVariantIndex(self: *Codegen, decl_index: u32, name: []const u8) ?usize {
        const decl = self.enumDecl(decl_index);
        for (decl.variants, 0..) |variant, i| {
            if (std.mem.eql(u8, variant.name, name)) return i;
        }
        return null;
    }

    fn fileSpanForDecl(self: *const Codegen, decl_index: u32, span: Span) import_driver.FileSpan {
        const file = if (decl_index < self.check_result.decl_files.len) self.check_result.decl_files[decl_index] else 0;
        return .{ .span = span, .file = file };
    }

    fn fileSpanForCurrentDecl(self: *const Codegen, span: Span) import_driver.FileSpan {
        if (self.current_decl_index) |decl_index| return self.fileSpanForDecl(decl_index, span);
        if (self.active_fn_decl_index) |decl_index| return self.fileSpanForDecl(decl_index, span);
        return .{ .span = span, .file = 0 };
    }

    fn allocType(self: *Codegen, ty: Type) !*const Type {
        const ptr = try self.arena.create(Type);
        ptr.* = ty;
        return ptr;
    }

    fn allocEnumType(self: *Codegen, decl_index: u32, type_args: []const *const Type) !*const Type {
        const stored_args = try self.arena.dupe(*const Type, type_args);
        return self.allocType(.{ .enum_ = .{ .decl_index = decl_index, .type_args = stored_args } });
    }

    fn fail(self: *Codegen, err: CodegenError) anyerror {
        _ = self;
        last_error = err;
        return switch (err) {
            .backend_disabled => error.LlvmBackendDisabled,
            .builtin_not_supported => error.BuiltinNotSupported,
            .recursive_enum => error.RecursiveEnum,
            .infinite_instantiation => error.InfiniteInstantiation,
            .eq_unsupported_at_instantiation => error.EqUnsupportedAtInstantiation,
            .llvm_verify_failed => error.LlvmVerifyFailed,
            .c_emit_failed => error.CEmitFailed,
        };
    }
};

fn isUnit(ty: *const Type) bool {
    return switch (ty.*) {
        .unit_ => true,
        else => false,
    };
}

fn isPlainIdent(code: []const u8) bool {
    if (code.len == 0) return false;
    if (!(std.ascii.isAlphabetic(code[0]) or code[0] == '_')) return false;
    for (code[1..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    }
    return true;
}

fn hashMapKeyKind(ty: *const Type) u32 {
    return switch (ty.*) {
        .i64_ => 0,
        .str_ => 1,
        .u64_ => 2,
        else => unreachable,
    };
}

fn typeExprIsName(type_expr: ast.TypeExpr, name: []const u8) bool {
    return switch (type_expr) {
        .ident => |ident| std.mem.eql(u8, ident.name, name) and ident.args.len == 0,
        .fn_ => false,
    };
}

fn containsTypeParam(ty: *const Type) bool {
    return switch (ty.*) {
        .i64_, .u64_, .f64_, .bool_, .str_, .ptr_, .allocator_, .unit_, .self_marker, .err_ => false,
        .type_param => true,
        .builtin_vec => |vec_ty| containsTypeParam(vec_ty.elem),
        .builtin_hashmap => |map_ty| containsTypeParam(map_ty.key) or containsTypeParam(map_ty.value),
        .fn_ => |fn_ty| {
            for (fn_ty.params) |param| {
                if (containsTypeParam(param)) return true;
            }
            return containsTypeParam(fn_ty.return_type);
        },
        .enum_ => |enum_ty| {
            for (enum_ty.type_args) |arg| {
                if (containsTypeParam(arg)) return true;
            }
            return false;
        },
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
