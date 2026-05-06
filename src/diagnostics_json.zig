const std = @import("std");
const Io = std.Io;
const diagnostics = @import("diagnostics.zig");
const squid = @import("squid");

const Span = squid.Span;
const FileSpan = squid.FileSpan;

const SourceContext = struct {
    root_source: []const u8,
    files: []const squid.ParsedFile = &.{},
};

pub fn writeAllJson(
    io: Io,
    source: []const u8,
    module: *const squid.Module,
    lex_errors: []const squid.LexError,
    parse_errors: []const squid.ParseError,
    type_errors: []const squid.TypeError,
    effect_errors: []const squid.EffectError,
    codegen_errors: []const squid.CodegenError,
) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (lex_errors) |err| {
        const diag = try diagnostics.buildLex(alloc, source, err);
        try writeLexErrorJson(stderr, source, err, diag);
    }
    for (parse_errors) |err| {
        const diag = try diagnostics.buildParse(alloc, source, err);
        try writeParseErrorJson(stderr, source, err, diag);
    }
    for (type_errors) |err| {
        const diag = try diagnostics.buildType(alloc, source, module, err);
        try writeTypeErrorJson(stderr, source, module, err, diag);
    }
    for (effect_errors) |err| {
        const diag = try diagnostics.buildEffect(alloc, source, err);
        try writeEffectErrorJson(stderr, source, err, diag);
    }
    for (codegen_errors) |err| {
        const diag = try diagnostics.buildCodegen(alloc, err);
        try writeCodegenErrorJson(stderr, err, diag);
    }

    try stderr.flush();
}

pub fn writeAllJsonFiles(
    io: Io,
    files: []const squid.ParsedFile,
    module: *const squid.Module,
    type_errors: []const squid.TypeError,
    effect_errors: []const squid.EffectError,
    codegen_errors: []const squid.CodegenError,
) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;
    const source: SourceContext = .{ .root_source = files[0].source, .files = files };

    for (type_errors) |err| {
        const diag = try diagnostics.buildTypeFiles(alloc, files, module, err);
        try writeTypeErrorJson(stderr, source, module, err, diag);
    }
    for (effect_errors) |err| {
        const diag = try diagnostics.buildEffectFiles(alloc, files, err);
        try writeEffectErrorJson(stderr, source, err, diag);
    }
    for (codegen_errors) |err| {
        const diag = try diagnostics.buildCodegen(alloc, err);
        try writeCodegenErrorJson(stderr, err, diag);
    }

    try stderr.flush();
}

pub fn writeFrontEndJsonFile(
    io: Io,
    source: []const u8,
    file_id: squid.FileId,
    module: *const squid.Module,
    lex_errors: []const squid.LexError,
    parse_errors: []const squid.ParseError,
) anyerror!void {
    _ = module;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (lex_errors) |err| {
        var diag = try diagnostics.buildLex(alloc, source, err);
        annotatePrimaryFile(&diag, file_id);
        try writeLexErrorJson(stderr, source, err, diag);
    }
    for (parse_errors) |err| {
        var diag = try diagnostics.buildParse(alloc, source, err);
        annotatePrimaryFile(&diag, file_id);
        try writeParseErrorJson(stderr, source, err, diag);
    }

    try stderr.flush();
}

pub fn writeImportErrorsJson(io: Io, errors: []const squid.ImportError) anyerror!void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (errors) |err| {
        const diag = try diagnostics.buildImport(alloc, err);
        try writeImportErrorJson(stderr, err, diag);
    }

    try stderr.flush();
}

fn annotatePrimaryFile(diag: *diagnostics.StructuredDiagnostic, file_id: squid.FileId) void {
    if (file_id == 0) return;
    if (diag.primary) |primary| {
        diag.primary = .{ .span = primary.span, .file = file_id };
    }
}

fn writeLexErrorJson(
    w: *Io.Writer,
    source: []const u8,
    err: squid.LexError,
    diag: diagnostics.StructuredDiagnostic,
) !void {
    try writeDiagnosticBase(w, "lex", @tagName(err.kind), diag);
    switch (err.kind) {
        .unterminated_string, .source_too_large => try writeEmptyFieldsClose(w),
        .invalid_char => {
            var fields = try beginFields(w);
            try fields.string("char", sliceSpan(source, err.span));
            try endFieldsClose(&fields);
        },
        .invalid_escape => {
            var fields = try beginFields(w);
            try fields.string("escape", sliceSpan(source, err.span));
            try endFieldsClose(&fields);
        },
    }
}

fn writeParseErrorJson(
    w: *Io.Writer,
    source: []const u8,
    err: squid.ParseError,
    diag: diagnostics.StructuredDiagnostic,
) !void {
    try writeDiagnosticBase(w, "parse", @tagName(err.kind), diag);
    switch (err.kind) {
        .unexpected_token => {
            var fields = try beginFields(w);
            try fields.string("token", sliceSpan(source, err.span));
            try endFieldsClose(&fields);
        },
        .integer_too_large => {
            var fields = try beginFields(w);
            try fields.string("literal", sliceSpan(source, err.span));
            try endFieldsClose(&fields);
        },
        .float_literal_not_finite => {
            var fields = try beginFields(w);
            try fields.string("literal", sliceSpan(source, err.span));
            try endFieldsClose(&fields);
        },
        else => try writeEmptyFieldsClose(w),
    }
}

fn writeTypeErrorJson(
    w: *Io.Writer,
    source: anytype,
    module: *const squid.Module,
    err: squid.TypeError,
    diag: diagnostics.StructuredDiagnostic,
) !void {
    const kind: squid.TypeErrorKind = err;
    try writeDiagnosticBase(w, "type", @tagName(kind), diag);
    switch (err) {
        .type_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.type_("expected", module, x.expected);
            try fields.type_("actual", module, x.actual);
            try endFieldsClose(&fields);
        },
        .return_type_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.type_("expected", module, x.expected);
            try fields.type_("actual", module, x.actual);
            try endFieldsClose(&fields);
        },
        .cond_must_be_bool => |x| {
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            try endFieldsClose(&fields);
        },
        .arith_requires_i64,
        .bit_op_requires_integer,
        .main_missing,
        .unreachable_arm,
        .cannot_infer_variant_type,
        => try writeEmptyFieldsClose(w),
        .arith_type_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.type_("lhs", module, x.lhs);
            try fields.type_("rhs", module, x.rhs);
            try endFieldsClose(&fields);
        },
        .cmp_requires_i64 => try writeEmptyFieldsClose(w),
        .main_signature_invalid => |x| {
            var fields = try beginFields(w);
            try fields.string("reason", mainSignatureReasonText(x.reason));
            try endFieldsClose(&fields);
        },
        .main_in_non_root_file => try writeEmptyFieldsClose(w),
        .eq_requires_same_type => |x| {
            var fields = try beginFields(w);
            try fields.type_("lhs", module, x.lhs);
            try fields.type_("rhs", module, x.rhs);
            try endFieldsClose(&fields);
        },
        .eq_unsupported_type => |x| {
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            if (x.note) |note| try fields.string("note", note);
            if (x.call_span) |call_span| {
                try fields.span("operator_span", x.span);
                try fields.span("call_span", call_span);
            }
            try endFieldsClose(&fields);
        },
        .eq_unsupported_collection => |x| {
            var fields = try beginFields(w);
            try fields.type_("operand_type", module, x.actual);
            try endFieldsClose(&fields);
        },
        .hashmap_unsupported_key => |x| {
            var fields = try beginFields(w);
            try fields.type_("key_type", module, x.key_type);
            try fields.stringArray("supported", &.{ "i64", "u64", "str" });
            if (x.site_span) |site_span| try fields.span("site_span", site_span);
            try endFieldsClose(&fields);
        },
        .ffi_type_not_marshalable => |x| {
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            try fields.stringArray("param_supported", &.{ "i64", "u64", "f64", "bool", "ptr", "str" });
            try fields.stringArray("return_supported", &.{ "i64", "u64", "f64", "bool", "ptr", "unit" });
            try endFieldsClose(&fields);
        },
        .trait_constraint_not_satisfied => |x| {
            var fields = try beginFields(w);
            try fields.type_("type_arg", module, x.type_arg);
            try fields.string("trait_name", x.trait_name);
            try fields.span("trait_name_span", x.trait_name_span);
            try endFieldsClose(&fields);
        },
        .trait_method_ambiguous => |x| {
            var fields = try beginFields(w);
            try fields.string("method_name", x.method_name);
            try fields.span("method_name_span", x.method_name_span);
            try endFieldsClose(&fields);
        },
        .shadowed_binding => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.second_name_span));
            try fields.span("first_name_span", x.first_name_span);
            try endFieldsClose(&fields);
        },
        .unused_binding => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.name_span));
            try endFieldsClose(&fields);
        },
        .neg_requires_i64 => |x| {
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            try endFieldsClose(&fields);
        },
        .undefined_identifier => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.span));
            try endFieldsClose(&fields);
        },
        .undefined_function => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.callee_name_span));
            try endFieldsClose(&fields);
        },
        .arity_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.string("callee", sliceSpan(source, x.callee_name_span));
            try fields.int("expected", x.expected);
            try fields.int("actual", x.actual);
            try endFieldsClose(&fields);
        },
        .unknown_type => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.name_span));
            try endFieldsClose(&fields);
        },
        .type_arg_arity_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.name_span));
            try fields.int("expected", x.expected);
            try fields.int("actual", x.actual);
            try endFieldsClose(&fields);
        },
        .decl_redeclared => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.second_name_span));
            try fields.boolean("reserved_by_stdlib", x.reserved_by_stdlib);
            try endFieldsClose(&fields);
        },
        .enum_variant_redeclared => |x| {
            var fields = try beginFields(w);
            try fields.string("enum", sliceSpan(source, x.enum_name_span));
            try fields.string("variant", sliceSpan(source, x.second_name_span));
            try endFieldsClose(&fields);
        },
        .duplicate_param => |x| {
            var fields = try beginFields(w);
            try fields.string("param", sliceSpan(source, x.second_name_span));
            try endFieldsClose(&fields);
        },
        .not_an_enum => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.enum_name_span));
            try endFieldsClose(&fields);
        },
        .unknown_variant => |x| {
            var fields = try beginFields(w);
            try fields.string("enum", sliceSpan(source, x.enum_name_span));
            try fields.string("variant", sliceSpan(source, x.variant_name_span));
            try endFieldsClose(&fields);
        },
        .variant_arity_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.string("enum", sliceSpan(source, x.enum_name_span));
            try fields.string("variant", sliceSpan(source, x.variant_name_span));
            try fields.int("expected", x.expected);
            try fields.int("actual", x.actual);
            try endFieldsClose(&fields);
        },
        .pattern_arity_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.string("enum", x.enum_name);
            try fields.string("variant", x.variant_name);
            try fields.int("expected", x.expected);
            try fields.int("actual", x.actual);
            try endFieldsClose(&fields);
        },
        .match_scrutinee_must_be_enum => |x| {
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            try endFieldsClose(&fields);
        },
        .non_exhaustive_match => |x| {
            var fields = try beginFields(w);
            try fields.string("enum", x.enum_name);
            try fields.string("missing_variant", x.missing_variant_name);
            try endFieldsClose(&fields);
        },
        .match_arm_type_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.type_("expected", module, x.expected);
            try fields.type_("actual", module, x.actual);
            try endFieldsClose(&fields);
        },
        .assign_to_undefined => |x| {
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.span));
            try endFieldsClose(&fields);
        },
        .assign_type_mismatch => |x| {
            var fields = try beginFields(w);
            try fields.type_("expected", module, x.expected);
            try fields.type_("actual", module, x.actual);
            try endFieldsClose(&fields);
        },
        .contract_not_bool => |x| {
            var fields = try beginFields(w);
            try fields.string("clause_kind", contractKindText(x.clause_kind));
            try fields.type_("actual", module, x.actual);
            try endFieldsClose(&fields);
        },
        .contract_has_effects => |x| {
            var fields = try beginFields(w);
            try fields.string("clause_kind", contractKindText(x.clause_kind));
            try fields.effects("effects", x.effects);
            try endFieldsClose(&fields);
        },
        .result_outside_ensures => try writeEmptyFieldsClose(w),
        .cannot_infer_fn_type_args => |x| {
            var fields = try beginFields(w);
            try fields.string("callee", sliceSpan(source, x.callee_name_span));
            try fields.stringArray("unconstrained", x.unconstrained);
            try endFieldsClose(&fields);
        },
        .lambda_needs_allocator => try writeEmptyFieldsClose(w),
    }
}

fn writeImportErrorJson(
    w: *Io.Writer,
    err: squid.ImportError,
    diag: diagnostics.StructuredDiagnostic,
) !void {
    const kind: squid.ImportErrorKind = err;
    try writeDiagnosticBase(w, "import", @tagName(kind), diag);
    switch (err) {
        .not_found => |x| {
            var fields = try beginFields(w);
            try fields.string("importing_file", x.importing_file);
            try fields.string("requested_path", x.requested_path);
            try endFieldsClose(&fields);
        },
        .circular => |x| {
            var fields = try beginFields(w);
            try fields.string("importing_file", x.importing_file);
            try fields.stringArray("cycle_files", x.cycle_files);
            try endFieldsClose(&fields);
        },
        .path_escapes_root => |x| {
            var fields = try beginFields(w);
            try fields.string("importing_file", x.importing_file);
            try fields.string("requested_path", x.requested_path);
            try fields.string("canonical_path", x.canonical_path);
            try fields.string("root_dir", x.root_dir);
            try endFieldsClose(&fields);
        },
        .unused_import => |x| {
            var fields = try beginFields(w);
            try fields.string("importing_file", x.importing_file);
            try fields.string("requested_path", x.requested_path);
            try endFieldsClose(&fields);
        },
    }
}

fn writeEffectErrorJson(
    w: *Io.Writer,
    source: anytype,
    err: squid.EffectError,
    diag: diagnostics.StructuredDiagnostic,
) !void {
    const kind: squid.EffectErrorKind = err;
    try writeDiagnosticBase(w, "effect", @tagName(kind), diag);
    switch (err) {
        .missing_effect => |x| {
            var fields = try beginFields(w);
            try fields.string("effect", @tagName(x.effect));
            try endFieldsClose(&fields);
        },
        .unknown_effect => |x| {
            const ref = sliceSpan(source, x.ref_span);
            const name = if (ref.len > 0 and ref[0] == '!') ref[1..] else ref;
            var fields = try beginFields(w);
            try fields.string("effect", name);
            try endFieldsClose(&fields);
        },
        .duplicate_effect => |x| {
            var fields = try beginFields(w);
            try fields.string("effect", @tagName(x.effect));
            try endFieldsClose(&fields);
        },
    }
}

fn writeCodegenErrorJson(
    w: *Io.Writer,
    err: squid.CodegenError,
    diag: diagnostics.StructuredDiagnostic,
) !void {
    const kind: squid.CodegenErrorKind = err;
    try writeDiagnosticBase(w, "codegen", @tagName(kind), diag);
    switch (err) {
        .backend_disabled => try writeEmptyFieldsClose(w),
        .builtin_not_supported => |x| {
            var fields = try beginFields(w);
            try fields.string("name", x.name);
            try endFieldsClose(&fields);
        },
        .recursive_enum => |x| {
            var fields = try beginFields(w);
            try fields.string("enum_name", x.enum_name);
            try endFieldsClose(&fields);
        },
        .infinite_instantiation => |x| {
            var fields = try beginFields(w);
            try fields.string("fn_name", x.fn_name);
            try fields.int("depth", x.depth);
            try fields.stringArray("chain", x.chain);
            try endFieldsClose(&fields);
        },
        .eq_unsupported_at_instantiation => |x| {
            var fields = try beginFields(w);
            try fields.string("instantiated_type", x.instantiated_type);
            try fields.string("fn_name", x.fn_name);
            try fields.stringArray("type_args", x.type_args);
            try endFieldsClose(&fields);
        },
        .llvm_verify_failed => |x| {
            var fields = try beginFields(w);
            try fields.string("detail", x.detail);
            try endFieldsClose(&fields);
        },
        .c_emit_failed => |x| {
            var fields = try beginFields(w);
            try fields.string("detail", x.detail);
            try endFieldsClose(&fields);
        },
    }
}

fn writeDiagnosticBase(
    w: *Io.Writer,
    phase: []const u8,
    kind: []const u8,
    diag: diagnostics.StructuredDiagnostic,
) !void {
    try w.writeAll("{\"severity\":\"");
    try w.writeAll(severityText(diag.severity));
    try w.writeAll("\",\"phase\":\"");
    try w.writeAll(phase);
    try w.writeAll("\",\"code\":\"");
    try w.writeAll(diag.code);
    try w.writeAll("\",\"kind\":\"");
    try w.writeAll(kind);
    try w.writeAll("\",\"message\":");
    try writeJsonString(w, diag.message);
    try w.writeAll(",\"primary\":");
    if (diag.primary) |primary| {
        try writeSpan(w, primary, diag.primary_label);
    } else {
        try w.writeAll("null");
    }
    try w.writeAll(",\"secondary\":[");
    for (diag.secondary, 0..) |secondary, i| {
        if (i != 0) try w.writeByte(',');
        try writeSpan(w, secondary.span, secondary.message);
    }
    try w.writeByte(']');
}

fn writeSpan(w: *Io.Writer, file_span: FileSpan, label: ?[]const u8) !void {
    const span = file_span.span;
    try w.print("{{\"start\":{d},\"end\":{d}", .{ span.start, span.end });
    if (file_span.file != 0) {
        try w.print(",\"file\":{d}", .{file_span.file});
    }
    try w.writeAll(",\"label\":");
    if (label) |text| {
        try writeJsonString(w, text);
    } else {
        try w.writeAll("null");
    }
    try w.writeByte('}');
}

fn writeEmptyFieldsClose(w: *Io.Writer) !void {
    try w.writeAll(",\"fields\":{}}\n");
}

fn sliceSpan(source: anytype, span: anytype) []const u8 {
    const raw = if (@TypeOf(span) == FileSpan) span.span else span;
    const file = if (@TypeOf(span) == FileSpan) span.file else 0;
    const bytes = sourceBytes(source, file);
    return bytes[raw.start..raw.end];
}

fn sourceBytes(source: anytype, file: squid.FileId) []const u8 {
    if (@TypeOf(source) == SourceContext) {
        if (file < source.files.len) return source.files[file].source;
        return source.root_source;
    }
    return source;
}

fn severityText(severity: diagnostics.Severity) []const u8 {
    return switch (severity) {
        .error_ => "error",
        .warning => "warning",
        .info => "info",
        .hint => "hint",
    };
}

fn writeJsonString(w: *Io.Writer, slice: []const u8) !void {
    try w.writeByte('"');
    try writeJsonStringContent(w, slice);
    try w.writeByte('"');
}

fn writeJsonStringContent(w: *Io.Writer, slice: []const u8) !void {
    var i: usize = 0;
    while (i < slice.len) {
        const b = slice[i];
        switch (b) {
            '"' => {
                try w.writeAll("\\\"");
                i += 1;
            },
            '\\' => {
                try w.writeAll("\\\\");
                i += 1;
            },
            '\n' => {
                try w.writeAll("\\n");
                i += 1;
            },
            '\r' => {
                try w.writeAll("\\r");
                i += 1;
            },
            '\t' => {
                try w.writeAll("\\t");
                i += 1;
            },
            0...0x08, 0x0b...0x0c, 0x0e...0x1f => {
                try writeJsonByteEscape(w, b);
                i += 1;
            },
            0x20...0x21, 0x23...0x5b, 0x5d...0x7f => {
                try w.writeByte(b);
                i += 1;
            },
            else => {
                const len = utf8SequenceLen(slice[i..]) orelse {
                    try writeJsonByteEscape(w, b);
                    i += 1;
                    continue;
                };
                try w.writeAll(slice[i .. i + len]);
                i += len;
            },
        }
    }
}

fn writeJsonByteEscape(w: *Io.Writer, b: u8) !void {
    try w.print("\\u00{X:0>2}", .{b});
}

fn utf8SequenceLen(slice: []const u8) ?usize {
    if (slice.len == 0) return null;
    const b0 = slice[0];
    if (b0 < 0x80) return 1;
    if (b0 >= 0xC2 and b0 <= 0xDF) {
        if (slice.len < 2) return null;
        if (!isUtf8Cont(slice[1])) return null;
        return 2;
    }
    if (b0 >= 0xE0 and b0 <= 0xEF) {
        if (slice.len < 3) return null;
        const b1 = slice[1];
        const b2 = slice[2];
        if (!isUtf8Cont(b1) or !isUtf8Cont(b2)) return null;
        if (b0 == 0xE0 and b1 < 0xA0) return null;
        if (b0 == 0xED and b1 > 0x9F) return null;
        return 3;
    }
    if (b0 >= 0xF0 and b0 <= 0xF4) {
        if (slice.len < 4) return null;
        const b1 = slice[1];
        const b2 = slice[2];
        const b3 = slice[3];
        if (!isUtf8Cont(b1) or !isUtf8Cont(b2) or !isUtf8Cont(b3)) return null;
        if (b0 == 0xF0 and b1 < 0x90) return null;
        if (b0 == 0xF4 and b1 > 0x8F) return null;
        return 4;
    }
    return null;
}

fn isUtf8Cont(b: u8) bool {
    return b >= 0x80 and b <= 0xBF;
}

const FieldWriter = struct {
    w: *Io.Writer,
    first: bool = true,

    fn string(self: *FieldWriter, key: []const u8, value: []const u8) !void {
        try self.sep();
        try writeJsonString(self.w, key);
        try self.w.writeByte(':');
        try writeJsonString(self.w, value);
    }

    fn int(self: *FieldWriter, key: []const u8, value: anytype) !void {
        try self.sep();
        try writeJsonString(self.w, key);
        try self.w.writeByte(':');
        try self.w.print("{d}", .{value});
    }

    fn boolean(self: *FieldWriter, key: []const u8, value: bool) !void {
        try self.sep();
        try writeJsonString(self.w, key);
        try self.w.writeByte(':');
        try self.w.writeAll(if (value) "true" else "false");
    }

    fn stringArray(self: *FieldWriter, key: []const u8, values: []const []const u8) !void {
        try self.sep();
        try writeJsonString(self.w, key);
        try self.w.writeAll(":[");
        for (values, 0..) |value, i| {
            if (i != 0) try self.w.writeByte(',');
            try writeJsonString(self.w, value);
        }
        try self.w.writeByte(']');
    }

    fn type_(self: *FieldWriter, key: []const u8, module: *const squid.Module, ty: *const squid.Type) !void {
        try self.sep();
        try writeJsonString(self.w, key);
        try self.w.writeByte(':');
        try self.w.writeByte('"');
        try squid.formatType(ty, module, self.w);
        try self.w.writeByte('"');
    }

    fn effects(self: *FieldWriter, key: []const u8, value: squid.EffectSet) !void {
        try self.sep();
        try writeJsonString(self.w, key);
        try self.w.writeAll(":[");
        var first_effect = true;
        var iter = value.iterator();
        while (iter.next()) |effect| {
            if (first_effect) {
                first_effect = false;
            } else {
                try self.w.writeByte(',');
            }
            try writeJsonString(self.w, @tagName(effect));
        }
        try self.w.writeByte(']');
    }

    fn span(self: *FieldWriter, key: []const u8, value: FileSpan) !void {
        try self.sep();
        try writeJsonString(self.w, key);
        try self.w.writeByte(':');
        try writeSpan(self.w, value, null);
    }

    fn sep(self: *FieldWriter) !void {
        if (self.first) {
            self.first = false;
        } else {
            try self.w.writeByte(',');
        }
    }
};

fn beginFields(w: *Io.Writer) !FieldWriter {
    try w.writeAll(",\"fields\":{");
    return .{ .w = w };
}

fn endFieldsClose(fields: *FieldWriter) !void {
    try fields.w.writeAll("}}\n");
}

fn contractKindText(kind: squid.ContractKind) []const u8 {
    return switch (kind) {
        .requires_ => "requires",
        .ensures_ => "ensures",
    };
}

fn mainSignatureReasonText(reason: squid.MainSignatureInvalidReason) []const u8 {
    return switch (reason) {
        .has_value_params => "has_value_params",
        .wrong_return_type => "wrong_return_type",
        .has_type_params => "has_type_params",
    };
}

pub fn codeForLexErrorKind(kind: squid.LexErrorKind) []const u8 {
    return diagnostics.codeForLexErrorKind(kind);
}

pub fn codeForParseErrorKind(kind: squid.ParseErrorKind) []const u8 {
    return diagnostics.codeForParseErrorKind(kind);
}

pub fn codeForTypeErrorKind(kind: squid.TypeErrorKind) []const u8 {
    return diagnostics.codeForTypeErrorKind(kind);
}

pub fn codeForEffectErrorKind(kind: squid.EffectErrorKind) []const u8 {
    return diagnostics.codeForEffectErrorKind(kind);
}

pub fn codeForCodegenErrorKind(kind: squid.CodegenErrorKind) []const u8 {
    return diagnostics.codeForCodegenErrorKind(kind);
}

pub fn codeForImportErrorKind(kind: squid.ImportErrorKind) []const u8 {
    return diagnostics.codeForImportErrorKind(kind);
}
