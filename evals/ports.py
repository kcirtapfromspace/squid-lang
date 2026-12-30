"""Compatibility edits applied only to the temporary copies of pinned sources."""
import re


def port_c(src):
    # malloc.h is absent on Darwin. The benchmark PBM accumulator needs
    # unsigned shifts. Size the reverse complement buffer for the largest
    # fixture up front to avoid upstream arithmetic on a freed pointer.
    return (
        src.replace("#include <malloc.h>", "")
        .replace("QBFSIZE 5200", "QBFSIZE 4194304")
        .replace("char byte_acc =", "unsigned char byte_acc =")
    )


def port_zig(src):
    # Preserve the kernels, replace pre-0.16 argument and output APIs.
    if "pub fn readInput" in src:
        src = src.replace(
            "const stdout = std.io.getStdOut().writer();",
            "var stdout: *std.Io.Writer = undefined;",
        )
        src = src.replace(
            "const input = try readInput();",
            """
    var ob: [8192]u8 = undefined;
    var file = std.Io.File.stdout().writer(init.io, &ob);
    stdout = &file.interface;
    defer stdout.flush() catch unreachable;
    var ib: [8192]u8 = undefined;
    var source = std.Io.File.stdin().readerStreaming(init.io, &ib);
    const input = try readInput(&source.interface);""",
        )
        src = re.sub(
            r"pub fn readInput.*?\{ // skip",
            "pub fn readInput(reader: *std.Io.Reader) ![]const u8 {\n    { // skip",
            src,
            flags=re.S,
        )
        src = src.replace("reader.readByte()", "reader.takeByte()").replace(
            "reader.readAllAlloc(global_allocator, std.math.maxInt(u32))",
            "reader.allocRemaining(global_allocator, .unlimited)",
        )
        src = src.replace("std.ArrayList(", "std.array_list.Managed(").replace(
            "f32,", "f64,"
        )
    src = re.sub(r"fn get_n\(\).*?\n}", "", src, flags=re.S)
    src = src.replace("fn main()", "fn main(init: std.process.Init)")
    src = src.replace(
        "try get_n()",
        "try std.fmt.parseInt(usize, (try init.minimal.args.toSlice(init.arena.allocator()))[1], 10)",
    )
    return re.sub(
        r"    (?:var buffered_stdout.*?const stdout = buffered_stdout.writer\(\);|const stdout = std.io.getStdOut\(\).writer\(\);)",
        """
    var buf: [8192]u8 = undefined;
    var file = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &file.interface;
    defer stdout.flush() catch unreachable;""",
        src,
        flags=re.S,
    )
