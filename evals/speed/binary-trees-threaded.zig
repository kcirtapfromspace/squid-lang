const std = @import("std");
const allocator = std.heap.c_allocator;

const Tree = struct {
    left: ?*Tree = null,
    right: ?*Tree = null,

    fn build(depth: usize) *Tree {
        const node = allocator.create(Tree) catch @panic("out of memory");
        node.* = if (depth == 0) .{} else .{ .left = build(depth - 1), .right = build(depth - 1) };
        return node;
    }

    fn count(t: *Tree) usize {
        return if (t.left) |l| 1 + l.count() + t.right.?.count() else 1;
    }

    fn free(t: *Tree) void {
        if (t.left) |l| {
            l.free();
            t.right.?.free();
        }
        allocator.destroy(t);
    }
};

const Job = struct {
    depth: usize,
    times: usize,
    total: usize = 0,
    fn run(job: *Job) void {
        for (0..job.times) |_| {
            const tree = Tree.build(job.depth);
            defer tree.free();
            job.total += tree.count();
        }
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const n = try std.fmt.parseInt(usize, (try init.minimal.args.toSlice(arena))[1], 10);
    var buf: [4096]u8 = undefined;
    var file = std.Io.File.stdout().writer(init.io, &buf);
    const out = &file.interface;
    const stretch = Tree.build(n + 1);
    try out.print("stretch tree of depth {d}\t check: {d}\n", .{ n + 1, stretch.count() });
    stretch.free();
    const tree = Tree.build(n);
    defer tree.free();
    const jobs = try arena.alloc(Job, n / 2 - 1);
    const threads = try arena.alloc(std.Thread, jobs.len);
    for (jobs, threads, 0..) |*j, *t, i| {
        j.* = .{ .depth = 4 + 2 * i, .times = @as(usize, 1) << @intCast(n - 2 * i) };
        t.* = try std.Thread.spawn(.{}, Job.run, .{j});
    }
    for (jobs, threads) |*j, t| {
        t.join();
        try out.print("{d}\t trees of depth {d}\t check: {d}\n", .{ j.times, j.depth, j.total });
    }
    try out.print("long lived tree of depth {d}\t check: {d}\n", .{ n, tree.count() });
    try out.flush();
}
