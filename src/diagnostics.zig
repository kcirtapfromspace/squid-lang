const std = @import("std");
const squid = @import("squid");

const Allocator = std.mem.Allocator;
const Span = squid.Span;
const FileSpan = squid.FileSpan;

const SourceContext = struct {
    root_source: []const u8,
    files: []const squid.ParsedFile = &.{},
};

pub const Severity = enum {
    error_,
    warning,
    info,
    hint,
};

pub const SecondarySpan = struct {
    span: FileSpan,
    message: []const u8,
};

pub const StructuredDiagnostic = struct {
    code: []const u8,
    severity: Severity,
    primary: ?FileSpan,
    primary_label: ?[]const u8,
    message: []const u8,
    secondary: []const SecondarySpan,
};

pub const DiagnosticClass = enum {
    cli_fixture,
    api_synth,
    build_gated,
    internal_fallback,
};

pub const DiagnosticSubcommand = enum {
    check,
    compile,
    emit_c,
};

pub const DiagnosticRegistryEntry = struct {
    code: []const u8,
    class: DiagnosticClass,
    subcommand: ?DiagnosticSubcommand = null,
    fixture_path: ?[]const u8 = null,
    untestable: bool = false,
    note: []const u8 = "",
};

pub const registry = [_]DiagnosticRegistryEntry{
    .{ .code = "LEX_UNTERMINATED_STRING", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/LEX_UNTERMINATED_STRING.sq" },
    .{ .code = "LEX_INVALID_CHAR", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/LEX_INVALID_CHAR.sq" },
    .{ .code = "LEX_INVALID_ESCAPE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/LEX_INVALID_ESCAPE.sq" },
    .{ .code = "LEX_SOURCE_TOO_LARGE", .class = .api_synth, .untestable = true, .note = "requires constructing a source buffer larger than u32::max" },

    .{ .code = "PRS_UNEXPECTED_TOKEN", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_UNEXPECTED_TOKEN.sq" },
    .{ .code = "PRS_EXPECTED_IDENT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_IDENT.sq" },
    .{ .code = "PRS_EXPECTED_CALLEE_IDENT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_CALLEE_IDENT.sq" },
    .{ .code = "PRS_EXPECTED_IDENT_BEFORE_DOT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_IDENT_BEFORE_DOT.sq" },
    .{ .code = "PRS_EXPECTED_LPAREN", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_LPAREN.sq" },
    .{ .code = "PRS_EXPECTED_RPAREN", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_RPAREN.sq" },
    .{ .code = "PRS_EXPECTED_RANGLE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_RANGLE.sq" },
    .{ .code = "PRS_EXPECTED_LBRACE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_LBRACE.sq" },
    .{ .code = "PRS_EXPECTED_RBRACE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_RBRACE.sq" },
    .{ .code = "PRS_EXPECTED_ARROW", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_ARROW.sq" },
    .{ .code = "PRS_EXPECTED_FAT_ARROW", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_FAT_ARROW.sq" },
    .{ .code = "PRS_EXPECTED_TYPE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_TYPE.sq" },
    .{ .code = "PRS_EXPECTED_EXPRESSION", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_EXPRESSION.sq" },
    .{ .code = "PRS_EXPECTED_STATEMENT_TERMINATOR", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_STATEMENT_TERMINATOR.sq" },
    .{ .code = "PRS_EXPECTED_TOP_LEVEL_DECL", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_TOP_LEVEL_DECL.sq" },
    .{ .code = "PRS_EXPECTED_IMPORT_PATH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_IMPORT_PATH.sq" },
    .{ .code = "PRS_EXPECTED_EQ", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_EQ.sq" },
    .{ .code = "PRS_EXPECTED_RETURN_VALUE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_EXPECTED_RETURN_VALUE.sq" },
    .{ .code = "PRS_INTEGER_TOO_LARGE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_INTEGER_TOO_LARGE.sq" },
    .{ .code = "PRS_FLOAT_LITERAL_NOT_FINITE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/PRS_FLOAT_LITERAL_NOT_FINITE.sq" },

    .{ .code = "TYP_TYPE_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_TYPE_MISMATCH.sq" },
    .{ .code = "TYP_RETURN_TYPE_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_RETURN_TYPE_MISMATCH.sq" },
    .{ .code = "TYP_COND_MUST_BE_BOOL", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_COND_MUST_BE_BOOL.sq" },
    .{ .code = "TYP_ARITH_REQUIRES_I64", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_ARITH_REQUIRES_I64.sq" },
    .{ .code = "TYP_ARITH_TYPE_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_ARITH_TYPE_MISMATCH.sq" },
    .{ .code = "TYP_BIT_OP_REQUIRES_INTEGER", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_BIT_OP_REQUIRES_INTEGER.sq" },
    .{ .code = "TYP_CMP_REQUIRES_I64", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_CMP_REQUIRES_I64.sq" },
    .{ .code = "TYP_EQ_REQUIRES_SAME_TYPE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_EQ_REQUIRES_SAME_TYPE.sq" },
    .{ .code = "TYP_EQ_UNSUPPORTED_TYPE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_EQ_UNSUPPORTED_TYPE.sq" },
    .{ .code = "TYP_NEG_REQUIRES_I64", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_NEG_REQUIRES_I64.sq" },
    .{ .code = "TYP_UNDEFINED_IDENTIFIER", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_UNDEFINED_IDENTIFIER.sq" },
    .{ .code = "TYP_UNDEFINED_FUNCTION", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_UNDEFINED_FUNCTION.sq" },
    .{ .code = "TYP_ARITY_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_ARITY_MISMATCH.sq" },
    .{ .code = "TYP_MAIN_MISSING", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_MAIN_MISSING.sq" },
    .{ .code = "TYP_MAIN_SIGNATURE_INVALID", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_MAIN_SIGNATURE_INVALID.sq" },
    .{ .code = "TYP_MAIN_IN_NON_ROOT_FILE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_MAIN_IN_NON_ROOT_FILE.sq" },
    .{ .code = "TYP_UNKNOWN_TYPE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_UNKNOWN_TYPE.sq" },
    .{ .code = "TYP_TYPE_ARG_ARITY_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_TYPE_ARG_ARITY_MISMATCH.sq" },
    .{ .code = "TYP_DECL_REDECLARED", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_DECL_REDECLARED.sq" },
    .{ .code = "TYP_ENUM_VARIANT_REDECLARED", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_ENUM_VARIANT_REDECLARED.sq" },
    .{ .code = "TYP_DUPLICATE_PARAM", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_DUPLICATE_PARAM.sq" },
    .{ .code = "TYP_NOT_AN_ENUM", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_NOT_AN_ENUM.sq" },
    .{ .code = "TYP_UNKNOWN_VARIANT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_UNKNOWN_VARIANT.sq" },
    .{ .code = "TYP_VARIANT_ARITY_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_VARIANT_ARITY_MISMATCH.sq" },
    .{ .code = "TYP_PATTERN_ARITY_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_PATTERN_ARITY_MISMATCH.sq" },
    .{ .code = "TYP_MATCH_SCRUTINEE_MUST_BE_ENUM", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_MATCH_SCRUTINEE_MUST_BE_ENUM.sq" },
    .{ .code = "TYP_NON_EXHAUSTIVE_MATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_NON_EXHAUSTIVE_MATCH.sq" },
    .{ .code = "TYP_UNREACHABLE_ARM", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_UNREACHABLE_ARM.sq" },
    .{ .code = "TYP_MATCH_ARM_TYPE_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_MATCH_ARM_TYPE_MISMATCH.sq" },
    .{ .code = "TYP_CANNOT_INFER_VARIANT_TYPE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_CANNOT_INFER_VARIANT_TYPE.sq" },
    .{ .code = "TYP_ASSIGN_TO_UNDEFINED", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_ASSIGN_TO_UNDEFINED.sq" },
    .{ .code = "TYP_ASSIGN_TYPE_MISMATCH", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_ASSIGN_TYPE_MISMATCH.sq" },
    .{ .code = "TYP_CONTRACT_NOT_BOOL", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_CONTRACT_NOT_BOOL.sq" },
    .{ .code = "TYP_CONTRACT_HAS_EFFECTS", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_CONTRACT_HAS_EFFECTS.sq" },
    .{ .code = "TYP_RESULT_OUTSIDE_ENSURES", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_RESULT_OUTSIDE_ENSURES.sq" },
    .{ .code = "TYP_CANNOT_INFER_FN_TYPE_ARGS", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_CANNOT_INFER_FN_TYPE_ARGS.sq" },
    .{ .code = "TYP_LAMBDA_NEEDS_ALLOCATOR", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_LAMBDA_NEEDS_ALLOCATOR.sq" },
    .{ .code = "TYP_HASHMAP_UNSUPPORTED_KEY", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_HASHMAP_UNSUPPORTED_KEY.sq" },
    .{ .code = "TYP_FFI_TYPE_NOT_MARSHALABLE", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_FFI_TYPE_NOT_MARSHALABLE.sq" },
    .{ .code = "TYP_EQ_UNSUPPORTED_COLLECTION", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_EQ_UNSUPPORTED_COLLECTION.sq" },
    .{ .code = "TYP_TRAIT_CONSTRAINT_NOT_SATISFIED", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_TRAIT_CONSTRAINT_NOT_SATISFIED.sq" },
    .{ .code = "TYP_TRAIT_METHOD_AMBIGUOUS", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_TRAIT_METHOD_AMBIGUOUS.sq" },
    .{ .code = "TYP_SHADOWED_BINDING", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_SHADOWED_BINDING.sq" },
    .{ .code = "TYP_UNUSED_BINDING", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/TYP_UNUSED_BINDING.sq" },

    .{ .code = "EFF_MISSING_EFFECT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/EFF_MISSING_EFFECT.sq" },
    .{ .code = "EFF_UNKNOWN_EFFECT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/EFF_UNKNOWN_EFFECT.sq" },
    .{ .code = "EFF_DUPLICATE_EFFECT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/EFF_DUPLICATE_EFFECT.sq" },

    .{ .code = "CGN_BACKEND_DISABLED", .class = .build_gated, .subcommand = .compile, .untestable = true, .note = "requires running a compiler binary built with -Dwith-llvm=false" },
    .{ .code = "CGN_BUILTIN_NOT_SUPPORTED", .class = .internal_fallback, .subcommand = .emit_c, .untestable = true, .note = "only retained for internal lowering invariant failures after HTTP builtin removal" },
    .{ .code = "CGN_RECURSIVE_ENUM", .class = .cli_fixture, .subcommand = .emit_c, .fixture_path = "tests/cases/diag-fixtures/CGN_RECURSIVE_ENUM.sq" },
    .{ .code = "CGN_INFINITE_INSTANTIATION", .class = .cli_fixture, .subcommand = .emit_c, .fixture_path = "tests/cases/diag-fixtures/CGN_INFINITE_INSTANTIATION.sq" },
    .{ .code = "CGN_EQ_UNSUPPORTED_AT_INSTANTIATION", .class = .cli_fixture, .subcommand = .emit_c, .fixture_path = "tests/cases/diag-fixtures/CGN_EQ_UNSUPPORTED_AT_INSTANTIATION.sq" },
    .{ .code = "CGN_LLVM_VERIFY_FAILED", .class = .internal_fallback, .subcommand = .compile, .untestable = true, .note = "requires LLVM verifier rejecting generated IR" },
    .{ .code = "CGN_C_EMIT_FAILED", .class = .internal_fallback, .subcommand = .emit_c, .untestable = true, .note = "requires injected writer or filesystem failure" },

    .{ .code = "IMP_NOT_FOUND", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/IMP_NOT_FOUND.sq" },
    .{ .code = "IMP_CIRCULAR", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/IMP_CIRCULAR.sq" },
    .{ .code = "IMP_PATH_ESCAPES_ROOT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/IMP_PATH_ESCAPES_ROOT.sq" },
    .{ .code = "IMP_UNUSED_IMPORT", .class = .cli_fixture, .subcommand = .check, .fixture_path = "tests/cases/diag-fixtures/IMP_UNUSED_IMPORT.sq" },
};

pub fn buildLex(arena: Allocator, source: []const u8, err: squid.LexError) !StructuredDiagnostic {
    return switch (err.kind) {
        .unterminated_string => diag(
            codeForLexErrorKind(err.kind),
            err.span,
            "string literal ends before a closing quote",
            "unterminated string literal",
            &.{},
        ),
        .invalid_char => blk: {
            const text = sliceSpan(source, err.span);
            break :blk diag(
                codeForLexErrorKind(err.kind),
                err.span,
                try std.fmt.allocPrint(arena, "invalid character `{s}`", .{text}),
                try std.fmt.allocPrint(arena, "invalid character `{s}`", .{text}),
                &.{},
            );
        },
        .invalid_escape => blk: {
            const text = sliceSpan(source, err.span);
            break :blk diag(
                codeForLexErrorKind(err.kind),
                err.span,
                try std.fmt.allocPrint(arena, "invalid escape `{s}`", .{text}),
                try std.fmt.allocPrint(arena, "invalid escape sequence `{s}`", .{text}),
                &.{},
            );
        },
        .source_too_large => diag(
            codeForLexErrorKind(err.kind),
            err.span,
            "source exceeds the maximum supported size",
            "source file is too large",
            &.{},
        ),
    };
}

pub fn buildParse(arena: Allocator, source: []const u8, err: squid.ParseError) !StructuredDiagnostic {
    _ = arena;
    _ = source;
    return switch (err.kind) {
        .unexpected_token => diag(codeForParseErrorKind(err.kind), err.span, "unexpected token here", "unexpected token", &.{}),
        .expected_ident => diag(codeForParseErrorKind(err.kind), err.span, "identifier expected here", "expected identifier", &.{}),
        .expected_callee_ident => diag(codeForParseErrorKind(err.kind), err.span, "callee name expected here", "expected callee identifier", &.{}),
        .expected_ident_before_dot => diag(codeForParseErrorKind(err.kind), err.span, "identifier expected before `.`", "expected identifier before `.`", &.{}),
        .expected_lparen => diag(codeForParseErrorKind(err.kind), err.span, "`(` expected here", "expected `(`", &.{}),
        .expected_rparen => diag(codeForParseErrorKind(err.kind), err.span, "`)` expected here", "expected `)`", &.{}),
        .expected_rangle => diag(codeForParseErrorKind(err.kind), err.span, "`>` expected here", "expected `>`", &.{}),
        .expected_lbrace => diag(codeForParseErrorKind(err.kind), err.span, "`{` expected here", "expected `{`", &.{}),
        .expected_rbrace => diag(codeForParseErrorKind(err.kind), err.span, "`}` expected here", "expected `}`", &.{}),
        .expected_arrow => diag(codeForParseErrorKind(err.kind), err.span, "`->` expected here", "expected `->`", &.{}),
        .expected_fat_arrow => diag(codeForParseErrorKind(err.kind), err.span, "`=>` expected here", "expected `=>`", &.{}),
        .expected_type => diag(codeForParseErrorKind(err.kind), err.span, "type expected here", "expected type", &.{}),
        .expected_expression => diag(codeForParseErrorKind(err.kind), err.span, "expression expected here", "expected expression", &.{}),
        .expected_statement_terminator => diag(codeForParseErrorKind(err.kind), err.span, "statement must end here", "expected newline or `}`", &.{}),
        .expected_top_level_decl => diag(codeForParseErrorKind(err.kind), err.span, "top-level declaration expected here", "expected `fn` or `enum`", &.{}),
        .expected_import_path => diag(codeForParseErrorKind(err.kind), err.span, "string literal import path expected here", "expected import path", &.{}),
        .expected_eq => diag(codeForParseErrorKind(err.kind), err.span, "`=` expected here", "expected `=`", &.{}),
        .expected_return_value => diag(codeForParseErrorKind(err.kind), err.span, "return value expected here", "expected return value", &.{}),
        .integer_too_large => diag(codeForParseErrorKind(err.kind), err.span, "integer literal overflows `i64`", "integer literal is too large", &.{}),
        .float_literal_not_finite => diag(codeForParseErrorKind(err.kind), err.span, "float literal must be finite", "float literal is not finite", &.{}),
    };
}

pub fn buildType(
    arena: Allocator,
    source: []const u8,
    module: *const squid.Module,
    err: squid.TypeError,
) !StructuredDiagnostic {
    return buildTypeWithSources(arena, .{ .root_source = source }, module, err);
}

pub fn buildTypeFiles(
    arena: Allocator,
    files: []const squid.ParsedFile,
    module: *const squid.Module,
    err: squid.TypeError,
) !StructuredDiagnostic {
    return buildTypeWithSources(arena, .{ .root_source = files[0].source, .files = files }, module, err);
}

fn buildTypeWithSources(
    arena: Allocator,
    source: SourceContext,
    module: *const squid.Module,
    err: squid.TypeError,
) !StructuredDiagnostic {
    const kind: squid.TypeErrorKind = err;
    return switch (err) {
        .type_mismatch => |x| blk: {
            const expected = try typeString(arena, module, x.expected);
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this expression has type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "expected `{s}`, got `{s}`", .{ expected, actual }),
                try oneSecondary(arena, x.fn_name_span, try expectedBecauseOfFn(arena, source, x.fn_name_span)),
            );
        },
        .return_type_mismatch => |x| blk: {
            const expected = try typeString(arena, module, x.expected);
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.return_span,
                try std.fmt.allocPrint(arena, "this return value has type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "expected `{s}`, got `{s}`", .{ expected, actual }),
                try oneSecondary(
                    arena,
                    x.fn_name_span,
                    try std.fmt.allocPrint(arena, "fn `{s}` returns `{s}`", .{ sliceSpan(source, x.fn_name_span), expected }),
                ),
            );
        },
        .cond_must_be_bool => |x| blk: {
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this condition has type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "condition must be `bool`, got `{s}`", .{actual}),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .arith_requires_i64 => |x| diag(
            codeForTypeErrorKind(kind),
            x.span,
            "this expression must use numeric operands",
            "arithmetic operands must be matching `i64`, `u64`, or `f64` values; `%` is integer-only",
            try fnContext(arena, source, x.fn_name_span),
        ),
        .bit_op_requires_integer => |x| diag(
            codeForTypeErrorKind(kind),
            x.span,
            "this bit operation must use integer operands",
            "bit operations require `i64` or `u64` operands",
            try fnContext(arena, source, x.fn_name_span),
        ),
        .arith_type_mismatch => |x| blk: {
            const lhs = try typeString(arena, module, x.lhs);
            const rhs = try typeString(arena, module, x.rhs);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "lhs is `{s}`, rhs is `{s}`", .{ lhs, rhs }),
                "numeric operands must have the same type",
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .cmp_requires_i64 => |x| diag(
            codeForTypeErrorKind(kind),
            x.span,
            "this expression must use numeric operands",
            "comparison operands must be matching `i64`, `u64`, or `f64` values",
            try fnContext(arena, source, x.fn_name_span),
        ),
        .eq_requires_same_type => |x| blk: {
            const lhs = try typeString(arena, module, x.lhs);
            const rhs = try typeString(arena, module, x.rhs);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "lhs is `{s}`, rhs is `{s}`", .{ lhs, rhs }),
                "equality operands must have the same type",
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .eq_unsupported_type => |x| blk: {
            const actual = try typeString(arena, module, x.actual);
            const secondary = if (x.call_span) |call_span|
                try twoSecondaries(
                    arena,
                    try fnContextItem(arena, source, x.fn_name_span),
                    .{ .span = call_span, .message = x.note orelse "instantiation site" },
                )
            else if (x.note) |note|
                try twoSecondaries(
                    arena,
                    try fnContextItem(arena, source, x.fn_name_span),
                    .{ .span = toFileSpan(x.span), .message = note },
                )
            else
                try fnContext(arena, source, x.fn_name_span);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this expression has type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "equality is unsupported for `{s}`", .{actual}),
                secondary,
            );
        },
        .eq_unsupported_collection => |x| blk: {
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this expression has collection type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "equality is unsupported for collection-containing type `{s}`", .{actual}),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .hashmap_unsupported_key => |x| blk: {
            const key_type = try typeString(arena, module, x.key_type);
            const fn_context = try fnContextItem(arena, source, x.fn_name_span);
            const secondary = if (x.site_span) |site_span|
                try twoSecondaries(
                    arena,
                    .{ .span = site_span, .message = "instantiation site" },
                    fn_context,
                )
            else
                try oneSecondary(arena, fn_context.span, fn_context.message);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "`HashMap` key type `{s}` is unsupported", .{key_type}),
                try std.fmt.allocPrint(arena, "`HashMap` keys must be `i64`, `u64`, or `str`, got `{s}`", .{key_type}),
                secondary,
            );
        },
        .ffi_type_not_marshalable => |x| blk: {
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "`{s}` cannot cross the FFI boundary", .{actual}),
                try std.fmt.allocPrint(arena, "extern functions cannot marshal `{s}`", .{actual}),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .trait_constraint_not_satisfied => |x| blk: {
            const type_arg = try typeString(arena, module, x.type_arg);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "`{s}` does not implement trait `{s}`", .{ type_arg, x.trait_name }),
                try std.fmt.allocPrint(arena, "trait constraint `{s}` is not satisfied for `{s}`", .{ x.trait_name, type_arg }),
                try twoSecondaries(
                    arena,
                    .{ .span = x.trait_name_span, .message = "required trait" },
                    try fnContextItem(arena, source, x.fn_name_span),
                ),
            );
        },
        .trait_method_ambiguous => |x| diag(
            codeForTypeErrorKind(kind),
            x.call_span,
            try std.fmt.allocPrint(arena, "trait method `{s}` is ambiguous", .{x.method_name}),
            "use `Trait::method(...)` to choose a trait method explicitly",
            try oneSecondary(arena, x.fn_name_span, try expectedBecauseOfFn(arena, source, x.fn_name_span)),
        ),
        .shadowed_binding => |x| diag(
            codeForTypeErrorKind(kind),
            x.second_name_span,
            "binding redeclared in this block",
            try std.fmt.allocPrint(arena, "binding `{s}` is already declared in this block", .{sliceSpan(source, x.second_name_span)}),
            try twoSecondaries(
                arena,
                .{ .span = x.first_name_span, .message = "first binding in this block" },
                try fnContextItem(arena, source, x.fn_name_span),
            ),
        ),
        .unused_binding => |x| diag(
            codeForTypeErrorKind(kind),
            x.name_span,
            "binding is never read",
            try std.fmt.allocPrint(arena, "binding `{s}` is never read", .{sliceSpan(source, x.name_span)}),
            try fnContext(arena, source, x.fn_name_span),
        ),
        .neg_requires_i64 => |x| blk: {
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this expression has type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "unary operator requires `i64`, got `{s}`", .{actual}),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .undefined_identifier => |x| blk: {
            const name = sliceSpan(source, x.span);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "no binding named `{s}`", .{name}),
                try std.fmt.allocPrint(arena, "undefined identifier `{s}`", .{name}),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .undefined_function => |x| blk: {
            const name = sliceSpan(source, x.callee_name_span);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.call_span,
                "this call has no known callee",
                try std.fmt.allocPrint(arena, "undefined function `{s}`", .{name}),
                try twoSecondaries(
                    arena,
                    .{ .span = x.callee_name_span, .message = try std.fmt.allocPrint(arena, "unknown function `{s}`", .{name}) },
                    try fnContextItem(arena, source, x.fn_name_span),
                ),
            );
        },
        .arity_mismatch => |x| blk: {
            const callee = sliceSpan(source, x.callee_name_span);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.call_span,
                try std.fmt.allocPrint(arena, "this call has {d} arg(s)", .{x.actual}),
                try std.fmt.allocPrint(arena, "call to `{s}` expects {d} arg(s), got {d}", .{ callee, x.expected, x.actual }),
                try twoSecondaries(
                    arena,
                    .{ .span = x.callee_name_span, .message = try std.fmt.allocPrint(arena, "callee `{s}`", .{callee}) },
                    try fnContextItem(arena, source, x.fn_name_span),
                ),
            );
        },
        .main_missing => |x| diag(codeForTypeErrorKind(kind), x.span, null, "`main` is missing", &.{}),
        .main_signature_invalid => |x| diag(
            codeForTypeErrorKind(kind),
            x.decl_span,
            "invalid `main` signature",
            try std.fmt.allocPrint(arena, "main signature invalid: {s}", .{mainSignatureReasonText(x.reason)}),
            try oneSecondary(arena, x.fn_name_span, "`main` declared here"),
        ),
        .main_in_non_root_file => |x| diag(
            codeForTypeErrorKind(kind),
            x.decl_span,
            "`main` must be declared in the root file",
            "`main` declared in an imported file",
            try oneSecondary(arena, x.fn_name_span, "`main` declared here"),
        ),
        .unknown_type => |x| blk: {
            const name = sliceSpan(source, x.name_span);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.type_span,
                try std.fmt.allocPrint(arena, "this annotation references `{s}`", .{name}),
                try std.fmt.allocPrint(arena, "unknown type `{s}`", .{name}),
                try declContext(arena, source, x.decl_name_span),
            );
        },
        .type_arg_arity_mismatch => |x| blk: {
            const name = sliceSpan(source, x.name_span);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.type_span,
                try std.fmt.allocPrint(arena, "this type annotation has {d} type arg(s)", .{x.actual}),
                try std.fmt.allocPrint(arena, "`{s}` expects {d} type arg(s), got {d}", .{ name, x.expected, x.actual }),
                try declContext(arena, source, x.decl_name_span),
            );
        },
        .decl_redeclared => |x| diag(
            codeForTypeErrorKind(kind),
            x.second_name_span,
            if (x.reserved_by_stdlib) "reserved stdlib name" else "redeclared here",
            if (x.reserved_by_stdlib)
                try std.fmt.allocPrint(arena, "name `{s}` is reserved by stdlib", .{sliceSpan(source, x.second_name_span)})
            else
                try std.fmt.allocPrint(arena, "declaration `{s}` is redeclared", .{sliceSpan(source, x.second_name_span)}),
            if (x.reserved_by_stdlib)
                &.{}
            else
                try oneSecondary(arena, x.first_name_span, "first declared here"),
        ),
        .enum_variant_redeclared => |x| diag(
            codeForTypeErrorKind(kind),
            x.second_name_span,
            "redeclared here",
            try std.fmt.allocPrint(arena, "enum variant `{s}.{s}` is redeclared", .{
                sliceSpan(source, x.enum_name_span),
                sliceSpan(source, x.second_name_span),
            }),
            try twoSecondaries(
                arena,
                .{ .span = x.enum_name_span, .message = try std.fmt.allocPrint(arena, "enum `{s}`", .{sliceSpan(source, x.enum_name_span)}) },
                .{ .span = x.first_name_span, .message = "first declared here" },
            ),
        ),
        .duplicate_param => |x| diag(
            codeForTypeErrorKind(kind),
            x.second_name_span,
            "duplicate parameter",
            try std.fmt.allocPrint(arena, "parameter `{s}` is duplicated", .{sliceSpan(source, x.second_name_span)}),
            try twoSecondaries(arena, try fnContextItem(arena, source, x.fn_name_span), .{
                .span = x.first_name_span,
                .message = "first declared here",
            }),
        ),
        .not_an_enum => |x| diag(
            codeForTypeErrorKind(kind),
            x.use_span,
            "this use requires an enum",
            try std.fmt.allocPrint(arena, "`{s}` is not an enum", .{sliceSpan(source, x.enum_name_span)}),
            try twoSecondaries(
                arena,
                .{
                    .span = x.enum_name_span,
                    .message = try std.fmt.allocPrint(arena, "`{s}` used as an enum name", .{sliceSpan(source, x.enum_name_span)}),
                },
                try fnContextItem(arena, source, x.fn_name_span),
            ),
        ),
        .unknown_variant => |x| diag(
            codeForTypeErrorKind(kind),
            x.use_span,
            "this variant does not exist",
            try std.fmt.allocPrint(arena, "unknown variant `{s}.{s}`", .{
                sliceSpan(source, x.enum_name_span),
                sliceSpan(source, x.variant_name_span),
            }),
            try threeSecondaries(
                arena,
                .{ .span = x.enum_name_span, .message = try std.fmt.allocPrint(arena, "enum `{s}`", .{sliceSpan(source, x.enum_name_span)}) },
                .{ .span = x.variant_name_span, .message = try std.fmt.allocPrint(arena, "unknown variant `{s}`", .{sliceSpan(source, x.variant_name_span)}) },
                try fnContextItem(arena, source, x.fn_name_span),
            ),
        ),
        .variant_arity_mismatch => |x| diag(
            codeForTypeErrorKind(kind),
            x.use_span,
            try std.fmt.allocPrint(arena, "this constructor has {d} arg(s)", .{x.actual}),
            try std.fmt.allocPrint(arena, "variant `{s}.{s}` expects {d} arg(s), got {d}", .{
                sliceSpan(source, x.enum_name_span),
                sliceSpan(source, x.variant_name_span),
                x.expected,
                x.actual,
            }),
            try twoSecondaries(
                arena,
                .{ .span = x.variant_name_span, .message = try std.fmt.allocPrint(arena, "variant `{s}`", .{sliceSpan(source, x.variant_name_span)}) },
                try fnContextItem(arena, source, x.fn_name_span),
            ),
        ),
        .pattern_arity_mismatch => |x| diag(
            codeForTypeErrorKind(kind),
            x.pattern_span,
            try std.fmt.allocPrint(arena, "this pattern has {d} binding(s)", .{x.actual}),
            try std.fmt.allocPrint(arena, "pattern `{s}.{s}` expects {d} binding(s), got {d}", .{ x.enum_name, x.variant_name, x.expected, x.actual }),
            try twoSecondaries(
                arena,
                .{ .span = x.variant_name_span, .message = try std.fmt.allocPrint(arena, "variant `{s}`", .{x.variant_name}) },
                try fnContextItem(arena, source, x.fn_name_span),
            ),
        ),
        .match_scrutinee_must_be_enum => |x| blk: {
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this scrutinee has type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "match scrutinee must be an enum, got `{s}`", .{actual}),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .non_exhaustive_match => |x| diag(
            codeForTypeErrorKind(kind),
            x.match_span,
            "this match is not exhaustive",
            try std.fmt.allocPrint(arena, "match is missing variant `{s}.{s}`", .{ x.enum_name, x.missing_variant_name }),
            try fnContext(arena, source, x.fn_name_span),
        ),
        .unreachable_arm => |x| diag(
            codeForTypeErrorKind(kind),
            x.arm_span,
            "this arm can never match",
            "match arm is unreachable",
            try fnContext(arena, source, x.fn_name_span),
        ),
        .match_arm_type_mismatch => |x| blk: {
            const expected = try typeString(arena, module, x.expected);
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.arm_span,
                try std.fmt.allocPrint(arena, "this arm has type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "match arm expected `{s}`, got `{s}`", .{ expected, actual }),
                try oneSecondary(
                    arena,
                    x.fn_name_span,
                    try std.fmt.allocPrint(arena, "match result expects `{s}` in fn `{s}`", .{ expected, sliceSpan(source, x.fn_name_span) }),
                ),
            );
        },
        .cannot_infer_variant_type => |x| diag(
            codeForTypeErrorKind(kind),
            x.ctor_span,
            "type annotation or expected type is required",
            try std.fmt.allocPrint(arena, "cannot infer variant type for `{s}.{s}`", .{
                sliceSpan(source, x.enum_name_span),
                sliceSpan(source, x.variant_name_span),
            }),
            try threeSecondaries(
                arena,
                .{ .span = x.enum_name_span, .message = try std.fmt.allocPrint(arena, "enum `{s}`", .{sliceSpan(source, x.enum_name_span)}) },
                .{ .span = x.variant_name_span, .message = try std.fmt.allocPrint(arena, "variant `{s}`", .{sliceSpan(source, x.variant_name_span)}) },
                try fnContextItem(arena, source, x.fn_name_span),
            ),
        ),
        .assign_to_undefined => |x| blk: {
            const name = sliceSpan(source, x.span);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "no binding named `{s}`", .{name}),
                try std.fmt.allocPrint(arena, "assignment to undefined identifier `{s}`", .{name}),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .assign_type_mismatch => |x| blk: {
            const expected = try typeString(arena, module, x.expected);
            const actual = try typeString(arena, module, x.actual);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this value has type `{s}`", .{actual}),
                try std.fmt.allocPrint(arena, "assignment expected `{s}`, got `{s}`", .{ expected, actual }),
                try oneSecondary(
                    arena,
                    x.fn_name_span,
                    try std.fmt.allocPrint(arena, "binding expects `{s}` in fn `{s}`", .{ expected, sliceSpan(source, x.fn_name_span) }),
                ),
            );
        },
        .contract_not_bool => |x| blk: {
            const actual = try typeString(arena, module, x.actual);
            const clause_kind = contractKindText(x.clause_kind);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this {s} clause has type `{s}`", .{ clause_kind, actual }),
                try std.fmt.allocPrint(arena, "{s} clause must be `bool`, got `{s}`", .{ clause_kind, actual }),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .contract_has_effects => |x| blk: {
            const effects = try effectSetString(arena, x.effects);
            const clause_kind = contractKindText(x.clause_kind);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.span,
                try std.fmt.allocPrint(arena, "this {s} clause invokes effects: {s}", .{ clause_kind, effects }),
                try std.fmt.allocPrint(arena, "contract clause must be pure; got effects: {s}", .{effects}),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .result_outside_ensures => |x| diag(
            codeForTypeErrorKind(kind),
            x.span,
            "`result` is only available in `ensures` clauses",
            "`result` cannot be used outside an `ensures` clause",
            try fnContext(arena, source, x.fn_name_span),
        ),
        .cannot_infer_fn_type_args => |x| blk: {
            const callee = sliceSpan(source, x.callee_name_span);
            const names = try joinNames(arena, x.unconstrained);
            break :blk diag(
                codeForTypeErrorKind(kind),
                x.callee_name_span,
                "type annotation or expected type is required",
                try std.fmt.allocPrint(arena, "cannot infer type argument(s) for generic function `{s}`: {s}", .{ callee, names }),
                try fnContext(arena, source, x.fn_name_span),
            );
        },
        .lambda_needs_allocator => |x| diag(
            codeForTypeErrorKind(kind),
            x.lambda_span,
            "this capturing lambda needs an allocator",
            "capturing lambdas allocate a closure environment; add an allocator parameter to the enclosing function",
            try fnContext(arena, source, x.fn_name_span),
        ),
    };
}

pub fn buildEffect(arena: Allocator, source: []const u8, err: squid.EffectError) !StructuredDiagnostic {
    return buildEffectWithSources(arena, .{ .root_source = source }, err);
}

pub fn buildEffectFiles(arena: Allocator, files: []const squid.ParsedFile, err: squid.EffectError) !StructuredDiagnostic {
    return buildEffectWithSources(arena, .{ .root_source = files[0].source, .files = files }, err);
}

fn buildEffectWithSources(arena: Allocator, source: SourceContext, err: squid.EffectError) !StructuredDiagnostic {
    const kind: squid.EffectErrorKind = err;
    return switch (err) {
        .missing_effect => |x| diag(
            codeForEffectErrorKind(kind),
            x.call_span,
            try std.fmt.allocPrint(arena, "this call requires `!{s}`", .{@tagName(x.effect)}),
            try std.fmt.allocPrint(arena, "missing `!{s}` effect declaration", .{@tagName(x.effect)}),
            try oneSecondary(
                arena,
                x.fn_name_span,
                try std.fmt.allocPrint(arena, "add `!{s}` to fn `{s}`", .{ @tagName(x.effect), sliceSpan(source, x.fn_name_span) }),
            ),
        ),
        .unknown_effect => |x| diag(
            codeForEffectErrorKind(kind),
            x.ref_span,
            "unknown effect name",
            try std.fmt.allocPrint(arena, "unknown effect `{s}`", .{sliceSpan(source, x.ref_span)}),
            try fnContext(arena, source, x.fn_name_span),
        ),
        .duplicate_effect => |x| diag(
            codeForEffectErrorKind(kind),
            x.ref_span,
            "duplicate effect declaration",
            try std.fmt.allocPrint(arena, "duplicate `!{s}` effect declaration", .{@tagName(x.effect)}),
            try fnContext(arena, source, x.fn_name_span),
        ),
    };
}

pub fn buildCodegen(arena: Allocator, err: squid.CodegenError) !StructuredDiagnostic {
    const kind: squid.CodegenErrorKind = err;
    return switch (err) {
        .backend_disabled => diagNoPrimary(
            codeForCodegenErrorKind(kind),
            "squidc was built without LLVM support; rebuild with -Dwith-llvm=true",
        ),
        .builtin_not_supported => |x| diag(
            codeForCodegenErrorKind(kind),
            x.span,
            "this builtin has no codegen backend lowering",
            try std.fmt.allocPrint(arena, "builtin `{s}` is not supported by the codegen backend", .{x.name}),
            &.{},
        ),
        .recursive_enum => |x| diag(
            codeForCodegenErrorKind(kind),
            x.span,
            "recursive enum layout reaches itself here",
            try std.fmt.allocPrint(arena, "recursive enum `{s}` cannot be lowered by the codegen backend", .{x.enum_name}),
            &.{},
        ),
        .infinite_instantiation => |x| diag(
            codeForCodegenErrorKind(kind),
            x.span,
            "generic function instantiation chain is too deep",
            try std.fmt.allocPrint(arena, "instantiation depth limit exceeded ({d}) while lowering `{s}`", .{ x.depth, x.fn_name }),
            &.{},
        ),
        .eq_unsupported_at_instantiation => |x| diag(
            codeForCodegenErrorKind(kind),
            x.span,
            "equality is unsupported for this instantiated type",
            try std.fmt.allocPrint(arena, "equality is unsupported for instantiated type `{s}` in `{s}`", .{ x.instantiated_type, x.fn_name }),
            &.{},
        ),
        .llvm_verify_failed => |x| diagNoPrimary(
            codeForCodegenErrorKind(kind),
            try std.fmt.allocPrint(arena, "LLVM verifier rejected generated module: {s}", .{x.detail}),
        ),
        .c_emit_failed => |x| diagNoPrimary(
            codeForCodegenErrorKind(kind),
            try std.fmt.allocPrint(arena, "C emitter failed to write output: {s}", .{x.detail}),
        ),
    };
}

pub fn buildImport(arena: Allocator, err: squid.ImportError) !StructuredDiagnostic {
    const kind: squid.ImportErrorKind = err;
    return switch (err) {
        .not_found => |x| diag(
            codeForImportErrorKind(kind),
            x.import_span,
            "import path could not be resolved",
            try std.fmt.allocPrint(arena, "import `{s}` was not found", .{x.requested_path}),
            &.{},
        ),
        .circular => |x| diag(
            codeForImportErrorKind(kind),
            x.import_span,
            "this import participates in a cycle",
            try std.fmt.allocPrint(arena, "circular import while loading `{s}`", .{x.importing_file}),
            &.{},
        ),
        .path_escapes_root => |x| diag(
            codeForImportErrorKind(kind),
            x.import_span,
            "import path escapes the root file directory",
            try std.fmt.allocPrint(arena, "import `{s}` resolves outside `{s}`", .{ x.requested_path, x.root_dir }),
            &.{},
        ),
        .unused_import => |x| diag(
            codeForImportErrorKind(kind),
            x.import_span,
            "import is never referenced",
            try std.fmt.allocPrint(arena, "import `{s}` is never referenced", .{x.requested_path}),
            &.{},
        ),
    };
}

pub fn codeForLexErrorKind(kind: squid.LexErrorKind) []const u8 {
    return switch (kind) {
        .unterminated_string => "LEX_UNTERMINATED_STRING",
        .invalid_char => "LEX_INVALID_CHAR",
        .invalid_escape => "LEX_INVALID_ESCAPE",
        .source_too_large => "LEX_SOURCE_TOO_LARGE",
    };
}

pub fn codeForParseErrorKind(kind: squid.ParseErrorKind) []const u8 {
    return switch (kind) {
        .unexpected_token => "PRS_UNEXPECTED_TOKEN",
        .expected_ident => "PRS_EXPECTED_IDENT",
        .expected_callee_ident => "PRS_EXPECTED_CALLEE_IDENT",
        .expected_ident_before_dot => "PRS_EXPECTED_IDENT_BEFORE_DOT",
        .expected_lparen => "PRS_EXPECTED_LPAREN",
        .expected_rparen => "PRS_EXPECTED_RPAREN",
        .expected_rangle => "PRS_EXPECTED_RANGLE",
        .expected_lbrace => "PRS_EXPECTED_LBRACE",
        .expected_rbrace => "PRS_EXPECTED_RBRACE",
        .expected_arrow => "PRS_EXPECTED_ARROW",
        .expected_fat_arrow => "PRS_EXPECTED_FAT_ARROW",
        .expected_type => "PRS_EXPECTED_TYPE",
        .expected_expression => "PRS_EXPECTED_EXPRESSION",
        .expected_statement_terminator => "PRS_EXPECTED_STATEMENT_TERMINATOR",
        .expected_top_level_decl => "PRS_EXPECTED_TOP_LEVEL_DECL",
        .expected_import_path => "PRS_EXPECTED_IMPORT_PATH",
        .expected_eq => "PRS_EXPECTED_EQ",
        .expected_return_value => "PRS_EXPECTED_RETURN_VALUE",
        .integer_too_large => "PRS_INTEGER_TOO_LARGE",
        .float_literal_not_finite => "PRS_FLOAT_LITERAL_NOT_FINITE",
    };
}

pub fn codeForTypeErrorKind(kind: squid.TypeErrorKind) []const u8 {
    return switch (kind) {
        .type_mismatch => "TYP_TYPE_MISMATCH",
        .return_type_mismatch => "TYP_RETURN_TYPE_MISMATCH",
        .cond_must_be_bool => "TYP_COND_MUST_BE_BOOL",
        .arith_requires_i64 => "TYP_ARITH_REQUIRES_I64",
        .arith_type_mismatch => "TYP_ARITH_TYPE_MISMATCH",
        .bit_op_requires_integer => "TYP_BIT_OP_REQUIRES_INTEGER",
        .cmp_requires_i64 => "TYP_CMP_REQUIRES_I64",
        .eq_requires_same_type => "TYP_EQ_REQUIRES_SAME_TYPE",
        .eq_unsupported_type => "TYP_EQ_UNSUPPORTED_TYPE",
        .neg_requires_i64 => "TYP_NEG_REQUIRES_I64",
        .undefined_identifier => "TYP_UNDEFINED_IDENTIFIER",
        .undefined_function => "TYP_UNDEFINED_FUNCTION",
        .arity_mismatch => "TYP_ARITY_MISMATCH",
        .main_missing => "TYP_MAIN_MISSING",
        .main_signature_invalid => "TYP_MAIN_SIGNATURE_INVALID",
        .main_in_non_root_file => "TYP_MAIN_IN_NON_ROOT_FILE",
        .unknown_type => "TYP_UNKNOWN_TYPE",
        .type_arg_arity_mismatch => "TYP_TYPE_ARG_ARITY_MISMATCH",
        .decl_redeclared => "TYP_DECL_REDECLARED",
        .enum_variant_redeclared => "TYP_ENUM_VARIANT_REDECLARED",
        .duplicate_param => "TYP_DUPLICATE_PARAM",
        .not_an_enum => "TYP_NOT_AN_ENUM",
        .unknown_variant => "TYP_UNKNOWN_VARIANT",
        .variant_arity_mismatch => "TYP_VARIANT_ARITY_MISMATCH",
        .pattern_arity_mismatch => "TYP_PATTERN_ARITY_MISMATCH",
        .match_scrutinee_must_be_enum => "TYP_MATCH_SCRUTINEE_MUST_BE_ENUM",
        .non_exhaustive_match => "TYP_NON_EXHAUSTIVE_MATCH",
        .unreachable_arm => "TYP_UNREACHABLE_ARM",
        .match_arm_type_mismatch => "TYP_MATCH_ARM_TYPE_MISMATCH",
        .cannot_infer_variant_type => "TYP_CANNOT_INFER_VARIANT_TYPE",
        .assign_to_undefined => "TYP_ASSIGN_TO_UNDEFINED",
        .assign_type_mismatch => "TYP_ASSIGN_TYPE_MISMATCH",
        .contract_not_bool => "TYP_CONTRACT_NOT_BOOL",
        .contract_has_effects => "TYP_CONTRACT_HAS_EFFECTS",
        .result_outside_ensures => "TYP_RESULT_OUTSIDE_ENSURES",
        .cannot_infer_fn_type_args => "TYP_CANNOT_INFER_FN_TYPE_ARGS",
        .lambda_needs_allocator => "TYP_LAMBDA_NEEDS_ALLOCATOR",
        .hashmap_unsupported_key => "TYP_HASHMAP_UNSUPPORTED_KEY",
        .ffi_type_not_marshalable => "TYP_FFI_TYPE_NOT_MARSHALABLE",
        .eq_unsupported_collection => "TYP_EQ_UNSUPPORTED_COLLECTION",
        .trait_constraint_not_satisfied => "TYP_TRAIT_CONSTRAINT_NOT_SATISFIED",
        .trait_method_ambiguous => "TYP_TRAIT_METHOD_AMBIGUOUS",
        .shadowed_binding => "TYP_SHADOWED_BINDING",
        .unused_binding => "TYP_UNUSED_BINDING",
    };
}

pub fn codeForEffectErrorKind(kind: squid.EffectErrorKind) []const u8 {
    return switch (kind) {
        .missing_effect => "EFF_MISSING_EFFECT",
        .unknown_effect => "EFF_UNKNOWN_EFFECT",
        .duplicate_effect => "EFF_DUPLICATE_EFFECT",
    };
}

pub fn codeForCodegenErrorKind(kind: squid.CodegenErrorKind) []const u8 {
    return switch (kind) {
        .backend_disabled => "CGN_BACKEND_DISABLED",
        .builtin_not_supported => "CGN_BUILTIN_NOT_SUPPORTED",
        .recursive_enum => "CGN_RECURSIVE_ENUM",
        .infinite_instantiation => "CGN_INFINITE_INSTANTIATION",
        .eq_unsupported_at_instantiation => "CGN_EQ_UNSUPPORTED_AT_INSTANTIATION",
        .llvm_verify_failed => "CGN_LLVM_VERIFY_FAILED",
        .c_emit_failed => "CGN_C_EMIT_FAILED",
    };
}

pub fn codeForImportErrorKind(kind: squid.ImportErrorKind) []const u8 {
    return switch (kind) {
        .not_found => "IMP_NOT_FOUND",
        .circular => "IMP_CIRCULAR",
        .path_escapes_root => "IMP_PATH_ESCAPES_ROOT",
        .unused_import => "IMP_UNUSED_IMPORT",
    };
}

fn diag(
    code: []const u8,
    primary: anytype,
    primary_label: ?[]const u8,
    message: []const u8,
    secondary: []const SecondarySpan,
) StructuredDiagnostic {
    return .{
        .code = code,
        .severity = .error_,
        .primary = toFileSpan(primary),
        .primary_label = primary_label,
        .message = message,
        .secondary = secondary,
    };
}

fn diagNoPrimary(code: []const u8, message: []const u8) StructuredDiagnostic {
    return .{
        .code = code,
        .severity = .error_,
        .primary = null,
        .primary_label = null,
        .message = message,
        .secondary = &.{},
    };
}

fn oneSecondary(arena: Allocator, span: anytype, message: []const u8) ![]const SecondarySpan {
    const items = try arena.alloc(SecondarySpan, 1);
    items[0] = .{ .span = toFileSpan(span), .message = message };
    return items;
}

fn twoSecondaries(arena: Allocator, a: SecondarySpan, b: SecondarySpan) ![]const SecondarySpan {
    const items = try arena.alloc(SecondarySpan, 2);
    items[0] = a;
    items[1] = b;
    return items;
}

fn threeSecondaries(arena: Allocator, a: SecondarySpan, b: SecondarySpan, c: SecondarySpan) ![]const SecondarySpan {
    const items = try arena.alloc(SecondarySpan, 3);
    items[0] = a;
    items[1] = b;
    items[2] = c;
    return items;
}

fn fnContext(arena: Allocator, source: anytype, fn_name_span: anytype) ![]const SecondarySpan {
    return oneSecondary(arena, fn_name_span, try std.fmt.allocPrint(arena, "in fn `{s}`", .{sliceSpan(source, fn_name_span)}));
}

fn fnContextItem(arena: Allocator, source: anytype, fn_name_span: anytype) !SecondarySpan {
    return .{
        .span = toFileSpan(fn_name_span),
        .message = try std.fmt.allocPrint(arena, "in fn `{s}`", .{sliceSpan(source, fn_name_span)}),
    };
}

fn declContext(arena: Allocator, source: anytype, decl_name_span: anytype) ![]const SecondarySpan {
    return oneSecondary(arena, decl_name_span, try std.fmt.allocPrint(arena, "in decl `{s}`", .{sliceSpan(source, decl_name_span)}));
}

fn expectedBecauseOfFn(arena: Allocator, source: anytype, fn_name_span: anytype) ![]const u8 {
    return std.fmt.allocPrint(arena, "expected because of fn `{s}`", .{sliceSpan(source, fn_name_span)});
}

fn typeString(arena: Allocator, module: *const squid.Module, ty: *const squid.Type) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    try squid.formatType(ty, module, &out.writer);
    return out.toOwnedSlice();
}

fn effectSetString(arena: Allocator, effects: squid.EffectSet) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    var first = true;
    var iter = effects.iterator();
    while (iter.next()) |effect| {
        if (first) {
            first = false;
        } else {
            try out.writer.writeAll(", ");
        }
        try out.writer.writeAll(@tagName(effect));
    }
    if (first) try out.writer.writeAll("<none>");
    return out.toOwnedSlice();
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

fn joinNames(arena: Allocator, names: []const []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    errdefer out.deinit();
    for (names, 0..) |name, i| {
        if (i != 0) try out.writer.writeAll(", ");
        try out.writer.writeAll(name);
    }
    return out.toOwnedSlice();
}

fn sliceSpan(source: anytype, span: anytype) []const u8 {
    const raw = rawSpan(span);
    const bytes = sourceBytes(source, if (@TypeOf(span) == FileSpan) span.file else 0);
    return bytes[raw.start..raw.end];
}

fn rawSpan(span: anytype) Span {
    return if (@TypeOf(span) == FileSpan) span.span else span;
}

fn toFileSpan(span: anytype) FileSpan {
    return if (@TypeOf(span) == FileSpan) span else .{ .span = span, .file = 0 };
}

fn sourceBytes(source: anytype, file: squid.FileId) []const u8 {
    if (@TypeOf(source) == SourceContext) {
        if (file < source.files.len) return source.files[file].source;
        return source.root_source;
    }
    return source;
}
