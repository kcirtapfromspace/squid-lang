const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

// -----------------------------------------------------------------------------
// Helpers
// -----------------------------------------------------------------------------

const Outcome = struct {
    parse_result: squid.ParseResult,
    check_result: squid.StaticCheckResult,

    fn deinit(self: *Outcome) void {
        self.check_result.deinit();
        self.parse_result.deinit();
    }
};

fn checkSource(allocator: std.mem.Allocator, source: []const u8) !Outcome {
    var lex_result = try squid.tokenize(allocator, source);
    defer lex_result.deinit(allocator);
    try testing.expectEqual(@as(usize, 0), lex_result.errors.len);

    var parse_result = try squid.parse(allocator, source, lex_result.tokens);
    errdefer parse_result.deinit();
    try testing.expectEqual(@as(usize, 0), parse_result.errors.len);

    var check_result = try squid.check(allocator, &parse_result.module);
    errdefer check_result.deinit();

    return .{ .parse_result = parse_result, .check_result = check_result };
}

fn sliceSpan(source: []const u8, span: anytype) []const u8 {
    const raw = if (@TypeOf(span) == squid.FileSpan) span.span else span;
    return source[raw.start..raw.end];
}

fn expectClean(allocator: std.mem.Allocator, source: []const u8) !void {
    var outcome = try checkSource(allocator, source);
    defer outcome.deinit();
    if (outcome.check_result.type_errors.len != 0) {
        std.debug.print("expected clean typecheck, got {d} type error(s):\n", .{outcome.check_result.type_errors.len});
        for (outcome.check_result.type_errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.UnexpectedTypeErrors;
    }
    if (outcome.check_result.effect_errors.len != 0) {
        std.debug.print("expected clean effect-check, got {d} effect error(s):\n", .{outcome.check_result.effect_errors.len});
        for (outcome.check_result.effect_errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.UnexpectedEffectErrors;
    }
}

fn expectTypeClean(allocator: std.mem.Allocator, source: []const u8) !void {
    var outcome = try checkSource(allocator, source);
    defer outcome.deinit();
    if (outcome.check_result.type_errors.len != 0) {
        std.debug.print("expected clean typecheck, got {d} type error(s):\n", .{outcome.check_result.type_errors.len});
        for (outcome.check_result.type_errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.UnexpectedTypeErrors;
    }
}

fn expectKinds(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected: []const squid.TypeErrorKind,
) !void {
    var outcome = try checkSource(allocator, source);
    defer outcome.deinit();

    const errors = outcome.check_result.type_errors;
    if (errors.len != expected.len) {
        std.debug.print(
            "expected {d} type error(s), got {d}:\n",
            .{ expected.len, errors.len },
        );
        for (errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.WrongTypeErrorCount;
    }

    for (errors, expected, 0..) |actual, want, i| {
        const actual_kind: squid.TypeErrorKind = actual;
        if (actual_kind != want) {
            std.debug.print(
                "type error {d}: expected kind {s}, got {s}\n",
                .{ i, @tagName(want), @tagName(actual_kind) },
            );
            return error.WrongTypeErrorKind;
        }
    }
}

fn expectGatedEffectKinds(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected: []const squid.EffectErrorKind,
) !void {
    var outcome = try checkSource(allocator, source);
    defer outcome.deinit();
    if (outcome.check_result.type_errors.len != 0) {
        std.debug.print("expected typecheck to pass, got {d} type error(s):\n", .{outcome.check_result.type_errors.len});
        for (outcome.check_result.type_errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.UnexpectedTypeErrors;
    }
    const errors = outcome.check_result.effect_errors;
    if (errors.len != expected.len) {
        std.debug.print(
            "expected {d} effect error(s), got {d}:\n",
            .{ expected.len, errors.len },
        );
        for (errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.WrongEffectErrorCount;
    }
    for (errors, expected, 0..) |actual, want, i| {
        const actual_kind: squid.EffectErrorKind = actual;
        if (actual_kind != want) {
            std.debug.print(
                "effect error {d}: expected kind {s}, got {s}\n",
                .{ i, @tagName(want), @tagName(actual_kind) },
            );
            return error.WrongEffectErrorKind;
        }
    }
}

fn expectGatedMissingEffects(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected: []const squid.Effect,
) !void {
    var outcome = try checkSource(allocator, source);
    defer outcome.deinit();
    if (outcome.check_result.type_errors.len != 0) {
        std.debug.print("expected typecheck to pass, got {d} type error(s):\n", .{outcome.check_result.type_errors.len});
        for (outcome.check_result.type_errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.UnexpectedTypeErrors;
    }
    const errors = outcome.check_result.effect_errors;
    if (errors.len != expected.len) {
        std.debug.print(
            "expected {d} missing effect error(s), got {d}:\n",
            .{ expected.len, errors.len },
        );
        for (errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.WrongEffectErrorCount;
    }
    for (errors, expected, 0..) |actual, want, i| {
        switch (actual) {
            .missing_effect => |payload| try testing.expectEqual(want, payload.effect),
            else => {
                std.debug.print("effect error {d}: expected missing_effect, got {s}\n", .{ i, @tagName(actual) });
                return error.WrongEffectErrorKind;
            },
        }
    }
}

fn formatTypeAlloc(allocator: std.mem.Allocator, ty: *const squid.Type, module: *const squid.Module) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(allocator);
    var aw = std.Io.Writer.Allocating.fromArrayList(allocator, &buf);
    defer aw.deinit();
    try squid.formatType(ty, module, &aw.writer);
    return aw.toOwnedSlice();
}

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

fn expectGraphFrontendClean(graph: squid.GraphParseResult) !void {
    try testing.expectEqual(@as(usize, 0), graph.import_errors.len);
    for (graph.files) |file| {
        try testing.expectEqual(@as(usize, 0), file.lex_result.errors.len);
        if (file.parse_result) |parse_result| {
            try testing.expectEqual(@as(usize, 0), parse_result.errors.len);
        }
    }
}

const GraphCheckOutcome = struct {
    merged: squid.MergeResult,
    check_result: squid.StaticCheckResult,

    fn deinit(self: *GraphCheckOutcome) void {
        self.check_result.deinit();
    }
};

fn checkFixtureGraph(allocator: std.mem.Allocator, graph: *squid.GraphParseResult) !GraphCheckOutcome {
    try expectGraphFrontendClean(graph.*);
    const merged = try squid.mergeModules(graph.arena.allocator(), graph.files, graph.topo_order);
    var check_result = try squid.checkGraph(allocator, &merged.module, &merged.graph);
    errdefer check_result.deinit();
    return .{ .merged = merged, .check_result = check_result };
}

fn expectGraphClean(allocator: std.mem.Allocator, graph: *squid.GraphParseResult) !void {
    var checked = try checkFixtureGraph(allocator, graph);
    defer checked.deinit();
    if (checked.check_result.type_errors.len != 0) {
        std.debug.print("expected clean graph typecheck, got {d} type error(s):\n", .{checked.check_result.type_errors.len});
        for (checked.check_result.type_errors) |err| std.debug.print("  {s}\n", .{@tagName(err)});
        return error.UnexpectedTypeErrors;
    }
    if (checked.check_result.effect_errors.len != 0) {
        std.debug.print("expected clean graph effect-check, got {d} effect error(s):\n", .{checked.check_result.effect_errors.len});
        for (checked.check_result.effect_errors) |err| std.debug.print("  {s}\n", .{@tagName(err)});
        return error.UnexpectedEffectErrors;
    }
}

// -----------------------------------------------------------------------------
// Section 1: fib.sq baseline typechecks
// -----------------------------------------------------------------------------

test "fib.sq typechecks clean" {
    const source =
        \\fn fib(n: i64) -> i64 {
        \\    if n < 2 {
        \\        return n
        \\    }
        \\    return fib(n - 1) + fib(n - 2)
        \\}
        \\
        \\fn main() -> i64 {
        \\    return fib(30)
        \\}
    ;
    try expectClean(testing.allocator, source);
}

// -----------------------------------------------------------------------------
// Section 2: diagnostic fixture pattern — typecheck clean, effect-check fires
// -----------------------------------------------------------------------------

test "EFF_MISSING_EFFECT fixture typechecks then fires effect error" {
    const source = try std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        "tests/cases/diag-fixtures/EFF_MISSING_EFFECT.sq",
        testing.allocator,
        .limited(std.math.maxInt(usize)),
    );
    defer testing.allocator.free(source);

    try expectGatedEffectKinds(testing.allocator, source, &.{.missing_effect});
}

// -----------------------------------------------------------------------------
// Section 3: option.sq — full pipeline clean
// -----------------------------------------------------------------------------

test "option.sq typechecks and effect-checks clean" {
    const source = try std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        "examples/option.sq",
        testing.allocator,
        .limited(std.math.maxInt(usize)),
    );
    defer testing.allocator.free(source);

    try expectClean(testing.allocator, source);
}

// -----------------------------------------------------------------------------
// Section 4: type-error coverage on calls / returns / conds / arith / cmp / eq / neg / idents / assigns
// -----------------------------------------------------------------------------

test "wrong arity at user-defined call" {
    const source =
        \\fn add(a: i64, b: i64) -> i64 { return a + b }
        \\fn main() -> i64 { return add(1) }
    ;
    try expectKinds(testing.allocator, source, &.{.arity_mismatch});
}

test "undefined function" {
    const source =
        \\fn main() -> i64 { return missing(1, 2) }
    ;
    try expectKinds(testing.allocator, source, &.{.undefined_function});
}

test "type mismatch on call arg" {
    const source =
        \\fn add(a: i64, b: i64) -> i64 { return a + b }
        \\fn main() -> i64 { return add(true, 2) }
    ;
    try expectKinds(testing.allocator, source, &.{.type_mismatch});
}

test "return type mismatch" {
    const source =
        \\fn main() -> i64 { return true }
    ;
    try expectKinds(testing.allocator, source, &.{.return_type_mismatch});
}

test "if cond must be bool" {
    const source =
        \\fn main() -> i64 {
        \\    if 1 { return 0 }
        \\    return 1
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.cond_must_be_bool});
}

test "while cond must be bool" {
    const source =
        \\fn main() -> i64 {
        \\    while 1 { return 0 }
        \\    return 1
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.cond_must_be_bool});
}

test "arith requires i64" {
    const source =
        \\fn main() -> i64 { return true + 1 }
    ;
    try expectKinds(testing.allocator, source, &.{.arith_requires_i64});
}

test "phase 13 binary operators require i64" {
    const arithmetic_sources = [_][]const u8{
        "fn main() -> i64 { return true * 1 }\n",
        "fn main() -> i64 { return true / 1 }\n",
        "fn main() -> i64 { return true % 1 }\n",
    };
    for (arithmetic_sources) |source| {
        try expectKinds(testing.allocator, source, &.{.arith_requires_i64});
    }

    const bit_sources = [_][]const u8{
        "fn main() -> i64 { return true & 1 }\n",
        "fn main() -> i64 { return true | 1 }\n",
        "fn main() -> i64 { return true ^ 1 }\n",
        "fn main() -> i64 { return true << 1 }\n",
        "fn main() -> i64 { return true >> 1 }\n",
        "fn main() -> i64 { return true >>> 1 }\n",
    };
    for (bit_sources) |source| {
        try expectKinds(testing.allocator, source, &.{.bit_op_requires_integer});
    }
}

test "phase 13 multiplicative operators reject non-i64 rhs" {
    const source =
        \\fn main() -> i64 { return 1 * true }
    ;
    try expectKinds(testing.allocator, source, &.{.arith_requires_i64});
}

test "phase 13 bitwise operators reject non-i64 rhs" {
    const source =
        \\fn main() -> i64 { return 1 & true }
    ;
    try expectKinds(testing.allocator, source, &.{.bit_op_requires_integer});
}

test "phase 13 shift operators reject non-i64 rhs" {
    const source =
        \\fn main() -> i64 { return 1 << true }
    ;
    try expectKinds(testing.allocator, source, &.{.bit_op_requires_integer});
}

test "u64 primitive annotations, arithmetic, comparisons, and shifts typecheck" {
    try expectClean(testing.allocator,
        \\fn id(x: u64) -> u64 {
        \\    return x
        \\}
        \\fn main() -> i64 {
        \\    let a: u64 = id(40u)
        \\    let b: u64 = 2u
        \\    let sum = a + b
        \\    let prod = sum * 2u
        \\    let div = prod / 2u
        \\    let mask = (255u & 63u) ^ 21u
        \\    let shifted = (21u << 1u) >>> 0u
        \\    if sum == 42u {
        \\        if prod >= div {
        \\            return u64_to_i64(mask + shifted - 42u)
        \\        }
        \\    }
        \\    return 0
        \\}
    );
}

test "mixed i64 and u64 integer operations are rejected" {
    const sources = [_][]const u8{
        "fn main() -> i64 { return 1 + 1u }\n",
        "fn main() -> i64 { return 1u << 1 }\n",
        "fn main() -> i64 {\n    if 1u < 1 { return 1 }\n    return 0\n}\n",
        "fn main() -> i64 {\n    if 1u == 1 { return 1 }\n    return 0\n}\n",
    };
    for (sources) |source| {
        try expectKinds(testing.allocator, source, &.{.arith_type_mismatch});
    }
}

test "f64 primitive annotations arithmetic comparisons and unary minus typecheck" {
    try expectClean(testing.allocator,
        \\fn calc(a: f64, b: f64) -> f64 {
        \\    return -((a + b) * 2.0 / 1.0)
        \\}
        \\fn main() -> i64 {
        \\    let x: f64 = calc(1.5, 2.5)
        \\    if x < 0.0 { return 0 }
        \\    if x == x { return 1 }
        \\    if x != x { return 2 }
        \\    return 3
        \\}
    );
}

test "mixed integer and f64 numeric operations are rejected" {
    const sources = [_][]const u8{
        "fn main() -> i64 { let x = 1.0 + 1\nreturn 0 }\n",
        "fn main() -> i64 { if 1.0 < 1 { return 1 }\nreturn 0 }\n",
        "fn main() -> i64 { if 1.0 == 1u { return 1 }\nreturn 0 }\n",
    };
    for (sources) |source| {
        try expectKinds(testing.allocator, source, &.{.arith_type_mismatch});
    }
}

test "f64 rejects bit ops and remainder" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = 1.0 & 1.0
        \\    return 0
        \\}
    , &.{.bit_op_requires_integer});
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = ~1.0
        \\    return 0
        \\}
    , &.{.bit_op_requires_integer});
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = 1.0 % 1.0
        \\    return 0
        \\}
    , &.{.arith_requires_i64});
}

test "cmp requires i64" {
    const source =
        \\fn main() -> i64 {
        \\    if true < false { return 0 }
        \\    return 1
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.cmp_requires_i64});
}

test "eq requires same type" {
    const source =
        \\fn main() -> i64 {
        \\    if 1 == true { return 0 }
        \\    return 1
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.eq_requires_same_type});
}

test "eq_unsupported_type — comparing units" {
    const source =
        \\fn main() !io -> i64 {
        \\    if print("a") == print("b") { return 1 }
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.eq_unsupported_type});
}

test "not_an_enum — local var used as enum prefix" {
    const source =
        \\fn main() -> i64 {
        \\    let x = 1
        \\    let y = x.foo
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.not_an_enum});
}

test "eq supports str" {
    const source =
        \\fn main() -> i64 {
        \\    if "a" == "b" { return 0 }
        \\    return 1
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "neg requires i64" {
    const source =
        \\fn main() -> i64 {
        \\    let x = -true
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.neg_requires_i64});
}

test "bitnot requires integer operands" {
    const source =
        \\fn main() -> i64 {
        \\    let x = ~true
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.bit_op_requires_integer});
}

test "bitnot accepts u64 but unary minus rejects u64" {
    try expectClean(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = ~0u
        \\    return u64_to_i64(x)
        \\}
    );

    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = -1u
        \\    return 0
        \\}
    , &.{.neg_requires_i64});
}

test "undefined identifier" {
    const source =
        \\fn main() -> i64 { return x }
    ;
    try expectKinds(testing.allocator, source, &.{.undefined_identifier});
}

test "assign to undefined" {
    const source =
        \\fn main() -> i64 {
        \\    x = 1
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.assign_to_undefined});
}

test "assign type mismatch" {
    const source =
        \\fn main() -> i64 {
        \\    let x = 0
        \\    x = true
        \\    return x
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.assign_type_mismatch});
}

test "duplicate param" {
    const source =
        \\fn add(a: i64, a: i64) -> i64 { return a + a }
        \\fn main() -> i64 { return add(1, 2) }
    ;
    try expectKinds(testing.allocator, source, &.{.duplicate_param});
}

test "decl_redeclared (fn vs fn)" {
    const source =
        \\fn foo() -> i64 { return 0 }
        \\fn foo() -> i64 { return 1 }
        \\fn main() -> i64 { return foo() }
    ;
    try expectKinds(testing.allocator, source, &.{.decl_redeclared});
}

test "decl_redeclared payload spans (first vs second name spans)" {
    // Payload-sensitive check: confirms first_name_span points at the
    // original `foo` decl and second_name_span points at the duplicate.
    // This locks the renderer's "lead with the offending site" behavior.
    const source =
        \\fn foo() -> i64 { return 0 }
        \\fn foo() -> i64 { return 1 }
        \\fn main() -> i64 { return foo() }
    ;
    var outcome = try checkSource(testing.allocator, source);
    defer outcome.deinit();
    try testing.expectEqual(@as(usize, 1), outcome.check_result.type_errors.len);
    const err = outcome.check_result.type_errors[0];
    switch (err) {
        .decl_redeclared => |x| {
            try testing.expectEqualStrings("foo", sliceSpan(source, x.first_name_span));
            try testing.expectEqualStrings("foo", sliceSpan(source, x.second_name_span));
            // The first declaration must precede the second in the source.
            try testing.expect(x.first_name_span.span.start < x.second_name_span.span.start);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "unknown type at signature" {
    const source =
        \\fn main(x: Mystery) -> i64 { return 0 }
    ;
    // type-arg arity is fine (0), but Mystery is unresolved → unknown_type.
    // main also has wrong signature (param), so main_signature_invalid fires too.
    try expectKinds(testing.allocator, source, &.{ .unknown_type, .main_signature_invalid });
}

test "main missing fires" {
    const source =
        \\fn helper() -> i64 { return 0 }
    ;
    try expectKinds(testing.allocator, source, &.{.main_missing});
}

test "main signature invalid (wrong return type)" {
    const source =
        \\fn main() -> bool { return true }
    ;
    try expectKinds(testing.allocator, source, &.{.main_signature_invalid});
}

// -----------------------------------------------------------------------------
// Section 5: enum / match coverage
// -----------------------------------------------------------------------------

test "enum_variant_redeclared" {
    const source =
        \\enum Color { red, red, green }
        \\fn main() -> i64 { return 0 }
    ;
    try expectKinds(testing.allocator, source, &.{.enum_variant_redeclared});
}

test "decl_redeclared (enum vs enum)" {
    const source =
        \\enum Color { red }
        \\enum Color { blue }
        \\fn main() -> i64 { return 0 }
    ;
    try expectKinds(testing.allocator, source, &.{.decl_redeclared});
}

test "decl_redeclared (fn vs enum) — shared namespace" {
    const source =
        \\fn Color() -> i64 { return 0 }
        \\enum Color { red }
        \\fn main() -> i64 { return 0 }
    ;
    try expectKinds(testing.allocator, source, &.{.decl_redeclared});
}

test "unknown_variant" {
    const source =
        \\enum Color { red, green, blue }
        \\fn main() -> i64 {
        \\    let c = Color.purple
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.unknown_variant});
}

test "variant_arity_mismatch (nullary called with arg)" {
    const source =
        \\enum Color { red, green, blue }
        \\fn main() -> i64 {
        \\    let c = Color.red(1)
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.variant_arity_mismatch});
}

test "non_exhaustive_match" {
    const source =
        \\enum Color { red, green, blue }
        \\fn main() -> i64 {
        \\    let c = Color.red
        \\    return match c { Color.red => 1 }
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.non_exhaustive_match});
}

test "unreachable_arm — duplicate variant" {
    const source =
        \\enum Color { red, green, blue }
        \\fn main() -> i64 {
        \\    let c = Color.red
        \\    return match c {
        \\        Color.red => 1,
        \\        Color.red => 2,
        \\        Color.green => 3,
        \\        Color.blue => 4,
        \\    }
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.unreachable_arm});
}

test "unreachable_arm — wildcard before variant" {
    const source =
        \\enum Color { red, green, blue }
        \\fn main() -> i64 {
        \\    let c = Color.red
        \\    return match c { _ => 1, Color.red => 2 }
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.unreachable_arm});
}

test "match_scrutinee_must_be_enum" {
    const source =
        \\fn main() -> i64 {
        \\    return match 1 { _ => 0 }
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.match_scrutinee_must_be_enum});
}

test "pattern_arity_mismatch — nullary variant pattern with binding" {
    const source =
        \\enum Color { red, green, blue }
        \\fn pick(c: Color) -> i64 {
        \\    return match c {
        \\        Color.red(x) => 1,
        \\        Color.green => 2,
        \\        Color.blue => 3,
        \\    }
        \\}
        \\fn main() -> i64 { return pick(Color.red) }
    ;
    try expectKinds(testing.allocator, source, &.{.pattern_arity_mismatch});
}

fn isOutsideSource(source: []const u8, slice: []const u8) bool {
    const src_start = @intFromPtr(source.ptr);
    const src_end = src_start + source.len;
    const slice_start = @intFromPtr(slice.ptr);
    return slice_start < src_start or slice_start >= src_end;
}

test "pattern_arity_mismatch payload owns enum and variant names" {
    // Phase 4 widened the payload: enum_name and variant_name are
    // arena-owned slices (not source borrows). Verifies the typechecker
    // snapshots both at the offending pattern site, and that the slice
    // pointers do NOT fall inside the source buffer.
    const source =
        \\enum Color { red, green, blue }
        \\fn pick(c: Color) -> i64 {
        \\    return match c {
        \\        Color.red(x) => 1,
        \\        Color.green => 2,
        \\        Color.blue => 3,
        \\    }
        \\}
        \\fn main() -> i64 { return pick(Color.red) }
    ;
    var outcome = try checkSource(testing.allocator, source);
    defer outcome.deinit();
    try testing.expectEqual(@as(usize, 1), outcome.check_result.type_errors.len);
    const err = outcome.check_result.type_errors[0];
    switch (err) {
        .pattern_arity_mismatch => |x| {
            try testing.expectEqualStrings("Color", x.enum_name);
            try testing.expectEqualStrings("red", x.variant_name);
            try testing.expectEqual(@as(u32, 0), x.expected);
            try testing.expectEqual(@as(u32, 1), x.actual);
            // Pointer-range guard: arena-owned slices live outside `source`.
            try testing.expect(isOutsideSource(source, x.enum_name));
            try testing.expect(isOutsideSource(source, x.variant_name));
        },
        else => return error.TestUnexpectedResult,
    }
}

test "non_exhaustive_match payload owns enum and missing variant names" {
    // Phase 4 rewrote the payload to drop AST indices and snapshot
    // arena-owned enum_name + missing_variant_name. Verifies the
    // typechecker writes those at the non-exhaustive branch and that
    // the slice pointers do NOT fall inside the source buffer.
    const source =
        \\enum Color { red, green, blue }
        \\fn main() -> i64 {
        \\    let c = Color.red
        \\    return match c { Color.red => 1 }
        \\}
    ;
    var outcome = try checkSource(testing.allocator, source);
    defer outcome.deinit();
    try testing.expectEqual(@as(usize, 1), outcome.check_result.type_errors.len);
    const err = outcome.check_result.type_errors[0];
    switch (err) {
        .non_exhaustive_match => |x| {
            try testing.expectEqualStrings("Color", x.enum_name);
            try testing.expectEqualStrings("green", x.missing_variant_name);
            // Pointer-range guard: arena-owned slices live outside `source`.
            try testing.expect(isOutsideSource(source, x.enum_name));
            try testing.expect(isOutsideSource(source, x.missing_variant_name));
        },
        else => return error.TestUnexpectedResult,
    }
}

test "match_arm_type_mismatch" {
    const source =
        \\enum Color { red, green, blue }
        \\fn main() -> i64 {
        \\    let c = Color.red
        \\    return match c {
        \\        Color.red => 1,
        \\        Color.green => true,
        \\        Color.blue => 3,
        \\    }
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.match_arm_type_mismatch});
}

test "exhaustive enum match typechecks" {
    const source =
        \\enum Color { red, green, blue }
        \\fn pick(c: Color) -> i64 {
        \\    return match c {
        \\        Color.red => 1,
        \\        Color.green => 2,
        \\        Color.blue => 3,
        \\    }
        \\}
        \\fn main() -> i64 { return pick(Color.green) }
    ;
    try expectClean(testing.allocator, source);
}

test "wildcard match typechecks" {
    const source =
        \\enum Color { red, green, blue }
        \\fn pick(c: Color) -> i64 {
        \\    return match c {
        \\        Color.red => 1,
        \\        _ => 0,
        \\    }
        \\}
        \\fn main() -> i64 { return pick(Color.green) }
    ;
    try expectClean(testing.allocator, source);
}

// -----------------------------------------------------------------------------
// Section 6: generics
// -----------------------------------------------------------------------------

test "Option(i64) and Option(str) are distinct types" {
    const source =
        \\fn main() -> i64 {
        \\    let a: Option(i64) = Option.some(1)
        \\    let b: Option(str) = a
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.type_mismatch});
}

test "stdlib Result(str, NetError) typechecks" {
    const source =
        \\enum NetError { timeout, refused }
        \\fn main() -> i64 {
        \\    let _: Result(str, NetError) = Result.err(NetError.timeout)
        \\    return 0
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "read_file result match typechecks" {
    const source =
        \\fn main() !fs !alloc -> i64 {
        \\    let a = c_allocator()
        \\    return match read_file(a, "missing.txt") {
        \\        Result.ok(s) => {
        \\            defer str_free(a, s)
        \\            str_len(s)
        \\        },
        \\        Result.err(_) => 0,
        \\    }
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "Result match missing err arm is non-exhaustive" {
    const source =
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = Result.ok(1)
        \\    return match r {
        \\        Result.ok(n) => n,
        \\    }
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.non_exhaustive_match});
}

test "nested FsError match typechecks" {
    const source =
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = Result.err(FsError.no_space)
        \\    return match r {
        \\        Result.ok(n) => n,
        \\        Result.err(e) => match e {
        \\            FsError.no_space => 1,
        \\            _ => 0,
        \\        },
        \\    }
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "Result.ok with explicit annotation infers error type" {
    const source =
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = Result.ok(9)
        \\    return match r {
        \\        Result.ok(n) => n,
        \\        Result.err(_) => 0,
        \\    }
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "Result.ok without context cannot infer error type" {
    const source =
        \\fn main() -> i64 {
        \\    let r = Result.ok(9)
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.cannot_infer_variant_type});
}

test "match arm block final expression type participates in arm type" {
    const source =
        \\fn main() -> i64 {
        \\    let opt: Option(i64) = Option.some(1)
        \\    return match opt {
        \\        Option.some(n) => {
        \\            let s = "bad"
        \\            s
        \\        },
        \\        Option.none => 0,
        \\    }
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.match_arm_type_mismatch});
}

test "type_arg_arity_mismatch — Option without type args" {
    const source =
        \\fn use(x: Option) -> i64 { return 0 }
        \\fn main() -> i64 { return 0 }
    ;
    try expectKinds(testing.allocator, source, &.{.type_arg_arity_mismatch});
}

test "cannot_infer_variant_type — let without ascription" {
    const source =
        \\fn main() -> i64 {
        \\    let x = Option.none
        \\    return 0
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.cannot_infer_variant_type});
}

test "typed-let with Option(i64) = Option.none works" {
    const source =
        \\fn main() -> i64 {
        \\    let _: Option(i64) = Option.none
        \\    return 0
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "fn param expected-type propagates to nullary variant" {
    const source =
        \\fn use(x: Option(i64)) -> i64 { return 0 }
        \\fn main() -> i64 { return use(Option.none) }
    ;
    try expectClean(testing.allocator, source);
}

test "Option(i64) and Option(str) format distinctly" {
    // Sanity-check formatType through the full pipeline by triggering
    // a type_mismatch and confirming the rendered expected/actual differ.
    const source =
        \\fn want_int(x: Option(i64)) -> i64 { return 0 }
        \\fn main() -> i64 {
        \\    let s: Option(str) = Option.some("hi")
        \\    return want_int(s)
        \\}
    ;
    var outcome = try checkSource(testing.allocator, source);
    defer outcome.deinit();
    try testing.expectEqual(@as(usize, 1), outcome.check_result.type_errors.len);
    const err = outcome.check_result.type_errors[0];
    switch (err) {
        .type_mismatch => |x| {
            const expected = try formatTypeAlloc(testing.allocator, x.expected, &outcome.parse_result.module);
            defer testing.allocator.free(expected);
            const actual = try formatTypeAlloc(testing.allocator, x.actual, &outcome.parse_result.module);
            defer testing.allocator.free(actual);
            try testing.expectEqualStrings("Option(i64)", expected);
            try testing.expectEqualStrings("Option(str)", actual);
        },
        else => return error.TestUnexpectedResult,
    }
}

test "generic fn infers single type parameter from argument" {
    try expectClean(testing.allocator,
        \\fn id<T>(x: T) -> T { return x }
        \\fn main() -> i64 { return id(42) }
    );
}

test "generic fn infers multiple type parameters from Result argument and default" {
    try expectClean(testing.allocator,
        \\fn unwrap_or<T, E>(r: Result(T, E), default: T) -> T {
        \\    return match r {
        \\        Result.ok(x) => x,
        \\        Result.err(_) => default,
        \\    }
        \\}
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = Result.err(FsError.not_found)
        \\    return unwrap_or(r, 7)
        \\}
    );
}

test "generic fn infers return type from let annotation" {
    try expectClean(testing.allocator,
        \\fn none<T>() -> Option(T) { return Option.none }
        \\fn main() -> i64 {
        \\    let x: Option(i64) = none()
        \\    return match x {
        \\        Option.some(n) => n,
        \\        Option.none => 0,
        \\    }
        \\}
    );
}

test "generic fn uses mixed argument and return-context inference" {
    try expectClean(testing.allocator,
        \\fn ok_as<T, E>(x: T) -> Result(T, E) { return Result.ok(x) }
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = ok_as(9)
        \\    return match r {
        \\        Result.ok(n) => n,
        \\        Result.err(_) => 0,
        \\    }
        \\}
    );
}

test "cannot infer generic fn type args without argument or return context" {
    try expectKinds(testing.allocator,
        \\fn none<T>() -> Option(T) { return Option.none }
        \\fn main() -> i64 {
        \\    let x = none()
        \\    return 0
        \\}
    , &.{.cannot_infer_fn_type_args});
}

test "generic fn contracts typecheck with type parameters" {
    try expectClean(testing.allocator,
        \\fn same<T>(x: T, y: T) -> T
        \\    requires x == y
        \\{
        \\    return x
        \\}
        \\fn main() -> i64 { return same(3, 3) }
    );
}

test "generic fn can call generic fn with caller-context substitution" {
    try expectClean(testing.allocator,
        \\fn id<T>(x: T) -> T { return x }
        \\fn wrap<T>(x: T) -> Option(T) {
        \\    return Option.some(id(x))
        \\}
        \\fn main() -> i64 {
        \\    let x = wrap(5)
        \\    return match x {
        \\        Option.some(n) => n,
        \\        Option.none => 0,
        \\    }
        \\}
    );
}

test "generic main is rejected with has_type_params reason" {
    var outcome = try checkSource(testing.allocator,
        \\fn main<T>() -> i64 { return 0 }
    );
    defer outcome.deinit();
    try testing.expectEqual(@as(usize, 1), outcome.check_result.type_errors.len);
    switch (outcome.check_result.type_errors[0]) {
        .main_signature_invalid => |x| try testing.expectEqual(squid.MainSignatureInvalidReason.has_type_params, x.reason),
        else => return error.TestUnexpectedResult,
    }
}

test "generic fn uses expected type to check deferred variant argument" {
    try expectClean(testing.allocator,
        \\fn id<T>(x: T) -> T { return x }
        \\fn main() -> i64 {
        \\    let x: Option(i64) = id(Option.none)
        \\    return match x {
        \\        Option.some(n) => n,
        \\        Option.none => 0,
        \\    }
        \\}
    );
}

test "generic fn reports mismatch when inferred type args conflict" {
    try expectKinds(testing.allocator,
        \\fn choose<T>(a: T, b: T) -> T { return a }
        \\fn main() -> i64 {
        \\    return choose(1, "two")
        \\}
    , &.{.type_mismatch});
}

// -----------------------------------------------------------------------------
// Section 7: strings
// -----------------------------------------------------------------------------

test "string literal binds and equality" {
    const source =
        \\fn main() -> i64 {
        \\    let s = "hello"
        \\    if s == "hello" { return 0 }
        \\    return 1
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "string equality across distinct literals" {
    const source =
        \\fn main() -> i64 {
        \\    if "a" == "b" { return 0 }
        \\    return 1
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "string with escapes typechecks" {
    const source =
        \\fn main() -> i64 {
        \\    let s = "a\nb"
        \\    if s == "a\nb" { return 0 }
        \\    return 1
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "allocator primitive type spelling typechecks" {
    const source =
        \\fn keep(a: allocator) -> i64 { return 1 }
        \\fn main() -> i64 { return keep(c_allocator()) }
    ;
    try expectClean(testing.allocator, source);
}

test "c_allocator return type can be passed through allocator params" {
    const source =
        \\fn id(a: allocator) -> allocator { return a }
        \\fn main() !alloc -> i64 {
        \\    let a = id(c_allocator())
        \\    let s = int_to_str(a, 7)
        \\    let n = str_len(s)
        \\    str_free(a, s)
        \\    return n
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "stdlib allocator arg uses normal parameter type checking" {
    const source =
        \\fn main() !alloc -> i64 {
        \\    let s = int_to_str(1, 2)
        \\    return str_len(s)
        \\}
    ;
    try expectKinds(testing.allocator, source, &.{.type_mismatch});
}

test "alloc effect propagates through user fn to stdlib allocator builtin" {
    const source =
        \\fn make(a: allocator) !alloc -> str {
        \\    return int_to_str(a, 42)
        \\}
        \\fn main() -> i64 {
        \\    let s = make(c_allocator())
        \\    return str_len(s)
        \\}
    ;
    try expectGatedEffectKinds(testing.allocator, source, &.{.missing_effect});
}

test "defer of typed stdlib cleanup call typechecks" {
    const source =
        \\fn main() !alloc -> i64 {
        \\    let a = c_allocator()
        \\    let s = str_concat(a, "a", "b")
        \\    defer str_free(a, s)
        \\    return str_len(s)
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "deferred call participates in integrated effect checking" {
    const source =
        \\fn main() -> i64 {
        \\    defer print("cleanup")
        \\    return 0
        \\}
    ;
    try expectGatedEffectKinds(testing.allocator, source, &.{.missing_effect});
}

// -----------------------------------------------------------------------------
// Section 8: effect-check still works post-typecheck (gated layer)
// -----------------------------------------------------------------------------

test "effect-check fires on fn missing !io" {
    const source =
        \\fn broken(a: i64) -> i64 {
        \\    print("hello")
        \\    return a
        \\}
        \\fn main() -> i64 { return broken(1) }
    ;
    try expectGatedEffectKinds(testing.allocator, source, &.{.missing_effect});
}

test "effect-check skipped when typecheck fails" {
    // Calls `print` with wrong arg type. Typecheck fails with type_mismatch;
    // effect-check does NOT run, so no missing_effect fires.
    const source =
        \\fn broken() -> i64 {
        \\    let _ = print(1)
        \\    return 0
        \\}
        \\fn main() -> i64 { return broken() }
    ;
    var outcome = try checkSource(testing.allocator, source);
    defer outcome.deinit();
    try testing.expect(outcome.check_result.type_errors.len > 0);
    try testing.expectEqual(@as(usize, 0), outcome.check_result.effect_errors.len);
}

// ============================================================================
// Phase 4.6 — contracts type-checking
// ============================================================================

test "contracts: clean requires + ensures with bool predicates typechecks" {
    try expectClean(testing.allocator,
        \\fn pos(n: i64) -> i64
        \\    requires n >= 0
        \\    ensures result >= 0
        \\{
        \\    return n
        \\}
        \\fn main() -> i64 { return pos(5) }
    );
}

test "contracts: predicate with i64 type → TYP_CONTRACT_NOT_BOOL" {
    try expectKinds(testing.allocator,
        \\fn bad(n: i64) -> i64
        \\    requires n + 1
        \\{
        \\    return n
        \\}
        \\fn main() -> i64 { return bad(5) }
    , &.{.contract_not_bool});
}

test "contracts: ensures with i64 result expression → TYP_CONTRACT_NOT_BOOL" {
    // `ensures result` — predicate is the i64 result, not a bool.
    try expectKinds(testing.allocator,
        \\fn bad() -> i64
        \\    ensures result
        \\{
        \\    return 0
        \\}
        \\fn main() -> i64 { return bad() }
    , &.{.contract_not_bool});
}

test "contracts: result in requires clause → TYP_RESULT_OUTSIDE_ENSURES" {
    try expectKinds(testing.allocator,
        \\fn bad() -> i64
        \\    requires result > 0
        \\{
        \\    return 0
        \\}
        \\fn main() -> i64 { return bad() }
    , &.{.result_outside_ensures});
}

test "contracts: predicate calls effectful fn (bool return) → TYP_CONTRACT_HAS_EFFECTS only" {
    // Helper has !io and returns bool — isolates the effects error from the
    // not-bool error. Without the bool return, `print(s)` (unit) would
    // trigger BOTH contract_has_effects AND contract_not_bool.
    try expectKinds(testing.allocator,
        \\fn check(s: str) !io -> bool {
        \\    print(s)
        \\    return true
        \\}
        \\fn bad(s: str) -> i64
        \\    requires check(s)
        \\{
        \\    return 0
        \\}
        \\fn main() -> i64 { return bad("hi") }
    , &.{.contract_has_effects});
}

test "contracts: predicate calls pure helper fn typechecks" {
    try expectClean(testing.allocator,
        \\fn is_valid(n: i64) -> bool { return n >= 0 }
        \\fn pos(n: i64) -> i64
        \\    requires is_valid(n)
        \\    ensures result >= 0
        \\{
        \\    return n
        \\}
        \\fn main() -> i64 { return pos(5) }
    );
}

test "contracts: ensures references param + result of correct types" {
    try expectClean(testing.allocator,
        \\fn checked_add(a: i64, b: i64) -> i64
        \\    requires a >= 0
        \\    requires b >= 0
        \\    ensures result == a + b
        \\{
        \\    return a + b
        \\}
        \\fn main() -> i64 { return checked_add(1, 2) }
    );
}

test "collections: Vec(i64) type annotation accepted" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let v: Vec(i64) = vec_new(c_allocator())
        \\    vec_free(v)
        \\    return 0
        \\}
    );
}

test "collections: HashMap(i64, str) type annotation accepted" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let m: HashMap(i64, str) = hashmap_new(c_allocator())
        \\    hashmap_free(m)
        \\    return 0
        \\}
    );
}

test "collections: HashMap(u64, str) type annotation accepted" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let m: HashMap(u64, str) = hashmap_new(c_allocator())
        \\    hashmap_insert(m, 1u, "one")
        \\    hashmap_free(m)
        \\    return 0
        \\}
    );
}

test "collections: HashMap(str, Vec(i64)) type annotation accepted" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let m: HashMap(str, Vec(i64)) = hashmap_new(c_allocator())
        \\    hashmap_free(m)
        \\    return 0
        \\}
    );
}

test "collections: HashMap(bool, i64) key rejected" {
    try expectKinds(testing.allocator,
        \\fn f() -> HashMap(bool, i64) { return hashmap_new(c_allocator()) }
        \\fn main() -> i64 { return 0 }
    , &.{.hashmap_unsupported_key});
}

test "collections: HashMap(f64, str) key rejected" {
    try expectKinds(testing.allocator,
        \\fn f() -> HashMap(f64, str) { return hashmap_new(c_allocator()) }
        \\fn main() -> i64 { return 0 }
    , &.{.hashmap_unsupported_key});
}

test "collections: HashMap(unit, i64) key rejected" {
    try expectKinds(testing.allocator,
        \\fn f() -> HashMap(unit, i64) { return hashmap_new(c_allocator()) }
        \\fn main() -> i64 { return 0 }
    , &.{.hashmap_unsupported_key});
}

test "collections: HashMap(Vec(i64), i64) key rejected" {
    try expectKinds(testing.allocator,
        \\fn f() -> HashMap(Vec(i64), i64) { return hashmap_new(c_allocator()) }
        \\fn main() -> i64 { return 0 }
    , &.{.hashmap_unsupported_key});
}

test "collections: generic HashMap key deferred until supported instantiation" {
    try expectClean(testing.allocator,
        \\fn make<K>(a: allocator) !alloc -> HashMap(K, i64) {
        \\    return hashmap_new(a)
        \\}
        \\fn main() !alloc -> i64 {
        \\    let m: HashMap(str, i64) = make(c_allocator())
        \\    hashmap_free(m)
        \\    return 0
        \\}
    );
}

test "collections: generic HashMap key rejects unsupported instantiation" {
    try expectKinds(testing.allocator,
        \\fn use<K>(a: allocator, key: K) !alloc -> i64 {
        \\    let m: HashMap(K, i64) = hashmap_new(a)
        \\    hashmap_free(m)
        \\    return 0
        \\}
        \\fn main() !alloc -> i64 {
        \\    return use(c_allocator(), true)
        \\}
    , &.{.hashmap_unsupported_key});
}

test "traits: constrained generic accepts stdlib Hash and Eq impls" {
    try expectClean(testing.allocator,
        \\fn hash_if_equal<T: Hash + Eq>(x: T, y: T) -> i64 {
        \\    if Eq::eq(x, y) {
        \\        return Hash::hash(x)
        \\    }
        \\    return 0
        \\}
        \\fn main() -> i64 {
        \\    return hash_if_equal(7, 7)
        \\}
    );
}

test "traits: constrained generic accepts stdlib u64 Hash and Eq impls" {
    try expectClean(testing.allocator,
        \\fn hash_if_equal<T: Hash + Eq>(x: T, y: T) -> i64 {
        \\    if Eq::eq(x, y) {
        \\        return Hash::hash(x)
        \\    }
        \\    return 0
        \\}
        \\fn main() -> i64 {
        \\    return hash_if_equal(7u, 7u)
        \\}
    );
}

test "traits: missing constraint impl rejects generic instantiation" {
    try expectKinds(testing.allocator,
        \\fn hash_one<T: Hash>(x: T) -> i64 {
        \\    return Hash::hash(x)
        \\}
        \\fn main() -> i64 {
        \\    return hash_one(true)
        \\}
    , &.{.trait_constraint_not_satisfied});
}

test "traits: f64 does not satisfy Eq constraint" {
    try expectKinds(testing.allocator,
        \\fn same<T: Eq>(x: T, y: T) -> bool {
        \\    return Eq::eq(x, y)
        \\}
        \\fn main() -> i64 {
        \\    if same(1.0, 1.0) { return 1 }
        \\    return 0
        \\}
    , &.{.trait_constraint_not_satisfied});
}

test "traits: UFCS and unqualified trait calls typecheck" {
    try expectClean(testing.allocator,
        \\fn via_ufcs() -> i64 {
        \\    return Hash::hash(7)
        \\}
        \\fn via_unqualified() -> i64 {
        \\    return hash(7)
        \\}
        \\fn main() -> i64 {
        \\    return via_ufcs() + via_unqualified()
        \\}
    );
}

test "traits: UFCS bypasses unqualified ambiguity" {
    try expectClean(testing.allocator,
        \\trait A {
        \\    fn go(self: Self) -> i64
        \\}
        \\trait B {
        \\    fn go(self: Self) -> i64
        \\}
        \\impl A for i64 {
        \\    fn go(self: Self) -> i64 {
        \\        return 1
        \\    }
        \\}
        \\impl B for i64 {
        \\    fn go(self: Self) -> i64 {
        \\        return 2
        \\    }
        \\}
        \\fn main() -> i64 {
        \\    return A::go(1) + B::go(1)
        \\}
    );
}

test "traits: top-level function wins before trait method lookup" {
    try expectClean(testing.allocator,
        \\trait LocalHash {
        \\    fn hash(self: Self) -> i64
        \\}
        \\impl LocalHash for i64 {
        \\    fn hash(self: Self) -> i64 {
        \\        return 1
        \\    }
        \\}
        \\fn hash(x: i64) -> i64 {
        \\    return x + 1
        \\}
        \\fn main() -> i64 {
        \\    return hash(41)
        \\}
    );
}

test "traits: direct unconstrained bool trait call is rejected" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    return hash(true)
        \\}
    , &.{.trait_constraint_not_satisfied});
}

test "traits: unqualified duplicate method names are ambiguous" {
    try expectKinds(testing.allocator,
        \\trait A {
        \\    fn go(self: Self) -> i64
        \\}
        \\trait B {
        \\    fn go(self: Self) -> i64
        \\}
        \\impl A for i64 {
        \\    fn go(self: Self) -> i64 {
        \\        return 1
        \\    }
        \\}
        \\impl B for i64 {
        \\    fn go(self: Self) -> i64 {
        \\        return 2
        \\    }
        \\}
        \\fn main() -> i64 {
        \\    return go(1)
        \\}
    , &.{.trait_method_ambiguous});
}

test "traits: user Hash and Eq impls do not extend HashMap key set" {
    try expectKinds(testing.allocator,
        \\enum Key { only }
        \\impl Hash for Key {
        \\    fn hash(self: Self) -> i64 {
        \\        return 1
        \\    }
        \\}
        \\impl Eq for Key {
        \\    fn eq(self: Self, other: Self) -> bool {
        \\        return self == other
        \\    }
        \\}
        \\fn main() !alloc -> i64 {
        \\    let m: HashMap(Key, i64) = hashmap_new(c_allocator())
        \\    hashmap_free(m)
        \\    return 0
        \\}
    , &.{.hashmap_unsupported_key});
}

test "traits: impl return type must match trait method" {
    try expectKinds(testing.allocator,
        \\trait WantsI64 {
        \\    fn value(self: Self) -> i64
        \\}
        \\impl WantsI64 for i64 {
        \\    fn value(self: Self) -> bool {
        \\        return true
        \\    }
        \\}
        \\fn main() -> i64 {
        \\    return 0
        \\}
    , &.{.type_mismatch});
}

test "traits: impl parameter types must match trait method" {
    try expectKinds(testing.allocator,
        \\trait Same {
        \\    fn same(self: Self, other: Self) -> bool
        \\}
        \\impl Same for i64 {
        \\    fn same(self: Self, other: bool) -> bool {
        \\        return other
        \\    }
        \\}
        \\fn main() -> i64 {
        \\    return 0
        \\}
    , &.{.type_mismatch});
}

test "traits: impl method effects must match trait signature" {
    try expectKinds(testing.allocator,
        \\trait NeedsIo {
        \\    fn value(self: Self) !io -> i64
        \\}
        \\impl NeedsIo for i64 {
        \\    fn value(self: Self) -> i64 {
        \\        return self
        \\    }
        \\}
        \\fn main() -> i64 {
        \\    return 0
        \\}
    , &.{.type_mismatch});
}

test "traits: trait call effects are checked at call site" {
    try expectGatedEffectKinds(testing.allocator,
        \\trait Printer {
        \\    fn write(self: Self) !io -> unit
        \\}
        \\impl Printer for i64 {
        \\    fn write(self: Self) !io -> unit {
        \\        print("x")
        \\    }
        \\}
        \\fn main() -> i64 {
        \\    write(1)
        \\    return 0
        \\}
    , &.{.missing_effect});
}

test "collections: nested Vec(Option(i64)) accepted" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let v: Vec(Option(i64)) = vec_new(c_allocator())
        \\    vec_free(v)
        \\    return 0
        \\}
    );
}

test "collections: vec_new needs return-context inference" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let v = vec_new(c_allocator())
        \\    return 0
        \\}
    , &.{.cannot_infer_fn_type_args});
}

test "collections: vec_push infers element type from handle" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let v: Vec(i64) = vec_new(c_allocator())
        \\    vec_push(v, 42)
        \\    vec_free(v)
        \\    return 0
        \\}
    );
}

test "collections: vec_push rejects wrong element type" {
    try expectKinds(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let v: Vec(i64) = vec_new(c_allocator())
        \\    vec_push(v, true)
        \\    return 0
        \\}
    , &.{.type_mismatch});
}

test "collections: vec_get returns Option(T)" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let v: Vec(i64) = vec_new(c_allocator())
        \\    let x: Option(i64) = vec_get(v, 0)
        \\    vec_free(v)
        \\    return option_unwrap_or(x, 0)
        \\}
    );
}

test "collections: hashmap_new needs return-context inference" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let m = hashmap_new(c_allocator())
        \\    return 0
        \\}
    , &.{.cannot_infer_fn_type_args});
}

test "collections: hashmap_insert infers key and value from handle" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let m: HashMap(str, i64) = hashmap_new(c_allocator())
        \\    hashmap_insert(m, "x", 1)
        \\    hashmap_free(m)
        \\    return 0
        \\}
    );
}

test "collections: hashmap_insert rejects wrong key type" {
    try expectKinds(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let m: HashMap(str, i64) = hashmap_new(c_allocator())
        \\    hashmap_insert(m, 1, 1)
        \\    return 0
        \\}
    , &.{.type_mismatch});
}

test "collections: hashmap_get returns Option(V)" {
    try expectClean(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    let m: HashMap(str, i64) = hashmap_new(c_allocator())
        \\    let x: Option(i64) = hashmap_get(m, "x")
        \\    hashmap_free(m)
        \\    return option_unwrap_or(x, 0)
        \\}
    );
}

test "collections: Vec is reserved by stdlib" {
    try expectKinds(testing.allocator,
        \\enum Vec { x }
        \\fn main() -> i64 { return 0 }
    , &.{.decl_redeclared});
}

test "collections: HashMap is reserved by stdlib" {
    try expectKinds(testing.allocator,
        \\fn HashMap() -> i64 { return 0 }
        \\fn main() -> i64 { return 0 }
    , &.{.decl_redeclared});
}

test "stdlib: NumError is reserved by stdlib" {
    const source =
        \\enum NumError { invalid_format }
        \\fn main() -> i64 { return 0 }
    ;
    var outcome = try checkSource(testing.allocator, source);
    defer outcome.deinit();
    try testing.expectEqual(@as(usize, 1), outcome.check_result.type_errors.len);
    switch (outcome.check_result.type_errors[0]) {
        .decl_redeclared => |x| {
            try testing.expect(x.reserved_by_stdlib);
            try testing.expectEqualStrings("NumError", sliceSpan(source, x.second_name_span));
        },
        else => return error.TestUnexpectedResult,
    }
}

test "collections: equality on Vec is rejected" {
    try expectKinds(testing.allocator,
        \\fn same(v: Vec(i64), w: Vec(i64)) -> bool {
        \\    return v == w
        \\}
        \\fn main() -> i64 { return 0 }
    , &.{.eq_unsupported_collection});
}

test "collections: equality on nested Option(Vec) is rejected" {
    try expectKinds(testing.allocator,
        \\fn same(v: Option(Vec(i64)), w: Option(Vec(i64))) -> bool {
        \\    return v == w
        \\}
        \\fn main() -> i64 { return 0 }
    , &.{.eq_unsupported_collection});
}

test "collections: enum-owned deferred HashMap key rejects Box(bool)" {
    try expectKinds(testing.allocator,
        \\enum Box(K) { wrap(HashMap(K, i64)) }
        \\fn use(x: Box(bool)) -> i64 { return 0 }
        \\fn main() -> i64 { return 0 }
    , &.{.hashmap_unsupported_key});
}

test "collections: recursive enum collection equality walk is cycle-safe" {
    try expectKinds(testing.allocator,
        \\enum Tree(T) { leaf, node(Tree(T)), boxed(Vec(T)) }
        \\fn same(a: Option(Tree(i64)), b: Option(Tree(i64))) -> bool {
        \\    return a == b
        \\}
        \\fn main() -> i64 { return 0 }
    , &.{.eq_unsupported_collection});
}

test "imports: cross-file fn call typechecks with correct arguments" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return add(20, 22) }\n" },
        .{ .path = "lib.sq", .source = "fn add(a: i64, b: i64) -> i64 { return a + b }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectGraphClean(allocator, &graph);
}

test "imports: Result payload may be enum declared in imported file" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 {\n    let r: Result(Status, FsError) = Result.ok(Status.ready)\n    if result_is_ok(r) { return 1 }\n    return 0\n}\n" },
        .{ .path = "lib.sq", .source = "enum Status { ready, blocked }\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    try expectGraphClean(allocator, &graph);
}

test "imports: HashMap key validation fixpoint follows imported generic fn instantiations" {
    const allocator = testing.allocator;

    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var path_buf: [1024]u8 = undefined;
        var graph = try parseFixtureGraph(allocator, &tmp, &.{
            .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() !alloc -> i64 {\n    let m = box_keyed(c_allocator(), \"k\")\n    hashmap_free(m)\n    return 0\n}\n" },
            .{ .path = "lib.sq", .source = "fn box_keyed<K>(a: allocator, key: K) !alloc -> HashMap(K, i64) {\n    let m: HashMap(K, i64) = hashmap_new(a)\n    hashmap_insert(m, key, 1)\n    return m\n}\n" },
        }, "main.sq", &path_buf);
        defer graph.deinit();
        try expectGraphClean(allocator, &graph);
    }

    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var path_buf: [1024]u8 = undefined;
        var graph = try parseFixtureGraph(allocator, &tmp, &.{
            .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() !alloc -> i64 {\n    let v: Vec(i64) = vec_new(c_allocator())\n    let m = box_keyed(c_allocator(), v)\n    hashmap_free(m)\n    vec_free(v)\n    return 0\n}\n" },
            .{ .path = "lib.sq", .source = "fn box_keyed<K>(a: allocator, key: K) !alloc -> HashMap(K, i64) {\n    let m: HashMap(K, i64) = hashmap_new(a)\n    hashmap_insert(m, key, 1)\n    return m\n}\n" },
        }, "main.sq", &path_buf);
        defer graph.deinit();
        var checked = try checkFixtureGraph(allocator, &graph);
        defer checked.deinit();

        try testing.expectEqual(@as(usize, 1), checked.check_result.type_errors.len);
        const err = checked.check_result.type_errors[0];
        switch (err) {
            .hashmap_unsupported_key => |x| {
                const site_span = x.site_span orelse return error.MissingInstantiationSiteSpan;
                try testing.expectEqual(@as(squid.FileId, 0), site_span.file);
            },
            else => return error.UnexpectedTypeError,
        }
    }
}

test "closures: zero-capture lambda unifies with fn type and calls locally" {
    try expectClean(testing.allocator,
        \\fn main() -> i64 {
        \\    let inc: fn(i64) -> i64 = |x: i64| x + 1
        \\    return inc(41)
        \\}
    );
}

test "closures: capture without enclosing allocator is rejected" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let base = 40
        \\    let add: fn(i64) -> i64 = |x: i64| x + base
        \\    return add(2)
        \\}
    , &.{.lambda_needs_allocator});
}

test "closures: capturing lambda construction requires alloc effect" {
    try expectGatedEffectKinds(testing.allocator,
        \\fn run(a: allocator) -> i64 {
        \\    let base = 40
        \\    let add: fn(i64) -> i64 = |x: i64| x + base
        \\    return add(2)
        \\}
        \\fn main() -> i64 { return run(c_allocator()) }
    , &.{.missing_effect});
}

test "closures: closure call propagates callback effects" {
    try expectGatedEffectKinds(testing.allocator,
        \\fn loud() !io -> i64 {
        \\    print("x")
        \\    return 1
        \\}
        \\fn main() -> i64 {
        \\    let f: fn() -> i64 !io = || loud()
        \\    return f()
        \\}
    , &.{.missing_effect});
}

test "closures: stdlib helpers accept effect-polymorphic callbacks when caller declares effects" {
    try expectClean(testing.allocator,
        \\fn loud(x: i64) !io -> i64 {
        \\    print("x")
        \\    return x
        \\}
        \\fn main() !io -> i64 {
        \\    let opt: Option(i64) = Option.some(1)
        \\    let mapped: Option(i64) = option_map(opt, |x: i64| loud(x))
        \\    return option_unwrap_or(mapped, 0)
        \\}
    );
}

test "closures: pure effect-polymorphic vec_map still propagates helper alloc" {
    try expectGatedMissingEffects(testing.allocator,
        \\fn run(a: allocator, v: Vec(i64)) -> i64 {
        \\    let mapped = vec_map(a, v, |x: i64| x + 1)
        \\    return vec_len(mapped)
        \\}
        \\fn main() -> i64 {
        \\    return 0
        \\}
    , &.{.alloc});
}

test "closures: vec_each propagates callback io and alloc effects" {
    try expectGatedMissingEffects(testing.allocator,
        \\fn run(a: allocator, v: Vec(i64)) -> unit {
        \\    vec_each(v, |x: i64| print(int_to_str(a, x)))
        \\}
        \\fn main() -> i64 {
        \\    return 0
        \\}
    , &.{ .alloc, .io, .alloc });
}

test "closures: nested fs callback effects propagate through vec_map" {
    try expectGatedMissingEffects(testing.allocator,
        \\fn run(a: allocator, v: Vec(i64)) -> Vec(str) {
        \\    return vec_map(a, v, |x: i64| match read_file(a, "x") {
        \\        Result.ok(s) => s,
        \\        Result.err(_) => "",
        \\    })
        \\}
        \\fn main() -> i64 {
        \\    return 0
        \\}
    , &.{ .alloc, .fs, .alloc });
}

test "closures: effect-polymorphic fn type diagnostics do not print marker syntax" {
    var outcome = try checkSource(testing.allocator,
        \\fn loud(x: i64) !io -> i64 {
        \\    print("x")
        \\    return x
        \\}
        \\fn main() !io -> i64 {
        \\    let opt: Option(i64) = Option.some(1)
        \\    let mapped: Option(str) = option_map(opt, |x: i64| loud(x))
        \\    return 0
        \\}
    );
    defer outcome.deinit();

    try testing.expectEqual(@as(usize, 1), outcome.check_result.type_errors.len);
    const err = outcome.check_result.type_errors[0];
    switch (err) {
        .type_mismatch => |payload| {
            const expected = try formatTypeAlloc(testing.allocator, payload.expected, &outcome.parse_result.module);
            defer testing.allocator.free(expected);
            const actual = try formatTypeAlloc(testing.allocator, payload.actual, &outcome.parse_result.module);
            defer testing.allocator.free(actual);
            try testing.expectEqualStrings("fn(i64) -> str", expected);
            try testing.expectEqualStrings("fn(i64) -> i64 !io", actual);
            try testing.expect(std.mem.indexOf(u8, expected, "!*") == null);
            try testing.expect(std.mem.indexOf(u8, actual, "!*") == null);
        },
        else => return error.UnexpectedTypeError,
    }
}

test "closures: closure_free accepts only fn-typed values" {
    try expectKinds(testing.allocator,
        \\fn main() !alloc -> i64 {
        \\    closure_free(c_allocator(), 1)
        \\    return 0
        \\}
    , &.{.type_mismatch});
}

test "closures: transitive allocator capture through three-deep nested lambdas typechecks" {
    try expectClean(testing.allocator,
        \\fn run(a: allocator) !alloc -> i64 {
        \\    let f = |x: i64| {
        \\        |y: i64| {
        \\            |z: i64| x + y + z
        \\        }
        \\    }
        \\    let g = f(10)
        \\    let h = g(20)
        \\    let out = h(12)
        \\    closure_free(a, h)
        \\    closure_free(a, g)
        \\    closure_free(a, f)
        \\    return out
        \\}
        \\fn main() !alloc -> i64 {
        \\    return run(c_allocator())
        \\}
    );
}

test "same-block let shadowing is rejected" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = 1
        \\    let x = 2
        \\    return x
        \\}
    , &.{.shadowed_binding});
}

test "cross-block let shadowing is allowed" {
    try expectClean(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = 1
        \\    if true {
        \\        let x = 2
        \\        return x
        \\    }
        \\    return x
        \\}
    );
}

test "underscore bindings are exempt from shadowing and unused checks" {
    try expectClean(testing.allocator,
        \\fn main() -> i64 {
        \\    let _ = 1
        \\    let _ = 2
        \\    return 0
        \\}
    );
}

test "match-arm duplicate pattern binding is rejected within one arm" {
    try expectKinds(testing.allocator,
        \\enum Pair { both(i64, i64) }
        \\fn main() -> i64 {
        \\    let p = Pair.both(1, 2)
        \\    return match p {
        \\        Pair.both(x, x) => x,
        \\    }
        \\}
    , &.{.shadowed_binding});
}

test "match-arm pattern may shadow outer binding" {
    try expectClean(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = 1
        \\    let opt: Option(i64) = Option.some(2)
        \\    return match opt {
        \\        Option.some(x) => x,
        \\        Option.none => x,
        \\    }
        \\}
    );
}

test "lambda block body rejects same-block shadowing" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let f: fn(i64) -> i64 = |n: i64| {
        \\        let x = n
        \\        let x = n + 1
        \\        x
        \\    }
        \\    return f(1)
        \\}
    , &.{.shadowed_binding});
}

test "unused let binding is rejected" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let unused_var = 5
        \\    return 0
        \\}
    , &.{.unused_binding});
}

test "read let binding is accepted" {
    try expectClean(testing.allocator,
        \\fn main() -> i64 {
        \\    let used_var = 5
        \\    return used_var
        \\}
    );
}

test "unused let inside nested block is rejected" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    if true {
        \\        let inner_unused = 5
        \\    }
        \\    return 0
        \\}
    , &.{.unused_binding});
}

test "assignment target does not count as a read for unused let" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let x = 1
        \\    x = 2
        \\    return 0
        \\}
    , &.{.unused_binding});
}

test "closure-valued let callee counts as a read" {
    try expectClean(testing.allocator,
        \\fn main() -> i64 {
        \\    let f: fn(i64) -> i64 = |n: i64| n
        \\    return f(3)
        \\}
    );
}

test "cond_must_be_bool remains strict for integer conditions" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    if 5 {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.cond_must_be_bool});
}

test "extern FFI pointer builtins typecheck" {
    try expectClean(testing.allocator,
        \\fn main() -> i64 {
        \\    let p = null_ptr()
        \\    if ptr_is_null(p) {
        \\        if ptr_eq(p, null_ptr()) {
        \\            return 42
        \\        }
        \\    }
        \\    return 0
        \\}
    );
}

test "extern FFI rejects non-marshalable Vec parameter" {
    try expectKinds(testing.allocator,
        \\extern fn bad(v: Vec(i64)) -> unit !ffi from "c"
        \\fn main() -> i64 { return 0 }
    , &.{.ffi_type_not_marshalable});
}

test "extern FFI rejects unit parameter" {
    try expectKinds(testing.allocator,
        \\extern fn bad(x: unit) -> unit !ffi from "c"
        \\fn main() -> i64 { return 0 }
    , &.{.ffi_type_not_marshalable});
}

test "extern FFI rejects str return" {
    try expectKinds(testing.allocator,
        \\extern fn bad() -> str !ffi from "c"
        \\fn main() -> i64 { return 0 }
    , &.{.ffi_type_not_marshalable});
}

test "ptr equality must use pointer builtins" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let p = null_ptr()
        \\    if p == p {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "enum carrying ptr cannot use equality" {
    try expectKinds(testing.allocator,
        \\enum Handle {
        \\    Some(ptr),
        \\}
        \\fn main() -> i64 {
        \\    let p = Handle.Some(null_ptr())
        \\    if p == p {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "generic equality rejects ptr instantiation in body at call site" {
    try expectKinds(testing.allocator,
        \\fn same<T>(x: T, y: T) -> bool {
        \\    return x == y
        \\}
        \\fn main() -> i64 {
        \\    let p = null_ptr()
        \\    if same(p, p) {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "generic equality rejects ptr instantiation in requires at call site" {
    try expectKinds(testing.allocator,
        \\fn same<T>(x: T, y: T) -> T
        \\    requires x == y
        \\{
        \\    return x
        \\}
        \\fn main() -> i64 {
        \\    let p = null_ptr()
        \\    let q = same(p, p)
        \\    if ptr_is_null(q) {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "HashMap rejects ptr key" {
    try expectKinds(testing.allocator,
        \\fn main() -> i64 {
        \\    let m: HashMap(ptr, i64) = hashmap_new(c_allocator())
        \\    return hashmap_len(m)
        \\}
    , &.{.hashmap_unsupported_key});
}

test "extern FFI rejects expanded non-marshalable parameter matrix" {
    const cases = [_][]const u8{
        \\extern fn bad(v: HashMap(i64, i64)) -> unit !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
        \\extern fn bad(v: Option(i64)) -> unit !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
        \\extern fn bad(v: Result(i64, FsError)) -> unit !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
        \\enum Color {
        \\    red,
        \\}
        \\extern fn bad(v: Color) -> unit !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
        \\extern fn bad(v: fn(i64) -> i64) -> unit !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
    };
    for (cases) |source| {
        try expectKinds(testing.allocator, source, &.{.ffi_type_not_marshalable});
    }
}

test "extern FFI rejects expanded non-marshalable return matrix" {
    const cases = [_][]const u8{
        \\extern fn bad() -> Vec(i64) !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
        \\extern fn bad() -> HashMap(i64, i64) !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
        \\enum Color {
        \\    red,
        \\}
        \\extern fn bad() -> Color !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
        \\extern fn bad() -> Option(i64) !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
        \\extern fn bad() -> Result(i64, FsError) !ffi from "c"
        \\fn main() -> i64 { return 0 }
        ,
    };
    for (cases) |source| {
        try expectKinds(testing.allocator, source, &.{.ffi_type_not_marshalable});
    }
}

test "generic equality rejects ptr instantiation with not-equals in body" {
    try expectKinds(testing.allocator,
        \\fn different<T>(x: T, y: T) -> bool {
        \\    return x != y
        \\}
        \\fn main() -> i64 {
        \\    let p = null_ptr()
        \\    if different(p, p) {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "generic equality rejects ptr instantiation in ensures at call site" {
    try expectKinds(testing.allocator,
        \\fn same<T>(x: T, y: T) -> T
        \\    ensures x == y
        \\{
        \\    return x
        \\}
        \\fn main() -> i64 {
        \\    let p = null_ptr()
        \\    let q = same(p, p)
        \\    if ptr_is_null(q) {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "generic equality rejects Option(ptr) instantiation" {
    try expectKinds(testing.allocator,
        \\fn same_opt<T>(x: Option(T), y: Option(T)) -> bool {
        \\    return x == y
        \\}
        \\fn main() -> i64 {
        \\    let p: Option(ptr) = Option.some(null_ptr())
        \\    if same_opt(p, p) {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "generic equality rejects ptr-bearing enum payload instantiation" {
    try expectKinds(testing.allocator,
        \\enum Box(T) {
        \\    some(T),
        \\}
        \\fn same<T>(x: T, y: T) -> bool {
        \\    return x == y
        \\}
        \\fn main() -> i64 {
        \\    let p: Box(ptr) = Box.some(null_ptr())
        \\    if same(p, p) {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "generic ptr equality propagates through nested generic call" {
    try expectKinds(testing.allocator,
        \\fn same<T>(x: T, y: T) -> bool {
        \\    return x == y
        \\}
        \\fn wrap<U>(x: U, y: U) -> bool {
        \\    return same(x, y)
        \\}
        \\fn main() -> i64 {
        \\    let p = null_ptr()
        \\    if wrap(p, p) {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    , &.{.eq_unsupported_type});
}

test "generic ptr passthrough without equality stays valid" {
    try expectClean(testing.allocator,
        \\fn id<T>(x: T) -> T {
        \\    return x
        \\}
        \\fn main() -> i64 {
        \\    let p = id(null_ptr())
        \\    if ptr_is_null(p) {
        \\        return 42
        \\    }
        \\    return 0
        \\}
    );
}

test "generic ptr equality diagnostic carries operator and call spans" {
    const source =
        \\fn same<T>(x: T, y: T) -> bool {
        \\    return x == y
        \\}
        \\fn main() -> i64 {
        \\    let p = null_ptr()
        \\    if same(p, p) {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    ;
    var outcome = try checkSource(testing.allocator, source);
    defer outcome.deinit();
    try testing.expectEqual(@as(usize, 1), outcome.check_result.type_errors.len);
    switch (outcome.check_result.type_errors[0]) {
        .eq_unsupported_type => |err| {
            try testing.expectEqualStrings("==", sliceSpan(source, err.span));
            const call_span = err.call_span orelse return error.MissingCallSpan;
            try testing.expectEqualStrings("same(p, p)", sliceSpan(source, call_span));
        },
        else => return error.UnexpectedTypeError,
    }
}
