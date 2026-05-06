const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

const ExpectedError = union(squid.EffectErrorKind) {
    missing_effect: struct {
        effect: squid.Effect,
        call_slice: []const u8,
        fn_name_slice: []const u8,
    },
    unknown_effect: struct {
        ref_slice: []const u8,
        fn_name_slice: []const u8,
    },
    duplicate_effect: struct {
        effect: squid.Effect,
        ref_slice: []const u8,
        fn_name_slice: []const u8,
    },
};

const CheckOutcome = struct {
    parse_result: squid.ParseResult,
    check_result: squid.CheckResult,

    fn deinit(self: *CheckOutcome) void {
        self.check_result.deinit();
        self.parse_result.deinit();
    }
};

fn checkSource(allocator: std.mem.Allocator, source: []const u8) !CheckOutcome {
    var lex_result = try squid.tokenize(allocator, source);
    defer lex_result.deinit(allocator);
    try testing.expectEqual(@as(usize, 0), lex_result.errors.len);

    var parse_result = try squid.parse(allocator, source, lex_result.tokens);
    errdefer parse_result.deinit();
    try testing.expectEqual(@as(usize, 0), parse_result.errors.len);

    var check_result = try squid.checkEffects(allocator, &parse_result.module);
    errdefer check_result.deinit();

    return .{ .parse_result = parse_result, .check_result = check_result };
}

fn expectClean(allocator: std.mem.Allocator, source: []const u8) !void {
    var outcome = try checkSource(allocator, source);
    defer outcome.deinit();
    if (outcome.check_result.errors.len != 0) {
        std.debug.print("expected clean check, got {d} error(s):\n", .{outcome.check_result.errors.len});
        for (outcome.check_result.errors) |e| {
            std.debug.print("  {s}\n", .{@tagName(e)});
        }
        return error.UnexpectedEffectErrors;
    }
}

fn sliceForSpan(source: []const u8, span: anytype) []const u8 {
    const raw = if (@TypeOf(span) == squid.FileSpan) span.span else span;
    const start: usize = @intCast(raw.start);
    const end: usize = @intCast(raw.end);
    return source[start..end];
}

fn expectErrors(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected: []const ExpectedError,
) !void {
    var outcome = try checkSource(allocator, source);
    defer outcome.deinit();

    const errors = outcome.check_result.errors;
    if (errors.len != expected.len) {
        std.debug.print(
            "expected {d} effect error(s), got {d}:\n",
            .{ expected.len, errors.len },
        );
        for (errors) |e| std.debug.print("  {s}\n", .{@tagName(e)});
        return error.WrongEffectErrorCount;
    }

    for (errors, expected, 0..) |actual, want, i| {
        const got_tag: squid.EffectErrorKind = actual;
        const want_tag: squid.EffectErrorKind = want;
        if (got_tag != want_tag) {
            std.debug.print(
                "error {d}: expected kind {s}, got {s}\n",
                .{ i, @tagName(want_tag), @tagName(got_tag) },
            );
            return error.WrongEffectErrorKind;
        }

        switch (want) {
            .missing_effect => |w| {
                const a = actual.missing_effect;
                try testing.expectEqual(w.effect, a.effect);
                try testing.expectEqualStrings(w.call_slice, sliceForSpan(source, a.call_span));
                try testing.expectEqualStrings(w.fn_name_slice, sliceForSpan(source, a.fn_name_span));
            },
            .unknown_effect => |w| {
                const a = actual.unknown_effect;
                try testing.expectEqualStrings(w.ref_slice, sliceForSpan(source, a.ref_span));
                try testing.expectEqualStrings(w.fn_name_slice, sliceForSpan(source, a.fn_name_span));
            },
            .duplicate_effect => |w| {
                const a = actual.duplicate_effect;
                try testing.expectEqual(w.effect, a.effect);
                try testing.expectEqualStrings(w.ref_slice, sliceForSpan(source, a.ref_span));
                try testing.expectEqualStrings(w.fn_name_slice, sliceForSpan(source, a.fn_name_span));
            },
        }
    }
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

test "fib is effect-clean" {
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

test "hello.sq produces exactly one missing_effect on broken" {
    const source = try std.Io.Dir.cwd().readFileAlloc(
        testing.io,
        "examples/hello.sq",
        testing.allocator,
        .limited(std.math.maxInt(usize)),
    );
    defer testing.allocator.free(source);

    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .net,
            .call_slice = "get(\"https://example.com\")",
            .fn_name_slice = "broken",
        } },
    });
}

test "fn declaring !net can call get" {
    const source =
        \\fn fetch(url: i64) !net -> i64 {
        \\    let _ = get(url)
        \\    return 0
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "no-effect fn calling print produces missing_effect io" {
    const source =
        \\fn main() -> i64 {
        \\    let _ = print(1)
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .io,
            .call_slice = "print(1)",
            .fn_name_slice = "main",
        } },
    });
}

test "no-effect fn calling read_file produces alloc then fs" {
    const source =
        \\fn main() -> i64 {
        \\    let _ = read_file(1)
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .alloc,
            .call_slice = "read_file(1)",
            .fn_name_slice = "main",
        } },
        .{ .missing_effect = .{
            .effect = .fs,
            .call_slice = "read_file(1)",
            .fn_name_slice = "main",
        } },
    });
}

test "no-effect fn calling spawn_process produces alloc then proc" {
    const source =
        \\fn main() -> i64 {
        \\    let _ = spawn_process(1, 2)
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .alloc,
            .call_slice = "spawn_process(1, 2)",
            .fn_name_slice = "main",
        } },
        .{ .missing_effect = .{
            .effect = .proc,
            .call_slice = "spawn_process(1, 2)",
            .fn_name_slice = "main",
        } },
    });
}

test "spawn_process missing proc is rejected separately from alloc" {
    const source =
        \\fn main() !alloc -> i64 {
        \\    let a = c_allocator()
        \\    let v: Vec(str) = vec_new(a)
        \\    vec_push(v, "true")
        \\    let code = spawn_process(a, v)
        \\    vec_free(v)
        \\    return code
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .proc,
            .call_slice = "spawn_process(a, v)",
            .fn_name_slice = "main",
        } },
    });
}

test "effects propagate through match arm block statements" {
    const source =
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = Result.ok(1)
        \\    return match r {
        \\        Result.ok(n) => {
        \\            defer print("cleanup")
        \\            n
        \\        },
        \\        Result.err(_) => 0,
        \\    }
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .io,
            .call_slice = "print(\"cleanup\")",
            .fn_name_slice = "main",
        } },
    });
}

test "unknown effect on signature is rejected" {
    const source =
        \\fn helper() !nrt -> i64 {
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .unknown_effect = .{
            .ref_slice = "!nrt",
            .fn_name_slice = "helper",
        } },
    });
}

test "duplicate effect on signature is rejected" {
    const source =
        \\fn helper() !net !net -> i64 {
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .duplicate_effect = .{
            .effect = .net,
            .ref_slice = "!net",
            .fn_name_slice = "helper",
        } },
    });
}

test "user-defined fn shadows builtin" {
    const source =
        \\fn print(msg: i64) -> i64 {
        \\    return msg
        \\}
        \\
        \\fn main() -> i64 {
        \\    return print(1)
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "duplicate fn names: first declares !net, caller without !net errors" {
    const source =
        \\fn helper() !net -> i64 {
        \\    return 0
        \\}
        \\
        \\fn helper() -> i64 {
        \\    return 1
        \\}
        \\
        \\fn main() -> i64 {
        \\    return helper()
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .net,
            .call_slice = "helper()",
            .fn_name_slice = "main",
        } },
    });
}

test "duplicate fn names: first declares nothing, caller without !net is clean" {
    const source =
        \\fn helper() -> i64 {
        \\    return 0
        \\}
        \\
        \\fn helper() !net -> i64 {
        \\    return 1
        \\}
        \\
        \\fn main() -> i64 {
        \\    return helper()
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "forward reference resolves correctly" {
    const source =
        \\fn main() -> i64 {
        \\    return helper()
        \\}
        \\
        \\fn helper() -> i64 {
        \\    return 42
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "self-recursion is clean when no effects involved" {
    const source =
        \\fn fib(n: i64) -> i64 {
        \\    if n < 2 { return n }
        \\    return fib(n - 1) + fib(n - 2)
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "mutual recursion with matching effects is clean" {
    const source =
        \\fn g(n: i64) !net -> i64 {
        \\    if n < 1 { return 0 }
        \\    return h(n - 1)
        \\}
        \\
        \\fn h(n: i64) !net -> i64 {
        \\    if n < 1 { return 0 }
        \\    return g(n - 1)
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "over-declared effects are not an error" {
    const source =
        \\fn over() !net -> i64 {
        \\    return 0
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "wrong-arity calls on user fns still pass effect check (deferred to runtime)" {
    // Effect-check is name-only; arity is a runtime concern. Locked test
    // originally used `get(1, 2)` but builtins have no runtime impl in v0,
    // so the runtime would fire `undefined_function` first, not `arity_mismatch`.
    // Use a user-defined callee so the runtime layer actually exercises arity.
    const source =
        \\fn helper(a: i64) -> i64 {
        \\    return a
        \\}
        \\
        \\fn main() -> i64 {
        \\    return helper(1, 2)
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "wrong-arity user-fn call: clean effect check, arity_mismatch at runtime" {
    const source =
        \\fn helper(a: i64) -> i64 {
        \\    return a
        \\}
        \\
        \\fn main() -> i64 {
        \\    return helper(1, 2)
        \\}
    ;
    var lex_result = try squid.tokenize(testing.allocator, source);
    defer lex_result.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), lex_result.errors.len);

    var parse_result = try squid.parse(testing.allocator, source, lex_result.tokens);
    defer parse_result.deinit();
    try testing.expectEqual(@as(usize, 0), parse_result.errors.len);

    var check_result = try squid.checkEffects(testing.allocator, &parse_result.module);
    defer check_result.deinit();
    try testing.expectEqual(@as(usize, 0), check_result.errors.len);

    var static_check = try squid.check(testing.allocator, &parse_result.module);
    defer static_check.deinit();
    const run_result = try squid.run(testing.allocator, &parse_result.module, &static_check);
    switch (run_result) {
        .ok => return error.ExpectedRuntimeError,
        .runtime_error => |e| try testing.expectEqual(squid.RuntimeErrorKind.arity_mismatch, e.kind),
    }
}

test "callee with unknown_effect cascades only its known subset" {
    const source =
        \\fn helper() !nrt !net -> i64 {
        \\    return 0
        \\}
        \\
        \\fn caller() !net -> i64 {
        \\    return helper()
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .unknown_effect = .{
            .ref_slice = "!nrt",
            .fn_name_slice = "helper",
        } },
    });
}

test "missing effect from a chain of calls only fires at the offending caller" {
    const source =
        \\fn writer() !io -> i64 {
        \\    let _ = print(1)
        \\    return 0
        \\}
        \\
        \\fn main() -> i64 {
        \\    return writer()
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .io,
            .call_slice = "writer()",
            .fn_name_slice = "main",
        } },
    });
}

test "call inside if-else condition is checked" {
    const source =
        \\fn main() -> i64 {
        \\    if get(1) == 0 {
        \\        return 1
        \\    }
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .net,
            .call_slice = "get(1)",
            .fn_name_slice = "main",
        } },
    });
}

test "call inside while body is checked" {
    const source =
        \\fn main() -> i64 {
        \\    let n = 0
        \\    while n < 3 {
        \\        let _ = print(n)
        \\        n = n + 1
        \\    }
        \\    return n
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .io,
            .call_slice = "print(n)",
            .fn_name_slice = "main",
        } },
    });
}

test "nested call: outer error fires before inner" {
    const source =
        \\fn main() -> i64 {
        \\    let _ = print(get(1))
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .io,
            .call_slice = "print(get(1))",
            .fn_name_slice = "main",
        } },
        .{ .missing_effect = .{
            .effect = .net,
            .call_slice = "get(1)",
            .fn_name_slice = "main",
        } },
    });
}

test "unknown callees are silently skipped (Phase 2 deferred unsoundness)" {
    const source =
        \\fn main() -> i64 {
        \\    let _ = mystery_function(1, 2)
        \\    return 0
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "signature errors emitted before body errors for the same decl" {
    const source =
        \\fn helper() !nrt !net !net -> i64 {
        \\    let _ = print(1)
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .unknown_effect = .{
            .ref_slice = "!nrt",
            .fn_name_slice = "helper",
        } },
        .{ .duplicate_effect = .{
            .effect = .net,
            .ref_slice = "!net",
            .fn_name_slice = "helper",
        } },
        .{ .missing_effect = .{
            .effect = .io,
            .call_slice = "print(1)",
            .fn_name_slice = "helper",
        } },
    });
}

test "errors across decls follow source order" {
    const source =
        \\fn first() -> i64 {
        \\    let _ = print(1)
        \\    return 0
        \\}
        \\
        \\fn second() -> i64 {
        \\    let _ = get(1)
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .io,
            .call_slice = "print(1)",
            .fn_name_slice = "first",
        } },
        .{ .missing_effect = .{
            .effect = .net,
            .call_slice = "get(1)",
            .fn_name_slice = "second",
        } },
    });
}

test "alloc effect propagates through user fn to stdlib chain" {
    const source =
        \\fn make() !alloc -> str {
        \\    return int_to_str(c_allocator(), 1)
        \\}
        \\
        \\fn main() -> i64 {
        \\    let _ = make()
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .alloc,
            .call_slice = "make()",
            .fn_name_slice = "main",
        } },
    });
}

test "deferred str_free requires alloc effect" {
    const source =
        \\fn cleanup(a: allocator, s: str) -> i64 {
        \\    defer str_free(a, s)
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .alloc,
            .call_slice = "str_free(a, s)",
            .fn_name_slice = "cleanup",
        } },
    });
}

test "deferred print requires io effect" {
    const source =
        \\fn main() -> i64 {
        \\    defer print("cleanup")
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .io,
            .call_slice = "print(\"cleanup\")",
            .fn_name_slice = "main",
        } },
    });
}

test "over-declared alloc effect with no allocations is accepted" {
    const source =
        \\fn main() !alloc -> i64 {
        \\    return 0
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "generic fn declared alloc propagates effect across instantiation" {
    const source =
        \\fn make<T>(a: allocator, x: T) !alloc -> T {
        \\    let s = int_to_str(a, 1)
        \\    str_free(a, s)
        \\    return x
        \\}
        \\fn main() -> i64 {
        \\    return make(c_allocator(), 4)
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .alloc,
            .call_slice = "make(c_allocator(), 4)",
            .fn_name_slice = "main",
        } },
    });
}

test "collections: vec_push requires alloc effect" {
    const source =
        \\fn main() -> i64 {
        \\    let v: Vec(i64) = vec_new(c_allocator())
        \\    vec_push(v, 1)
        \\    return 0
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .alloc,
            .call_slice = "vec_new(c_allocator())",
            .fn_name_slice = "main",
        } },
        .{ .missing_effect = .{
            .effect = .alloc,
            .call_slice = "vec_push(v, 1)",
            .fn_name_slice = "main",
        } },
    });
}

test "collections: vec_get is pure" {
    const source =
        \\fn read(v: Vec(i64)) -> Option(i64) {
        \\    return vec_get(v, 0)
        \\}
        \\fn main() -> i64 { return 0 }
    ;
    try expectClean(testing.allocator, source);
}

test "string phase 12 builtin effects are locked" {
    const source =
        \\fn pure_ops() -> i64 {
        \\    let a = str_starts_with("abc", "a")
        \\    let b = str_ends_with("abc", "c")
        \\    let c = str_index_of("abc", "b")
        \\    let d = str_to_int("42")
        \\    return 0
        \\}
        \\fn split_without_alloc(a: allocator) -> i64 {
        \\    let _ = str_split(a, "a,b", ",")
        \\    return 0
        \\}
        \\fn main() -> i64 { return pure_ops() + split_without_alloc(c_allocator()) }
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .alloc,
            .call_slice = "str_split(a, \"a,b\", \",\")",
            .fn_name_slice = "split_without_alloc",
        } },
    });
}

test "imports: cross-file fn call propagates missing io effect" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return noisy() }\n" },
        .{ .path = "lib.sq", .source = "fn noisy() !io -> i64 {\n    print(\"x\")\n    return 1\n}\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    var checked = try checkFixtureGraph(allocator, &graph);
    defer checked.deinit();
    try testing.expectEqual(@as(usize, 0), checked.check_result.type_errors.len);
    try testing.expectEqual(@as(usize, 1), checked.check_result.effect_errors.len);
    switch (checked.check_result.effect_errors[0]) {
        .missing_effect => |x| {
            try testing.expectEqual(squid.Effect.io, x.effect);
            try testing.expectEqual(@as(squid.FileId, 0), x.call_span.file);
        },
        else => return error.UnexpectedEffectError,
    }
}

test "imports: contract effect collector sees imported helper effects" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn guarded() -> i64\n    requires ok()\n{\n    return 1\n}\nfn main() -> i64 { return guarded() }\n" },
        .{ .path = "lib.sq", .source = "fn ok() !io -> bool {\n    print(\"checking\")\n    return true\n}\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    var checked = try checkFixtureGraph(allocator, &graph);
    defer checked.deinit();
    try testing.expectEqual(@as(usize, 1), checked.check_result.type_errors.len);
    switch (checked.check_result.type_errors[0]) {
        .contract_has_effects => |x| {
            try testing.expectEqual(squid.ContractKind.requires_, x.clause_kind);
            try testing.expect(x.effects.contains(.io));
            try testing.expectEqual(@as(squid.FileId, 0), x.span.file);
        },
        else => return error.UnexpectedTypeError,
    }
}

test "imports: effect lookup respects direct visibility boundary" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./b\"\nimport \"./c\"\nfn main() -> i64 { return bar() }\n" },
        .{ .path = "b.sq", .source = "fn bar() -> i64 { return foo() }\n" },
        .{ .path = "c.sq", .source = "fn foo() !io -> i64 {\n    print(\"hidden\")\n    return 1\n}\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();

    var checked = try checkFixtureGraph(allocator, &graph);
    defer checked.deinit();
    try testing.expectEqual(@as(usize, 1), checked.check_result.type_errors.len);
    const kind: squid.TypeErrorKind = checked.check_result.type_errors[0];
    try testing.expectEqual(squid.TypeErrorKind.undefined_function, kind);
    try testing.expectEqual(@as(usize, 0), checked.check_result.effect_errors.len);
}

test "extern fn declaration must list ffi effect" {
    const source =
        \\extern fn bad() -> i64 from "c"
        \\fn main() -> i64 { return 0 }
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .ffi,
            .call_slice = "bad",
            .fn_name_slice = "bad",
        } },
    });
}

test "extern declaration missing ffi still enforces callers transitively" {
    const source =
        \\extern fn bad() -> i64 from "c"
        \\fn main() -> i64 {
        \\    return bad()
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .ffi,
            .call_slice = "bad",
            .fn_name_slice = "bad",
        } },
        .{ .missing_effect = .{
            .effect = .ffi,
            .call_slice = "bad()",
            .fn_name_slice = "main",
        } },
    });
}

test "caller must list ffi when calling extern fn" {
    const source =
        \\extern fn squid_test_strlen(s: str) -> i64 !ffi from "c"
        \\fn main() -> i64 {
        \\    return squid_test_strlen("abc")
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .ffi,
            .call_slice = "squid_test_strlen(\"abc\")",
            .fn_name_slice = "main",
        } },
    });
}

test "extern ffi effect propagates through declared caller" {
    const source =
        \\extern fn squid_test_strlen(s: str) -> i64 !ffi from "c"
        \\fn main() !ffi -> i64 {
        \\    return squid_test_strlen("abc")
        \\}
    ;
    try expectClean(testing.allocator, source);
}

test "extern ffi effect propagates through two declared callers to main" {
    const source =
        \\extern fn squid_test_strlen(s: str) -> i64 !ffi from "c"
        \\fn b() !ffi -> i64 {
        \\    return squid_test_strlen("abc")
        \\}
        \\fn a() !ffi -> i64 {
        \\    return b()
        \\}
        \\fn main() -> i64 {
        \\    return a()
        \\}
    ;
    try expectErrors(testing.allocator, source, &.{
        .{ .missing_effect = .{
            .effect = .ffi,
            .call_slice = "a()",
            .fn_name_slice = "main",
        } },
    });
}
