const std = @import("std");
const topics = @import("compiler/topics.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const mod = b.createModule(.{ .root_source_file = b.path("compiler/main.zig"), .target = target, .optimize = optimize });
    mod.link_libc = true;
    mod.addCSourceFile(.{ .file = b.path("compiler/lib/runtime/native.c"), .flags = &.{"-DSQ_HOST"} });
    mod.addAnonymousImport("guide", .{ .root_source_file = b.path("docs/guide.md") });
    for (topics.all) |chapter| {
        mod.addAnonymousImport(b.fmt("guide/{s}", .{chapter}), .{ .root_source_file = b.path(b.fmt("docs/book/{s}.md", .{chapter})) });
    }
    const exe = b.addExecutable(.{ .name = "squidc", .root_module = mod });
    b.installArtifact(exe);

    const unit = b.addRunArtifact(b.addTest(.{ .root_module = mod }));
    const step = b.step("test", "Run the compiler's tests");
    step.dependOn(&unit.step);
}
