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
    try testing.expectEqualStrings("PRS_EXPECTED_EQ", diagnostics_json.codeForParseErrorKind(.expected_eq));
    try testing.expectEqualStrings("PRS_EXPECTED_RETURN_VALUE", diagnostics_json.codeForParseErrorKind(.expected_return_value));
    try testing.expectEqualStrings("PRS_INTEGER_TOO_LARGE", diagnostics_json.codeForParseErrorKind(.integer_too_large));
}

test "type code strings are stable" {
    try testing.expectEqualStrings("TYP_TYPE_MISMATCH", diagnostics_json.codeForTypeErrorKind(.type_mismatch));
    try testing.expectEqualStrings("TYP_RETURN_TYPE_MISMATCH", diagnostics_json.codeForTypeErrorKind(.return_type_mismatch));
    try testing.expectEqualStrings("TYP_COND_MUST_BE_BOOL", diagnostics_json.codeForTypeErrorKind(.cond_must_be_bool));
    try testing.expectEqualStrings("TYP_ARITH_REQUIRES_I64", diagnostics_json.codeForTypeErrorKind(.arith_requires_i64));
    try testing.expectEqualStrings("TYP_CMP_REQUIRES_I64", diagnostics_json.codeForTypeErrorKind(.cmp_requires_i64));
    try testing.expectEqualStrings("TYP_EQ_REQUIRES_SAME_TYPE", diagnostics_json.codeForTypeErrorKind(.eq_requires_same_type));
    try testing.expectEqualStrings("TYP_EQ_UNSUPPORTED_TYPE", diagnostics_json.codeForTypeErrorKind(.eq_unsupported_type));
    try testing.expectEqualStrings("TYP_NEG_REQUIRES_I64", diagnostics_json.codeForTypeErrorKind(.neg_requires_i64));
    try testing.expectEqualStrings("TYP_UNDEFINED_IDENTIFIER", diagnostics_json.codeForTypeErrorKind(.undefined_identifier));
    try testing.expectEqualStrings("TYP_UNDEFINED_FUNCTION", diagnostics_json.codeForTypeErrorKind(.undefined_function));
    try testing.expectEqualStrings("TYP_ARITY_MISMATCH", diagnostics_json.codeForTypeErrorKind(.arity_mismatch));
    try testing.expectEqualStrings("TYP_MAIN_MISSING", diagnostics_json.codeForTypeErrorKind(.main_missing));
    try testing.expectEqualStrings("TYP_MAIN_SIGNATURE_INVALID", diagnostics_json.codeForTypeErrorKind(.main_signature_invalid));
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
    try testing.expectEqualStrings("TYP_EQ_UNSUPPORTED_COLLECTION", diagnostics_json.codeForTypeErrorKind(.eq_unsupported_collection));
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

    try testing.expectEqual(@as(usize, 4), lex_tag_count);
    try testing.expectEqual(@as(usize, 18), parse_tag_count);
    try testing.expectEqual(@as(usize, 35), type_tag_count);
    try testing.expectEqual(@as(usize, 3), effect_tag_count);
    try testing.expectEqual(@as(usize, 6), codegen_tag_count);
}

test "Phase 10 pins TYP_HASHMAP_UNSUPPORTED_KEY" {
    try testing.expectEqualStrings("TYP_HASHMAP_UNSUPPORTED_KEY", diagnostics_json.codeForTypeErrorKind(.hashmap_unsupported_key));
}

test "Phase 10 pins TYP_EQ_UNSUPPORTED_COLLECTION" {
    try testing.expectEqualStrings("TYP_EQ_UNSUPPORTED_COLLECTION", diagnostics_json.codeForTypeErrorKind(.eq_unsupported_collection));
}
