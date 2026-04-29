const std = @import("std");
const Io = std.Io;
const squid = @import("squid");

const fatal = std.process.fatal;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    if (args.len < 2) usageAndExit();

    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "lex")) {
        if (args.len < 3) usageAndExit();
        try cmdLex(io, init.gpa, args[2]);
        return;
    }
    if (std.mem.eql(u8, cmd, "parse")) {
        if (args.len < 3) usageAndExit();
        try cmdParse(io, init.gpa, args[2]);
        return;
    }
    if (std.mem.eql(u8, cmd, "check")) {
        if (args.len < 3) usageAndExit();
        try cmdCheck(io, init.gpa, args[2]);
        return;
    }
    if (std.mem.eql(u8, cmd, "run")) {
        if (args.len < 3) usageAndExit();
        try cmdRun(io, init.gpa, args[2]);
        return;
    }
    usageAndExit();
}

fn usageAndExit() noreturn {
    std.log.err("usage: squidc <lex|parse|check|run> <file.sq>", .{});
    std.process.exit(2);
}

fn cmdLex(io: Io, gpa: std.mem.Allocator, path: []const u8) !void {
    const source = readSource(io, gpa, path);
    defer gpa.free(source);

    var result = try squid.tokenize(gpa, source);
    defer result.deinit(gpa);

    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_writer.interface;

    for (result.tokens) |t| {
        const slice = source[t.span.start..t.span.end];
        try stdout.print("{s}\t{d}..{d}\t", .{ @tagName(t.kind), t.span.start, t.span.end });
        try writeEscaped(stdout, slice);
        try stdout.writeByte('\n');
    }
    try stdout.flush();

    if (result.errors.len > 0) {
        try writeLexErrors(io, result.errors);
        std.process.exit(1);
    }
}

fn cmdParse(io: Io, gpa: std.mem.Allocator, path: []const u8) !void {
    const source = readSource(io, gpa, path);
    defer gpa.free(source);

    var lex_result = try squid.tokenize(gpa, source);
    defer lex_result.deinit(gpa);

    if (lex_result.errors.len > 0) {
        try writeLexErrors(io, lex_result.errors);
        std.process.exit(1);
    }

    var parse_result = try squid.parse(gpa, source, lex_result.tokens);
    defer parse_result.deinit();

    if (parse_result.errors.len > 0) {
        try writeParseErrors(io, parse_result.errors);
        std.process.exit(1);
    }

    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_writer.interface;

    try printModule(stdout, parse_result.module);
    try stdout.writeByte('\n');
    try stdout.flush();
}

fn cmdCheck(io: Io, gpa: std.mem.Allocator, path: []const u8) !void {
    const source = readSource(io, gpa, path);
    defer gpa.free(source);

    var lex_result = try squid.tokenize(gpa, source);
    defer lex_result.deinit(gpa);

    if (lex_result.errors.len > 0) {
        try writeLexErrors(io, lex_result.errors);
        std.process.exit(1);
    }

    var parse_result = try squid.parse(gpa, source, lex_result.tokens);
    defer parse_result.deinit();

    if (parse_result.errors.len > 0) {
        try writeParseErrors(io, parse_result.errors);
        std.process.exit(1);
    }

    var check_result = try squid.check(gpa, &parse_result.module);
    defer check_result.deinit();

    if (check_result.errors.len > 0) {
        try writeEffectErrors(io, source, check_result.errors);
        std.process.exit(1);
    }
}

fn cmdRun(io: Io, gpa: std.mem.Allocator, path: []const u8) !void {
    const source = readSource(io, gpa, path);
    defer gpa.free(source);

    var lex_result = try squid.tokenize(gpa, source);
    defer lex_result.deinit(gpa);

    if (lex_result.errors.len > 0) {
        try writeLexErrors(io, lex_result.errors);
        std.process.exit(1);
    }

    var parse_result = try squid.parse(gpa, source, lex_result.tokens);
    defer parse_result.deinit();

    if (parse_result.errors.len > 0) {
        try writeParseErrors(io, parse_result.errors);
        std.process.exit(1);
    }

    var check_result = try squid.check(gpa, &parse_result.module);
    defer check_result.deinit();

    if (check_result.errors.len > 0) {
        try writeEffectErrors(io, source, check_result.errors);
        std.process.exit(1);
    }

    const result = try squid.run(gpa, &parse_result.module);
    switch (result) {
        .ok => |n| {
            var stdout_buf: [64]u8 = undefined;
            var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
            const stdout = &stdout_writer.interface;
            try stdout.print("{d}\n", .{n});
            try stdout.flush();
        },
        .runtime_error => |e| {
            var stderr_buf: [4096]u8 = undefined;
            var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
            const stderr = &stderr_writer.interface;
            try stderr.print("runtime error: {s} at {d}..{d}\n", .{
                @tagName(e.kind),
                e.span.start,
                e.span.end,
            });
            try stderr.flush();
            std.process.exit(1);
        },
    }
}

fn readSource(io: Io, gpa: std.mem.Allocator, path: []const u8) []u8 {
    return Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(std.math.maxInt(u32))) catch |err|
        fatal("cannot read {s}: {t}", .{ path, err });
}

fn writeLexErrors(io: Io, errors: []const squid.LexError) anyerror!void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (errors) |e| {
        try stderr.print("lex error: {s} at {d}..{d}\n", .{
            @tagName(e.kind),
            e.span.start,
            e.span.end,
        });
    }
    try stderr.flush();
}

fn writeParseErrors(io: Io, errors: []const squid.ParseError) anyerror!void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (errors) |e| {
        try stderr.print("parse error: {s} at {d}..{d}\n", .{
            @tagName(e.kind),
            e.span.start,
            e.span.end,
        });
    }
    try stderr.flush();
}

fn writeEffectErrors(io: Io, source: []const u8, errors: []const squid.EffectError) anyerror!void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (errors) |e| {
        switch (e) {
            .missing_effect => |m| {
                const fn_name = source[m.fn_name_span.start..m.fn_name_span.end];
                try stderr.print(
                    "effect error: missing_effect !{s} in fn `{s}` at {d}..{d}\n  call site: {d}..{d}\n",
                    .{
                        @tagName(m.effect),
                        fn_name,
                        m.fn_name_span.start,
                        m.fn_name_span.end,
                        m.call_span.start,
                        m.call_span.end,
                    },
                );
            },
            .unknown_effect => |u| {
                const fn_name = source[u.fn_name_span.start..u.fn_name_span.end];
                const ref = source[u.ref_span.start..u.ref_span.end];
                try stderr.print(
                    "effect error: unknown_effect {s} in fn `{s}` at {d}..{d}\n  declared at: {d}..{d}\n",
                    .{
                        ref,
                        fn_name,
                        u.fn_name_span.start,
                        u.fn_name_span.end,
                        u.ref_span.start,
                        u.ref_span.end,
                    },
                );
            },
            .duplicate_effect => |d| {
                const fn_name = source[d.fn_name_span.start..d.fn_name_span.end];
                try stderr.print(
                    "effect error: duplicate_effect !{s} in fn `{s}` at {d}..{d}\n  declared at: {d}..{d}\n",
                    .{
                        @tagName(d.effect),
                        fn_name,
                        d.fn_name_span.start,
                        d.fn_name_span.end,
                        d.ref_span.start,
                        d.ref_span.end,
                    },
                );
            },
        }
    }
    try stderr.flush();
}

fn writeEscaped(w: *Io.Writer, slice: []const u8) !void {
    for (slice) |b| {
        switch (b) {
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => try w.writeByte(b),
        }
    }
}

fn printModule(w: *Io.Writer, module: squid.Module) anyerror!void {
    try w.writeAll("(module");
    if (module.decls.len == 0) {
        try w.writeByte(')');
        return;
    }
    try w.writeByte('\n');
    for (module.decls) |decl| {
        try printFnDecl(w, decl, 2);
    }
    try w.writeByte(')');
}

fn printFnDecl(w: *Io.Writer, decl: squid.FnDecl, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    try w.print("(fn {s} ", .{decl.name});
    try printParams(w, decl.params);
    try w.print(" (return-type {s}) ", .{decl.return_type.name});
    try printEffects(w, decl.effects);
    try w.writeByte('\n');
    try printLabeledBlock(w, "body", decl.body, indent + 2);
    try w.writeByte('\n');
    try writeIndent(w, indent);
    try w.writeByte(')');
    try w.writeByte('\n');
}

fn printParams(w: *Io.Writer, params: []const squid.Param) anyerror!void {
    try w.writeAll("(params");
    for (params) |param| {
        try w.print(" (param {s} {s})", .{ param.name, param.type_ann.name });
    }
    try w.writeByte(')');
}

fn printEffects(w: *Io.Writer, effects: []const squid.EffectRef) anyerror!void {
    try w.writeAll("(effects");
    for (effects) |effect| {
        try w.print(" {s}", .{effect.name});
    }
    try w.writeByte(')');
}

fn printLabeledBlock(w: *Io.Writer, label: []const u8, block: squid.Block, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    try w.print("({s}", .{label});
    if (block.stmts.len == 0) {
        try w.writeByte(')');
        return;
    }
    try w.writeByte('\n');
    for (block.stmts) |stmt| {
        try printStmt(w, stmt, indent + 2);
        try w.writeByte('\n');
    }
    try writeIndent(w, indent);
    try w.writeByte(')');
}

fn printStmt(w: *Io.Writer, stmt: squid.Stmt, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    switch (stmt) {
        .let_ => |node| {
            try w.print("(let {s} ", .{node.name});
            try printExpr(w, node.value);
            try w.writeByte(')');
        },
        .return_ => |node| {
            try w.writeAll("(return ");
            try printExpr(w, node.value);
            try w.writeByte(')');
        },
        .if_ => |node| {
            try w.writeAll("(if ");
            try printExpr(w, node.cond);
            try w.writeByte('\n');
            try printLabeledBlock(w, "then", node.then_block, indent + 2);
            if (node.else_branch) |else_branch| {
                try w.writeByte('\n');
                switch (else_branch) {
                    .block => |block| try printLabeledBlock(w, "else", block, indent + 2),
                    .if_ => |nested| {
                        try writeIndent(w, indent + 2);
                        try w.writeAll("(else\n");
                        try printStmt(w, .{ .if_ = nested.* }, indent + 4);
                        try w.writeByte('\n');
                        try writeIndent(w, indent + 2);
                        try w.writeByte(')');
                    },
                }
            }
            try w.writeByte(')');
        },
        .while_ => |node| {
            try w.writeAll("(while ");
            try printExpr(w, node.cond);
            try w.writeByte('\n');
            try printLabeledBlock(w, "body", node.body, indent + 2);
            try w.writeByte(')');
        },
        .assign => |node| {
            try w.print("(assign {s} ", .{node.target});
            try printExpr(w, node.value);
            try w.writeByte(')');
        },
        .expr => |node| try printExpr(w, node.expr),
    }
}

fn printExpr(w: *Io.Writer, expr: *const squid.Expr) anyerror!void {
    switch (expr.*) {
        .int_lit => |node| try w.print("{d}", .{node.value}),
        .bool_lit => |node| try w.writeAll(if (node.value) "true" else "false"),
        .str_lit => |node| try w.writeAll(node.raw),
        .ident => |node| try w.writeAll(node.name),
        .binary => |node| {
            try w.print("({s} ", .{binaryOpText(node.op)});
            try printExpr(w, node.lhs);
            try w.writeByte(' ');
            try printExpr(w, node.rhs);
            try w.writeByte(')');
        },
        .unary => |node| {
            try w.writeAll("(- ");
            try printExpr(w, node.operand);
            try w.writeByte(')');
        },
        .call => |node| {
            try w.print("(call {s}", .{node.callee.name});
            for (node.args) |arg| {
                try w.writeByte(' ');
                try printExpr(w, arg);
            }
            try w.writeByte(')');
        },
        .field => |node| {
            try w.writeAll("(field ");
            try printExpr(w, node.receiver);
            try w.print(" {s})", .{node.name});
        },
    }
}

fn binaryOpText(op: squid.BinaryOp) []const u8 {
    return switch (op) {
        .add => "+",
        .sub => "-",
        .eq => "==",
        .neq => "!=",
        .lt => "<",
        .lte => "<=",
        .gt => ">",
        .gte => ">=",
    };
}

fn writeIndent(w: *Io.Writer, indent: usize) anyerror!void {
    var i: usize = 0;
    while (i < indent) : (i += 1) {
        try w.writeByte(' ');
    }
}
