const std = @import("std");
const squid = @import("squid");
const ssc = @import("ssc.zig");
const str_fuzz = @import("str_fuzz.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const FnTruthScore = struct {
    name: []const u8,
    declared_mask: u8,
    truthful_mask: u8,
    score: f64,
};

pub const CorpusScore = struct {
    functions: []const FnTruthScore,
    average: f64,
};

pub fn scoreSource(alloc: Allocator, source: []const u8) !CorpusScore {
    return scoreSourceWithIo(alloc, .failing, source);
}

pub fn scoreSourceWithIo(alloc: Allocator, io: Io, source: []const u8) !CorpusScore {
    var lex_result = try squid.tokenize(alloc, source);
    defer lex_result.deinit(alloc);
    if (lex_result.errors.len != 0) return error.InvalidCorpus;

    var parse_result = try squid.parse(alloc, source, lex_result.tokens);
    defer parse_result.deinit();
    if (parse_result.errors.len != 0) return error.InvalidCorpus;

    var check_result = try squid.check(alloc, &parse_result.module);
    defer check_result.deinit();

    return scoreModuleWithIo(alloc, io, &parse_result.module, check_result.ok());
}

pub fn scoreModuleWithIo(
    alloc: Allocator,
    io: Io,
    module: *const squid.Module,
    typechecked: bool,
) !CorpusScore {
    var rows: std.ArrayList(FnTruthScore) = .empty;
    var total: f64 = 0;
    for (module.decls) |decl| {
        const fn_decl = switch (decl) {
            .fn_ => |node| node,
            else => continue,
        };
        if (fn_decl.synthetic) continue;
        const declared = ssc.factMask(fn_decl);
        const truthful = if (typechecked)
            try dynamicTruthMask(alloc, io, module, fn_decl, declared)
        else
            staticTruthMask(fn_decl, declared);
        const declared_count = @popCount(declared);
        const score = if (declared_count == 0)
            1.0
        else
            @as(f64, @floatFromInt(@popCount(truthful))) / @as(f64, @floatFromInt(declared_count));
        try rows.append(alloc, .{
            .name = fn_decl.name,
            .declared_mask = declared,
            .truthful_mask = truthful,
            .score = score,
        });
        total += score;
    }

    const functions = try rows.toOwnedSlice(alloc);
    return .{
        .functions = functions,
        .average = if (functions.len == 0) 0 else total / @as(f64, @floatFromInt(functions.len)),
    };
}

fn staticTruthMask(fn_decl: squid.FnDecl, declared: u8) u8 {
    _ = fn_decl;
    // If type/effect checking failed, only static signature-surface facts that
    // do not depend on body behavior can be trusted by this v1 scorer.
    const f1 = @as(u8, 1) << @intFromEnum(ssc.Fact.return_type);
    const f2 = @as(u8, 1) << @intFromEnum(ssc.Fact.param_types);
    const f4 = @as(u8, 1) << @intFromEnum(ssc.Fact.contracts);
    const f5 = @as(u8, 1) << @intFromEnum(ssc.Fact.trait_constraints);
    return declared & (f1 | f2 | f4 | f5);
}

fn dynamicTruthMask(
    alloc: Allocator,
    io: Io,
    module: *const squid.Module,
    fn_decl: squid.FnDecl,
    declared: u8,
) !u8 {
    if (!isFuzzableI64Fn(fn_decl)) return declared;
    if (!(try fuzzFnI64(alloc, io, module, fn_decl.name))) return 0;
    return declared;
}

fn isFuzzableI64Fn(fn_decl: squid.FnDecl) bool {
    if (std.mem.eql(u8, fn_decl.name, "main")) return false;
    if (fn_decl.type_params.len != 0) return false;
    if (fn_decl.params.len != 1) return false;
    if (hasRequires(fn_decl)) return false;
    return typeExprIsI64(fn_decl.params[0].type_ann) and typeExprIsI64(fn_decl.return_type);
}

fn hasRequires(fn_decl: squid.FnDecl) bool {
    for (fn_decl.contracts) |contract| {
        if (contract.kind == .requires_) return true;
    }
    return false;
}

fn typeExprIsI64(type_expr: squid.TypeExpr) bool {
    return switch (type_expr) {
        .ident => |ident| std.mem.eql(u8, ident.name, "i64") and ident.args.len == 0,
        .fn_ => false,
    };
}

fn fuzzFnI64(alloc: Allocator, io: Io, module: *const squid.Module, fn_name: []const u8) !bool {
    const edges = [_]i64{
        0,
        1,
        -1,
        2,
        -2,
        42,
        -42,
        std.math.maxInt(i64),
        std.math.minInt(i64),
    };
    for (edges) |input| {
        _ = str_fuzz.runFnI64WithIo(alloc, io, module, fn_name, input) catch return false;
    }

    var fuzz = fuzzInputs(0xC0FFEE, 64 - edges.len);
    while (fuzz.next()) |input| {
        _ = str_fuzz.runFnI64WithIo(alloc, io, module, fn_name, input) catch return false;
    }
    return true;
}

pub fn fuzzInputs(seed: u64, count: usize) FuzzStream {
    return .{ .state = seed, .remaining = count };
}

pub const FuzzStream = struct {
    state: u64,
    remaining: usize,

    pub fn next(self: *FuzzStream) ?i64 {
        if (self.remaining == 0) return null;
        self.remaining -= 1;
        self.state = self.state *% 6364136223846793005 +% 1442695040888963407;
        return @as(i64, @bitCast(self.state));
    }
};

test "str fuzzes fn(i64) -> i64 signatures and exposes deterministic fuzz inputs" {
    const source =
        \\fn id(n: i64) -> i64 {
        \\    return n
        \\}
        \\
        \\fn main() -> i64 {
        \\    return id(1)
        \\}
    ;
    const score = try scoreSource(std.testing.allocator, source);
    defer std.testing.allocator.free(score.functions);
    try std.testing.expectEqual(@as(f64, 1.0), score.average);

    var fuzz = fuzzInputs(7, 2);
    const first = fuzz.next() orelse return error.MissingFuzzInput;
    const second = fuzz.next() orelse return error.MissingFuzzInput;
    try std.testing.expect(first != second);
    try std.testing.expect(fuzz.next() == null);
}

test "str fuzz marks overflowing unchecked i64 function untruthful" {
    const source =
        \\fn inc(n: i64) -> i64 {
        \\    return n + 1
        \\}
        \\
        \\fn main() -> i64 {
        \\    return inc(41)
        \\}
    ;
    const score = try scoreSource(std.testing.allocator, source);
    defer std.testing.allocator.free(score.functions);
    try std.testing.expectEqual(@as(usize, 2), score.functions.len);
    try std.testing.expectEqual(@as(f64, 0.0), score.functions[0].score);
    try std.testing.expectEqual(@as(f64, 0.5), score.average);
}
