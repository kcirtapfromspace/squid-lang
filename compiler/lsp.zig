//! `squidc lsp`: the language server, over standard input and output.
const std = @import("std");

pub fn run(gpa: std.mem.Allocator, io: std.Io, cache: []const u8) !void {
    _ = .{ gpa, io, cache };
}
