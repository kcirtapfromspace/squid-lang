//! `squidc doc`: what a module offers, from its signatures and `///` comments.
const std = @import("std");
const sema = @import("sema.zig");

/// Writes module number `module` of a checked program as Markdown. With `name`, only that item
/// (`read_text`, `File`, `File.read`). False when there is none.
pub fn write(w: *std.Io.Writer, s: *sema.Sema, module: u32, name: ?[]const u8) !bool {
    _ = .{ w, s, module, name };
    return false;
}
