const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The interpreter is recursion-heavy; Debug builds make `fib(30)` take
    // minutes. Default the test build to ReleaseSafe (still has bounds /
    // overflow / undefined-behavior checks) but honor an explicit user choice.
    const test_optimize: std.builtin.OptimizeMode = if (optimize == .Debug) .ReleaseSafe else optimize;

    const squid_mod = b.addModule("squid", .{
        .root_source_file = b.path("src/squid.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "squidc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run squidc");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);

    const lexer_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/lexer_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        }),
    });
    const run_lexer_tests = b.addRunArtifact(lexer_tests);

    const parser_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/parser_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        }),
    });
    const run_parser_tests = b.addRunArtifact(parser_tests);

    const interpreter_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/interpreter_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        }),
    });
    const run_interpreter_tests = b.addRunArtifact(interpreter_tests);

    const effect_check_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/effect_check_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        }),
    });
    const run_effect_check_tests = b.addRunArtifact(effect_check_tests);

    const type_check_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/type_check_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        }),
    });
    const run_type_check_tests = b.addRunArtifact(type_check_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_lexer_tests.step);
    test_step.dependOn(&run_parser_tests.step);
    test_step.dependOn(&run_interpreter_tests.step);
    test_step.dependOn(&run_effect_check_tests.step);
    test_step.dependOn(&run_type_check_tests.step);
}
