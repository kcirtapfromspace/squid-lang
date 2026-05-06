const std = @import("std");
const testing = std.testing;
const squid = @import("squid");

fn parseAndCheck(allocator: std.mem.Allocator, source: []const u8) !struct {
    parse_result: squid.ParseResult,
    check_result: squid.StaticCheckResult,

    fn deinit(self: *@This()) void {
        self.check_result.deinit();
        self.parse_result.deinit();
    }
} {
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

fn runSourceWithIo(io: std.Io, allocator: std.mem.Allocator, source: []const u8) !squid.RunResult {
    var parsed = try parseAndCheck(allocator, source);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 0), parsed.check_result.type_errors.len);
    try testing.expectEqual(@as(usize, 0), parsed.check_result.effect_errors.len);
    return squid.runWithIo(io, allocator, &parsed.parse_result.module, &parsed.check_result);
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

fn expectOk(source: []const u8, expected: i64) !void {
    const result = try runSourceWithIo(.failing, testing.allocator, source);
    switch (result) {
        .ok => |v| try testing.expectEqual(expected, v),
        .runtime_error => return error.UnexpectedRuntimeError,
    }
}

test "stdlib builtin table has locked allocator signatures" {
    const c_allocator = squid.lookup("c_allocator") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), c_allocator.params.len);
    switch (c_allocator.return_type) {
        .allocator_ => {},
        else => return error.UnexpectedBuiltinShape,
    }

    const read_file = squid.lookup("read_file") orelse return error.MissingBuiltin;
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{ .allocator_, .str_ }, read_file.params);
    const result_ref = switch (read_file.return_type) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("Result", result_ref.name);
    try testing.expectEqual(@as(usize, 2), result_ref.args.len);
    switch (result_ref.args[0]) {
        .str_ => {},
        else => return error.UnexpectedBuiltinShape,
    }
    const fs_ref = switch (result_ref.args[1]) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("FsError", fs_ref.name);
    try testing.expectEqual(@as(usize, 0), fs_ref.args.len);
    try testing.expect(read_file.effects.contains(.fs));
    try testing.expect(read_file.effects.contains(.alloc));
}

test "parser injects stdlib Result FsError and Option at locked indices" {
    var parsed = try parseAndCheck(testing.allocator,
        \\fn main() -> i64 { return 0 }
    );
    defer parsed.deinit();
    try testing.expect(parsed.parse_result.module.decls.len >= 10);
    const result_decl = switch (parsed.parse_result.module.decls[0]) {
        .enum_ => |decl| decl,
        else => return error.UnexpectedDecl,
    };
    const fs_decl = switch (parsed.parse_result.module.decls[1]) {
        .enum_ => |decl| decl,
        else => return error.UnexpectedDecl,
    };
    try testing.expect(result_decl.synthetic);
    try testing.expect(fs_decl.synthetic);
    try testing.expectEqualStrings("Result", result_decl.name);
    try testing.expectEqualStrings("FsError", fs_decl.name);
    try testing.expectEqual(@as(usize, 2), result_decl.variants.len);
    try testing.expectEqual(@as(usize, 16), fs_decl.variants.len);
    const option_decl = switch (parsed.parse_result.module.decls[2]) {
        .enum_ => |decl| decl,
        else => return error.UnexpectedDecl,
    };
    try testing.expect(option_decl.synthetic);
    try testing.expectEqualStrings("Option", option_decl.name);
    try testing.expectEqual(@as(usize, 1), option_decl.type_params.len);
    try testing.expectEqual(@as(usize, 2), option_decl.variants.len);
    const num_decl = switch (parsed.parse_result.module.decls[9]) {
        .enum_ => |decl| decl,
        else => return error.UnexpectedDecl,
    };
    try testing.expect(num_decl.synthetic);
    try testing.expectEqualStrings("NumError", num_decl.name);
    try testing.expectEqual(@as(usize, 0), num_decl.type_params.len);
    try testing.expectEqual(@as(usize, 3), num_decl.variants.len);
    try testing.expectEqualStrings("invalid_format", num_decl.variants[0].name);
    try testing.expectEqualStrings("overflow", num_decl.variants[1].name);
    try testing.expectEqualStrings("underflow", num_decl.variants[2].name);
}

test "parser injects Phase 17 effect-polymorphic closure helpers at locked indices" {
    var parsed = try parseAndCheck(testing.allocator,
        \\fn main() -> i64 { return 0 }
    );
    defer parsed.deinit();
    try testing.expect(parsed.parse_result.module.decls.len >= 15);

    inline for (.{
        .{ 10, "option_map" },
        .{ 11, "vec_map" },
        .{ 12, "vec_filter" },
        .{ 13, "vec_fold" },
        .{ 14, "vec_each" },
    }) |expected| {
        const decl = switch (parsed.parse_result.module.decls[expected[0]]) {
            .fn_ => |fn_decl| fn_decl,
            else => return error.UnexpectedDecl,
        };
        try testing.expect(decl.synthetic);
        try testing.expectEqualStrings(expected[1], decl.name);
    }

    const option_map = parsed.parse_result.module.decls[10].fn_;
    const callback_ty = switch (option_map.params[1].type_ann) {
        .fn_ => |fn_ty| fn_ty,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqual(@as(usize, 1), callback_ty.params.len);
    try testing.expectEqual(@as(usize, 0), callback_ty.effects.len);
    try testing.expect(callback_ty.effect_polymorphic);

    inline for (.{
        .{ 11, 2 },
        .{ 12, 2 },
        .{ 13, 2 },
        .{ 14, 1 },
    }) |expected| {
        const decl = parsed.parse_result.module.decls[expected[0]].fn_;
        const fn_ty = switch (decl.params[expected[1]].type_ann) {
            .fn_ => |ty| ty,
            else => return error.UnexpectedBuiltinShape,
        };
        try testing.expectEqual(@as(usize, 0), fn_ty.effects.len);
        try testing.expect(fn_ty.effect_polymorphic);
    }
}

test "parser injects Phase 19 traits and impls at locked indices" {
    var parsed = try parseAndCheck(testing.allocator,
        \\fn main() -> i64 { return 0 }
    );
    defer parsed.deinit();
    try testing.expect(parsed.parse_result.module.decls.len >= 23);

    const hash_trait = switch (parsed.parse_result.module.decls[15]) {
        .trait_ => |decl| decl,
        else => return error.UnexpectedDecl,
    };
    const eq_trait = switch (parsed.parse_result.module.decls[16]) {
        .trait_ => |decl| decl,
        else => return error.UnexpectedDecl,
    };
    try testing.expect(hash_trait.synthetic);
    try testing.expect(eq_trait.synthetic);
    try testing.expectEqualStrings("Hash", hash_trait.name);
    try testing.expectEqualStrings("Eq", eq_trait.name);
    try testing.expectEqualStrings("hash", hash_trait.methods[0].name);
    try testing.expectEqualStrings("eq", eq_trait.methods[0].name);

    inline for (.{
        .{ 17, "Hash", "i64", "hash" },
        .{ 18, "Eq", "i64", "eq" },
        .{ 19, "Hash", "str", "hash" },
        .{ 20, "Eq", "str", "eq" },
        .{ 21, "Hash", "u64", "hash" },
        .{ 22, "Eq", "u64", "eq" },
    }) |expected| {
        const impl_decl = switch (parsed.parse_result.module.decls[expected[0]]) {
            .impl => |decl| decl,
            else => return error.UnexpectedDecl,
        };
        try testing.expect(impl_decl.synthetic);
        try testing.expectEqualStrings(expected[1], impl_decl.trait_name);
        const impl_ty = switch (impl_decl.type_expr) {
            .ident => |ident| ident,
            else => return error.UnexpectedDecl,
        };
        try testing.expectEqualStrings(expected[2], impl_ty.name);
        try testing.expectEqualStrings(expected[3], impl_decl.methods[0].name);
    }
}

test "stdlib option_unwrap_or signature typechecks" {
    try expectOk(
        \\fn main() -> i64 {
        \\    let x: Option(i64) = Option.none
        \\    return option_unwrap_or(x, 5)
        \\}
    , 5);
}

test "stdlib option_is_some signature typechecks" {
    try expectOk(
        \\fn main() -> i64 {
        \\    let x: Option(i64) = Option.some(1)
        \\    if option_is_some(x) { return 1 }
        \\    return 0
        \\}
    , 1);
}

test "stdlib option_is_none signature typechecks" {
    try expectOk(
        \\fn main() -> i64 {
        \\    let x: Option(i64) = Option.none
        \\    if option_is_none(x) { return 1 }
        \\    return 0
        \\}
    , 1);
}

test "stdlib result_unwrap_or signature typechecks" {
    try expectOk(
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = Result.ok(9)
        \\    return result_unwrap_or(r, 0)
        \\}
    , 9);
}

test "stdlib result_is_ok signature typechecks" {
    try expectOk(
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = Result.ok(1)
        \\    if result_is_ok(r) { return 1 }
        \\    return 0
        \\}
    , 1);
}

test "stdlib result_is_err signature typechecks" {
    try expectOk(
        \\fn main() -> i64 {
        \\    let r: Result(i64, FsError) = Result.err(FsError.other)
        \\    if result_is_err(r) { return 1 }
        \\    return 0
        \\}
    , 1);
}

test "allocator type formats as lowercase primitive" {
    const source =
        \\fn needs(a: allocator) -> i64 { return 0 }
        \\fn main() -> i64 { return needs(1) }
    ;
    var parsed = try parseAndCheck(testing.allocator, source);
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 1), parsed.check_result.type_errors.len);
    const err = parsed.check_result.type_errors[0];
    switch (err) {
        .type_mismatch => |x| {
            var out: std.Io.Writer.Allocating = .init(testing.allocator);
            defer out.deinit();
            try squid.formatType(x.expected, &parsed.parse_result.module, &out.writer);
            const bytes = try out.toOwnedSlice();
            defer testing.allocator.free(bytes);
            try testing.expectEqualStrings("allocator", bytes);
        },
        else => return error.UnexpectedTypeError,
    }
}

test "pure string stdlib operations run without effects" {
    try expectOk(
        \\fn main() -> i64 {
        \\    return str_len("abc") + str_at("abc", 0)
        \\}
    , 100);
}

test "allocating string stdlib roundtrip frees explicitly" {
    try expectOk(
        \\fn main() !alloc -> i64 {
        \\    let a = c_allocator()
        \\    let left = int_to_str(a, 12)
        \\    let both = str_concat(a, left, "34")
        \\    let mid = str_slice(a, both, 1, 3)
        \\    let ok = mid == "23"
        \\    str_free(a, mid)
        \\    str_free(a, both)
        \\    str_free(a, left)
        \\    if ok { return 1 }
        \\    return 0
        \\}
    , 1);
}

test "read_file returns bytes allocated from passed allocator" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "fixture.txt", .data = "hello" });
    var path_buf: [1024]u8 = undefined;
    const path_len = try tmp.dir.realPathFile(testing.io, "fixture.txt", &path_buf);
    const path = path_buf[0..path_len];
    const source = try std.fmt.allocPrint(testing.allocator,
        \\fn main() !fs !alloc -> i64 {{
        \\    let a = c_allocator()
        \\    let r = read_file(a, "{s}")
        \\    return match r {{
        \\        Result.ok(s) => {{
        \\            defer str_free(a, s)
        \\            str_at(s, 4)
        \\        }},
        \\        Result.err(_) => 0 - 1,
        \\    }}
        \\}}
        \\
    , .{path});
    defer testing.allocator.free(source);
    const result = try runSourceWithIo(testing.io, testing.allocator, source);
    switch (result) {
        .ok => |v| try testing.expectEqual(@as(i64, 111), v),
        .runtime_error => return error.UnexpectedRuntimeError,
    }
}

test "read_file missing path returns FsError.not_found" {
    const path = "/tmp/squid-stdlib-test-missing-file.txt";
    std.Io.Dir.cwd().deleteFile(testing.io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    const source = try std.fmt.allocPrint(testing.allocator,
        \\fn main() !fs !alloc -> i64 {{
        \\    let r = read_file(c_allocator(), "{s}")
        \\    return match r {{
        \\        Result.ok(_) => 0,
        \\        Result.err(e) => match e {{
        \\            FsError.not_found => 1,
        \\            _ => 0,
        \\        }},
        \\    }}
        \\}}
        \\
    , .{path});
    defer testing.allocator.free(source);
    const result = try runSourceWithIo(testing.io, testing.allocator, source);
    switch (result) {
        .ok => |v| try testing.expectEqual(@as(i64, 1), v),
        .runtime_error => return error.UnexpectedRuntimeError,
    }
}

test "synthetic Result FsError Option decls are visible in imported files" {
    const allocator = testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [1024]u8 = undefined;

    var graph = try parseFixtureGraph(allocator, &tmp, &.{
        .{ .path = "main.sq", .source = "import \"./lib\"\nfn main() -> i64 { return pick() }\n" },
        .{ .path = "lib.sq", .source = "fn pick() -> i64 {\n    let r: Result(i64, FsError) = Result.ok(42)\n    let o: Option(i64) = Option.some(result_unwrap_or(r, 0))\n    return option_unwrap_or(o, 0)\n}\n" },
    }, "main.sq", &path_buf);
    defer graph.deinit();
    try expectGraphFrontendClean(graph);
    const merged = try squid.mergeModules(graph.arena.allocator(), graph.files, graph.topo_order);
    var check_result = try squid.checkGraph(allocator, &merged.module, &merged.graph);
    defer check_result.deinit();
    try testing.expectEqual(@as(usize, 0), check_result.type_errors.len);
    try testing.expectEqual(@as(usize, 0), check_result.effect_errors.len);

    const result = try squid.runWithIo(.failing, allocator, &merged.module, &check_result);
    switch (result) {
        .ok => |value| try testing.expectEqual(@as(i64, 42), value),
        .runtime_error => return error.UnexpectedRuntimeError,
    }
}

test "collections builtins are present" {
    inline for (.{
        "vec_new",
        "vec_push",
        "vec_get",
        "vec_len",
        "vec_free",
        "hashmap_new",
        "hashmap_insert",
        "hashmap_get",
        "hashmap_len",
        "hashmap_free",
        "u64_to_i64",
        "i64_to_u64",
    }) |name| {
        try testing.expect(squid.lookup(name) != null);
    }
}

test "collections lookupIndex returns stable builtin positions" {
    try testing.expectEqual(@as(?u32, 1), squid.lookupIndex("null_ptr"));
    try testing.expectEqual(@as(?u32, 2), squid.lookupIndex("ptr_eq"));
    try testing.expectEqual(@as(?u32, 3), squid.lookupIndex("ptr_is_null"));
    try testing.expectEqual(@as(?u32, 13), squid.lookupIndex("vec_new"));
    try testing.expectEqual(@as(?u32, 22), squid.lookupIndex("hashmap_free"));
    try testing.expectEqual(@as(?u32, 23), squid.lookupIndex("str_ends_with"));
    try testing.expectEqual(@as(?u32, 24), squid.lookupIndex("str_index_of"));
    try testing.expectEqual(@as(?u32, 25), squid.lookupIndex("str_split"));
    try testing.expectEqual(@as(?u32, 26), squid.lookupIndex("str_starts_with"));
    try testing.expectEqual(@as(?u32, 27), squid.lookupIndex("str_to_int"));
    try testing.expectEqual(@as(?u32, 28), squid.lookupIndex("spawn_process"));
    try testing.expectEqual(@as(?u32, 29), squid.lookupIndex("write_file"));
    try testing.expectEqual(@as(?u32, 30), squid.lookupIndex("closure_free"));
    try testing.expectEqual(@as(?u32, 35), squid.lookupIndex("u64_to_i64"));
    try testing.expectEqual(@as(?u32, 36), squid.lookupIndex("i64_to_u64"));
}

test "closure_free builtin signature and fn constraint are locked" {
    const b = squid.lookup("closure_free") orelse return error.MissingBuiltin;
    try testing.expectEqualSlices([]const u8, &.{"F"}, b.type_params);
    try testing.expectEqualSlices(squid.TypeParamConstraint, &.{.fn_typed}, b.type_param_constraints);
    try testing.expectEqual(@as(usize, 2), b.params.len);
    try testing.expectEqual(squid.BuiltinTypeRef.allocator_, b.params[0]);
    try testing.expectEqual(squid.BuiltinTypeRef.unit_, b.return_type);
    try testing.expect(b.effects.contains(.alloc));
}

test "u64 conversion builtin signatures are locked" {
    const to_i64 = squid.lookup("u64_to_i64") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), to_i64.type_params.len);
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{.u64_}, to_i64.params);
    try testing.expectEqual(squid.BuiltinTypeRef.i64_, to_i64.return_type);
    try testing.expect(to_i64.effects.eql(.empty));

    const to_u64 = squid.lookup("i64_to_u64") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), to_u64.type_params.len);
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{.i64_}, to_u64.params);
    try testing.expectEqual(squid.BuiltinTypeRef.u64_, to_u64.return_type);
    try testing.expect(to_u64.effects.eql(.empty));
}

test "vec_new builtin signature shape" {
    const b = squid.lookup("vec_new") orelse return error.MissingBuiltin;
    try testing.expectEqualSlices([]const u8, &.{"T"}, b.type_params);
    try testing.expectEqual(@as(usize, 1), b.params.len);
    try testing.expectEqual(squid.BuiltinTypeRef.allocator_, b.params[0]);
    switch (b.return_type) {
        .vec_t => {},
        else => return error.UnexpectedBuiltinShape,
    }
}

test "vec_push builtin signature shape" {
    const b = squid.lookup("vec_push") orelse return error.MissingBuiltin;
    try testing.expect(b.effects.contains(.alloc));
    try testing.expectEqual(@as(usize, 2), b.params.len);
    switch (b.params[0]) {
        .vec_t => {},
        else => return error.UnexpectedBuiltinShape,
    }
    switch (b.return_type) {
        .unit_ => {},
        else => return error.UnexpectedBuiltinShape,
    }
}

test "vec_get builtin returns Option" {
    const b = squid.lookup("vec_get") orelse return error.MissingBuiltin;
    const ret = switch (b.return_type) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("Option", ret.name);
    try testing.expectEqual(@as(usize, 1), ret.args.len);
}

test "hashmap_new builtin signature shape" {
    const b = squid.lookup("hashmap_new") orelse return error.MissingBuiltin;
    try testing.expectEqualSlices([]const u8, &.{ "K", "V" }, b.type_params);
    switch (b.return_type) {
        .hashmap_kv => {},
        else => return error.UnexpectedBuiltinShape,
    }
}

test "hashmap_get builtin returns Option" {
    const b = squid.lookup("hashmap_get") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 2), b.params.len);
    const ret = switch (b.return_type) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("Option", ret.name);
}

test "collection builtin effects are locked" {
    try testing.expect((squid.lookup("vec_push") orelse return error.MissingBuiltin).effects.contains(.alloc));
    try testing.expect(!(squid.lookup("vec_get") orelse return error.MissingBuiltin).effects.contains(.alloc));
    try testing.expect((squid.lookup("hashmap_insert") orelse return error.MissingBuiltin).effects.contains(.alloc));
    try testing.expect(!(squid.lookup("hashmap_get") orelse return error.MissingBuiltin).effects.contains(.alloc));
}

test "str_ends_with builtin signature shape" {
    const b = squid.lookup("str_ends_with") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), b.type_params.len);
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{ .str_, .str_ }, b.params);
    try testing.expectEqual(squid.BuiltinTypeRef.bool_, b.return_type);
    try testing.expect(!b.effects.contains(.alloc));
}

test "str_index_of builtin signature shape" {
    const b = squid.lookup("str_index_of") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), b.type_params.len);
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{ .str_, .str_ }, b.params);
    const ret = switch (b.return_type) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("Option", ret.name);
    try testing.expectEqual(@as(usize, 1), ret.args.len);
    try testing.expectEqual(squid.BuiltinTypeRef.i64_, ret.args[0]);
    try testing.expect(!b.effects.contains(.alloc));
}

test "str_split builtin signature shape" {
    const b = squid.lookup("str_split") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), b.type_params.len);
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{ .allocator_, .str_, .str_ }, b.params);
    const ret = switch (b.return_type) {
        .vec_t => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqual(squid.BuiltinTypeRef.str_, ret.elem.*);
    try testing.expect(b.effects.contains(.alloc));
}

test "str_starts_with builtin signature shape" {
    const b = squid.lookup("str_starts_with") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), b.type_params.len);
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{ .str_, .str_ }, b.params);
    try testing.expectEqual(squid.BuiltinTypeRef.bool_, b.return_type);
    try testing.expect(!b.effects.contains(.alloc));
}

test "str_to_int builtin signature shape" {
    const b = squid.lookup("str_to_int") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), b.type_params.len);
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{.str_}, b.params);
    const ret = switch (b.return_type) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("Result", ret.name);
    try testing.expectEqual(@as(usize, 2), ret.args.len);
    try testing.expectEqual(squid.BuiltinTypeRef.i64_, ret.args[0]);
    const err_ref = switch (ret.args[1]) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("NumError", err_ref.name);
    try testing.expectEqual(@as(usize, 0), err_ref.args.len);
    try testing.expect(!b.effects.contains(.alloc));
}

test "f64 conversion builtin signature shapes" {
    const int_to_float = squid.lookup("int_to_float") orelse return error.MissingBuiltin;
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{.i64_}, int_to_float.params);
    try testing.expectEqual(squid.BuiltinTypeRef.f64_, int_to_float.return_type);
    try testing.expect(!int_to_float.effects.contains(.alloc));

    const float_to_int = squid.lookup("float_to_int") orelse return error.MissingBuiltin;
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{.f64_}, float_to_int.params);
    const int_ret = switch (float_to_int.return_type) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("Result", int_ret.name);
    try testing.expectEqual(squid.BuiltinTypeRef.i64_, int_ret.args[0]);

    const str_to_float = squid.lookup("str_to_float") orelse return error.MissingBuiltin;
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{.str_}, str_to_float.params);
    const float_ret = switch (str_to_float.return_type) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("Result", float_ret.name);
    try testing.expectEqual(squid.BuiltinTypeRef.f64_, float_ret.args[0]);
}

test "f64 special-value builtin signature shapes" {
    inline for (.{
        "f64_inf",
        "f64_neg_inf",
        "f64_nan",
    }) |name| {
        const b = squid.lookup(name) orelse return error.MissingBuiltin;
        try testing.expectEqual(@as(usize, 0), b.params.len);
        try testing.expectEqual(squid.BuiltinTypeRef.f64_, b.return_type);
        try testing.expect(!b.effects.contains(.alloc));
    }
}

test "spawn_process builtin signature shape" {
    const b = squid.lookup("spawn_process") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), b.type_params.len);
    try testing.expectEqual(@as(usize, 2), b.params.len);
    try testing.expectEqual(squid.BuiltinTypeRef.allocator_, b.params[0]);
    const argv_ref = switch (b.params[1]) {
        .vec_t => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqual(squid.BuiltinTypeRef.str_, argv_ref.elem.*);
    try testing.expectEqual(squid.BuiltinTypeRef.i64_, b.return_type);
    try testing.expect(b.effects.contains(.proc));
    try testing.expect(b.effects.contains(.alloc));
}

test "write_file builtin signature shape" {
    const b = squid.lookup("write_file") orelse return error.MissingBuiltin;
    try testing.expectEqual(@as(usize, 0), b.type_params.len);
    try testing.expectEqualSlices(squid.BuiltinTypeRef, &.{ .allocator_, .str_, .str_ }, b.params);
    const ret = switch (b.return_type) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("Result", ret.name);
    try testing.expectEqual(@as(usize, 2), ret.args.len);
    try testing.expectEqual(squid.BuiltinTypeRef.unit_, ret.args[0]);
    const err_ref = switch (ret.args[1]) {
        .stdlib_enum => |ref| ref,
        else => return error.UnexpectedBuiltinShape,
    };
    try testing.expectEqualStrings("FsError", err_ref.name);
    try testing.expectEqual(@as(usize, 0), err_ref.args.len);
    try testing.expect(b.effects.contains(.fs));
    try testing.expect(b.effects.contains(.alloc));
}
