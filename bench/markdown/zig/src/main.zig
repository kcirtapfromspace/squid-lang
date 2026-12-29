const std = @import("std");
const render = @import("render.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

const Fixture = struct {
    input: []const u8,
    output: []const u8,
    alt_input: []const u8,
    alt_output: []const u8,
};

const fixtures = [_]Fixture{
    .{
        .input = "examples/markdown/fixtures/hello.md",
        .output = "examples/markdown/fixtures/hello.actual.html",
        .alt_input = "../../examples/markdown/fixtures/hello.md",
        .alt_output = "../../examples/markdown/fixtures/hello.actual.html",
    },
    .{
        .input = "examples/markdown/fixtures/full.md",
        .output = "examples/markdown/fixtures/full.actual.html",
        .alt_input = "../../examples/markdown/fixtures/full.md",
        .alt_output = "../../examples/markdown/fixtures/full.actual.html",
    },
    .{
        .input = "examples/markdown/fixtures/edge.md",
        .output = "examples/markdown/fixtures/edge.actual.html",
        .alt_input = "../../examples/markdown/fixtures/edge.md",
        .alt_output = "../../examples/markdown/fixtures/edge.actual.html",
    },
};

const default_big = Fixture{
    .input = "examples/markdown/fixtures/big.md",
    .output = "examples/markdown/fixtures/big.actual.html",
    .alt_input = "../../examples/markdown/fixtures/big.md",
    .alt_output = "../../examples/markdown/fixtures/big.actual.html",
};

fn convertFile(io: Io, allocator: Allocator, input: []const u8, output: []const u8) !void {
    const cwd = Io.Dir.cwd();
    const src = try cwd.readFileAlloc(io, input, allocator, .limited(std.math.maxInt(usize)));
    defer allocator.free(src);

    const html = try render.convert(allocator, src);
    defer allocator.free(html);

    try cwd.writeFile(io, .{ .sub_path = output, .data = html });
}

fn convertFixture(io: Io, allocator: Allocator, fixture: Fixture) !void {
    convertFile(io, allocator, fixture.input, fixture.output) catch |err| switch (err) {
        error.FileNotFound => return convertFile(io, allocator, fixture.alt_input, fixture.alt_output),
        else => return err,
    };
}

fn actualPathFor(allocator: Allocator, input: []const u8) ![]u8 {
    if (std.mem.endsWith(u8, input, ".md")) {
        return std.mem.concat(allocator, u8, &.{ input[0 .. input.len - 3], ".actual.html" });
    }
    return std.mem.concat(allocator, u8, &.{ input, ".actual.html" });
}

fn runBigMode(init: std.process.Init) !void {
    var args = std.process.Args.Iterator.init(init.minimal.args);
    _ = args.skip();
    const input_arg = args.next();

    if (input_arg) |input| {
        const output = try actualPathFor(init.gpa, input);
        defer init.gpa.free(output);
        return convertFile(init.io, init.gpa, input, output);
    }

    return convertFixture(init.io, init.gpa, default_big);
}

pub fn main(init: std.process.Init) !void {
    if (init.environ_map.get("MARKDOWN_BIG")) |value| {
        if (std.mem.eql(u8, value, "1")) return runBigMode(init);
    }

    for (fixtures) |fixture| {
        try convertFixture(init.io, init.gpa, fixture);
    }
}
