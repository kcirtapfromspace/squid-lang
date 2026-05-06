//! Phase 4.5 Round 4 formatter test suite.
//!
//! Three layers:
//!   1. Per-construct unit tests — small canonical-input/canonical-output
//!      pairs that lock the printer's fixed shape per AST node.
//!   2. Comment-preservation tests — each corpus fixture under
//!      `tests/cases/fmt-valid/` is asserted to round-trip byte-for-byte through
//!      fmt (each fixture is itself canonical). The list is enumerated
//!      explicitly so test failures are localized to a named fixture.
//!   3. Idempotency property — for every `.sq` under `examples/` and
//!      `tests/cases/fmt-valid/`, fmt(fmt(s)) == fmt(s). Implemented as a true
//!      directory walk so future fixtures are automatically covered.
//!
//! `@embedFile` can only reach files inside the test module's package
//! (`tests/`). Examples live at `examples/` (one level up), so the
//! idempotency walk loads them at runtime via the `SQUID_ROOT` env var
//! that `build.zig` injects.

const std = @import("std");
const testing = std.testing;
const squid = @import("squid");
const formatter = @import("formatter");

// ============================================================================
// Helpers
// ============================================================================

fn formatToOwned(allocator: std.mem.Allocator, source: []const u8) ![]u8 {
    var lex_result = try squid.tokenize(allocator, source);
    defer lex_result.deinit(allocator);
    if (lex_result.errors.len > 0) return error.LexFailed;

    var parse_result = try squid.parse(allocator, source, lex_result.tokens);
    defer parse_result.deinit();
    if (parse_result.errors.len > 0) return error.ParseFailed;

    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();
    try formatter.format(allocator, source, lex_result.comments, &parse_result.module, &aw.writer);
    return aw.toOwnedSlice();
}

fn expectFormat(input: []const u8, expected: []const u8) !void {
    const out = try formatToOwned(testing.allocator, input);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(expected, out);
}

fn expectIdempotent(label: []const u8, source: []const u8) !void {
    const allocator = testing.allocator;
    const once = formatToOwned(allocator, source) catch |err| {
        std.debug.print("\n[idempotency] first format failed on {s}: {t}\n", .{ label, err });
        return err;
    };
    defer allocator.free(once);

    const twice = formatToOwned(allocator, once) catch |err| {
        std.debug.print("\n[idempotency] second format failed on {s}: {t}\n", .{ label, err });
        return err;
    };
    defer allocator.free(twice);

    testing.expectEqualStrings(once, twice) catch |err| {
        std.debug.print("\n[idempotency] mismatch on {s}\n", .{label});
        return err;
    };
}

fn projectRoot() []const u8 {
    return testing.environ.getPosix("SQUID_ROOT") orelse ".";
}

fn readProjectFile(allocator: std.mem.Allocator, rel_path: []const u8) ![]u8 {
    const root = projectRoot();
    const joined = try std.fs.path.join(allocator, &.{ root, rel_path });
    defer allocator.free(joined);
    return std.Io.Dir.cwd().readFileAlloc(testing.io, joined, allocator, .limited(1 << 20));
}

fn squidcBinary() []const u8 {
    return testing.environ.getPosix("SQUIDC_BIN") orelse "zig-out/bin/squidc";
}

const Outcome = struct {
    stdout: []u8,
    stderr: []u8,
    exit: u8,

    fn deinit(self: *Outcome, allocator: std.mem.Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
};

fn runArgv(allocator: std.mem.Allocator, argv: []const []const u8) !Outcome {
    const result = try std.process.run(allocator, testing.io, .{
        .argv = argv,
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });
    return .{
        .stdout = result.stdout,
        .stderr = result.stderr,
        .exit = switch (result.term) {
            .exited => |code| code,
            else => 255,
        },
    };
}

fn parseSexprForSource(allocator: std.mem.Allocator, label: []const u8, source: []const u8) ![]u8 {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "source.sq", .data = source });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "source.sq", &path_buf);
    const path = path_buf[0..path_len];

    var outcome = try runArgv(allocator, &.{ squidcBinary(), "parse", path });
    errdefer outcome.deinit(allocator);
    if (outcome.exit != 0) {
        std.debug.print("parse failed for {s}: stderr={s}\n", .{ label, outcome.stderr });
        return error.ParseFailed;
    }
    try testing.expectEqualStrings("", outcome.stderr);
    allocator.free(outcome.stderr);
    return outcome.stdout;
}

// Walk every `.sq` file under `<root>/<rel_dir>` and run `op` on it.
// `rel_dir` is relative to `SQUID_ROOT`. The test fails if the directory
// can't be opened (catches build-wiring regressions where SQUID_ROOT is
// unset or wrong).
fn forEachSqFile(
    allocator: std.mem.Allocator,
    rel_dir: []const u8,
    op: *const fn ([]const u8, []const u8) anyerror!void,
) !void {
    const root = projectRoot();
    const dir_path = try std.fs.path.join(allocator, &.{ root, rel_dir });
    defer allocator.free(dir_path);

    var dir = try std.Io.Dir.cwd().openDir(testing.io, dir_path, .{ .iterate = true });
    defer dir.close(testing.io);

    var iter = dir.iterate();
    while (try iter.next(testing.io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".sq")) continue;

        const rel = try std.fs.path.join(allocator, &.{ rel_dir, entry.name });
        defer allocator.free(rel);

        const source = try readProjectFile(allocator, rel);
        defer allocator.free(source);

        try op(rel, source);
    }
}

// ============================================================================
// Per-construct unit tests
// ============================================================================

test "import decl: basic" {
    try expectFormat(
        "import \"./lib\"\n",
        "import \"./lib\"\n",
    );
}

test "traits: declarations and UFCS format canonically" {
    try expectFormat(
        "trait Hashable{fn hash<T:Hash+Eq>(self:Self)->i64}\nimpl Hashable for i64{fn hash(self:Self)->i64{return Hashable::hash(self)}}\n",
        "trait Hashable {\n    fn hash<T: Hash + Eq>(self: Self) -> i64\n}\n\nimpl Hashable for i64 {\n    fn hash(self: Self) -> i64 {\n        return Hashable::hash(self)\n    }\n}\n",
    );
}

test "import decl: multiple imports stay at top" {
    try expectFormat(
        "import \"./a\"\nimport \"../b.sq\"\n",
        "import \"./a\"\nimport \"../b.sq\"\n",
    );
}

test "import decl: blank line separates imports from fn decls" {
    try expectFormat(
        "import \"./lib\"\nfn main() -> i64 { return 0 }\n",
        "import \"./lib\"\n\nfn main() -> i64 {\n    return 0\n}\n",
    );
}

test "fn decl: no params, single return" {
    try expectFormat(
        "fn main() -> i64 { return 0 }\n",
        "fn main() -> i64 {\n    return 0\n}\n",
    );
}

test "fn decl: two params, compact input expands" {
    try expectFormat(
        "fn add(a:i64,b:i64)->i64{return a+b}\n",
        "fn add(a: i64, b: i64) -> i64 {\n    return a + b\n}\n",
    );
}

test "fn decl: generic type params print before value params" {
    try expectFormat(
        "fn id<T>(x:T)->T{return x}\n",
        "fn id<T>(x: T) -> T {\n    return x\n}\n",
    );
}

test "fn decl: generic type params with comments print vertically" {
    try expectFormat(
        "fn pair<\n// first\nT,\nU,\n>(x:T,y:U)->T{return x}\n",
        "fn pair<\n    // first\n    T,\n    U,\n>(x: T, y: U) -> T {\n    return x\n}\n",
    );
}

test "fn decl: single effect emits with one space before !" {
    try expectFormat(
        "fn say(message: str) !io -> unit { print(message) }\n",
        "fn say(message: str) !io -> unit {\n    print(message)\n}\n",
    );
}

test "fn decl: multiple effects keep relative order, single space each" {
    try expectFormat(
        "fn say(message: str) !alloc !io -> unit { print(str_concat(c_allocator(), message, \"!\")) }\n",
        "fn say(message: str) !alloc !io -> unit {\n    print(str_concat(c_allocator(), message, \"!\"))\n}\n",
    );
}

test "let: typed annotation has single space after colon" {
    try expectFormat(
        "fn main() -> i64 {\nlet x: i64 = 1\nreturn x\n}\n",
        "fn main() -> i64 {\n    let x: i64 = 1\n    return x\n}\n",
    );
}

test "if/else: closing brace meets else with one space" {
    try expectFormat(
        "fn f(x: i64) -> i64 { if x < 0 { return 0 } else { return x } }\n",
        "fn f(x: i64) -> i64 {\n    if x < 0 {\n        return 0\n    } else {\n        return x\n    }\n}\n",
    );
}

test "if/else if/else: chain stays inline" {
    try expectFormat(
        "fn f(x: i64) -> i64 { if x < 0 { return 0 } else if x == 0 { return 1 } else { return x } }\n",
        "fn f(x: i64) -> i64 {\n    if x < 0 {\n        return 0\n    } else if x == 0 {\n        return 1\n    } else {\n        return x\n    }\n}\n",
    );
}

test "while: header on one line, body indents" {
    try expectFormat(
        "fn f() -> i64 {\nlet i = 5\nwhile i > 0 {\ni = i - 1\n}\nreturn i\n}\n",
        "fn f() -> i64 {\n    let i = 5\n    while i > 0 {\n        i = i - 1\n    }\n    return i\n}\n",
    );
}

test "assign: single space around = at statement position" {
    try expectFormat(
        "fn f() -> i64 {\nlet x = 1\nx=2\nreturn x\n}\n",
        "fn f() -> i64 {\n    let x = 1\n    x = 2\n    return x\n}\n",
    );
}

test "expr stmt: bare call expression on its own line" {
    try expectFormat(
        "fn main() -> i64 {\nprint(\"hi\")\nreturn 0\n}\n",
        "fn main() -> i64 {\n    print(\"hi\")\n    return 0\n}\n",
    );
}

test "binary expr: single space around + and -" {
    try expectFormat(
        "fn f() -> i64 { return 1+2-3 }\n",
        "fn f() -> i64 {\n    return 1 + 2 - 3\n}\n",
    );
}

test "binary expr: phase 13 operators and precedence parens" {
    try expectFormat(
        "fn f(x:i64,y:i64)->i64{return ~x*y+(1+2)<<3&4^5|6}\n",
        "fn f(x: i64, y: i64) -> i64 {\n    return ~x * y + (1 + 2) << 3 & 4 ^ 5 | 6\n}\n",
    );
    try expectFormat(
        "fn g()->i64{return (1|2)&3}\n",
        "fn g() -> i64 {\n    return (1 | 2) & 3\n}\n",
    );
}

test "binary expr: phase 13 equal-precedence rhs keeps parens" {
    try expectFormat(
        "fn f()->i64{return 1-(2-3)}\n",
        "fn f() -> i64 {\n    return 1 - (2 - 3)\n}\n",
    );
    try expectFormat(
        "fn g()->i64{return 1<<(2>>3)}\n",
        "fn g() -> i64 {\n    return 1 << (2 >> 3)\n}\n",
    );
}

test "binary expr: phase 13 tighter parent wraps looser child" {
    try expectFormat(
        "fn f()->i64{return 1*(2+3)}\n",
        "fn f() -> i64 {\n    return 1 * (2 + 3)\n}\n",
    );
}

test "unary expr: no space between - and operand" {
    try expectFormat(
        "fn f(x: i64) -> i64 { return -x }\n",
        "fn f(x: i64) -> i64 {\n    return -x\n}\n",
    );
}

test "collections: Vec type expression formats canonically" {
    try expectFormat(
        "fn f()->Vec(i64){return vec_new(c_allocator())}\n",
        "fn f() -> Vec(i64) {\n    return vec_new(c_allocator())\n}\n",
    );
}

test "collections: HashMap type expression formats canonically" {
    try expectFormat(
        "fn f()->HashMap(str,Vec(i64)){return hashmap_new(c_allocator())}\n",
        "fn f() -> HashMap(str, Vec(i64)) {\n    return hashmap_new(c_allocator())\n}\n",
    );
}

test "closures: lambda and fn type expressions format canonically" {
    try expectFormat(
        "fn main()->i64{let f:fn(i64)->i64=|x:i64|x+1\nreturn f(41)}\n",
        "fn main() -> i64 {\n    let f: fn(i64) -> i64 = |x: i64| x + 1\n    return f(41)\n}\n",
    );
}

test "closures: block lambda body formats like value block" {
    try expectFormat(
        "fn main()->i64{let f:fn(i64)->i64=|x:i64|{let y=x+1\ny}\nreturn f(41)}\n",
        "fn main() -> i64 {\n    let f: fn(i64) -> i64 = |x: i64| {\n        let y = x + 1\n        y\n    }\n    return f(41)\n}\n",
    );
}

test "enum: nullary variants always vertical with trailing comma" {
    try expectFormat(
        "enum Color { red, green, blue }\nfn main() -> i64 { return 0 }\n",
        "enum Color {\n    red,\n    green,\n    blue,\n}\n\nfn main() -> i64 {\n    return 0\n}\n",
    );
}

test "enum: type param + payload variant" {
    try expectFormat(
        "enum MyOption(T) { some(T), none }\nfn main() -> i64 { return 0 }\n",
        "enum MyOption(T) {\n    some(T),\n    none,\n}\n\nfn main() -> i64 {\n    return 0\n}\n",
    );
}

test "match: always vertical with trailing comma" {
    try expectFormat(
        "enum Color { red, green }\nfn pick(c: Color) -> i64 { return match c { Color.red => 1, Color.green => 2 } }\nfn main() -> i64 { return pick(Color.red) }\n",
        "enum Color {\n    red,\n    green,\n}\n\nfn pick(c: Color) -> i64 {\n    return match c {\n        Color.red => 1,\n        Color.green => 2,\n    }\n}\n\nfn main() -> i64 {\n    return pick(Color.red)\n}\n",
    );
}

test "string literal: escapes preserved verbatim from source" {
    try expectFormat(
        "fn main() -> i64 {\nlet s = \"hi\\n\\t\\\"\"\nreturn 0\n}\n",
        "fn main() -> i64 {\n    let s = \"hi\\n\\t\\\"\"\n    return 0\n}\n",
    );
}

test "top-level: many blank lines collapse to exactly one" {
    try expectFormat(
        "fn a() -> i64 { return 1 }\n\n\n\nfn b() -> i64 { return 2 }\n",
        "fn a() -> i64 {\n    return 1\n}\n\nfn b() -> i64 {\n    return 2\n}\n",
    );
}

test "top-level: zero blank lines between decls become one" {
    try expectFormat(
        "fn a() -> i64 { return 1 }\nfn b() -> i64 { return 2 }\n",
        "fn a() -> i64 {\n    return 1\n}\n\nfn b() -> i64 {\n    return 2\n}\n",
    );
}

test "empty source emits a single newline" {
    try expectFormat("", "\n");
}

test "trailing newline is exactly one regardless of input" {
    try expectFormat(
        "fn main() -> i64 { return 0 }\n\n\n\n",
        "fn main() -> i64 {\n    return 0\n}\n",
    );
}

// ============================================================================
// Comment-preservation: byte-for-byte over each canonical fixture
// ============================================================================

test "leading comment before fn (BOF)" {
    const src = @embedFile("cases/fmt-valid/leading_comment_before_fn.sq");
    try expectFormat(src, src);
}

test "leading comment before stmt inside a block" {
    const src = @embedFile("cases/fmt-valid/leading_comment_before_stmt.sq");
    try expectFormat(src, src);
}

test "leading comment between two top-level decls" {
    const src = @embedFile("cases/fmt-valid/leading_comment_between_decls.sq");
    try expectFormat(src, src);
}

test "trailing comment on return" {
    const src = @embedFile("cases/fmt-valid/trailing_comment_on_return.sq");
    try expectFormat(src, src);
}

test "comment before block close" {
    const src = @embedFile("cases/fmt-valid/comment_before_block_close.sq");
    try expectFormat(src, src);
}

test "comment before paren close" {
    const src = @embedFile("cases/fmt-valid/comment_before_paren_close.sq");
    try expectFormat(src, src);
}

test "comment between brace and else (chain breaks across lines)" {
    const src = @embedFile("cases/fmt-valid/comment_between_brace_and_else.sq");
    try expectFormat(src, src);
}

test "consecutive comment-only lines" {
    const src = @embedFile("cases/fmt-valid/consecutive_comment_only_lines.sq");
    try expectFormat(src, src);
}

test "BOF comment (before first decl)" {
    const src = @embedFile("cases/fmt-valid/bof_comment.sq");
    try expectFormat(src, src);
}

test "EOF comment (after last decl)" {
    const src = @embedFile("cases/fmt-valid/eof_comment.sq");
    try expectFormat(src, src);
}

test "trailing comment on match arm" {
    const src = @embedFile("cases/fmt-valid/comment_in_match_arm.sq");
    try expectFormat(src, src);
}

test "trailing comment in vertical param list" {
    const src = @embedFile("cases/fmt-valid/comment_in_param_list.sq");
    try expectFormat(src, src);
}

test "trailing comment in vertical call arg list" {
    const src = @embedFile("cases/fmt-valid/comment_in_call_arg_list.sq");
    try expectFormat(src, src);
}

test "trailing comment in vertical type arg list" {
    const src = @embedFile("cases/fmt-valid/comment_in_type_arg_list.sq");
    try expectFormat(src, src);
}

test "trailing comment in vertical pattern binding list" {
    const src = @embedFile("cases/fmt-valid/comment_in_pattern_binding_list.sq");
    try expectFormat(src, src);
}

test "comment in parenthesized binary expr (return statement)" {
    // Phase 4.5 deviation: only the return-of-binary parenthesized form is
    // recovered by the formatter (parser drops generic grouping parens).
    // See docs/fmt.md "Limitations" and Codex Round 2 deviation note.
    const src = @embedFile("cases/fmt-valid/comment_in_parenthesized_expr.sq");
    try expectFormat(src, src);
}

test "comment-only file" {
    const src = @embedFile("cases/fmt-valid/comment_only.sq");
    try expectFormat(src, src);
}

test "extern_basic.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/extern_basic.sq");
    try expectFormat(src, src);
}

// ============================================================================
// Acceptance shape: examples are canonical; unformatted_fib reformats to fib
// ============================================================================

test "examples/fib.sq is canonical (fmt is identity)" {
    const allocator = testing.allocator;
    const src = try readProjectFile(allocator, "examples/fib.sq");
    defer allocator.free(src);
    try expectFormat(src, src);
}

test "examples/hello.sq is canonical (fmt is identity)" {
    const allocator = testing.allocator;
    const src = try readProjectFile(allocator, "examples/hello.sq");
    defer allocator.free(src);
    try expectFormat(src, src);
}

test "examples/option.sq is canonical after Round 3 reformat" {
    const allocator = testing.allocator;
    const src = try readProjectFile(allocator, "examples/option.sq");
    defer allocator.free(src);
    try expectFormat(src, src);
}

test "unformatted_fib reformats byte-equal to examples/fib.sq" {
    const allocator = testing.allocator;
    const src = @embedFile("cases/fmt-valid/unformatted_fib.sq");
    const fib = try readProjectFile(allocator, "examples/fib.sq");
    defer allocator.free(fib);
    try expectFormat(src, fib);
}

// ============================================================================
// Idempotency property: walk every .sq under examples/ and tests/cases/fmt-valid/
// ============================================================================

fn checkIdempotent(rel: []const u8, source: []const u8) anyerror!void {
    try expectIdempotent(rel, source);
}

test "idempotency: fmt(fmt(s)) == fmt(s) for every .sq under examples/" {
    try forEachSqFile(testing.allocator, "examples", &checkIdempotent);
}

test "idempotency: fmt(fmt(s)) == fmt(s) for every .sq under tests/cases/fmt-valid/" {
    try forEachSqFile(testing.allocator, "tests/cases/fmt-valid", &checkIdempotent);
}

fn checkInvalidFmt(rel: []const u8, source: []const u8) anyerror!void {
    try testing.expectError(error.ParseFailed, formatToOwned(testing.allocator, source));

    const abs = try std.fs.path.join(testing.allocator, &.{ projectRoot(), rel });
    defer testing.allocator.free(abs);
    var outcome = try runArgv(testing.allocator, &.{ squidcBinary(), "fmt", abs });
    defer outcome.deinit(testing.allocator);

    try testing.expectEqual(@as(u8, 1), outcome.exit);
    try testing.expectEqualStrings("", outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, outcome.stderr, "cannot format file with parse errors") != null);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "invalid.sq", .data = source });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "invalid.sq", &path_buf);
    const path = path_buf[0..path_len];
    var write_outcome = try runArgv(testing.allocator, &.{ squidcBinary(), "fmt", "--write", path });
    defer write_outcome.deinit(testing.allocator);
    try testing.expectEqual(@as(u8, 1), write_outcome.exit);
    try testing.expectEqualStrings("", write_outcome.stdout);
    try testing.expect(std.mem.indexOf(u8, write_outcome.stderr, "cannot format file with parse errors") != null);
    const after = try tmp.dir.readFileAlloc(testing.io, "invalid.sq", testing.allocator, .limited(64 * 1024));
    defer testing.allocator.free(after);
    try testing.expectEqualStrings(source, after);
}

test "invalid fmt fixtures fail with a diagnostic and no stdout" {
    try forEachSqFile(testing.allocator, "tests/cases/fmt-invalid", &checkInvalidFmt);
}

fn checkAstRoundTrip(rel: []const u8, source: []const u8) anyerror!void {
    const allocator = testing.allocator;
    const before = try parseSexprForSource(allocator, rel, source);
    defer allocator.free(before);

    const formatted = try formatToOwned(allocator, source);
    defer allocator.free(formatted);

    const after = try parseSexprForSource(allocator, rel, formatted);
    defer allocator.free(after);

    testing.expectEqualStrings(before, after) catch |err| {
        std.debug.print("AST round-trip mismatch on {s}\n", .{rel});
        return err;
    };
}

test "AST round-trip: parse, format, parse is structurally stable for fmt-valid corpus" {
    try forEachSqFile(testing.allocator, "tests/cases/fmt-valid", &checkAstRoundTrip);
}

// ============================================================================
// Phase 4.6 — contracts canonical shape
// ============================================================================

test "fn with single requires + ensures pushes { to its own line at fn indent" {
    try expectFormat(
        "fn pos(n: i64) -> i64 requires n >= 0 ensures result >= 0 { return n }\nfn main() -> i64 { return pos(5) }\n",
        "fn pos(n: i64) -> i64\n    requires n >= 0\n    ensures result >= 0\n{\n    return n\n}\n\nfn main() -> i64 {\n    return pos(5)\n}\n",
    );
}

test "fn without contracts keeps inline { unchanged" {
    try expectFormat(
        "fn add(a: i64, b: i64) -> i64 { return a + b }\nfn main() -> i64 { return add(1, 2) }\n",
        "fn add(a: i64, b: i64) -> i64 {\n    return a + b\n}\n\nfn main() -> i64 {\n    return add(1, 2)\n}\n",
    );
}

test "contracts: multi-clause source order preserved" {
    // ensures-then-requires order is preserved (formatter does NOT reorder).
    try expectFormat(
        "fn f(a: i64) -> i64 ensures result >= 0 requires a >= 0 { return a }\nfn main() -> i64 { return f(5) }\n",
        "fn f(a: i64) -> i64\n    ensures result >= 0\n    requires a >= 0\n{\n    return a\n}\n\nfn main() -> i64 {\n    return f(5)\n}\n",
    );
}

test "contracts_basic.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/contracts_basic.sq");
    try expectFormat(src, src);
}

test "contracts_multi_clause.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/contracts_multi_clause.sq");
    try expectFormat(src, src);
}

test "contracts_with_leading_comment.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/contracts_with_leading_comment.sq");
    try expectFormat(src, src);
}

test "contracts_with_trailing_comment.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/contracts_with_trailing_comment.sq");
    try expectFormat(src, src);
}

test "defer_basic.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/defer_basic.sq");
    try expectFormat(src, src);
}

test "defer_in_nested_block.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/defer_in_nested_block.sq");
    try expectFormat(src, src);
}

test "defer_with_leading_comment.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/defer_with_leading_comment.sq");
    try expectFormat(src, src);
}

test "defer_with_trailing_comment.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/defer_with_trailing_comment.sq");
    try expectFormat(src, src);
}

test "match_arm_block_basic.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/match_arm_block_basic.sq");
    try expectFormat(src, src);
}

test "match_arm_block_with_defer.sq fixture round-trips" {
    const src = @embedFile("cases/fmt-valid/match_arm_block_with_defer.sq");
    try expectFormat(src, src);
}
