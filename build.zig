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

    const cli_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/cli_test.zig"),
            .target = target,
            .optimize = test_optimize,
        }),
    });
    const run_cli_tests = b.addRunArtifact(cli_tests);
    // CLI tests subprocess the installed squidc binary. Pass its absolute
    // path through SQUIDC_BIN so tests don't depend on cwd or layout.
    run_cli_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
    run_cli_tests.step.dependOn(b.getInstallStep());

    // Constant-table contract test for diagnostic code strings. Imports the
    // CLI-internal `diagnostics_json` module directly to pin every code value.
    const diagnostics_json_mod = b.createModule(.{
        .root_source_file = b.path("src/diagnostics_json.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });
    const diagnostics_codes_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/diagnostics_codes_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
                .{ .name = "diagnostics_json", .module = diagnostics_json_mod },
            },
        }),
    });
    const run_diagnostics_codes_tests = b.addRunArtifact(diagnostics_codes_tests);

    const diagnostics_mod = b.createModule(.{
        .root_source_file = b.path("src/diagnostics.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });
    const source_map_mod = b.createModule(.{
        .root_source_file = b.path("src/source_map.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    _ = diagnostics_mod;
    _ = source_map_mod;

    const formatter_mod = b.createModule(.{
        .root_source_file = b.path("src/formatter.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });
    const formatter_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/formatter_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
                .{ .name = "formatter", .module = formatter_mod },
            },
        }),
    });
    const run_formatter_tests = b.addRunArtifact(formatter_tests);
    // The idempotency property test reads .sq files under examples/ and
    // tests/cases/fmt/ at runtime. @embedFile can't reach outside the test
    // module's package, so SQUID_ROOT supplies an absolute path the test
    // joins against. Same pattern as SQUIDC_BIN above.
    run_formatter_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");

    const lsp_mod = b.createModule(.{
        .root_source_file = b.path("src/lsp.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });
    const lsp_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/lsp_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
                .{ .name = "lsp", .module = lsp_mod },
            },
        }),
    });
    const run_lsp_tests = b.addRunArtifact(lsp_tests);
    run_lsp_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
    run_lsp_tests.step.dependOn(b.getInstallStep());

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_lexer_tests.step);
    test_step.dependOn(&run_parser_tests.step);
    test_step.dependOn(&run_interpreter_tests.step);
    test_step.dependOn(&run_effect_check_tests.step);
    test_step.dependOn(&run_type_check_tests.step);
    test_step.dependOn(&run_cli_tests.step);
    test_step.dependOn(&run_diagnostics_codes_tests.step);
    test_step.dependOn(&run_formatter_tests.step);
    test_step.dependOn(&run_lsp_tests.step);
}
