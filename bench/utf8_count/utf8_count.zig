const std = @import("std");

const corpus = "Hello, 世界! 🌍 Café naïve résumé. Greek: Καλημέρα. Arabic: مرحبا. Hindi: नमस्ते. Emoji: 🦑🚀✨.";

fn continuation(byte: u8) bool {
    return (byte & 0xC0) == 0x80;
}

fn decodeWidth(bytes: []const u8, i: usize) ?usize {
    const b0 = bytes[i];
    if (b0 <= 0x7F) return 1;
    if ((b0 & 0xE0) == 0xC0) {
        if (bytes.len - i < 2) return null;
        const b1 = bytes[i + 1];
        if (!continuation(b1)) return null;
        const cp: u32 = (@as(u32, b0 & 0x1F) << 6) | @as(u32, b1 & 0x3F);
        if (cp < 0x80) return null;
        return 2;
    }
    if ((b0 & 0xF0) == 0xE0) {
        if (bytes.len - i < 3) return null;
        const b1 = bytes[i + 1];
        const b2 = bytes[i + 2];
        if (!continuation(b1) or !continuation(b2)) return null;
        const cp: u32 = (@as(u32, b0 & 0x0F) << 12) | (@as(u32, b1 & 0x3F) << 6) | @as(u32, b2 & 0x3F);
        if (cp < 0x800 or (cp >= 0xD800 and cp <= 0xDFFF)) return null;
        return 3;
    }
    if ((b0 & 0xF8) == 0xF0) {
        if (bytes.len - i < 4) return null;
        const b1 = bytes[i + 1];
        const b2 = bytes[i + 2];
        const b3 = bytes[i + 3];
        if (!continuation(b1) or !continuation(b2) or !continuation(b3)) return null;
        const cp: u32 = (@as(u32, b0 & 0x07) << 18) | (@as(u32, b1 & 0x3F) << 12) | (@as(u32, b2 & 0x3F) << 6) | @as(u32, b3 & 0x3F);
        if (cp < 0x10000 or cp > 0x10FFFF) return null;
        return 4;
    }
    return null;
}

fn countCodepoints(bytes: []const u8) i64 {
    var i: usize = 0;
    var count: i64 = 0;
    while (i < bytes.len) {
        const width = decodeWidth(bytes, i) orelse return 0;
        count += 1;
        i += width;
    }
    return count;
}

pub fn main(init: std.process.Init) !void {
    var total: i64 = 0;
    var i: i64 = 0;
    while (i < 20000) : (i += 1) {
        total += countCodepoints(corpus);
    }
    var buf: [64]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(init.io, &buf);
    const stdout = &stdout_writer.interface;
    try stdout.print("{d}\n", .{total});
    try stdout.flush();
}
