const std = @import("std");

const Allocator = std.mem.Allocator;

pub const PositionEncoding = enum {
    utf8,
    utf16,
    utf32,
};

pub const Position = struct {
    line: u32,
    character: u32,
};

pub const LineStarts = struct {
    starts: []const u32,

    pub fn build(allocator: Allocator, source: []const u8) !LineStarts {
        var starts: std.ArrayList(u32) = .empty;
        try starts.append(allocator, 0);

        var i: usize = 0;
        while (i < source.len) : (i += 1) {
            switch (source[i]) {
                '\n' => try starts.append(allocator, @intCast(i + 1)),
                '\r' => {
                    if (i + 1 < source.len and source[i + 1] == '\n') i += 1;
                    try starts.append(allocator, @intCast(i + 1));
                },
                else => {},
            }
        }

        return .{ .starts = try starts.toOwnedSlice(allocator) };
    }

    pub fn deinit(self: *LineStarts, allocator: Allocator) void {
        allocator.free(self.starts);
        self.* = undefined;
    }

    pub fn lineIndex(self: LineStarts, byte_offset: u32) u32 {
        var lo: usize = 0;
        var hi: usize = self.starts.len;
        const offset = byte_offset;
        while (lo + 1 < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.starts[mid] <= offset) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        return @intCast(lo);
    }

    pub fn lineStart(self: LineStarts, line: u32) u32 {
        if (self.starts.len == 0) return 0;
        if (line >= self.starts.len) return self.starts[self.starts.len - 1];
        return self.starts[line];
    }
};

pub fn byteToPosition(
    line_starts: LineStarts,
    source: []const u8,
    byte_offset: u32,
    encoding: PositionEncoding,
) Position {
    const clamped: u32 = @intCast(@min(@as(usize, byte_offset), source.len));
    const line = line_starts.lineIndex(clamped);
    const start = line_starts.lineStart(line);
    return .{
        .line = line,
        .character = countUnits(source[start..clamped], encoding),
    };
}

pub fn positionToByte(
    line_starts: LineStarts,
    source: []const u8,
    pos: Position,
    encoding: PositionEncoding,
) u32 {
    if (line_starts.starts.len == 0) return 0;
    if (pos.line >= line_starts.starts.len) return @intCast(source.len);

    const start = line_starts.starts[pos.line];
    const end = lineEnd(line_starts, source, pos.line);
    if (encoding == .utf8) {
        return @intCast(@min(@as(usize, start) + pos.character, @as(usize, end)));
    }

    var i: usize = start;
    var units: u32 = 0;
    while (i < end) {
        const decoded = decodeUtf8LenAndValue(source[i..end]) orelse Decoded{ .len = 1, .value = source[i] };
        const next_units: u32 = switch (encoding) {
            .utf8 => unreachable,
            .utf16 => if (decoded.value > 0xffff) 2 else 1,
            .utf32 => 1,
        };
        if (units + next_units > pos.character) break;
        units += next_units;
        i += decoded.len;
    }
    return @intCast(i);
}

fn lineEnd(line_starts: LineStarts, source: []const u8, line: u32) u32 {
    var end: usize = if (line + 1 < line_starts.starts.len)
        line_starts.starts[line + 1]
    else
        source.len;

    if (end > 0 and source[end - 1] == '\n') end -= 1;
    if (end > 0 and source[end - 1] == '\r') end -= 1;
    return @intCast(end);
}

fn countUnits(slice: []const u8, encoding: PositionEncoding) u32 {
    if (encoding == .utf8) return @intCast(slice.len);

    var i: usize = 0;
    var units: u32 = 0;
    while (i < slice.len) {
        const decoded = decodeUtf8LenAndValue(slice[i..]) orelse Decoded{ .len = 1, .value = slice[i] };
        units += switch (encoding) {
            .utf8 => unreachable,
            .utf16 => if (decoded.value > 0xffff) 2 else 1,
            .utf32 => 1,
        };
        i += decoded.len;
    }
    return units;
}

const Decoded = struct {
    len: usize,
    value: u21,
};

fn decodeUtf8LenAndValue(slice: []const u8) ?Decoded {
    if (slice.len == 0) return null;
    const b0 = slice[0];
    if (b0 < 0x80) return .{ .len = 1, .value = b0 };
    if (b0 >= 0xc2 and b0 <= 0xdf) {
        if (slice.len < 2 or !isUtf8Cont(slice[1])) return null;
        return .{
            .len = 2,
            .value = (@as(u21, b0 & 0x1f) << 6) | @as(u21, slice[1] & 0x3f),
        };
    }
    if (b0 >= 0xe0 and b0 <= 0xef) {
        if (slice.len < 3 or !isUtf8Cont(slice[1]) or !isUtf8Cont(slice[2])) return null;
        if (b0 == 0xe0 and slice[1] < 0xa0) return null;
        if (b0 == 0xed and slice[1] > 0x9f) return null;
        return .{
            .len = 3,
            .value = (@as(u21, b0 & 0x0f) << 12) |
                (@as(u21, slice[1] & 0x3f) << 6) |
                @as(u21, slice[2] & 0x3f),
        };
    }
    if (b0 >= 0xf0 and b0 <= 0xf4) {
        if (slice.len < 4 or !isUtf8Cont(slice[1]) or !isUtf8Cont(slice[2]) or !isUtf8Cont(slice[3])) return null;
        if (b0 == 0xf0 and slice[1] < 0x90) return null;
        if (b0 == 0xf4 and slice[1] > 0x8f) return null;
        return .{
            .len = 4,
            .value = (@as(u21, b0 & 0x07) << 18) |
                (@as(u21, slice[1] & 0x3f) << 12) |
                (@as(u21, slice[2] & 0x3f) << 6) |
                @as(u21, slice[3] & 0x3f),
        };
    }
    return null;
}

fn isUtf8Cont(b: u8) bool {
    return b >= 0x80 and b <= 0xbf;
}
