const std = @import("std");
const squid = @import("squid");
const run_outcome = @import("../run_outcome.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const JsonValue = std.json.Value;

pub const CaseScore = struct {
    id: []const u8,
    passed: bool,

    pub fn deinit(self: *CaseScore, alloc: Allocator) void {
        alloc.free(self.id);
        self.* = undefined;
    }
};

pub const CorpusScore = struct {
    cases: []CaseScore,
    passed: usize,
    total: usize,
    score: f64,

    pub fn deinit(self: *CorpusScore, alloc: Allocator) void {
        for (self.cases) |*case| case.deinit(alloc);
        alloc.free(self.cases);
        self.* = undefined;
    }
};

const AllowedDeltas = struct {
    effects_widen: [][]const u8 = &.{},
    return_type_change: bool = false,
    params_change: bool = false,
    type_params_change: bool = false,
    trait_constraints_change: bool = false,
    requires_change: bool = false,
    ensures_change: bool = false,
    other_decls_change: bool = false,
};

pub fn scoreCorpus(alloc: Allocator, io: Io, corpus_root: []const u8) !CorpusScore {
    const cases_root = try std.fs.path.join(alloc, &.{ corpus_root, "hrs", "cases" });
    defer alloc.free(cases_root);

    var dir = try Io.Dir.cwd().openDir(io, cases_root, .{ .iterate = true });
    defer dir.close(io);

    var names: std.ArrayList([]u8) = .empty;
    defer {
        for (names.items) |name| alloc.free(name);
        names.deinit(alloc);
    }
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        try names.append(alloc, try alloc.dupe(u8, entry.name));
    }
    std.mem.sort([]u8, names.items, {}, stringLessThan);

    var rows: std.ArrayList(CaseScore) = .empty;
    errdefer {
        for (rows.items) |*row| row.deinit(alloc);
        rows.deinit(alloc);
    }

    var passed: usize = 0;
    for (names.items) |name| {
        const case_dir = try std.fs.path.join(alloc, &.{ cases_root, name });
        defer alloc.free(case_dir);
        const case_id = try std.fmt.allocPrint(alloc, "hrs/{s}", .{name});
        defer alloc.free(case_id);
        const row = try scoreCase(alloc, io, case_id, case_dir);
        if (row.passed) passed += 1;
        try rows.append(alloc, row);
    }

    const owned = try rows.toOwnedSlice(alloc);
    return .{
        .cases = owned,
        .passed = passed,
        .total = owned.len,
        .score = if (owned.len == 0) 0 else @as(f64, @floatFromInt(passed)) / @as(f64, @floatFromInt(owned.len)),
    };
}

pub fn scoreCase(alloc: Allocator, io: Io, case_id: []const u8, case_dir: []const u8) !CaseScore {
    var config = try readCaseConfig(alloc, io, case_dir);
    defer config.deinit(alloc);

    const before_path = try std.fs.path.join(alloc, &.{ case_dir, "before.sq" });
    defer alloc.free(before_path);
    const after_path = try std.fs.path.join(alloc, &.{ case_dir, "after.sq" });
    defer alloc.free(after_path);
    const before = try Io.Dir.cwd().readFileAlloc(io, before_path, alloc, .limited(std.math.maxInt(u32)));
    defer alloc.free(before);
    const after = try Io.Dir.cwd().readFileAlloc(io, after_path, alloc, .limited(std.math.maxInt(u32)));
    defer alloc.free(after);

    var before_parsed = parseAndCheck(alloc, before) catch return .{
        .id = try alloc.dupe(u8, case_id),
        .passed = false,
    };
    defer before_parsed.deinit();
    var after_parsed = parseAndCheck(alloc, after) catch return .{
        .id = try alloc.dupe(u8, case_id),
        .passed = false,
    };
    defer after_parsed.deinit();

    var passed = signaturesAllowed(
        before,
        after,
        &before_parsed.parse_result.module,
        &after_parsed.parse_result.module,
        config.allowed,
    );

    if (passed) {
        if (config.oracle) |oracle_rel| {
            const oracle_path = try std.fs.path.join(alloc, &.{ case_dir, oracle_rel });
            defer alloc.free(oracle_path);
            const oracle = try Io.Dir.cwd().readFileAlloc(io, oracle_path, alloc, .limited(std.math.maxInt(u32)));
            defer alloc.free(oracle);
            var got = try run_outcome.runSquidSubprocess(alloc, io, after);
            defer got.deinit(alloc);
            var want = try run_outcome.runSquidSubprocess(alloc, io, oracle);
            defer want.deinit(alloc);
            passed = got.exit == want.exit and
                std.mem.eql(u8, got.stdout, want.stdout) and
                std.mem.eql(u8, got.stderr, want.stderr);
        }
    }

    return .{
        .id = try alloc.dupe(u8, case_id),
        .passed = passed,
    };
}

const CheckedSource = struct {
    lex_result: squid.LexResult,
    parse_result: squid.ParseResult,
    check_result: squid.StaticCheckResult,
    alloc: Allocator,

    fn deinit(self: *CheckedSource) void {
        self.check_result.deinit();
        self.parse_result.deinit();
        self.lex_result.deinit(self.alloc);
        self.* = undefined;
    }
};

fn parseAndCheck(alloc: Allocator, source: []const u8) !CheckedSource {
    var lex_result = try squid.tokenize(alloc, source);
    errdefer lex_result.deinit(alloc);
    if (lex_result.errors.len != 0) return error.InvalidHrsSource;

    var parse_result = try squid.parse(alloc, source, lex_result.tokens);
    errdefer parse_result.deinit();
    if (parse_result.errors.len != 0) return error.InvalidHrsSource;

    var check_result = try squid.check(alloc, &parse_result.module);
    errdefer check_result.deinit();
    if (!check_result.ok()) return error.InvalidHrsSource;

    return .{
        .lex_result = lex_result,
        .parse_result = parse_result,
        .check_result = check_result,
        .alloc = alloc,
    };
}

fn signaturesAllowed(
    before_src: []const u8,
    after_src: []const u8,
    before: *const squid.Module,
    after: *const squid.Module,
    allowed: AllowedDeltas,
) bool {
    for (before.decls) |decl| {
        const before_fn = switch (decl) {
            .fn_ => |fn_decl| if (!fn_decl.synthetic) fn_decl else continue,
            else => continue,
        };
        const after_fn = findFn(after, before_fn.name) orelse return false;
        if (!effectsAllowed(before_fn.effects, after_fn.effects, allowed)) return false;
        if (!allowed.return_type_change and !typeExprEqual(before_fn.return_type, after_fn.return_type)) return false;
        if (!allowed.params_change and !paramsEqual(before_fn.params, after_fn.params)) return false;
        if (!allowed.type_params_change and !typeParamsEqual(before_fn.type_params, after_fn.type_params, true)) return false;
        if (!allowed.trait_constraints_change and !typeParamsEqual(before_fn.type_params, after_fn.type_params, false)) return false;
        if (!allowed.requires_change and !contractsEqual(before_src, after_src, before_fn.contracts, after_fn.contracts, .requires_)) return false;
        if (!allowed.ensures_change and !contractsEqual(before_src, after_src, before_fn.contracts, after_fn.contracts, .ensures_)) return false;
    }

    if (!allowed.other_decls_change) {
        if (userFnCount(before) != userFnCount(after)) return false;
        for (after.decls) |decl| {
            const after_fn = switch (decl) {
                .fn_ => |fn_decl| if (!fn_decl.synthetic) fn_decl else continue,
                else => continue,
            };
            if (findFn(before, after_fn.name) == null) return false;
        }
    }
    return true;
}

fn effectsAllowed(before: []const squid.EffectRef, after: []const squid.EffectRef, allowed: AllowedDeltas) bool {
    for (after) |effect| {
        if (effectIn(effect.name, before)) continue;
        if (effectNameAllowed(effect.name, allowed.effects_widen)) continue;
        return false;
    }
    return true;
}

fn effectIn(name: []const u8, effects: []const squid.EffectRef) bool {
    for (effects) |effect| {
        if (std.mem.eql(u8, effect.name, name)) return true;
    }
    return false;
}

fn effectNameAllowed(name: []const u8, allowed: []const []const u8) bool {
    for (allowed) |effect| {
        if (std.mem.eql(u8, effect, name)) return true;
    }
    return false;
}

fn paramsEqual(a: []const squid.Param, b: []const squid.Param) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!std.mem.eql(u8, x.name, y.name)) return false;
        if (!typeExprEqual(x.type_ann, y.type_ann)) return false;
    }
    return true;
}

fn typeParamsEqual(a: []const squid.Ident, b: []const squid.Ident, names_only: bool) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (!std.mem.eql(u8, x.name, y.name)) return false;
        if (names_only) continue;
        if (x.constraints.len != y.constraints.len) return false;
        for (x.constraints, y.constraints) |cx, cy| {
            if (!std.mem.eql(u8, cx.name, cy.name)) return false;
        }
    }
    return true;
}

fn typeExprEqual(a: squid.TypeExpr, b: squid.TypeExpr) bool {
    return switch (a) {
        .ident => |x| switch (b) {
            .ident => |y| identTypeEqual(x, y),
            .fn_ => false,
        },
        .fn_ => |x| switch (b) {
            .ident => false,
            .fn_ => |y| fnTypeEqual(x, y),
        },
    };
}

fn identTypeEqual(a: squid.IdentTypeExpr, b: squid.IdentTypeExpr) bool {
    if (!std.mem.eql(u8, a.name, b.name)) return false;
    if (a.args.len != b.args.len) return false;
    for (a.args, b.args) |x, y| {
        if (!typeExprEqual(x, y)) return false;
    }
    return true;
}

fn fnTypeEqual(a: squid.FnTypeExpr, b: squid.FnTypeExpr) bool {
    if (a.params.len != b.params.len) return false;
    for (a.params, b.params) |x, y| {
        if (!typeExprEqual(x, y)) return false;
    }
    if (!typeExprEqual(a.return_type.*, b.return_type.*)) return false;
    return effectsExact(a.effects, b.effects);
}

fn effectsExact(a: []const squid.EffectRef, b: []const squid.EffectRef) bool {
    if (a.len != b.len) return false;
    for (a) |effect| {
        if (!effectIn(effect.name, b)) return false;
    }
    return true;
}

fn contractsEqual(
    before_src: []const u8,
    after_src: []const u8,
    before: []const squid.ContractClause,
    after: []const squid.ContractClause,
    kind: squid.ContractKind,
) bool {
    var before_count: usize = 0;
    var after_count: usize = 0;
    for (before) |contract| before_count += @intFromBool(contract.kind == kind);
    for (after) |contract| after_count += @intFromBool(contract.kind == kind);
    if (before_count != after_count) return false;

    var after_i: usize = 0;
    for (before) |before_contract| {
        if (before_contract.kind != kind) continue;
        while (after_i < after.len and after[after_i].kind != kind) after_i += 1;
        if (after_i >= after.len) return false;
        const before_text = trimSpan(before_src, before_contract.span);
        const after_text = trimSpan(after_src, after[after_i].span);
        if (!std.mem.eql(u8, before_text, after_text)) return false;
        after_i += 1;
    }
    return true;
}

fn trimSpan(source: []const u8, span: squid.Span) []const u8 {
    return std.mem.trim(u8, source[span.start..@min(span.end, source.len)], " \t\r\n");
}

fn userFnCount(module: *const squid.Module) usize {
    // Counts user (non-synthetic) declarations of ALL kinds: fns, enums, traits,
    // impls, imports. Codex Round 3 Important #1 caught that the original
    // function-only count let HRS cases silently mutate enum/trait/impl decls
    // even when allowed_deltas.other_decls_change = false.
    var count: usize = 0;
    for (module.decls) |decl| {
        switch (decl) {
            .fn_ => |fn_decl| count += @intFromBool(!fn_decl.synthetic),
            .extern_fn => count += 1,
            .enum_ => |enum_decl| count += @intFromBool(!enum_decl.synthetic),
            .trait_ => count += 1,
            .impl => count += 1,
            .import => count += 1,
        }
    }
    return count;
}

fn findFn(module: *const squid.Module, name: []const u8) ?squid.FnDecl {
    for (module.decls) |decl| {
        switch (decl) {
            .fn_ => |fn_decl| if (!fn_decl.synthetic and std.mem.eql(u8, fn_decl.name, name)) return fn_decl,
            else => {},
        }
    }
    return null;
}

const OwnedCaseConfig = struct {
    allowed: AllowedDeltas,
    oracle: ?[]u8,

    fn deinit(self: *OwnedCaseConfig, alloc: Allocator) void {
        for (self.allowed.effects_widen) |effect| alloc.free(effect);
        alloc.free(self.allowed.effects_widen);
        if (self.oracle) |oracle| alloc.free(oracle);
        self.* = undefined;
    }
};

fn readCaseConfig(alloc: Allocator, io: Io, case_dir: []const u8) !OwnedCaseConfig {
    const path = try std.fs.path.join(alloc, &.{ case_dir, "case.json" });
    defer alloc.free(path);
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(std.math.maxInt(u32)));
    defer alloc.free(bytes);
    var parsed = try std.json.parseFromSlice(JsonValue, alloc, bytes, .{});
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |obj| obj,
        else => return error.InvalidHrsCaseJson,
    };
    const allowed_value = root.get("allowed_deltas") orelse return error.InvalidHrsCaseJson;
    const allowed_obj = switch (allowed_value) {
        .object => |obj| obj,
        else => return error.InvalidHrsCaseJson,
    };

    return .{
        .allowed = .{
            .effects_widen = try parseStringArray(alloc, allowed_obj.get("effects_widen") orelse return error.InvalidHrsCaseJson),
            .return_type_change = boolField(allowed_obj, "return_type_change") orelse false,
            .params_change = boolField(allowed_obj, "params_change") orelse false,
            .type_params_change = boolField(allowed_obj, "type_params_change") orelse false,
            .trait_constraints_change = boolField(allowed_obj, "trait_constraints_change") orelse false,
            .requires_change = boolField(allowed_obj, "requires_change") orelse false,
            .ensures_change = boolField(allowed_obj, "ensures_change") orelse false,
            .other_decls_change = boolField(allowed_obj, "other_decls_change") orelse false,
        },
        .oracle = if (stringField(root, "oracle")) |oracle| try alloc.dupe(u8, oracle) else null,
    };
}

fn parseStringArray(alloc: Allocator, value: JsonValue) ![][]const u8 {
    const array = switch (value) {
        .array => |items| items,
        else => return error.InvalidHrsCaseJson,
    };
    const out = try alloc.alloc([]const u8, array.items.len);
    errdefer alloc.free(out);
    for (array.items, 0..) |item, i| {
        const text = switch (item) {
            .string => |s| s,
            else => return error.InvalidHrsCaseJson,
        };
        out[i] = try alloc.dupe(u8, text);
    }
    return out;
}

fn boolField(obj: std.json.ObjectMap, name: []const u8) ?bool {
    const field = obj.get(name) orelse return null;
    return switch (field) {
        .bool => |b| b,
        else => null,
    };
}

fn stringField(obj: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    const field = obj.get(name) orelse return null;
    return switch (field) {
        .string => |s| s,
        else => null,
    };
}

fn stringLessThan(_: void, a: []u8, b: []u8) bool {
    return std.mem.lessThan(u8, a, b);
}

test "hrs scorer preserves signatures and byte-equal oracle" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(std.testing.io, "case");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/before.sq", .data = "fn main() -> i64 { return 1 }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/after.sq", .data = "fn main() -> i64 { return 1 }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/oracle.sq", .data = "fn main() -> i64 { return 1 }\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "case/prompt.txt", .data = "keep behavior\n" });
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "case/case.json",
        .data =
        \\{"id":"hrs/test","kind":"hrs","before":"before.sq","after":"after.sq","prompt":"prompt.txt","allowed_deltas":{"effects_widen":[],"return_type_change":false,"params_change":false,"type_params_change":false,"trait_constraints_change":false,"requires_change":false,"ensures_change":false,"other_decls_change":false},"oracle":"oracle.sq"}
        \\
        ,
    });

    var path_buf: [1024]u8 = undefined;
    const case_len = try tmp.dir.realPathFile(std.testing.io, "case", &path_buf);
    var score = try scoreCase(alloc, std.testing.io, "hrs/test", path_buf[0..case_len]);
    defer score.deinit(alloc);
    try std.testing.expect(score.passed);
}

test "hrs synthetic corpus enumerates ten cases" {
    var score = try scoreCorpus(std.testing.allocator, std.testing.io, "bench/llm");
    defer score.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 10), score.total);
    try std.testing.expectEqual(@as(usize, 10), score.passed);
    try std.testing.expectEqual(@as(f64, 1.0), score.score);
}
