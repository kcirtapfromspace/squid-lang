const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const with_llvm_flag = b.option(bool, "with-llvm", "Build LLVM codegen backend");
    const llvm_flag = b.option(bool, "llvm", "Build LLVM codegen backend (alias for with-llvm)");
    const with_llvm = llvm_flag orelse with_llvm_flag orelse false;
    const llvm_config_exe = b.option([]const u8, "llvm-config", "Path to llvm-config") orelse
        b.graph.environ_map.get("LLVM_CONFIG") orelse
        "llvm-config";
    const llvm_info = if (with_llvm) discoverLlvm(b, llvm_config_exe) else null;
    const clang_path = discoverClang(b, if (llvm_info) |info| info.bindir else b.graph.environ_map.get("LLVM_BINDIR"));

    // The interpreter is recursion-heavy; Debug builds make `fib(30)` take
    // minutes. Default the test build to ReleaseSafe (still has bounds /
    // overflow / undefined-behavior checks) but honor an explicit user choice.
    const test_optimize: std.builtin.OptimizeMode = if (optimize == .Debug) .ReleaseSafe else optimize;

    const build_options = b.addOptions();
    build_options.addOption(bool, "with_llvm", with_llvm);

    const squid_mod = b.addModule("squid", .{
        .root_source_file = b.path("src/squid.zig"),
        .target = target,
        .optimize = optimize,
    });
    squid_mod.addOptions("build_options", build_options);

    if (llvm_info) |info| {
        applyLlvmConfig(squid_mod, info);
    }

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });
    const llm_bench_mod = b.createModule(.{
        .root_source_file = b.path("bench/llm/run.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });
    exe_mod.addImport("llm_bench", llm_bench_mod);
    exe_mod.addOptions("build_options", build_options);
    if (llvm_info) |info| applyLlvmConfig(exe_mod, info);
    const exe = b.addExecutable(.{
        .name = "squidc",
        .root_module = exe_mod,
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

    const stdlib_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/stdlib_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        }),
    });
    const run_stdlib_tests = b.addRunArtifact(stdlib_tests);

    const builtins_mod = b.createModule(.{
        .root_source_file = b.path("src/builtins.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    const stdlib_snapshot_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/stdlib_snapshot_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "builtins", .module = builtins_mod },
            },
        }),
    });
    const run_stdlib_snapshot_tests = b.addRunArtifact(stdlib_snapshot_tests);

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

    const import_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/import_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        }),
    });
    const run_import_tests = b.addRunArtifact(import_tests);

    const cli_test_mod = b.createModule(.{
        .root_source_file = b.path("tests/cli_test.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    cli_test_mod.addOptions("build_options", build_options);
    const cli_tests = b.addTest(.{ .root_module = cli_test_mod });
    const run_cli_tests = b.addRunArtifact(cli_tests);
    // CLI tests subprocess the installed squidc binary. Pass its absolute
    // path through SQUIDC_BIN so tests don't depend on cwd or layout.
    run_cli_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
    // SQUID_ROOT lets the print-parity test resolve examples/print_hello.sq
    // by absolute path, same convention as the formatter and codegen suites.
    run_cli_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
    run_cli_tests.step.dependOn(b.getInstallStep());

    const cli_surface_test_mod = b.createModule(.{
        .root_source_file = b.path("tests/cli_surface_test.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    cli_surface_test_mod.addOptions("build_options", build_options);
    const cli_surface_tests = b.addTest(.{ .root_module = cli_surface_test_mod });
    const run_cli_surface_tests = b.addRunArtifact(cli_surface_tests);
    run_cli_surface_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
    run_cli_surface_tests.step.dependOn(b.getInstallStep());

    const diagnostics_mod = b.createModule(.{
        .root_source_file = b.path("src/diagnostics.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });

    // Constant-table contract test for diagnostic code strings.
    const diagnostics_codes_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/diagnostics_codes_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
                .{ .name = "diagnostics", .module = diagnostics_mod },
            },
        }),
    });
    const run_diagnostics_codes_tests = b.addRunArtifact(diagnostics_codes_tests);

    const diagnostics_registry_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/diagnostics_registry_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
                .{ .name = "diagnostics", .module = diagnostics_mod },
            },
        }),
    });
    const run_diagnostics_registry_tests = b.addRunArtifact(diagnostics_registry_tests);
    run_diagnostics_registry_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
    run_diagnostics_registry_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
    run_diagnostics_registry_tests.step.dependOn(b.getInstallStep());

    const source_map_mod = b.createModule(.{
        .root_source_file = b.path("src/source_map.zig"),
        .target = target,
        .optimize = test_optimize,
    });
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
    // tests/cases/fmt-valid/ at runtime. @embedFile can't reach outside the test
    // module's package, so SQUID_ROOT supplies an absolute path the test
    // joins against. Same pattern as SQUIDC_BIN above.
    run_formatter_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
    run_formatter_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
    run_formatter_tests.step.dependOn(b.getInstallStep());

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
    run_lsp_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
    run_lsp_tests.step.dependOn(b.getInstallStep());

    const runtime_traps_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/runtime_traps_test.zig"),
            .target = target,
            .optimize = test_optimize,
        }),
    });
    const run_runtime_traps_tests = b.addRunArtifact(runtime_traps_tests);
    run_runtime_traps_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
    run_runtime_traps_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
    if (clang_path) |path| run_runtime_traps_tests.setEnvironmentVariable("CLANG_PATH", path);
    const runtime_traps_c_install = b.addInstallFileWithDir(b.path("runtime/squid_runtime.c"), .prefix, "runtime/squid_runtime.c");
    const runtime_traps_h_install = b.addInstallFileWithDir(b.path("runtime/squid_runtime.h"), .prefix, "runtime/squid_runtime.h");
    run_runtime_traps_tests.step.dependOn(&runtime_traps_c_install.step);
    run_runtime_traps_tests.step.dependOn(&runtime_traps_h_install.step);
    run_runtime_traps_tests.step.dependOn(b.getInstallStep());

    const llm_bench_test_mod = b.createModule(.{
        .root_source_file = b.path("bench/llm/run.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });
    const llm_bench_tests = b.addTest(.{ .root_module = llm_bench_test_mod });
    const run_llm_bench_tests = b.addRunArtifact(llm_bench_tests);
    run_llm_bench_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
    run_llm_bench_tests.step.dependOn(b.getInstallStep());

    const example_markdown_exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
            .{ .name = "llm_bench", .module = llm_bench_mod },
        },
    });
    example_markdown_exe_mod.addOptions("build_options", build_options);
    if (llvm_info) |info| applyLlvmConfig(example_markdown_exe_mod, info);
    const example_markdown_exe = b.addExecutable(.{
        .name = "squidc-markdown-tests",
        .root_module = example_markdown_exe_mod,
    });
    const install_example_markdown_exe = b.addInstallArtifact(example_markdown_exe, .{});

    const example_markdown_test_mod = b.createModule(.{
        .root_source_file = b.path("tests/example_markdown_test.zig"),
        .target = target,
        .optimize = test_optimize,
    });
    example_markdown_test_mod.addOptions("build_options", build_options);
    const example_markdown_tests = b.addTest(.{ .root_module = example_markdown_test_mod });
    const run_example_markdown_tests = b.addRunArtifact(example_markdown_tests);
    run_example_markdown_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc-markdown-tests"));
    run_example_markdown_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
    if (clang_path) |path| run_example_markdown_tests.setEnvironmentVariable("CLANG_PATH", path);
    if (llvm_info) |info| run_example_markdown_tests.setEnvironmentVariable("LLVM_BINDIR", info.bindir);
    run_example_markdown_tests.step.dependOn(&install_example_markdown_exe.step);

    const bench_step = b.step("bench", "Run Phase 6 native benchmark corpus");
    if (!with_llvm) {
        bench_step.dependOn(&b.addFail("zig build bench requires -Dwith-llvm=true").step);
    } else {
        const bench_exe = b.addExecutable(.{
            .name = "squid-bench",
            .root_module = b.createModule(.{
                .root_source_file = b.path("bench/run.zig"),
                .target = target,
                .optimize = .ReleaseSafe,
            }),
        });
        const run_bench = b.addRunArtifact(bench_exe);
        run_bench.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc"));
        run_bench.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
        if (llvm_info) |info| run_bench.setEnvironmentVariable("LLVM_BINDIR", info.bindir);
        run_bench.step.dependOn(b.getInstallStep());
        bench_step.dependOn(&run_bench.step);
    }

    // C emitter parity tests are available in default builds. They subprocess
    // squidc, compile emitted C with clang, then compare against the interpreter.
    const codegen_c_exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
            .{ .name = "llm_bench", .module = llm_bench_mod },
        },
    });
    codegen_c_exe_mod.addOptions("build_options", build_options);
    if (llvm_info) |info| applyLlvmConfig(codegen_c_exe_mod, info);
    const codegen_c_exe = b.addExecutable(.{
        .name = "squidc-codegen-c-tests",
        .root_module = codegen_c_exe_mod,
    });
    const install_codegen_c_exe = b.addInstallArtifact(codegen_c_exe, .{});

    const codegen_c_test_mod = b.createModule(.{
        .root_source_file = b.path("tests/codegen_c_test.zig"),
        .target = target,
        .optimize = test_optimize,
        .imports = &.{
            .{ .name = "squid", .module = squid_mod },
        },
    });
    codegen_c_test_mod.addOptions("build_options", build_options);
    const codegen_c_tests = b.addTest(.{ .root_module = codegen_c_test_mod });
    const run_codegen_c_tests = b.addRunArtifact(codegen_c_tests);
    run_codegen_c_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc-codegen-c-tests"));
    run_codegen_c_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
    if (clang_path) |path| run_codegen_c_tests.setEnvironmentVariable("CLANG_PATH", path);
    if (llvm_info) |info| run_codegen_c_tests.setEnvironmentVariable("LLVM_BINDIR", info.bindir);
    const runtime_c_install = b.addInstallFileWithDir(b.path("runtime/squid_runtime.c"), .prefix, "runtime/squid_runtime.c");
    const runtime_h_install = b.addInstallFileWithDir(b.path("runtime/squid_runtime.h"), .prefix, "runtime/squid_runtime.h");
    run_codegen_c_tests.step.dependOn(&runtime_c_install.step);
    run_codegen_c_tests.step.dependOn(&runtime_h_install.step);
    run_codegen_c_tests.step.dependOn(&install_codegen_c_exe.step);

    var maybe_run_codegen_tests: ?*std.Build.Step.Run = null;
    if (with_llvm) {
        // Codegen tests subprocess `squidc run` for parity comparison; the
        // tree-walking interpreter on Debug fib(30) takes minutes, so we
        // always build a separate `squidc` artifact at `test_optimize` for
        // the harness regardless of the top-level `-Doptimize=` choice.
        const codegen_exe_mod = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
                .{ .name = "llm_bench", .module = llm_bench_mod },
            },
        });
        codegen_exe_mod.addOptions("build_options", build_options);
        if (llvm_info) |info| applyLlvmConfig(codegen_exe_mod, info);
        const codegen_exe = b.addExecutable(.{
            .name = "squidc-codegen-tests",
            .root_module = codegen_exe_mod,
        });
        const install_codegen_exe = b.addInstallArtifact(codegen_exe, .{});

        const codegen_test_mod = b.createModule(.{
            .root_source_file = b.path("tests/codegen_test.zig"),
            .target = target,
            .optimize = test_optimize,
            .imports = &.{
                .{ .name = "squid", .module = squid_mod },
            },
        });
        codegen_test_mod.addOptions("build_options", build_options);
        if (llvm_info) |info| applyLlvmConfig(codegen_test_mod, info);

        const codegen_tests = b.addTest(.{
            .root_module = codegen_test_mod,
        });
        const run_codegen_tests = b.addRunArtifact(codegen_tests);
        run_codegen_tests.setEnvironmentVariable("SQUIDC_BIN", b.getInstallPath(.bin, "squidc-codegen-tests"));
        run_codegen_tests.setEnvironmentVariable("SQUID_ROOT", b.build_root.path orelse ".");
        if (llvm_info) |info| run_codegen_tests.setEnvironmentVariable("LLVM_BINDIR", info.bindir);
        const runtime_install = b.addInstallFileWithDir(b.path("runtime/squid_runtime.c"), .prefix, "runtime/squid_runtime.c");
        const runtime_header_install = b.addInstallFileWithDir(b.path("runtime/squid_runtime.h"), .prefix, "runtime/squid_runtime.h");
        run_codegen_tests.step.dependOn(&runtime_install.step);
        run_codegen_tests.step.dependOn(&runtime_header_install.step);
        run_codegen_tests.step.dependOn(&install_codegen_exe.step);
        maybe_run_codegen_tests = run_codegen_tests;
    }

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_lexer_tests.step);
    test_step.dependOn(&run_parser_tests.step);
    test_step.dependOn(&run_interpreter_tests.step);
    test_step.dependOn(&run_stdlib_tests.step);
    test_step.dependOn(&run_stdlib_snapshot_tests.step);
    test_step.dependOn(&run_effect_check_tests.step);
    test_step.dependOn(&run_type_check_tests.step);
    test_step.dependOn(&run_import_tests.step);
    test_step.dependOn(&run_cli_tests.step);
    test_step.dependOn(&run_cli_surface_tests.step);
    test_step.dependOn(&run_diagnostics_codes_tests.step);
    test_step.dependOn(&run_diagnostics_registry_tests.step);
    test_step.dependOn(&run_formatter_tests.step);
    test_step.dependOn(&run_lsp_tests.step);
    test_step.dependOn(&run_runtime_traps_tests.step);
    test_step.dependOn(&run_llm_bench_tests.step);
    test_step.dependOn(&run_example_markdown_tests.step);
    test_step.dependOn(&run_codegen_c_tests.step);
    if (maybe_run_codegen_tests) |run_codegen_tests| {
        test_step.dependOn(&run_codegen_tests.step);
    }
}

const LlvmConfig = struct {
    include_dir: []const u8,
    lib_dir: []const u8,
    lib_names: []const []const u8,
    bindir: []const u8,
    ldflag_lib_dirs: []const []const u8,
};

fn discoverLlvm(b: *std.Build, llvm_config: []const u8) LlvmConfig {
    const version = runLlvmConfig(b, llvm_config, &.{"--version"});
    const major = parseLlvmMajor(version) orelse std.process.fatal(
        "could not parse LLVM version from `{s}` output: {s}",
        .{ llvm_config, version },
    );
    if (major < 18) {
        std.process.fatal("LLVM 18+ is required for -Dwith-llvm=true; `{s}` reported {s}", .{ llvm_config, version });
    }

    const libnames_output = runLlvmConfig(b, llvm_config, &.{ "--libnames", "core", "analysis", "bitwriter" });
    const ldflags_output = runLlvmConfig(b, llvm_config, &.{"--ldflags"});
    return .{
        .include_dir = runLlvmConfig(b, llvm_config, &.{"--includedir"}),
        .lib_dir = runLlvmConfig(b, llvm_config, &.{"--libdir"}),
        .lib_names = parseLibNames(b, libnames_output),
        .bindir = runLlvmConfig(b, llvm_config, &.{"--bindir"}),
        .ldflag_lib_dirs = parseLdflagLibDirs(b, ldflags_output),
    };
}

fn runLlvmConfig(b: *std.Build, llvm_config: []const u8, args: []const []const u8) []const u8 {
    var argv = std.ArrayList([]const u8).empty;
    argv.append(b.allocator, llvm_config) catch @panic("OOM");
    argv.appendSlice(b.allocator, args) catch @panic("OOM");

    var code: u8 = 0;
    const raw = b.runAllowFail(argv.items, &code, .inherit) catch |err| {
        switch (err) {
            error.FileNotFound => std.process.fatal(
                "llvm-config not found; install LLVM 18+ or set LLVM_CONFIG=/path/to/llvm-config (tried `{s}`)",
                .{llvm_config},
            ),
            else => std.process.fatal("failed to run `{s}`: {t}", .{ llvm_config, err }),
        }
    };
    return std.mem.trim(u8, raw, " \t\r\n");
}

fn parseLlvmMajor(version: []const u8) ?u32 {
    const dot = std.mem.indexOfScalar(u8, version, '.') orelse version.len;
    return std.fmt.parseInt(u32, version[0..dot], 10) catch null;
}

fn parseLibNames(b: *std.Build, output: []const u8) []const []const u8 {
    var names = std.ArrayList([]const u8).empty;
    var it = std.mem.tokenizeAny(u8, output, " \t\r\n");
    while (it.next()) |token| {
        const normalized = normalizeLibName(token);
        if (normalized.len == 0) continue;
        names.append(b.allocator, b.dupe(normalized)) catch @panic("OOM");
    }
    return names.toOwnedSlice(b.allocator) catch @panic("OOM");
}

fn normalizeLibName(token: []const u8) []const u8 {
    var name = token;
    if (std.mem.startsWith(u8, name, "-l")) name = name[2..];
    if (std.mem.startsWith(u8, name, "lib")) name = name[3..];
    if (std.mem.indexOf(u8, name, ".so")) |idx| name = name[0..idx];
    inline for (.{ ".dylib", ".a", ".lib" }) |suffix| {
        if (std.mem.endsWith(u8, name, suffix)) name = name[0 .. name.len - suffix.len];
    }
    return name;
}

fn parseLdflagLibDirs(b: *std.Build, output: []const u8) []const []const u8 {
    var dirs = std.ArrayList([]const u8).empty;
    var pending_l = false;
    var it = std.mem.tokenizeAny(u8, output, " \t\r\n");
    while (it.next()) |token| {
        if (pending_l) {
            dirs.append(b.allocator, b.dupe(token)) catch @panic("OOM");
            pending_l = false;
            continue;
        }
        if (std.mem.eql(u8, token, "-L")) {
            pending_l = true;
        } else if (std.mem.startsWith(u8, token, "-L") and token.len > 2) {
            dirs.append(b.allocator, b.dupe(token[2..])) catch @panic("OOM");
        }
    }
    return dirs.toOwnedSlice(b.allocator) catch @panic("OOM");
}

fn applyLlvmConfig(module: *std.Build.Module, info: LlvmConfig) void {
    module.addIncludePath(.{ .cwd_relative = info.include_dir });
    module.addLibraryPath(.{ .cwd_relative = info.lib_dir });
    for (info.ldflag_lib_dirs) |dir| {
        if (!std.mem.eql(u8, dir, info.lib_dir)) {
            module.addLibraryPath(.{ .cwd_relative = dir });
        }
    }
    for (info.lib_names) |name| module.linkSystemLibrary(name, .{});
    module.linkSystemLibrary("c", .{});
}

fn discoverClang(b: *std.Build, llvm_bindir: ?[]const u8) ?[]const u8 {
    if (llvm_bindir) |bindir| {
        const candidate = b.pathJoin(&.{ bindir, "clang" });
        if (probeClang(b, candidate)) return candidate;
    }
    const path_clang = b.findProgram(&.{"clang"}, &.{}) catch return null;
    if (probeClang(b, path_clang)) return path_clang;
    return null;
}

fn probeClang(b: *std.Build, clang: []const u8) bool {
    var code: u8 = 0;
    const stdout = b.runAllowFail(&.{ clang, "--version" }, &code, .ignore) catch return false;
    b.allocator.free(stdout);
    return true;
}
