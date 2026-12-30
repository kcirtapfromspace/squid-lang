const std = @import("std");
const Int = std.math.big.int.Managed;

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    var args = init.minimal.args.iterate();
    _ = args.next();
    const n = try std.fmt.parseInt(usize, args.next().?, 10);
    var buffer: [65536]u8 = undefined;
    var file = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &file.interface;

    var acc = try Int.initSet(gpa, 0);
    var den = try Int.initSet(gpa, 1);
    var num = try Int.initSet(gpa, 1);
    var small = try Int.init(gpa);
    var a = try Int.init(gpa);
    var b = try Int.init(gpa);
    var digit = try Int.init(gpa);
    var next = try Int.init(gpa);
    var rest = try Int.init(gpa);
    var line: [10]u8 = @splat(' ');
    var i: usize = 0;
    var k: u64 = 0;
    while (i < n) {
        k += 1;
        try small.set(2 * k + 1);
        try a.add(&num, &num);
        try b.add(&acc, &a);
        try acc.mul(&b, &small);
        try a.mul(&den, &small);
        den.swap(&a);
        try small.set(k);
        try a.mul(&num, &small);
        num.swap(&a);
        if (num.order(acc) == .gt) continue;
        try small.set(3);
        try a.mul(&num, &small);
        try b.add(&a, &acc);
        try digit.divTrunc(&rest, &b, &den);
        try a.add(&b, &num);
        try next.divTrunc(&rest, &a, &den);
        if (!digit.eql(next)) continue;
        line[i % 10] = '0' + try digit.toInt(u8);
        i += 1;
        if (i % 10 == 0 or i == n) {
            try out.print("{s}\t:{d}\n", .{ line, i });
            line = @splat(' ');
        }
        try small.set(10);
        try a.mul(&den, &digit);
        try b.sub(&acc, &a);
        try acc.mul(&b, &small);
        try a.mul(&num, &small);
        num.swap(&a);
    }
    try out.flush();
}
