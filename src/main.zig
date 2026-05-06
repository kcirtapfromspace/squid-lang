const std = @import("std");
const Io = std.Io;
const squid = @import("squid");
const diagnostics_json = @import("diagnostics_json.zig");
const formatter = @import("formatter.zig");
const lsp = @import("lsp.zig");
const llm_bench = @import("llm_bench");

const fatal = std.process.fatal;

const DiagnosticFormat = enum {
    json,
    text,
};

const CheckArgs = struct {
    path: []const u8,
    format: DiagnosticFormat,
};

const CompileArgs = struct {
    path: []const u8,
    output_path: []const u8,
    format: DiagnosticFormat,
};

const FmtMode = enum {
    stdout,
    check,
    write,
    stdin,
};

const FmtArgs = struct {
    mode: FmtMode,
    path: ?[]const u8,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    if (args.len < 2) usageAndExit();

    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "lex")) {
        try cmdLex(io, init.gpa, parseSinglePathArg(args[2..]));
        return;
    }
    if (std.mem.eql(u8, cmd, "parse")) {
        try cmdParse(io, init.gpa, parseSinglePathArg(args[2..]));
        return;
    }
    if (std.mem.eql(u8, cmd, "check")) {
        const check_args = parseCheckArgs(args[2..]);
        try cmdCheck(io, init.gpa, check_args.path, check_args.format);
        return;
    }
    if (std.mem.eql(u8, cmd, "fmt")) {
        try cmdFmt(io, init.gpa, parseFmtArgs(args[2..]));
        return;
    }
    if (std.mem.eql(u8, cmd, "lsp")) {
        try cmdLsp(io, init.gpa, parseLspArgs(args[2..]));
        return;
    }
    if (std.mem.eql(u8, cmd, "llm-bench")) {
        try llm_bench.runCli(io, init.gpa, args[2..]);
        return;
    }
    if (std.mem.eql(u8, cmd, "compile")) {
        const compile_args = try parseCompileArgs(arena, args[2..]);
        try cmdCompile(io, init.gpa, compile_args);
        return;
    }
    if (std.mem.eql(u8, cmd, "emit-c")) {
        const emit_c_args = try parseEmitCArgs(arena, args[2..]);
        try cmdEmitC(io, init.gpa, emit_c_args);
        return;
    }
    if (std.mem.eql(u8, cmd, "run")) {
        try cmdRun(io, init.gpa, parseRunPathArg(args[2..]));
        return;
    }
    usageAndExit();
}

fn usageAndExit() noreturn {
    std.log.err("{s}", .{
        \\usage:
        \\  squidc lex <file.sq>
        \\  squidc parse <file.sq>
        \\  squidc check [--format=json|text] <file.sq>
        \\  squidc fmt <file.sq>
        \\  squidc fmt --check <file.sq>
        \\  squidc fmt --write <file.sq>
        \\  squidc fmt --stdin
        \\  squidc lsp [--log <path>]
        \\  squidc llm-bench [--metric=ssc|cer|str|drr|hrs|all] [--lang=squid|rust|zig|python] [--format=tsv|json] [--corpus=<path>] [--baseline=synthetic|<run_path>] [corpus_path]
        \\  squidc compile [--format=json|text] <file.sq> [-o <output.ll>]
        \\  squidc emit-c [--format=json|text] <file.sq> [-o <output.c>]
        \\  squidc run <file.sq>
    });
    std.process.exit(2);
}

fn parseSinglePathArg(args: []const []const u8) []const u8 {
    if (args.len != 1) usageAndExit();
    if (std.mem.startsWith(u8, args[0], "--")) usageAndExit();
    return args[0];
}

fn parseCheckArgs(args: []const []const u8) CheckArgs {
    var path: ?[]const u8 = null;
    var format: DiagnosticFormat = .json;

    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--format")) usageAndExit();
        if (std.mem.startsWith(u8, arg, "--format=")) {
            const value = arg["--format=".len..];
            if (value.len == 0) usageAndExit();
            format = parseDiagnosticFormat(value) orelse usageAndExit();
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--")) usageAndExit();
        if (path != null) usageAndExit();
        path = arg;
    }

    return .{
        .path = path orelse usageAndExit(),
        .format = format,
    };
}

fn parseCompileArgs(arena: std.mem.Allocator, args: []const []const u8) !CompileArgs {
    var path: ?[]const u8 = null;
    var output_path: ?[]const u8 = null;
    var format: DiagnosticFormat = .json;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-o")) {
            if (output_path != null) usageAndExit();
            i += 1;
            if (i >= args.len) usageAndExit();
            if (std.mem.startsWith(u8, args[i], "--")) usageAndExit();
            output_path = args[i];
            continue;
        }
        if (std.mem.eql(u8, arg, "--format")) usageAndExit();
        if (std.mem.startsWith(u8, arg, "--format=")) {
            const value = arg["--format=".len..];
            if (value.len == 0) usageAndExit();
            format = parseDiagnosticFormat(value) orelse usageAndExit();
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--")) usageAndExit();
        if (path != null) usageAndExit();
        path = arg;
    }

    const input_path = path orelse usageAndExit();
    return .{
        .path = input_path,
        .output_path = output_path orelse try defaultCompileOutputPath(arena, input_path),
        .format = format,
    };
}

fn parseEmitCArgs(arena: std.mem.Allocator, args: []const []const u8) !CompileArgs {
    var parsed = try parseCompileArgs(arena, args);
    var explicit_output = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "-o")) {
            explicit_output = true;
            break;
        }
    }
    if (!explicit_output) parsed.output_path = try defaultEmitCOutputPath(arena, parsed.path);
    return parsed;
}

fn parseRunPathArg(args: []const []const u8) []const u8 {
    var path: ?[]const u8 = null;

    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--format") or std.mem.startsWith(u8, arg, "--format=")) {
            usageAndExit();
        }
        if (std.mem.startsWith(u8, arg, "--")) usageAndExit();
        if (path != null) usageAndExit();
        path = arg;
    }

    return path orelse usageAndExit();
}

fn defaultCompileOutputPath(arena: std.mem.Allocator, input_path: []const u8) ![]const u8 {
    if (std.mem.endsWith(u8, input_path, ".sq")) {
        return std.fmt.allocPrint(arena, "{s}.ll", .{input_path[0 .. input_path.len - 3]});
    }
    return std.fmt.allocPrint(arena, "{s}.ll", .{input_path});
}

fn defaultEmitCOutputPath(arena: std.mem.Allocator, input_path: []const u8) ![]const u8 {
    if (std.mem.endsWith(u8, input_path, ".sq")) {
        return std.fmt.allocPrint(arena, "{s}.c", .{input_path[0 .. input_path.len - 3]});
    }
    return std.fmt.allocPrint(arena, "{s}.c", .{input_path});
}

fn parseFmtArgs(args: []const []const u8) FmtArgs {
    var mode: FmtMode = .stdout;
    var mode_set = false;
    var path: ?[]const u8 = null;

    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--check")) {
            if (mode_set) usageAndExit();
            mode = .check;
            mode_set = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--write")) {
            if (mode_set) usageAndExit();
            mode = .write;
            mode_set = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--stdin")) {
            if (mode_set) usageAndExit();
            mode = .stdin;
            mode_set = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--format") or std.mem.startsWith(u8, arg, "--format=")) {
            usageAndExit();
        }
        if (std.mem.startsWith(u8, arg, "--")) usageAndExit();
        if (path != null) usageAndExit();
        path = arg;
    }

    switch (mode) {
        .stdin => {
            if (path != null) usageAndExit();
            return .{ .mode = .stdin, .path = null };
        },
        .stdout, .check, .write => return .{
            .mode = mode,
            .path = path orelse usageAndExit(),
        },
    }
}

fn parseLspArgs(args: []const []const u8) lsp.LspArgs {
    var log_path: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--log")) {
            if (log_path != null) usageAndExit();
            i += 1;
            if (i >= args.len) usageAndExit();
            if (std.mem.startsWith(u8, args[i], "--")) usageAndExit();
            log_path = args[i];
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--")) usageAndExit();
        usageAndExit();
    }
    return .{ .log_path = log_path };
}

fn parseDiagnosticFormat(value: []const u8) ?DiagnosticFormat {
    if (std.mem.eql(u8, value, "json")) return .json;
    if (std.mem.eql(u8, value, "text")) return .text;
    return null;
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
    for (result.comments) |comment| {
        try stdout.print("comment {d}..{d} \"", .{ comment.span.start, comment.span.end });
        try writeCommentEscaped(stdout, source[comment.span.start..comment.span.end]);
        try stdout.writeAll("\"\n");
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

fn cmdCheck(io: Io, gpa: std.mem.Allocator, path: []const u8, format: DiagnosticFormat) !void {
    var graph_result = try squid.parseGraph(io, gpa, path);
    defer graph_result.deinit();
    if (try emitGraphFrontEndErrors(io, format, &graph_result)) std.process.exit(1);

    const merged = try squid.mergeModules(graph_result.arena.allocator(), graph_result.files, graph_result.topo_order);
    var check_result = try squid.checkGraph(gpa, &merged.module, &merged.graph);
    defer check_result.deinit();

    if (check_result.type_errors.len > 0) {
        switch (format) {
            .text => try writeTypeErrors(io, graph_result.files, &merged.module, check_result.type_errors),
            .json => try diagnostics_json.writeAllJsonFiles(io, graph_result.files, &merged.module, check_result.type_errors, &.{}, &.{}),
        }
        std.process.exit(1);
    }
    if (check_result.import_errors.len > 0) {
        switch (format) {
            .text => try writeImportErrors(io, check_result.import_errors),
            .json => try diagnostics_json.writeImportErrorsJson(io, check_result.import_errors),
        }
        std.process.exit(1);
    }
    if (check_result.effect_errors.len > 0) {
        switch (format) {
            .text => try writeEffectErrors(io, graph_result.files, check_result.effect_errors),
            .json => try diagnostics_json.writeAllJsonFiles(io, graph_result.files, &merged.module, &.{}, check_result.effect_errors, &.{}),
        }
        std.process.exit(1);
    }
}

fn cmdCompile(io: Io, gpa: std.mem.Allocator, args: CompileArgs) !void {
    var graph_result = try squid.parseGraph(io, gpa, args.path);
    defer graph_result.deinit();
    if (try emitGraphFrontEndErrors(io, args.format, &graph_result)) std.process.exit(1);

    const merged = try squid.mergeModules(graph_result.arena.allocator(), graph_result.files, graph_result.topo_order);
    var check_result = try squid.checkGraph(gpa, &merged.module, &merged.graph);
    defer check_result.deinit();

    if (check_result.type_errors.len > 0) {
        switch (args.format) {
            .text => try writeTypeErrors(io, graph_result.files, &merged.module, check_result.type_errors),
            .json => try diagnostics_json.writeAllJsonFiles(io, graph_result.files, &merged.module, check_result.type_errors, &.{}, &.{}),
        }
        std.process.exit(1);
    }
    if (check_result.import_errors.len > 0) {
        switch (args.format) {
            .text => try writeImportErrors(io, check_result.import_errors),
            .json => try diagnostics_json.writeImportErrorsJson(io, check_result.import_errors),
        }
        std.process.exit(1);
    }
    if (check_result.effect_errors.len > 0) {
        switch (args.format) {
            .text => try writeEffectErrors(io, graph_result.files, check_result.effect_errors),
            .json => try diagnostics_json.writeAllJsonFiles(io, graph_result.files, &merged.module, &.{}, check_result.effect_errors, &.{}),
        }
        std.process.exit(1);
    }

    squid.compile_llvm(gpa, graph_result.files, &merged.module, &check_result, args.output_path) catch |err| {
        if (err == error.OutOfMemory) return err;
        const codegen_error = squid.lastCodegenError() orelse squid.CodegenError{
            .llvm_verify_failed = .{ .detail = @errorName(err) },
        };
        const errors = [_]squid.CodegenError{codegen_error};
        switch (args.format) {
            .text => try writeCodegenErrors(io, errors[0..]),
            .json => try diagnostics_json.writeAllJsonFiles(io, graph_result.files, &merged.module, &.{}, &.{}, errors[0..]),
        }
        std.process.exit(1);
    };
}

fn cmdEmitC(io: Io, gpa: std.mem.Allocator, args: CompileArgs) !void {
    var graph_result = try squid.parseGraph(io, gpa, args.path);
    defer graph_result.deinit();
    if (try emitGraphFrontEndErrors(io, args.format, &graph_result)) std.process.exit(1);

    const merged = try squid.mergeModules(graph_result.arena.allocator(), graph_result.files, graph_result.topo_order);
    var check_result = try squid.checkGraph(gpa, &merged.module, &merged.graph);
    defer check_result.deinit();

    if (check_result.type_errors.len > 0) {
        switch (args.format) {
            .text => try writeTypeErrors(io, graph_result.files, &merged.module, check_result.type_errors),
            .json => try diagnostics_json.writeAllJsonFiles(io, graph_result.files, &merged.module, check_result.type_errors, &.{}, &.{}),
        }
        std.process.exit(1);
    }
    if (check_result.import_errors.len > 0) {
        switch (args.format) {
            .text => try writeImportErrors(io, check_result.import_errors),
            .json => try diagnostics_json.writeImportErrorsJson(io, check_result.import_errors),
        }
        std.process.exit(1);
    }
    if (check_result.effect_errors.len > 0) {
        switch (args.format) {
            .text => try writeEffectErrors(io, graph_result.files, check_result.effect_errors),
            .json => try diagnostics_json.writeAllJsonFiles(io, graph_result.files, &merged.module, &.{}, check_result.effect_errors, &.{}),
        }
        std.process.exit(1);
    }

    squid.compile_c(gpa, graph_result.files, &merged.module, &check_result, args.output_path) catch |err| {
        if (err == error.OutOfMemory) return err;
        const codegen_error = squid.lastCodegenError() orelse squid.CodegenError{
            .c_emit_failed = .{ .detail = @errorName(err) },
        };
        const errors = [_]squid.CodegenError{codegen_error};
        switch (args.format) {
            .text => try writeCodegenErrors(io, errors[0..]),
            .json => try diagnostics_json.writeAllJsonFiles(io, graph_result.files, &merged.module, &.{}, &.{}, errors[0..]),
        }
        std.process.exit(1);
    };
}

fn cmdRun(io: Io, gpa: std.mem.Allocator, path: []const u8) !void {
    var graph_result = try squid.parseGraph(io, gpa, path);
    defer graph_result.deinit();
    if (try emitGraphFrontEndErrors(io, .text, &graph_result)) std.process.exit(1);

    const merged = try squid.mergeModules(graph_result.arena.allocator(), graph_result.files, graph_result.topo_order);
    var check_result = try squid.checkGraph(gpa, &merged.module, &merged.graph);
    defer check_result.deinit();

    if (check_result.type_errors.len > 0) {
        try writeTypeErrors(io, graph_result.files, &merged.module, check_result.type_errors);
        std.process.exit(1);
    }
    if (check_result.import_errors.len > 0) {
        try writeImportErrors(io, check_result.import_errors);
        std.process.exit(1);
    }
    if (check_result.effect_errors.len > 0) {
        try writeEffectErrors(io, graph_result.files, check_result.effect_errors);
        std.process.exit(1);
    }

    const result = try squid.runWithIo(io, gpa, &merged.module, &check_result);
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
            if (e.kind == .contract_violation and e.contract_kind != null) {
                try stderr.print("runtime error: contract_violation {s} at {d}..{d}\n", .{
                    contractKindText(e.contract_kind.?),
                    e.span.span.start,
                    e.span.span.end,
                });
            } else if (e.kind == .builtin_not_supported and e.builtin_name != null) {
                try stderr.print("runtime error: builtin_not_supported '{s}' at {d}..{d}\n", .{
                    e.builtin_name.?,
                    e.span.span.start,
                    e.span.span.end,
                });
            } else if (e.kind == .str_oob_at) {
                try stderr.print("runtime error: str_at oob: index {d} len {d}\n", .{ e.index, e.len });
            } else if (e.kind == .str_oob_slice) {
                try stderr.print("runtime error: str_slice oob: start {d} end {d} len {d}\n", .{ e.start_index, e.end_index, e.len });
            } else if (e.kind == .alloc_failed) {
                try stderr.writeAll("runtime error: alloc_failed\n");
            } else {
                try stderr.print("runtime error: {s} at {d}..{d}\n", .{
                    @tagName(e.kind),
                    e.span.span.start,
                    e.span.span.end,
                });
            }
            try stderr.flush();
            std.process.exit(1);
        },
    }
}

fn cmdLsp(io: Io, gpa: std.mem.Allocator, args: lsp.LspArgs) !void {
    const exit_code = try lsp.run(io, gpa, args);
    std.process.exit(exit_code);
}

fn cmdFmt(io: Io, gpa: std.mem.Allocator, args: FmtArgs) !void {
    const source = switch (args.mode) {
        .stdin => readStdin(io, gpa),
        .stdout, .check, .write => readSource(io, gpa, args.path.?),
    };
    defer gpa.free(source);

    var lex_result = try squid.tokenize(gpa, source);
    defer lex_result.deinit(gpa);

    if (lex_result.errors.len > 0) {
        try writeFmtParseError(io);
        std.process.exit(1);
    }

    var parse_result = try squid.parse(gpa, source, lex_result.tokens);
    defer parse_result.deinit();

    if (parse_result.errors.len > 0) {
        try writeFmtParseError(io);
        std.process.exit(1);
    }

    var formatted_writer: std.Io.Writer.Allocating = .init(gpa);
    defer formatted_writer.deinit();
    try formatter.format(gpa, source, lex_result.comments, &parse_result.module, &formatted_writer.writer);
    const formatted = try formatted_writer.toOwnedSlice();
    defer gpa.free(formatted);

    switch (args.mode) {
        .stdout, .stdin => {
            var stdout_buf: [4096]u8 = undefined;
            var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
            const stdout = &stdout_writer.interface;
            try stdout.writeAll(formatted);
            try stdout.flush();
        },
        .check => {
            if (!std.mem.eql(u8, source, formatted)) std.process.exit(1);
        },
        .write => {
            if (!std.mem.eql(u8, source, formatted)) {
                Io.Dir.cwd().writeFile(io, .{
                    .sub_path = args.path.?,
                    .data = formatted,
                }) catch |err| fatal("cannot write {s}: {t}", .{ args.path.?, err });
            }
        },
    }
}

fn readSource(io: Io, gpa: std.mem.Allocator, path: []const u8) []u8 {
    return Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(std.math.maxInt(u32))) catch |err|
        fatal("cannot read {s}: {t}", .{ path, err });
}

fn emitGraphFrontEndErrors(io: Io, format: DiagnosticFormat, graph_result: *const squid.GraphParseResult) !bool {
    var emitted = false;
    const empty_module: squid.Module = .{ .decls = &.{} };
    for (graph_result.files) |file| {
        if (file.lex_result.errors.len != 0) {
            emitted = true;
            switch (format) {
                .text => try writeLexErrors(io, file.lex_result.errors),
                .json => try diagnostics_json.writeFrontEndJsonFile(io, file.source, file.id, &empty_module, file.lex_result.errors, &.{}),
            }
        }
        if (file.parse_result) |parse_result| {
            if (parse_result.errors.len != 0) {
                emitted = true;
                switch (format) {
                    .text => try writeParseErrors(io, parse_result.errors),
                    .json => try diagnostics_json.writeFrontEndJsonFile(io, file.source, file.id, &parse_result.module, &.{}, parse_result.errors),
                }
            }
        }
    }
    if (graph_result.import_errors.len != 0) {
        emitted = true;
        switch (format) {
            .text => try writeImportErrors(io, graph_result.import_errors),
            .json => try diagnostics_json.writeImportErrorsJson(io, graph_result.import_errors),
        }
    }
    return emitted;
}

fn readStdin(io: Io, gpa: std.mem.Allocator) []u8 {
    var stdin_buf: [4096]u8 = undefined;
    var stdin_reader = Io.File.stdin().reader(io, &stdin_buf);
    return stdin_reader.interface.allocRemaining(gpa, .limited(std.math.maxInt(u32))) catch |err|
        fatal("cannot read stdin: {t}", .{err});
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

fn writeImportErrors(io: Io, errors: []const squid.ImportError) anyerror!void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (errors) |e| {
        switch (e) {
            .not_found => |x| try stderr.print(
                "import error: not_found: `{s}` imported from {s} at {d}..{d}\n",
                .{ x.requested_path, x.importing_file, x.import_span.span.start, x.import_span.span.end },
            ),
            .circular => |x| {
                try stderr.print(
                    "import error: circular import from {s} at {d}..{d}: ",
                    .{ x.importing_file, x.import_span.span.start, x.import_span.span.end },
                );
                for (x.cycle_files, 0..) |file, i| {
                    if (i != 0) try stderr.writeAll(" -> ");
                    try stderr.writeAll(file);
                }
                try stderr.writeByte('\n');
            },
            .path_escapes_root => |x| try stderr.print(
                "import error: path_escapes_root: `{s}` resolved to `{s}` outside `{s}` at {d}..{d}\n",
                .{ x.requested_path, x.canonical_path, x.root_dir, x.import_span.span.start, x.import_span.span.end },
            ),
            .unused_import => |x| try stderr.print(
                "import error: unused_import: `{s}` imported from {s} at {d}..{d}\n",
                .{ x.requested_path, x.importing_file, x.import_span.span.start, x.import_span.span.end },
            ),
        }
    }
    try stderr.flush();
}

fn writeEffectErrors(io: Io, files: []const squid.ParsedFile, errors: []const squid.EffectError) anyerror!void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (errors) |e| {
        try writeFilePrefix(stderr, files, effectErrorPrimaryFile(e));
        switch (e) {
            .missing_effect => |m| {
                const fn_name = sliceSpan(files, m.fn_name_span);
                try stderr.print(
                    "effect error: missing_effect !{s} in fn `{s}` at {d}..{d}\n  call site: {d}..{d}\n",
                    .{
                        @tagName(m.effect),
                        fn_name,
                        m.fn_name_span.span.start,
                        m.fn_name_span.span.end,
                        m.call_span.span.start,
                        m.call_span.span.end,
                    },
                );
            },
            .unknown_effect => |u| {
                const fn_name = sliceSpan(files, u.fn_name_span);
                const ref = sliceSpan(files, u.ref_span);
                try stderr.print(
                    "effect error: unknown_effect {s} in fn `{s}` at {d}..{d}\n  declared at: {d}..{d}\n",
                    .{
                        ref,
                        fn_name,
                        u.fn_name_span.span.start,
                        u.fn_name_span.span.end,
                        u.ref_span.span.start,
                        u.ref_span.span.end,
                    },
                );
            },
            .duplicate_effect => |d| {
                const fn_name = sliceSpan(files, d.fn_name_span);
                try stderr.print(
                    "effect error: duplicate_effect !{s} in fn `{s}` at {d}..{d}\n  declared at: {d}..{d}\n",
                    .{
                        @tagName(d.effect),
                        fn_name,
                        d.fn_name_span.span.start,
                        d.fn_name_span.span.end,
                        d.ref_span.span.start,
                        d.ref_span.span.end,
                    },
                );
            },
        }
    }
    try stderr.flush();
}

fn writeCodegenErrors(io: Io, errors: []const squid.CodegenError) anyerror!void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (errors) |err| {
        switch (err) {
            .backend_disabled => try stderr.writeAll(
                "codegen error: backend_disabled: squidc was built without LLVM support; rebuild with -Dwith-llvm=true\n",
            ),
            .builtin_not_supported => |x| try stderr.print(
                "codegen error: builtin_not_supported: builtin `{s}` is not supported by the codegen backend at {d}..{d}\n",
                .{ x.name, x.span.span.start, x.span.span.end },
            ),
            .recursive_enum => |x| try stderr.print(
                "codegen error: recursive_enum: enum `{s}` cannot be lowered by the codegen backend at {d}..{d}\n",
                .{ x.enum_name, x.span.span.start, x.span.span.end },
            ),
            .infinite_instantiation => |x| try stderr.print(
                "codegen error: infinite_instantiation: instantiation depth limit exceeded ({d}) while lowering `{s}` at {d}..{d}\n",
                .{ x.depth, x.fn_name, x.span.span.start, x.span.span.end },
            ),
            .eq_unsupported_at_instantiation => |x| try stderr.print(
                "codegen error: eq_unsupported_at_instantiation: equality is unsupported for `{s}` in `{s}` at {d}..{d}\n",
                .{ x.instantiated_type, x.fn_name, x.span.span.start, x.span.span.end },
            ),
            .llvm_verify_failed => |x| try stderr.print(
                "codegen error: llvm_verify_failed: {s}\n",
                .{x.detail},
            ),
            .c_emit_failed => |x| try stderr.print(
                "codegen error: c_emit_failed: {s}\n",
                .{x.detail},
            ),
        }
    }
    try stderr.flush();
}

fn writeTypeErrors(
    io: Io,
    files: []const squid.ParsedFile,
    module: *const squid.Module,
    errors: []const squid.TypeError,
) anyerror!void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (errors) |e| try writeTypeError(stderr, files, module, e);
    try stderr.flush();
}

fn writeTypeError(
    w: *Io.Writer,
    files: []const squid.ParsedFile,
    module: *const squid.Module,
    err: squid.TypeError,
) anyerror!void {
    try writeFilePrefix(w, files, typeErrorPrimaryFile(err));
    switch (err) {
        .type_mismatch => |x| {
            try w.writeAll("type error: type_mismatch: expected `");
            try squid.formatType(x.expected, module, w);
            try w.writeAll("`, got `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .return_type_mismatch => |x| {
            try w.writeAll("type error: return_type_mismatch: expected `");
            try squid.formatType(x.expected, module, w);
            try w.writeAll("`, got `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  return value: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.return_span.span.start,
                x.return_span.span.end,
            });
        },
        .cond_must_be_bool => |x| {
            try w.writeAll("type error: cond_must_be_bool: got `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .arith_requires_i64 => |x| try w.print(
            "type error: arith_requires_i64 in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            },
        ),
        .bit_op_requires_integer => |x| try w.print(
            "type error: bit_op_requires_integer in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            },
        ),
        .arith_type_mismatch => |x| {
            try w.writeAll("type error: arith_type_mismatch: `");
            try squid.formatType(x.lhs, module, w);
            try w.writeAll("` vs `");
            try squid.formatType(x.rhs, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .cmp_requires_i64 => |x| try w.print(
            "type error: cmp_requires_i64 in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            },
        ),
        .eq_requires_same_type => |x| {
            try w.writeAll("type error: eq_requires_same_type: `");
            try squid.formatType(x.lhs, module, w);
            try w.writeAll("` vs `");
            try squid.formatType(x.rhs, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .eq_unsupported_type => |x| {
            try w.writeAll("type error: eq_unsupported_type: `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
            if (x.note) |note| try w.print("  note: {s}\n", .{note});
            if (x.call_span) |call_span| try w.print("  instantiation site: {d}..{d}\n", .{
                call_span.span.start,
                call_span.span.end,
            });
        },
        .eq_unsupported_collection => |x| {
            try w.writeAll("type error: eq_unsupported_collection: `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .hashmap_unsupported_key => |x| {
            try w.writeAll("type error: hashmap_unsupported_key: key `");
            try squid.formatType(x.key_type, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .ffi_type_not_marshalable => |x| {
            try w.writeAll("type error: ffi_type_not_marshalable: `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in extern fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .neg_requires_i64 => |x| {
            try w.writeAll("type error: neg_requires_i64: got `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .undefined_identifier => |x| try w.print(
            "type error: undefined_identifier: `{s}` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.span),
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            },
        ),
        .undefined_function => |x| try w.print(
            "type error: undefined_function: `{s}` in fn `{s}` at {d}..{d}\n  call: {d}..{d}\n",
            .{
                sliceSpan(files, x.callee_name_span),
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.call_span.span.start,
                x.call_span.span.end,
            },
        ),
        .arity_mismatch => |x| try w.print(
            "type error: arity_mismatch: `{s}` expects {d} arg(s), got {d} in fn `{s}` at {d}..{d}\n  call: {d}..{d}\n",
            .{
                sliceSpan(files, x.callee_name_span),
                x.expected,
                x.actual,
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.call_span.span.start,
                x.call_span.span.end,
            },
        ),
        .main_missing => try w.writeAll("type error: main_missing\n"),
        .main_signature_invalid => |x| try w.print(
            "type error: main_signature_invalid: {s} at {d}..{d}\n  at: {d}..{d}\n",
            .{
                mainSignatureReasonText(x.reason),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.decl_span.span.start,
                x.decl_span.span.end,
            },
        ),
        .main_in_non_root_file => |x| try w.print(
            "type error: main_in_non_root_file at {d}..{d}\n  at: {d}..{d}\n",
            .{
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.decl_span.span.start,
                x.decl_span.span.end,
            },
        ),
        .unknown_type => |x| try w.print(
            "type error: unknown_type: `{s}` in decl `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.name_span),
                sliceSpan(files, x.decl_name_span),
                x.decl_name_span.span.start,
                x.decl_name_span.span.end,
                x.type_span.span.start,
                x.type_span.span.end,
            },
        ),
        .type_arg_arity_mismatch => |x| try w.print(
            "type error: type_arg_arity_mismatch: `{s}` expects {d} type arg(s), got {d} in decl `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.name_span),
                x.expected,
                x.actual,
                sliceSpan(files, x.decl_name_span),
                x.decl_name_span.span.start,
                x.decl_name_span.span.end,
                x.type_span.span.start,
                x.type_span.span.end,
            },
        ),
        .decl_redeclared => |x| {
            if (x.reserved_by_stdlib) {
                try w.print(
                    "type error: decl_redeclared: name `{s}` is reserved by stdlib at {d}..{d}\n",
                    .{
                        sliceSpan(files, x.second_name_span),
                        x.second_name_span.span.start,
                        x.second_name_span.span.end,
                    },
                );
            } else {
                try w.print(
                    "type error: decl_redeclared: `{s}` at {d}..{d}\n  first declared at: {d}..{d}\n",
                    .{
                        sliceSpan(files, x.second_name_span),
                        x.second_name_span.span.start,
                        x.second_name_span.span.end,
                        x.first_name_span.span.start,
                        x.first_name_span.span.end,
                    },
                );
            }
        },
        .enum_variant_redeclared => |x| try w.print(
            "type error: enum_variant_redeclared: `{s}` in enum `{s}` at {d}..{d}\n  first declared at: {d}..{d}\n",
            .{
                sliceSpan(files, x.second_name_span),
                sliceSpan(files, x.enum_name_span),
                x.second_name_span.span.start,
                x.second_name_span.span.end,
                x.first_name_span.span.start,
                x.first_name_span.span.end,
            },
        ),
        .duplicate_param => |x| try w.print(
            "type error: duplicate_param: `{s}` in fn `{s}` at {d}..{d}\n  first declared at: {d}..{d}\n",
            .{
                sliceSpan(files, x.second_name_span),
                sliceSpan(files, x.fn_name_span),
                x.second_name_span.span.start,
                x.second_name_span.span.end,
                x.first_name_span.span.start,
                x.first_name_span.span.end,
            },
        ),
        .not_an_enum => |x| try w.print(
            "type error: not_an_enum: `{s}` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.enum_name_span),
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.use_span.span.start,
                x.use_span.span.end,
            },
        ),
        .unknown_variant => |x| try w.print(
            "type error: unknown_variant: `{s}.{s}` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.enum_name_span),
                sliceSpan(files, x.variant_name_span),
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.use_span.span.start,
                x.use_span.span.end,
            },
        ),
        .variant_arity_mismatch => |x| try w.print(
            "type error: variant_arity_mismatch: `{s}.{s}` expects {d} arg(s), got {d} in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.enum_name_span),
                sliceSpan(files, x.variant_name_span),
                x.expected,
                x.actual,
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.use_span.span.start,
                x.use_span.span.end,
            },
        ),
        .pattern_arity_mismatch => |x| try w.print(
            "type error: pattern_arity_mismatch: `{s}.{s}` pattern expects {d} binding(s), got {d} in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                x.enum_name,
                x.variant_name,
                x.expected,
                x.actual,
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.pattern_span.span.start,
                x.pattern_span.span.end,
            },
        ),
        .match_scrutinee_must_be_enum => |x| {
            try w.writeAll("type error: match_scrutinee_must_be_enum: got `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .non_exhaustive_match => |x| try w.print(
            "type error: non_exhaustive_match: missing variant `{s}.{s}` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                x.enum_name,
                x.missing_variant_name,
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.match_span.span.start,
                x.match_span.span.end,
            },
        ),
        .unreachable_arm => |x| try w.print(
            "type error: unreachable_arm in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.arm_span.span.start,
                x.arm_span.span.end,
            },
        ),
        .match_arm_type_mismatch => |x| {
            try w.writeAll("type error: match_arm_type_mismatch: expected `");
            try squid.formatType(x.expected, module, w);
            try w.writeAll("`, got `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.arm_span.span.start,
                x.arm_span.span.end,
            });
        },
        .cannot_infer_variant_type => |x| try w.print(
            "type error: cannot_infer_variant_type: `{s}.{s}` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.enum_name_span),
                sliceSpan(files, x.variant_name_span),
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.ctor_span.span.start,
                x.ctor_span.span.end,
            },
        ),
        .assign_to_undefined => |x| try w.print(
            "type error: assign_to_undefined: `{s}` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.span),
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            },
        ),
        .assign_type_mismatch => |x| {
            try w.writeAll("type error: assign_type_mismatch: expected `");
            try squid.formatType(x.expected, module, w);
            try w.writeAll("`, got `");
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .contract_not_bool => |x| {
            try w.print("type error: contract_not_bool: {s} clause expected `bool`, got `", .{
                contractKindText(x.clause_kind),
            });
            try squid.formatType(x.actual, module, w);
            try w.print("` in fn `{s}` at {d}..{d}\n  clause: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .contract_has_effects => |x| {
            try w.print("type error: contract_has_effects: {s} clause has effects `", .{
                contractKindText(x.clause_kind),
            });
            try writeEffectSet(w, x.effects);
            try w.print("` in fn `{s}` at {d}..{d}\n  clause: {d}..{d}\n", .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .result_outside_ensures => |x| try w.print(
            "type error: result_outside_ensures in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            },
        ),
        .cannot_infer_fn_type_args => |x| {
            try w.print(
                "type error: cannot_infer_fn_type_args: `{s}` needs type argument(s) ",
                .{sliceSpan(files, x.callee_name_span)},
            );
            for (x.unconstrained, 0..) |name, i| {
                if (i != 0) try w.writeAll(", ");
                try w.writeAll(name);
            }
            try w.print(
                " in fn `{s}` at {d}..{d}\n  call: {d}..{d}\n",
                .{
                    sliceSpan(files, x.fn_name_span),
                    x.fn_name_span.span.start,
                    x.fn_name_span.span.end,
                    x.callee_name_span.span.start,
                    x.callee_name_span.span.end,
                },
            );
        },
        .lambda_needs_allocator => |x| try w.print(
            "type error: lambda_needs_allocator in fn `{s}` at {d}..{d}\n  lambda: {d}..{d}\n",
            .{
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.lambda_span.span.start,
                x.lambda_span.span.end,
            },
        ),
        .trait_constraint_not_satisfied => |x| {
            try w.writeAll("type error: trait_constraint_not_satisfied: `");
            try squid.formatType(x.type_arg, module, w);
            try w.print("` does not implement `{s}` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n", .{
                x.trait_name,
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.span.span.start,
                x.span.span.end,
            });
        },
        .trait_method_ambiguous => |x| try w.print(
            "type error: trait_method_ambiguous: `{s}` in fn `{s}` at {d}..{d}\n  call: {d}..{d}\n",
            .{
                x.method_name,
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.call_span.span.start,
                x.call_span.span.end,
            },
        ),
        .shadowed_binding => |x| try w.print(
            "type error: shadowed_binding: `{s}` in fn `{s}` at {d}..{d}\n  first declared at: {d}..{d}\n",
            .{
                sliceSpan(files, x.second_name_span),
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.first_name_span.span.start,
                x.first_name_span.span.end,
            },
        ),
        .unused_binding => |x| try w.print(
            "type error: unused_binding: `{s}` in fn `{s}` at {d}..{d}\n  at: {d}..{d}\n",
            .{
                sliceSpan(files, x.name_span),
                sliceSpan(files, x.fn_name_span),
                x.fn_name_span.span.start,
                x.fn_name_span.span.end,
                x.name_span.span.start,
                x.name_span.span.end,
            },
        ),
    }
}

fn typeErrorPrimaryFile(err: squid.TypeError) squid.FileId {
    return switch (err) {
        .type_mismatch => |x| x.span.file,
        .return_type_mismatch => |x| x.return_span.file,
        .cond_must_be_bool => |x| x.span.file,
        .arith_requires_i64 => |x| x.span.file,
        .arith_type_mismatch => |x| x.span.file,
        .bit_op_requires_integer => |x| x.span.file,
        .cmp_requires_i64 => |x| x.span.file,
        .eq_requires_same_type => |x| x.span.file,
        .eq_unsupported_type => |x| x.span.file,
        .neg_requires_i64 => |x| x.span.file,
        .undefined_identifier => |x| x.span.file,
        .undefined_function => |x| x.call_span.file,
        .arity_mismatch => |x| x.call_span.file,
        .main_missing => |x| x.span.file,
        .main_signature_invalid => |x| x.decl_span.file,
        .main_in_non_root_file => |x| x.decl_span.file,
        .unknown_type => |x| x.type_span.file,
        .type_arg_arity_mismatch => |x| x.type_span.file,
        .decl_redeclared => |x| x.second_name_span.file,
        .enum_variant_redeclared => |x| x.second_name_span.file,
        .duplicate_param => |x| x.second_name_span.file,
        .not_an_enum => |x| x.use_span.file,
        .unknown_variant => |x| x.use_span.file,
        .variant_arity_mismatch => |x| x.use_span.file,
        .pattern_arity_mismatch => |x| x.pattern_span.file,
        .match_scrutinee_must_be_enum => |x| x.span.file,
        .non_exhaustive_match => |x| x.match_span.file,
        .unreachable_arm => |x| x.arm_span.file,
        .match_arm_type_mismatch => |x| x.arm_span.file,
        .cannot_infer_variant_type => |x| x.ctor_span.file,
        .assign_to_undefined => |x| x.span.file,
        .assign_type_mismatch => |x| x.span.file,
        .contract_not_bool => |x| x.span.file,
        .contract_has_effects => |x| x.span.file,
        .result_outside_ensures => |x| x.span.file,
        .cannot_infer_fn_type_args => |x| x.callee_name_span.file,
        .lambda_needs_allocator => |x| x.lambda_span.file,
        .hashmap_unsupported_key => |x| x.span.file,
        .ffi_type_not_marshalable => |x| x.span.file,
        .eq_unsupported_collection => |x| x.span.file,
        .trait_constraint_not_satisfied => |x| x.span.file,
        .trait_method_ambiguous => |x| x.call_span.file,
        .shadowed_binding => |x| x.second_name_span.file,
        .unused_binding => |x| x.name_span.file,
    };
}

fn effectErrorPrimaryFile(err: squid.EffectError) squid.FileId {
    return switch (err) {
        .missing_effect => |x| x.call_span.file,
        .unknown_effect => |x| x.ref_span.file,
        .duplicate_effect => |x| x.ref_span.file,
    };
}

fn writeFilePrefix(w: *Io.Writer, files: []const squid.ParsedFile, file_id: squid.FileId) !void {
    if (file_id == 0 or file_id >= files.len) return;
    try w.print("{s}: ", .{files[file_id].path});
}

fn sliceSpan(files: []const squid.ParsedFile, span: anytype) []const u8 {
    const raw = if (@TypeOf(span) == squid.FileSpan) span.span else span;
    const file = if (@TypeOf(span) == squid.FileSpan) span.file else 0;
    const source = if (file < files.len) files[file].source else files[0].source;
    return source[raw.start..raw.end];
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

fn writeCommentEscaped(w: *Io.Writer, slice: []const u8) !void {
    for (slice) |b| {
        switch (b) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            else => try w.writeByte(b),
        }
    }
}

fn writeFmtParseError(io: Io) !void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;
    try stderr.writeAll("cannot format file with parse errors\n");
    try stderr.flush();
}

fn printModule(w: *Io.Writer, module: squid.Module) anyerror!void {
    try w.writeAll("(module");
    if (!hasVisibleDecls(module)) {
        try w.writeByte(')');
        return;
    }
    try w.writeByte('\n');
    for (module.decls) |decl| {
        if (squid.isSyntheticDecl(decl)) continue;
        switch (decl) {
            .import => |import_decl| try printImportDecl(w, import_decl, 2),
            .fn_ => |fn_decl| try printFnDecl(w, fn_decl, 2),
            .extern_fn => |extern_decl| try printExternFnDecl(w, extern_decl, 2),
            .enum_ => |enum_decl| try printEnumDecl(w, enum_decl, 2),
            .trait_ => |trait_decl| try printTraitDecl(w, trait_decl, 2),
            .impl => |impl_decl| try printImplDecl(w, impl_decl, 2),
        }
    }
    try w.writeByte(')');
}

fn printImportDecl(w: *Io.Writer, decl: squid.ImportDecl, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    try w.print("(import \"{s}\")\n", .{decl.path});
}

fn printFnDecl(w: *Io.Writer, decl: squid.FnDecl, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    try w.print("(fn {s} ", .{decl.name});
    if (decl.type_params.len != 0) {
        try w.writeAll("(type-params");
        for (decl.type_params) |type_param| {
            try w.print(" {s}", .{type_param.name});
        }
        try w.writeAll(") ");
    }
    try printParams(w, decl.params);
    try w.writeAll(" (return-type ");
    try printTypeExpr(w, decl.return_type);
    try w.writeAll(") ");
    try printEffects(w, decl.effects);
    if (decl.contracts.len != 0) {
        try w.writeByte(' ');
        try printContracts(w, decl.contracts);
    }
    try w.writeByte('\n');
    try printLabeledBlock(w, "body", decl.body, indent + 2);
    try w.writeByte('\n');
    try writeIndent(w, indent);
    try w.writeByte(')');
    try w.writeByte('\n');
}

fn printExternFnDecl(w: *Io.Writer, decl: squid.ExternFnDecl, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    try w.print("(extern-fn {s} ", .{decl.name});
    try printParams(w, decl.params);
    try w.writeAll(" (return-type ");
    try printTypeExpr(w, decl.return_type);
    try w.writeAll(") ");
    try printEffects(w, decl.effects);
    try w.print(" (from \"{s}\"))\n", .{decl.library});
}

fn printEnumDecl(w: *Io.Writer, decl: squid.EnumDecl, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    try w.print("(enum {s}", .{decl.name});
    if (decl.type_params.len != 0) {
        try w.writeAll(" (type-params");
        for (decl.type_params) |type_param| {
            try w.print(" {s}", .{type_param.name});
        }
        try w.writeByte(')');
    }
    if (decl.variants.len == 0) {
        try w.writeByte(')');
        try w.writeByte('\n');
        return;
    }
    try w.writeByte('\n');
    for (decl.variants) |variant| {
        try writeIndent(w, indent + 2);
        try w.print("(variant {s}", .{variant.name});
        if (variant.payload_types.len != 0) {
            try w.writeAll(" (payload");
            for (variant.payload_types) |payload_type| {
                try w.writeByte(' ');
                try printTypeExpr(w, payload_type);
            }
            try w.writeByte(')');
        }
        try w.writeByte(')');
        try w.writeByte('\n');
    }
    try writeIndent(w, indent);
    try w.writeByte(')');
    try w.writeByte('\n');
}

fn printTraitDecl(w: *Io.Writer, decl: squid.TraitDecl, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    try w.print("(trait {s}", .{decl.name});
    for (decl.methods) |method| {
        try w.writeByte('\n');
        try writeIndent(w, indent + 2);
        try w.print("(method {s} ", .{method.name});
        try printParams(w, method.params);
        try w.writeAll(" (return-type ");
        try printTypeExpr(w, method.return_type);
        try w.writeAll(") ");
        try printEffects(w, method.effects);
        try w.writeByte(')');
    }
    try w.writeByte(')');
    try w.writeByte('\n');
}

fn printImplDecl(w: *Io.Writer, decl: squid.ImplDecl, indent: usize) anyerror!void {
    try writeIndent(w, indent);
    try w.print("(impl {s} ", .{decl.trait_name});
    try printTypeExpr(w, decl.type_expr);
    for (decl.methods) |method| {
        try w.writeByte('\n');
        try printFnDecl(w, method, indent + 2);
    }
    try writeIndent(w, indent);
    try w.writeByte(')');
    try w.writeByte('\n');
}

fn printParams(w: *Io.Writer, params: []const squid.Param) anyerror!void {
    try w.writeAll("(params");
    for (params) |param| {
        try w.print(" (param {s} ", .{param.name});
        try printTypeExpr(w, param.type_ann);
        try w.writeByte(')');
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

fn printContracts(w: *Io.Writer, contracts: []const squid.ContractClause) anyerror!void {
    try w.writeAll("(contracts");
    for (contracts) |clause| {
        try w.print(" ({s} ", .{contractKindText(clause.kind)});
        try printExpr(w, clause.expr);
        try w.writeByte(')');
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
            if (node.type_ann) |type_ann| {
                try w.writeAll("(type ");
                try printTypeExpr(w, type_ann);
                try w.writeAll(") ");
            }
            try printExpr(w, node.value);
            try w.writeByte(')');
        },
        .return_ => |node| {
            try w.writeAll("(return ");
            try printExpr(w, node.value);
            try w.writeByte(')');
        },
        .defer_ => |node| {
            try w.writeAll("(defer ");
            try printExpr(w, node.expr);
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
        .int_lit => |node| try printIntLiteral(w, node),
        .float_lit => |node| try w.print("{d}", .{node.value}),
        .bool_lit => |node| try w.writeAll(if (node.value) "true" else "false"),
        .str_lit => |node| try printStringLiteral(w, node.value),
        .ident => |node| try w.writeAll(node.name),
        .result_ref => try w.writeAll("result"),
        .lambda => |node| {
            try w.writeAll("(lambda (params");
            for (node.params) |param| {
                try w.print(" (param {s} ", .{param.name});
                try printTypeExpr(w, param.type_ann);
                try w.writeByte(')');
            }
            try w.writeAll(") (body ");
            try printLambdaBody(w, node.body);
            try w.writeAll("))");
        },
        .binary => |node| {
            try w.print("({s} ", .{binaryOpText(node.op)});
            try printExpr(w, node.lhs);
            try w.writeByte(' ');
            try printExpr(w, node.rhs);
            try w.writeByte(')');
        },
        .unary => |node| {
            try w.print("({s} ", .{unaryOpText(node.op)});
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
        .qualified_call => |node| {
            try w.print("(qualified-call {s}::{s}", .{ node.trait_name.name, node.method_name.name });
            for (node.args) |arg| {
                try w.writeByte(' ');
                try printExpr(w, arg);
            }
            try w.writeByte(')');
        },
        .variant_ctor => |node| {
            try w.print("(variant {s}.{s}", .{ node.enum_name, node.variant_name });
            for (node.args) |arg| {
                try w.writeByte(' ');
                try printExpr(w, arg);
            }
            try w.writeByte(')');
        },
        .match_ => |node| {
            try w.writeAll("(match ");
            try printExpr(w, node.scrutinee);
            for (node.arms) |arm| {
                try w.writeByte('\n');
                try w.writeAll("  ");
                try printPattern(w, arm.pattern);
                try w.writeAll(" => ");
                try printArmBody(w, arm.body);
            }
            try w.writeByte(')');
        },
    }
}

fn printLambdaBody(w: *Io.Writer, body: squid.LambdaBody) anyerror!void {
    switch (body) {
        .expr => |expr| try printExpr(w, expr),
        .block => |block| {
            try w.writeAll("(block");
            if (block.stmts.len != 0) {
                for (block.stmts) |stmt| {
                    try w.writeByte(' ');
                    try printStmt(w, stmt, 0);
                }
            }
            try w.writeAll(" (value ");
            try printExpr(w, block.value);
            try w.writeAll("))");
        },
    }
}

fn printArmBody(w: *Io.Writer, body: squid.ArmBody) anyerror!void {
    switch (body) {
        .expr => |expr| try printExpr(w, expr),
        .block => |block| {
            try w.writeAll("(block");
            if (block.stmts.len != 0) {
                for (block.stmts) |stmt| {
                    try w.writeByte(' ');
                    try printStmt(w, stmt, 0);
                }
            }
            try w.writeAll(" (value ");
            try printExpr(w, block.value);
            try w.writeAll("))");
        },
    }
}

fn printTypeExpr(w: *Io.Writer, type_expr: squid.TypeExpr) anyerror!void {
    switch (type_expr) {
        .ident => |node| {
            try w.writeAll(node.name);
            if (node.args.len == 0) return;

            try w.writeByte('(');
            for (node.args, 0..) |arg, i| {
                if (i != 0) try w.writeAll(", ");
                try printTypeExpr(w, arg);
            }
            try w.writeByte(')');
        },
        .fn_ => |node| {
            try w.writeAll("fn(");
            for (node.params, 0..) |param, i| {
                if (i != 0) try w.writeAll(", ");
                try printTypeExpr(w, param);
            }
            try w.writeAll(") -> ");
            try printTypeExpr(w, node.return_type.*);
            for (node.effects) |effect| try w.print(" !{s}", .{effect.name});
        },
    }
}

fn printPattern(w: *Io.Writer, pattern: squid.Pattern) anyerror!void {
    switch (pattern) {
        .wildcard => try w.writeAll("_"),
        .variant => |node| {
            try w.print("{s}.{s}", .{ node.enum_name, node.variant_name });
            if (node.bindings.len == 0) return;

            try w.writeByte('(');
            for (node.bindings, 0..) |binding, i| {
                if (i != 0) try w.writeAll(", ");
                switch (binding) {
                    .ident => |ident| try w.writeAll(ident.name),
                    .wildcard => try w.writeAll("_"),
                }
            }
            try w.writeByte(')');
        },
    }
}

fn hasVisibleDecls(module: squid.Module) bool {
    for (module.decls) |decl| {
        if (!squid.isSyntheticDecl(decl)) return true;
    }
    return false;
}

fn printStringLiteral(w: *Io.Writer, value: []const u8) anyerror!void {
    try w.writeByte('"');
    for (value) |byte| {
        switch (byte) {
            '\n' => try w.writeAll("\\n"),
            '\t' => try w.writeAll("\\t"),
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            else => try w.writeByte(byte),
        }
    }
    try w.writeByte('"');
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

fn printIntLiteral(w: *Io.Writer, node: squid.IntLit) !void {
    try w.print("{d}", .{node.value});
    if (node.is_unsigned) try w.writeByte('u');
}

fn contractKindText(kind: squid.ContractKind) []const u8 {
    return switch (kind) {
        .requires_ => "requires",
        .ensures_ => "ensures",
    };
}

fn mainSignatureReasonText(reason: squid.MainSignatureInvalidReason) []const u8 {
    return switch (reason) {
        .has_value_params => "has value parameters",
        .wrong_return_type => "wrong return type",
        .has_type_params => "has type parameters",
    };
}

fn writeEffectSet(w: *Io.Writer, effects: squid.EffectSet) !void {
    var first = true;
    var iter = effects.iterator();
    while (iter.next()) |effect| {
        if (first) {
            first = false;
        } else {
            try w.writeAll(", ");
        }
        try w.writeAll(@tagName(effect));
    }
    if (first) try w.writeAll("<none>");
}

fn writeIndent(w: *Io.Writer, indent: usize) anyerror!void {
    var i: usize = 0;
    while (i < indent) : (i += 1) {
        try w.writeByte(' ');
    }
}
