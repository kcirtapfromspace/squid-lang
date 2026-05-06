const std = @import("std");
const squid = @import("squid");
const ssc = @import("ssc.zig");

const Allocator = std.mem.Allocator;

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
    var lex_result = try squid.tokenize(alloc, source);
    defer lex_result.deinit(alloc);
    if (lex_result.errors.len != 0) return error.InvalidCorpus;

    var parse_result = try squid.parse(alloc, source, lex_result.tokens);
    defer parse_result.deinit();
    if (parse_result.errors.len != 0) return error.InvalidCorpus;

    var check_result = try squid.check(alloc, &parse_result.module);
    defer check_result.deinit();
    const typechecked = check_result.ok();

    var rows: std.ArrayList(FnTruthScore) = .empty;
    var total: f64 = 0;
    for (parse_result.module.decls) |decl| {
        const fn_decl = switch (decl) {
            .fn_ => |node| node,
            else => continue,
        };
        if (fn_decl.synthetic) continue;
        const declared = ssc.factMask(fn_decl);
        const truthful = if (typechecked) declared else staticTruthMask(fn_decl, declared);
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

// Note (Codex Round 3 Important #1): the v1 STR scorer credits typechecked fns
// as "truthful = declared" without exercising fuzz inputs. The FuzzStream
// scaffold below is preserved for v2 — full STR requires running fns at fuzz
// inputs through the interpreter, observing return shapes, and verifying no
// undeclared traps fire. This is a known v1 limitation; documented in
// docs/llm-friendliness.md "What these metrics do not measure".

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

test "str marks typechecked signatures truthful and exposes deterministic fuzz inputs" {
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
