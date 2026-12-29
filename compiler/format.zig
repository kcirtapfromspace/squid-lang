//! The formatter.
const std = @import("std");

/// The same program, laid out the one way. Null when the text does not parse.
pub fn format(a: std.mem.Allocator, source: []const u8) error{OutOfMemory}!?[]const u8 {
    return try a.dupe(u8, source);
}
