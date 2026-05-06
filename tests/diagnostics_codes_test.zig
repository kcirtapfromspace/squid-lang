//! Constant-table contract test for diagnostic codes.
//!
//! The hand-curated `codeFor*` switches in `src/diagnostics_json.zig` enforce
//! that every error-kind enum tag has SOME code (a missing arm is a compile
//! error). This file enforces the next layer: the EXACT string each tag maps
//! to. A regression that renames `TYP_RETURN_TYPE_MISMATCH` -> `TYP_RTM` would
//! pass the existing exhaustive switch but fail this test.
//!
//! Added in Phase 4 Round 4 in response to Codex's review (the doc claims
//! `code` is stable across phases; this test makes that claim load-bearing).

const std = @import("std");
const testing = std.testing;
const squid = @import("squid");
const diagnostics_json = @import("diagnostics_json");

const GraphFixture = struct {
    path: []const u8,
    source: []const u8,
};

fn writeGraphFixtures(
    tmp: *std.testing.TmpDir,
    fixtures: []const GraphFixture,
    root_path: []const u8,
    path_buf: []u8,
) ![]const u8 {
    for (fixtures) |fixture| {
        if (std.fs.path.dirname(fixture.path)) |dir| {
            try tmp.dir.createDirPath(testing.io, dir);
        }
        try tmp.dir.writeFile(testing.io, .{ .sub_path = fixture.path, .data = fixture.source });
    }
    const len = try tmp.dir.realPathFile(testing.io, root_path, path_buf);
    return path_buf[0..len];
}

fn parseFixtureGraph(
    allocator: std.mem.Allocator,
    tmp: *std.testing.TmpDir,
    fixtures: []const GraphFixture,
    root_path: []const u8,
    path_buf: []u8,
) !squid.GraphParseResult {
    const root = try writeGraphFixtures(tmp, fixtures, root_path, path_buf);
    return squid.parseGraph(testing.io, allocator, root);
}

test "lex code strings are stable" {
    try testing.expectEqualStrings("LEX_UNTERMINATED_STRING", diagnostics_json.codeForLexErrorKind(.unterminated_string));
    try testing.expectEqualStrings("LEX_INVALID_CHAR", diagnostics_json.codeForLexErrorKind(.invalid_char));
    try testing.expectEqualStrings("LEX_INVALID_ESCAPE", diagnostics_json.codeForLexErrorKind(.invalid_escape));
    try testing.expectEqualStrings("LEX_SOURCE_TOO_LARGE", diagnostics_json.codeForLexErrorKind(.source_too_large));
}

test "parse code strings are stable" {
    try testing.expectEqualStrings("PRS_UNEXPECTED_TOKEN", diagnostics_json.codeForParseErrorKind(.unexpected_token));
    try testing.expectEqualStrings("PRS_EXPECTED_IDENT", diagnostics_json.codeForParseErrorKind(.expected_ident));
    try testing.expectEqualStrings("PRS_EXPECTED_CALLEE_IDENT", diagnostics_json.codeForParseErrorKind(.expected_callee_ident));
    try testing.expectEqualStrings("PRS_EXPECTED_IDENT_BEFORE_DOT", diagnostics_json.codeForParseErrorKind(.expected_ident_before_dot));
    try testing.expectEqualStrings("PRS_EXPECTED_LPAREN", diagnostics_json.codeForParseErrorKind(.expected_lparen));
    try testing.expectEqualStrings("PRS_EXPECTED_RPAREN", diagnostics_json.codeForParseErrorKind(.expected_rparen));
    try testing.expectEqualStrings("PRS_EXPECTED_RANGLE", diagnostics_json.codeForParseErrorKind(.expected_rangle));
    try testing.expectEqualStrings("PRS_EXPECTED_LBRACE", diagnostics_json.codeForParseErrorKind(.expected_lbrace));
    try testing.expectEqualStrings("PRS_EXPECTED_RBRACE", diagnostics_json.codeForParseErrorKind(.expected_rbrace));
    try testing.expectEqualStrings("PRS_EXPECTED_ARROW", diagnostics_json.codeForParseErrorKind(.expected_arrow));
    try testing.expectEqualStrings("PRS_EXPECTED_FAT_ARROW", diagnostics_json.codeForParseErrorKind(.expected_fat_arrow));
    try testing.expectEqualStrings("PRS_EXPECTED_TYPE", diagnostics_json.codeForParseErrorKind(.expected_type));
    try testing.expectEqualStrings("PRS_EXPECTED_EXPRESSION", diagnostics_json.codeForParseErrorKind(.expected_expression));
    try testing.expectEqualStrings("PRS_EXPECTED_STATEMENT_TERMINATOR", diagnostics_json.codeForParseErrorKind(.expected_statement_terminator));
    try testing.expectEqualStrings("PRS_EXPECTED_TOP_LEVEL_DECL", diagnostics_json.codeForParseErrorKind(.expected_top_level_decl));
    try testing.expectEqualStrings("PRS_EXPECTED_IMPORT_PATH", diagnostics_json.codeForParseErrorKind(.expected_import_path));
    try testing.expectEqualStrings("PRS_EXPECTED_EQ", diagnostics_json.codeForParseErrorKind(.expected_eq));
    try testing.expectEqualStrings("PRS_EXPECTED_RETURN_VALUE", diagnostics_json.codeForParseErrorKind(.expected_return_value));
    try testing.expectEqualStrings("PRS_INTEGER_TOO_LARGE", diagnostics_json.codeForParseErrorKind(.integer_too_large));
    try testing.expectEqualStrings("PRS_FLOAT_LITERAL_NOT_FINITE", diagnostics_json.codeForParseErrorKind(.float_literal_not_finite));
}

test "type code strings are stable" {
    try testing.expectEqualStrings("TYP_TYPE_MISMATCH", diagnostics_json.codeForTypeErrorKind(.type_mismatch));
    try testing.expectEqualStrings("TYP_RETURN_TYPE_MISMATCH", diagnostics_json.codeForTypeErrorKind(.return_type_mismatch));
    try testing.expectEqualStrings("TYP_COND_MUST_BE_BOOL", diagnostics_json.codeForTypeErrorKind(.cond_must_be_bool));
    try testing.expectEqualStrings("TYP_ARITH_REQUIRES_I64", diagnostics_json.codeForTypeErrorKind(.arith_requires_i64));
    try testing.expectEqualStrings("TYP_ARITH_TYPE_MISMATCH", diagnostics_json.codeForTypeErrorKind(.arith_type_mismatch));
    try testing.expectEqualStrings("TYP_BIT_OP_REQUIRES_INTEGER", diagnostics_json.codeForTypeErrorKind(.bit_op_requires_integer));
    try testing.expectEqualStrings("TYP_CMP_REQUIRES_I64", diagnostics_json.codeForTypeErrorKind(.cmp_requires_i64));
    try testing.expectEqualStrings("TYP_EQ_REQUIRES_SAME_TYPE", diagnostics_json.codeForTypeErrorKind(.eq_requires_same_type));
    try testing.expectEqualStrings("TYP_EQ_UNSUPPORTED_TYPE", diagnostics_json.codeForTypeErrorKind(.eq_unsupported_type));
    try testing.expectEqualStrings("TYP_NEG_REQUIRES_I64", diagnostics_json.codeForTypeErrorKind(.neg_requires_i64));
    try testing.expectEqualStrings("TYP_UNDEFINED_IDENTIFIER", diagnostics_json.codeForTypeErrorKind(.undefined_identifier));
    try testing.expectEqualStrings("TYP_UNDEFINED_FUNCTION", diagnostics_json.codeForTypeErrorKind(.undefined_function));
    try testing.expectEqualStrings("TYP_ARITY_MISMATCH", diagnostics_json.codeForTypeErrorKind(.arity_mismatch));
    try testing.expectEqualStrings("TYP_MAIN_MISSING", diagnostics_json.codeForTypeErrorKind(.main_missing));
    try testing.expectEqualStrings("TYP_MAIN_SIGNATURE_INVALID", diagnostics_json.codeForTypeErrorKind(.main_signature_invalid));
    try testing.expectEqualStrings("TYP_MAIN_IN_NON_ROOT_FILE", diagnostics_json.codeForTypeErrorKind(.main_in_non_root_file));
    try testing.expectEqualStrings("TYP_UNKNOWN_TYPE", diagnostics_json.codeForTypeErrorKind(.unknown_type));
    try testing.expectEqualStrings("TYP_TYPE_ARG_ARITY_MISMATCH", diagnostics_json.codeForTypeErrorKind(.type_arg_arity_mismatch));
    try testing.expectEqualStrings("TYP_DECL_REDECLARED", diagnostics_json.codeForTypeErrorKind(.decl_redeclared));
    try testing.expectEqualStrings("TYP_ENUM_VARIANT_REDECLARED", diagnostics_json.codeForTypeErrorKind(.enum_variant_redeclared));
    try testing.expectEqualStrings("TYP_DUPLICATE_PARAM", diagnostics_json.codeForTypeErrorKind(.duplicate_param));
    try testing.expectEqualStrings("TYP_NOT_AN_ENUM", diagnostics_json.codeForTypeErrorKind(.not_an_enum));
    try testing.expectEqualStrings("TYP_UNKNOWN_VARIANT", diagnostics_json.codeForTypeErrorKind(.unknown_variant));
    try testing.expectEqualStrings("TYP_VARIANT_ARITY_MISMATCH", diagnostics_json.codeForTypeErrorKind(.variant_arity_mismatch));
    try testing.expectEqualStrings("TYP_PATTERN_ARITY_MISMATCH", diagnostics_json.codeForTypeErrorKind(.pattern_arity_mismatch));
    try testing.expectEqualStrings("TYP_MATCH_SCRUTINEE_MUST_BE_ENUM", diagnostics_json.codeForTypeErrorKind(.match_scrutinee_must_be_enum));
    try testing.expectEqualStrings("TYP_NON_EXHAUSTIVE_MATCH", diagnostics_json.codeForTypeErrorKind(.non_exhaustive_match));
    try testing.expectEqualStrings("TYP_UNREACHABLE_ARM", diagnostics_json.codeForTypeErrorKind(.unreachable_arm));
    try testing.expectEqualStrings("TYP_MATCH_ARM_TYPE_MISMATCH", diagnostics_json.codeForTypeErrorKind(.match_arm_type_mismatch));
    try testing.expectEqualStrings("TYP_CANNOT_INFER_VARIANT_TYPE", diagnostics_json.codeForTypeErrorKind(.cannot_infer_variant_type));
    try testing.expectEqualStrings("TYP_ASSIGN_TO_UNDEFINED", diagnostics_json.codeForTypeErrorKind(.assign_to_undefined));
    try testing.expectEqualStrings("TYP_ASSIGN_TYPE_MISMATCH", diagnostics_json.codeForTypeErrorKind(.assign_type_mismatch));
    try testing.expectEqualStrings("TYP_CONTRACT_NOT_BOOL", diagnostics_json.codeForTypeErrorKind(.contract_not_bool));
    try testing.expectEqualStrings("TYP_CONTRACT_HAS_EFFECTS", diagnostics_json.codeForTypeErrorKind(.contract_has_effects));
    try testing.expectEqualStrings("TYP_RESULT_OUTSIDE_ENSURES", diagnostics_json.codeForTypeErrorKind(.result_outside_ensures));
    try testing.expectEqualStrings("TYP_CANNOT_INFER_FN_TYPE_ARGS", diagnostics_json.codeForTypeErrorKind(.cannot_infer_fn_type_args));
    try testing.expectEqualStrings("TYP_HASHMAP_UNSUPPORTED_KEY", diagnostics_json.codeForTypeErrorKind(.hashmap_unsupported_key));
    try testing.expectEqualStrings("TYP_FFI_TYPE_NOT_MARSHALABLE", diagnostics_json.codeForTypeErrorKind(.ffi_type_not_marshalable));
    try testing.expectEqualStrings("TYP_EQ_UNSUPPORTED_COLLECTION", diagnostics_json.codeForTypeErrorKind(.eq_unsupported_collection));
    try testing.expectEqualStrings("TYP_LAMBDA_NEEDS_ALLOCATOR", diagnostics_json.codeForTypeErrorKind(.lambda_needs_allocator));
    try testing.expectEqualStrings("TYP_TRAIT_CONSTRAINT_NOT_SATISFIED", diagnostics_json.codeForTypeErrorKind(.trait_constraint_not_satisfied));
    try testing.expectEqualStrings("TYP_TRAIT_METHOD_AMBIGUOUS", diagnostics_json.codeForTypeErrorKind(.trait_method_ambiguous));
    try testing.expectEqualStrings("TYP_SHADOWED_BINDING", diagnostics_json.codeForTypeErrorKind(.shadowed_binding));
    try testing.expectEqualStrings("TYP_UNUSED_BINDING", diagnostics_json.codeForTypeErrorKind(.unused_binding));
}

test "effect code strings are stable" {
    try testing.expectEqualStrings("EFF_MISSING_EFFECT", diagnostics_json.codeForEffectErrorKind(.missing_effect));
    try testing.expectEqualStrings("EFF_UNKNOWN_EFFECT", diagnostics_json.codeForEffectErrorKind(.unknown_effect));
    try testing.expectEqualStrings("EFF_DUPLICATE_EFFECT", diagnostics_json.codeForEffectErrorKind(.duplicate_effect));
}

test "codegen code strings are stable" {
    try testing.expectEqualStrings("CGN_BACKEND_DISABLED", diagnostics_json.codeForCodegenErrorKind(.backend_disabled));
    try testing.expectEqualStrings("CGN_BUILTIN_NOT_SUPPORTED", diagnostics_json.codeForCodegenErrorKind(.builtin_not_supported));
    try testing.expectEqualStrings("CGN_RECURSIVE_ENUM", diagnostics_json.codeForCodegenErrorKind(.recursive_enum));
    try testing.expectEqualStrings("CGN_INFINITE_INSTANTIATION", diagnostics_json.codeForCodegenErrorKind(.infinite_instantiation));
    try testing.expectEqualStrings("CGN_EQ_UNSUPPORTED_AT_INSTANTIATION", diagnostics_json.codeForCodegenErrorKind(.eq_unsupported_at_instantiation));
    try testing.expectEqualStrings("CGN_LLVM_VERIFY_FAILED", diagnostics_json.codeForCodegenErrorKind(.llvm_verify_failed));
    try testing.expectEqualStrings("CGN_C_EMIT_FAILED", diagnostics_json.codeForCodegenErrorKind(.c_emit_failed));
}

test "import code strings are stable" {
    try testing.expectEqualStrings("IMP_NOT_FOUND", diagnostics_json.codeForImportErrorKind(.not_found));
    try testing.expectEqualStrings("IMP_CIRCULAR", diagnostics_json.codeForImportErrorKind(.circular));
    try testing.expectEqualStrings("IMP_PATH_ESCAPES_ROOT", diagnostics_json.codeForImportErrorKind(.path_escapes_root));
    try testing.expectEqualStrings("IMP_UNUSED_IMPORT", diagnostics_json.codeForImportErrorKind(.unused_import));
}

test "every error-kind enum tag has a code string (counts match)" {
    // Cross-check: the number of tests above equals the number of enum tags.
    // If a kind is added in the future, the exhaustive switch in
    // diagnostics_json.zig will compile-fail; the tests above will then need
    // a new line. This count assertion is the second backstop.
    const lex_tag_count = @typeInfo(squid.LexErrorKind).@"enum".fields.len;
    const parse_tag_count = @typeInfo(squid.ParseErrorKind).@"enum".fields.len;
    const type_tag_count = @typeInfo(squid.TypeErrorKind).@"enum".fields.len;
    const effect_tag_count = @typeInfo(squid.EffectErrorKind).@"enum".fields.len;
    const codegen_tag_count = @typeInfo(squid.CodegenErrorKind).@"enum".fields.len;
    const import_tag_count = @typeInfo(squid.ImportErrorKind).@"enum".fields.len;

    try testing.expectEqual(@as(usize, 4), lex_tag_count);
    try testing.expectEqual(@as(usize, 20), parse_tag_count);
    try testing.expectEqual(@as(usize, 44), type_tag_count);
    try testing.expectEqual(@as(usize, 3), effect_tag_count);
    try testing.expectEqual(@as(usize, 7), codegen_tag_count);
    try testing.expectEqual(@as(usize, 4), import_tag_count);
    try testing.expectEqual(@as(usize, 82), lex_tag_count + parse_tag_count + type_tag_count + effect_tag_count + codegen_tag_count + import_tag_count);
}

test "fixture pins PRS_EXPECTED_IMPORT_PATH" {
    const source = "import 123\nfn main() -> i64 { return 0 }\n";
    var lex_result = try squid.tokenize(testing.allocator, source);
    defer lex_result.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), lex_result.errors.len);

    var parse_result = try squid.parse(testing.allocator, source, lex_result.tokens);
    defer parse_result.deinit();

    var saw = false;
    for (parse_result.errors) |err| {
        if (err.kind == .expected_import_path) {
            saw = true;
            try testing.expectEqualStrings("PRS_EXPECTED_IMPORT_PATH", diagnostics_json.codeForParseErrorKind(err.kind));
        }
    }
    try testing.expect(saw);
}

test "fixture pins TYP_MAIN_IN_NON_ROOT_FILE" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return 0 }\n" },
        .{ .path = "lib.sq", .source = "fn main() -> i64 { return 1 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();
    const merged = try squid.mergeModules(graph.arena.allocator(), graph.files, graph.topo_order);
    var check_result = try squid.checkGraph(allocator, &merged.module, &merged.graph);
    defer check_result.deinit();

    var saw = false;
    for (check_result.type_errors) |err| {
        const kind: squid.TypeErrorKind = err;
        if (kind == .main_in_non_root_file) {
            saw = true;
            try testing.expectEqualStrings("TYP_MAIN_IN_NON_ROOT_FILE", diagnostics_json.codeForTypeErrorKind(kind));
        }
    }
    try testing.expect(saw);
}

test "fixture pins IMP_NOT_FOUND" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./missing\"\nfn main() -> i64 { return 0 }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try testing.expectEqual(@as(usize, 1), graph.import_errors.len);
    const kind: squid.ImportErrorKind = graph.import_errors[0];
    try testing.expectEqual(squid.ImportErrorKind.not_found, kind);
    try testing.expectEqualStrings("IMP_NOT_FOUND", diagnostics_json.codeForImportErrorKind(kind));
}

test "fixtures pin IMP_CIRCULAR and IMP_PATH_ESCAPES_ROOT" {
    const allocator = testing.allocator;

    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var path_buf: [1024]u8 = undefined;
        var graph = try parseFixtureGraph(allocator, &tmp, &.{
            .{ .path = "a.sq", .source = "import \"./b\"\nfn main() -> i64 { return 0 }\n" },
            .{ .path = "b.sq", .source = "import \"./a\"\nfn b() -> i64 { return 1 }\n" },
        }, "a.sq", &path_buf);
        defer graph.deinit();

        try testing.expectEqual(@as(usize, 1), graph.import_errors.len);
        const kind: squid.ImportErrorKind = graph.import_errors[0];
        try testing.expectEqual(squid.ImportErrorKind.circular, kind);
        try testing.expectEqualStrings("IMP_CIRCULAR", diagnostics_json.codeForImportErrorKind(kind));
    }

    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.createDirPath(testing.io, "root");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "outside.sq", .data = "fn outside() -> i64 { return 1 }\n" });
        var path_buf: [1024]u8 = undefined;
        var graph = try parseFixtureGraph(allocator, &tmp, &.{
            .{ .path = "root/main.sq", .source = "import \"../outside\"\nfn main() -> i64 { return 0 }\n" },
        }, "root/main.sq", &path_buf);
        defer graph.deinit();

        try testing.expectEqual(@as(usize, 1), graph.import_errors.len);
        const kind: squid.ImportErrorKind = graph.import_errors[0];
        try testing.expectEqual(squid.ImportErrorKind.path_escapes_root, kind);
        try testing.expectEqualStrings("IMP_PATH_ESCAPES_ROOT", diagnostics_json.codeForImportErrorKind(kind));
    }
}

test "Phase 10 pins TYP_HASHMAP_UNSUPPORTED_KEY" {
    try testing.expectEqualStrings("TYP_HASHMAP_UNSUPPORTED_KEY", diagnostics_json.codeForTypeErrorKind(.hashmap_unsupported_key));
}

test "Phase 10 pins TYP_EQ_UNSUPPORTED_COLLECTION" {
    try testing.expectEqualStrings("TYP_EQ_UNSUPPORTED_COLLECTION", diagnostics_json.codeForTypeErrorKind(.eq_unsupported_collection));
}
