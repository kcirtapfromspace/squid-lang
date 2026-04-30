const std = @import("std");
const Io = std.Io;
const squid = @import("squid");

const Span = squid.Span;

pub fn writeAllJson(
    io: Io,
    source: []const u8,
    module: *const squid.Module,
    lex_errors: []const squid.LexError,
    parse_errors: []const squid.ParseError,
    type_errors: []const squid.TypeError,
    effect_errors: []const squid.EffectError,
) anyerror!void {
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = Io.File.stderr().writer(io, &stderr_buf);
    const stderr = &stderr_writer.interface;

    for (lex_errors) |err| try writeLexErrorJson(stderr, source, err);
    for (parse_errors) |err| try writeParseErrorJson(stderr, source, err);
    for (type_errors) |err| try writeTypeErrorJson(stderr, source, module, err);
    for (effect_errors) |err| try writeEffectErrorJson(stderr, source, err);

    try stderr.flush();
}

fn writeLexErrorJson(w: *Io.Writer, source: []const u8, err: squid.LexError) !void {
    try writeDiagnosticPrefix(w, "lex", codeForLexErrorKind(err.kind), @tagName(err.kind));
    switch (err.kind) {
        // Primary: the unterminated literal itself. No secondary context.
        .unterminated_string => {
            try writeJsonString(w, "unterminated string literal");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "string literal ends before a closing quote");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the offending character span. No secondary context.
        .invalid_char => {
            try w.writeByte('"');
            try writeJsonStringContent(w, "invalid character `");
            try writeJsonStringContent(w, sliceSpan(source, err.span));
            try writeJsonStringContent(w, "`");
            try w.writeByte('"');
            try w.writeAll(",\"primary\":");
            try w.writeByte('{');
            try writeSpanFieldsPrefix(w, err.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "invalid character `");
            try writeJsonStringContent(w, sliceSpan(source, err.span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[]");
            var fields = try beginFields(w);
            try fields.string("char", sliceSpan(source, err.span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the invalid escape sequence. No secondary context.
        .invalid_escape => {
            try w.writeByte('"');
            try writeJsonStringContent(w, "invalid escape sequence `");
            try writeJsonStringContent(w, sliceSpan(source, err.span));
            try writeJsonStringContent(w, "`");
            try w.writeByte('"');
            try w.writeAll(",\"primary\":");
            try w.writeByte('{');
            try writeSpanFieldsPrefix(w, err.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "invalid escape `");
            try writeJsonStringContent(w, sliceSpan(source, err.span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[]");
            var fields = try beginFields(w);
            try fields.string("escape", sliceSpan(source, err.span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the file-level failure marker. No secondary context.
        .source_too_large => {
            try writeJsonString(w, "source file is too large");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "source exceeds the maximum supported size");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
    }
}

fn writeParseErrorJson(w: *Io.Writer, source: []const u8, err: squid.ParseError) !void {
    try writeDiagnosticPrefix(w, "parse", codeForParseErrorKind(err.kind), @tagName(err.kind));
    switch (err.kind) {
        // Primary: the token span where parsing failed. No secondary context.
        .unexpected_token => {
            try writeJsonString(w, "unexpected token");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "unexpected token here");
            try w.writeAll(",\"secondary\":[]");
            var fields = try beginFields(w);
            try fields.string("token", sliceSpan(source, err.span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_ident => {
            try writeJsonString(w, "expected identifier");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "identifier expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_callee_ident => {
            try writeJsonString(w, "expected callee identifier");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "callee name expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the token span before `.`. No secondary context.
        .expected_ident_before_dot => {
            try writeJsonString(w, "expected identifier before `.`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "identifier expected before `.`");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_lparen => {
            try writeJsonString(w, "expected `(`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "`(` expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_rparen => {
            try writeJsonString(w, "expected `)`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "`)` expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_lbrace => {
            try writeJsonString(w, "expected `{`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "`{` expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_rbrace => {
            try writeJsonString(w, "expected `}`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "`}` expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_arrow => {
            try writeJsonString(w, "expected `->`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "`->` expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_fat_arrow => {
            try writeJsonString(w, "expected `=>`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "`=>` expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_type => {
            try writeJsonString(w, "expected type");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "type expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_expression => {
            try writeJsonString(w, "expected expression");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "expression expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_statement_terminator => {
            try writeJsonString(w, "expected newline or `}`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "statement must end here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_top_level_decl => {
            try writeJsonString(w, "expected `fn` or `enum`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "top-level declaration expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_eq => {
            try writeJsonString(w, "expected `=`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "`=` expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the current token span. No secondary context.
        .expected_return_value => {
            try writeJsonString(w, "expected return value");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "return value expected here");
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the oversized integer literal. No secondary context.
        .integer_too_large => {
            try writeJsonString(w, "integer literal is too large");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, err.span, "integer literal overflows `i64`");
            try w.writeAll(",\"secondary\":[]");
            var fields = try beginFields(w);
            try fields.string("literal", sliceSpan(source, err.span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
    }
}

fn writeTypeErrorJson(
    w: *Io.Writer,
    source: []const u8,
    module: *const squid.Module,
    err: squid.TypeError,
) !void {
    const kind: squid.TypeErrorKind = err;
    try writeDiagnosticPrefix(w, "type", codeForTypeErrorKind(kind), @tagName(kind));
    switch (err) {
        // Primary: the offending expression. Secondary: the enclosing fn signature.
        .type_mismatch => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "expected `");
            try writeTypeContent(w, module, x.expected);
            try writeJsonStringContent(w, "`, got `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this expression has type `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeSpanOpen(w, x.fn_name_span);
            try w.writeByte('"');
            try writeByteExpectedBecauseOfFnLabel(w, source, x.fn_name_span);
            try w.writeAll("\"}]");
            var fields = try beginFields(w);
            try fields.type_("expected", module, x.expected);
            try fields.type_("actual", module, x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the returned expression. Secondary: the enclosing fn signature.
        .return_type_mismatch => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "expected `");
            try writeTypeContent(w, module, x.expected);
            try writeJsonStringContent(w, "`, got `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.return_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this return value has type `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeSpanOpen(w, x.fn_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "fn `");
            try writeJsonStringContent(w, sliceSpan(source, x.fn_name_span));
            try writeJsonStringContent(w, "` returns `");
            try writeTypeContent(w, module, x.expected);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"}]");
            var fields = try beginFields(w);
            try fields.type_("expected", module, x.expected);
            try fields.type_("actual", module, x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the non-bool condition. Secondary: the enclosing fn.
        .cond_must_be_bool => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "condition must be `bool`, got `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this condition has type `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the arithmetic expression. Secondary: the enclosing fn.
        .arith_requires_i64 => |x| {
            try writeJsonString(w, "arithmetic operands must be `i64`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, x.span, "this expression must use `i64` operands");
            try w.writeAll(",\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("],\"fields\":{}}\n");
        },
        // Primary: the comparison expression. Secondary: the enclosing fn.
        .cmp_requires_i64 => |x| {
            try writeJsonString(w, "comparison operands must be `i64`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, x.span, "this expression must use `i64` operands");
            try w.writeAll(",\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("],\"fields\":{}}\n");
        },
        // Primary: the equality expression. Secondary: the enclosing fn.
        .eq_requires_same_type => |x| {
            try writeJsonString(w, "equality operands must have the same type");
            try w.writeAll(",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "lhs is `");
            try writeTypeContent(w, module, x.lhs);
            try writeJsonStringContent(w, "`, rhs is `");
            try writeTypeContent(w, module, x.rhs);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.type_("lhs", module, x.lhs);
            try fields.type_("rhs", module, x.rhs);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the equality expression. Secondary: the enclosing fn.
        .eq_unsupported_type => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "equality is unsupported for `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this expression has type `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the negation expression. Secondary: the enclosing fn.
        .neg_requires_i64 => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "negation requires `i64`, got `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this expression has type `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the missing identifier use. Secondary: the enclosing fn.
        .undefined_identifier => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "undefined identifier `");
            try writeJsonStringContent(w, sliceSpan(source, x.span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "no binding named `");
            try writeJsonStringContent(w, sliceSpan(source, x.span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the full call expression. Secondary: the callee token and enclosing fn.
        .undefined_function => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "undefined function `");
            try writeJsonStringContent(w, sliceSpan(source, x.callee_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.call_span, "this call has no known callee");
            try w.writeAll(",\"secondary\":[");
            try writeSpanOpen(w, x.callee_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "unknown function `");
            try writeJsonStringContent(w, sliceSpan(source, x.callee_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.callee_name_span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the full call expression. Secondary: the callee token and enclosing fn.
        .arity_mismatch => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "call to `");
            try writeJsonStringContent(w, sliceSpan(source, x.callee_name_span));
            try writeJsonStringContent(w, "` expects ");
            try writeJsonIntContent(w, x.expected);
            try writeJsonStringContent(w, " arg(s), got ");
            try writeJsonIntContent(w, x.actual);
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.call_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this call has ");
            try writeJsonIntContent(w, x.actual);
            try writeJsonStringContent(w, " arg(s)");
            try w.writeAll("\"},\"secondary\":[");
            try writeSpanOpen(w, x.callee_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "callee `");
            try writeJsonStringContent(w, sliceSpan(source, x.callee_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("callee", sliceSpan(source, x.callee_name_span));
            try fields.int("expected", x.expected);
            try fields.int("actual", x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: a synthetic file-level marker. No secondary context.
        .main_missing => |x| {
            _ = x;
            try writeJsonString(w, "`main` is missing");
            try w.writeAll(",\"primary\":");
            try writeSpanNull(w, .{ .start = 0, .end = 0 });
            try w.writeAll(",\"secondary\":[],\"fields\":{}}\n");
        },
        // Primary: the invalid `main` declaration. Secondary: the `main` name token.
        .main_signature_invalid => |x| {
            try writeJsonString(w, "`main` must be `fn main() -> i64`");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, x.decl_span, "invalid `main` signature");
            try w.writeAll(",\"secondary\":[");
            try writeSpanStatic(w, x.fn_name_span, "`main` declared here");
            try w.writeAll("],\"fields\":{}}\n");
        },
        // Primary: the full type annotation. Secondary: the enclosing declaration.
        .unknown_type => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "unknown type `");
            try writeJsonStringContent(w, sliceSpan(source, x.name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.type_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this annotation references `");
            try writeJsonStringContent(w, sliceSpan(source, x.name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeDeclContextSecondary(w, source, x.decl_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.name_span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the full type annotation. Secondary: the enclosing declaration.
        .type_arg_arity_mismatch => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "`");
            try writeJsonStringContent(w, sliceSpan(source, x.name_span));
            try writeJsonStringContent(w, "` expects ");
            try writeJsonIntContent(w, x.expected);
            try writeJsonStringContent(w, " type arg(s), got ");
            try writeJsonIntContent(w, x.actual);
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.type_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this type annotation has ");
            try writeJsonIntContent(w, x.actual);
            try writeJsonStringContent(w, " type arg(s)");
            try w.writeAll("\"},\"secondary\":[");
            try writeDeclContextSecondary(w, source, x.decl_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.name_span));
            try fields.int("expected", x.expected);
            try fields.int("actual", x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the offending redeclaration. Secondary: the original declaration.
        .decl_redeclared => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "declaration `");
            try writeJsonStringContent(w, sliceSpan(source, x.second_name_span));
            try writeJsonStringContent(w, "` is redeclared");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.second_name_span, "redeclared here");
            try w.writeAll(",\"secondary\":[");
            try writeSpanStatic(w, x.first_name_span, "first declared here");
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.second_name_span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the offending variant redeclaration. Secondary: the enum name then the original variant.
        .enum_variant_redeclared => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "enum variant `");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, ".");
            try writeJsonStringContent(w, sliceSpan(source, x.second_name_span));
            try writeJsonStringContent(w, "` is redeclared");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.second_name_span, "redeclared here");
            try w.writeAll(",\"secondary\":[");
            try writeSpanOpen(w, x.enum_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "enum `");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeSpanStatic(w, x.first_name_span, "first declared here");
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("enum", sliceSpan(source, x.enum_name_span));
            try fields.string("variant", sliceSpan(source, x.second_name_span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the duplicate parameter. Secondary: the enclosing fn then the original parameter.
        .duplicate_param => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "parameter `");
            try writeJsonStringContent(w, sliceSpan(source, x.second_name_span));
            try writeJsonStringContent(w, "` is duplicated");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.second_name_span, "duplicate parameter");
            try w.writeAll(",\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeByte(',');
            try writeSpanStatic(w, x.first_name_span, "first declared here");
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("param", sliceSpan(source, x.second_name_span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the full use site. Secondary: the prefix token and enclosing fn.
        .not_an_enum => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "`");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, "` is not an enum");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.use_span, "this use requires an enum");
            try w.writeAll(",\"secondary\":[");
            try writeSpanOpen(w, x.enum_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "`");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, "` used as an enum name");
            try w.writeAll("\"},");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.enum_name_span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the full use site. Secondary: the enum token, variant token, and enclosing fn.
        .unknown_variant => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "unknown variant `");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, ".");
            try writeJsonStringContent(w, sliceSpan(source, x.variant_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.use_span, "this variant does not exist");
            try w.writeAll(",\"secondary\":[");
            try writeSpanOpen(w, x.enum_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "enum `");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeSpanOpen(w, x.variant_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "unknown variant `");
            try writeJsonStringContent(w, sliceSpan(source, x.variant_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("enum", sliceSpan(source, x.enum_name_span));
            try fields.string("variant", sliceSpan(source, x.variant_name_span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the constructor use. Secondary: the variant token and enclosing fn.
        .variant_arity_mismatch => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "variant `");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, ".");
            try writeJsonStringContent(w, sliceSpan(source, x.variant_name_span));
            try writeJsonStringContent(w, "` expects ");
            try writeJsonIntContent(w, x.expected);
            try writeJsonStringContent(w, " arg(s), got ");
            try writeJsonIntContent(w, x.actual);
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.use_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this constructor has ");
            try writeJsonIntContent(w, x.actual);
            try writeJsonStringContent(w, " arg(s)");
            try w.writeAll("\"},\"secondary\":[");
            try writeSpanOpen(w, x.variant_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "variant `");
            try writeJsonStringContent(w, sliceSpan(source, x.variant_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("enum", sliceSpan(source, x.enum_name_span));
            try fields.string("variant", sliceSpan(source, x.variant_name_span));
            try fields.int("expected", x.expected);
            try fields.int("actual", x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the full pattern. Secondary: the variant token and enclosing fn.
        .pattern_arity_mismatch => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "pattern `");
            try writeJsonStringContent(w, x.enum_name);
            try writeJsonStringContent(w, ".");
            try writeJsonStringContent(w, x.variant_name);
            try writeJsonStringContent(w, "` expects ");
            try writeJsonIntContent(w, x.expected);
            try writeJsonStringContent(w, " binding(s), got ");
            try writeJsonIntContent(w, x.actual);
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.pattern_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this pattern has ");
            try writeJsonIntContent(w, x.actual);
            try writeJsonStringContent(w, " binding(s)");
            try w.writeAll("\"},\"secondary\":[");
            try writeSpanOpen(w, x.variant_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "variant `");
            try writeJsonStringContent(w, x.variant_name);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("enum", x.enum_name);
            try fields.string("variant", x.variant_name);
            try fields.int("expected", x.expected);
            try fields.int("actual", x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the scrutinee expression. Secondary: the enclosing fn.
        .match_scrutinee_must_be_enum => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "match scrutinee must be an enum, got `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this scrutinee has type `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.type_("actual", module, x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the match expression. Secondary: the enclosing fn.
        .non_exhaustive_match => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "match is missing variant `");
            try writeJsonStringContent(w, x.enum_name);
            try writeJsonStringContent(w, ".");
            try writeJsonStringContent(w, x.missing_variant_name);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.match_span, "this match is not exhaustive");
            try w.writeAll(",\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("enum", x.enum_name);
            try fields.string("missing_variant", x.missing_variant_name);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the unreachable arm. Secondary: the enclosing fn.
        .unreachable_arm => |x| {
            try writeJsonString(w, "match arm is unreachable");
            try w.writeAll(",\"primary\":");
            try writeSpanStatic(w, x.arm_span, "this arm can never match");
            try w.writeAll(",\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("],\"fields\":{}}\n");
        },
        // Primary: the mismatched arm body. Secondary: the enclosing fn.
        .match_arm_type_mismatch => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "match arm expected `");
            try writeTypeContent(w, module, x.expected);
            try writeJsonStringContent(w, "`, got `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.arm_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this arm has type `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeSpanOpen(w, x.fn_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "match result expects `");
            try writeTypeContent(w, module, x.expected);
            try writeJsonStringContent(w, "` in fn `");
            try writeJsonStringContent(w, sliceSpan(source, x.fn_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"}]");
            var fields = try beginFields(w);
            try fields.type_("expected", module, x.expected);
            try fields.type_("actual", module, x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the constructor expression. Secondary: the enum token, variant token, and enclosing fn.
        .cannot_infer_variant_type => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "cannot infer variant type for `");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, ".");
            try writeJsonStringContent(w, sliceSpan(source, x.variant_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.ctor_span, "type annotation or expected type is required");
            try w.writeAll(",\"secondary\":[");
            try writeSpanOpen(w, x.enum_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "enum `");
            try writeJsonStringContent(w, sliceSpan(source, x.enum_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeSpanOpen(w, x.variant_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "variant `");
            try writeJsonStringContent(w, sliceSpan(source, x.variant_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("enum", sliceSpan(source, x.enum_name_span));
            try fields.string("variant", sliceSpan(source, x.variant_name_span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the undefined assignment target. Secondary: the enclosing fn.
        .assign_to_undefined => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "assignment to undefined identifier `");
            try writeJsonStringContent(w, sliceSpan(source, x.span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "no binding named `");
            try writeJsonStringContent(w, sliceSpan(source, x.span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("name", sliceSpan(source, x.span));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the assigned expression. Secondary: the enclosing fn.
        .assign_type_mismatch => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "assignment expected `");
            try writeTypeContent(w, module, x.expected);
            try writeJsonStringContent(w, "`, got `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this value has type `");
            try writeTypeContent(w, module, x.actual);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeSpanOpen(w, x.fn_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "binding expects `");
            try writeTypeContent(w, module, x.expected);
            try writeJsonStringContent(w, "` in fn `");
            try writeJsonStringContent(w, sliceSpan(source, x.fn_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"}]");
            var fields = try beginFields(w);
            try fields.type_("expected", module, x.expected);
            try fields.type_("actual", module, x.actual);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
    }
}

fn writeEffectErrorJson(w: *Io.Writer, source: []const u8, err: squid.EffectError) !void {
    const kind: squid.EffectErrorKind = err;
    try writeDiagnosticPrefix(w, "effect", codeForEffectErrorKind(kind), @tagName(kind));
    switch (err) {
        // Primary: the call site that requires the missing effect. Secondary: the enclosing fn.
        .missing_effect => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "missing `!");
            try writeJsonStringContent(w, @tagName(x.effect));
            try writeJsonStringContent(w, "` effect declaration");
            try w.writeAll("\",\"primary\":");
            try writeSpanOpen(w, x.call_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "this call requires `!");
            try writeJsonStringContent(w, @tagName(x.effect));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"},\"secondary\":[");
            try writeSpanOpen(w, x.fn_name_span);
            try w.writeByte('"');
            try writeJsonStringContent(w, "add `!");
            try writeJsonStringContent(w, @tagName(x.effect));
            try writeJsonStringContent(w, "` to fn `");
            try writeJsonStringContent(w, sliceSpan(source, x.fn_name_span));
            try writeJsonStringContent(w, "`");
            try w.writeAll("\"}]");
            var fields = try beginFields(w);
            try fields.string("effect", @tagName(x.effect));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the bad effect reference. Secondary: the enclosing fn.
        // `ref_span` covers `!name`; strip the leading `!` for consistency with
        // missing_effect/duplicate_effect which emit just the canonical name.
        .unknown_effect => |x| {
            const ref = sliceSpan(source, x.ref_span);
            const name = if (ref.len > 0 and ref[0] == '!') ref[1..] else ref;
            try w.writeByte('"');
            try writeJsonStringContent(w, "unknown effect `");
            try writeJsonStringContent(w, ref);
            try writeJsonStringContent(w, "`");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.ref_span, "unknown effect name");
            try w.writeAll(",\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("effect", name);
            try endFields(&fields);
            try w.writeAll("}\n");
        },
        // Primary: the duplicate effect reference. Secondary: the enclosing fn.
        .duplicate_effect => |x| {
            try w.writeByte('"');
            try writeJsonStringContent(w, "duplicate `!");
            try writeJsonStringContent(w, @tagName(x.effect));
            try writeJsonStringContent(w, "` effect declaration");
            try w.writeAll("\",\"primary\":");
            try writeSpanStatic(w, x.ref_span, "duplicate effect declaration");
            try w.writeAll(",\"secondary\":[");
            try writeFnContextSecondary(w, source, x.fn_name_span);
            try w.writeAll("]");
            var fields = try beginFields(w);
            try fields.string("effect", @tagName(x.effect));
            try endFields(&fields);
            try w.writeAll("}\n");
        },
    }
}

fn writeDiagnosticPrefix(
    w: *Io.Writer,
    phase: []const u8,
    code: []const u8,
    kind: []const u8,
) !void {
    try w.writeAll("{\"severity\":\"error\",\"phase\":\"");
    try w.writeAll(phase);
    try w.writeAll("\",\"code\":\"");
    try w.writeAll(code);
    try w.writeAll("\",\"kind\":\"");
    try w.writeAll(kind);
    try w.writeAll("\",\"message\":");
}

fn writeSpanFieldsPrefix(w: *Io.Writer, span: Span) !void {
    try w.print("\"start\":{d},\"end\":{d},\"label\":", .{ span.start, span.end });
}

fn writeSpanOpen(w: *Io.Writer, span: Span) !void {
    try w.writeByte('{');
    try writeSpanFieldsPrefix(w, span);
}

fn writeSpanStatic(w: *Io.Writer, span: Span, label: []const u8) !void {
    try w.print("{{\"start\":{d},\"end\":{d},\"label\":", .{ span.start, span.end });
    try writeJsonString(w, label);
    try w.writeByte('}');
}

fn writeSpanNull(w: *Io.Writer, span: Span) !void {
    try w.print("{{\"start\":{d},\"end\":{d},\"label\":null}}", .{ span.start, span.end });
}

fn writeFnContextSecondary(w: *Io.Writer, source: []const u8, fn_name_span: Span) !void {
    try writeSpanOpen(w, fn_name_span);
    try w.writeByte('"');
    try writeJsonStringContent(w, "in fn `");
    try writeJsonStringContent(w, sliceSpan(source, fn_name_span));
    try writeJsonStringContent(w, "`");
    try w.writeAll("\"}");
}

fn writeDeclContextSecondary(w: *Io.Writer, source: []const u8, decl_name_span: Span) !void {
    try writeSpanOpen(w, decl_name_span);
    try w.writeByte('"');
    try writeJsonStringContent(w, "in decl `");
    try writeJsonStringContent(w, sliceSpan(source, decl_name_span));
    try writeJsonStringContent(w, "`");
    try w.writeAll("\"}");
}

fn writeByteExpectedBecauseOfFnLabel(w: *Io.Writer, source: []const u8, fn_name_span: Span) !void {
    try writeJsonStringContent(w, "expected because of fn `");
    try writeJsonStringContent(w, sliceSpan(source, fn_name_span));
    try writeJsonStringContent(w, "`");
}

fn sliceSpan(source: []const u8, span: Span) []const u8 {
    return source[span.start..span.end];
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

fn writeTypeContent(w: *Io.Writer, module: *const squid.Module, ty: *const squid.Type) !void {
    try squid.formatType(ty, module, w);
}

fn writeJsonIntContent(w: *Io.Writer, value: anytype) !void {
    try w.print("{d}", .{value});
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

    fn type_(self: *FieldWriter, key: []const u8, module: *const squid.Module, ty: *const squid.Type) !void {
        try self.sep();
        try writeJsonString(self.w, key);
        try self.w.writeByte(':');
        try self.w.writeByte('"');
        try writeTypeContent(self.w, module, ty);
        try self.w.writeByte('"');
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

fn endFields(fields: *FieldWriter) !void {
    try fields.w.writeByte('}');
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
        .expected_lbrace => "PRS_EXPECTED_LBRACE",
        .expected_rbrace => "PRS_EXPECTED_RBRACE",
        .expected_arrow => "PRS_EXPECTED_ARROW",
        .expected_fat_arrow => "PRS_EXPECTED_FAT_ARROW",
        .expected_type => "PRS_EXPECTED_TYPE",
        .expected_expression => "PRS_EXPECTED_EXPRESSION",
        .expected_statement_terminator => "PRS_EXPECTED_STATEMENT_TERMINATOR",
        .expected_top_level_decl => "PRS_EXPECTED_TOP_LEVEL_DECL",
        .expected_eq => "PRS_EXPECTED_EQ",
        .expected_return_value => "PRS_EXPECTED_RETURN_VALUE",
        .integer_too_large => "PRS_INTEGER_TOO_LARGE",
    };
}

pub fn codeForTypeErrorKind(kind: squid.TypeErrorKind) []const u8 {
    return switch (kind) {
        .type_mismatch => "TYP_TYPE_MISMATCH",
        .return_type_mismatch => "TYP_RETURN_TYPE_MISMATCH",
        .cond_must_be_bool => "TYP_COND_MUST_BE_BOOL",
        .arith_requires_i64 => "TYP_ARITH_REQUIRES_I64",
        .cmp_requires_i64 => "TYP_CMP_REQUIRES_I64",
        .eq_requires_same_type => "TYP_EQ_REQUIRES_SAME_TYPE",
        .eq_unsupported_type => "TYP_EQ_UNSUPPORTED_TYPE",
        .neg_requires_i64 => "TYP_NEG_REQUIRES_I64",
        .undefined_identifier => "TYP_UNDEFINED_IDENTIFIER",
        .undefined_function => "TYP_UNDEFINED_FUNCTION",
        .arity_mismatch => "TYP_ARITY_MISMATCH",
        .main_missing => "TYP_MAIN_MISSING",
        .main_signature_invalid => "TYP_MAIN_SIGNATURE_INVALID",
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
    };
}

pub fn codeForEffectErrorKind(kind: squid.EffectErrorKind) []const u8 {
    return switch (kind) {
        .missing_effect => "EFF_MISSING_EFFECT",
        .unknown_effect => "EFF_UNKNOWN_EFFECT",
        .duplicate_effect => "EFF_DUPLICATE_EFFECT",
    };
}
