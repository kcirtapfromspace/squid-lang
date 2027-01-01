//! The `squidc` command.
const std = @import("std");
const Io = std.Io;
const diag = @import("diag.zig");
const sema = @import("sema.zig");
const codegen = @import("codegen.zig");
const project = @import("project.zig");
const parser = @import("parser.zig");
const format = @import("format.zig");
const doc = @import("doc.zig");
const lsp = @import("lsp.zig");
const profile = @import("profile.zig");
const types = @import("types.zig");
const topics = @import("topics.zig");
const web = @import("web.zig");
const Allocator = std.mem.Allocator;

extern fn sq_native(dir: [*:0]const u8, code: [*:0]const u8, flags: [*]const [*:0]const u8, nf: c_int, libs: [*]const [*:0]const u8, nl: c_int) [*:0]u8;

pub const version = "0.0.4-dev";

const usage =
    \\squidc {s}: the Squid compiler
    \\
    \\  squidc new NAME               start a project
    \\  squidc check [PATH]           look for mistakes          --json for one JSON object a line
    \\  squidc run [PATH] [-- ARGS]   build and run              --target wasm to run as WebAssembly
    \\  squidc test [PATH]            run the tests              --filter TEXT, --samples N, --seed HEX, --json
    \\  squidc prove [PATH]           what can never go wrong    --all, --filter TEXT, --json
    \\  squidc build [PATH] [-o OUT]  an optimised program       in build/ without -o; --emit-c; --target wasm|web
    \\                                  --confined: stop where the system cannot hold it to what `main` says; --unconfined
    \\    run, test, build              --sanitize (address, undefined, leaks) or --sanitize=thread (native)
    \\  squidc profile [PATH] [-- ARGS]  where the time goes     --json, --folded FILE for a flame graph viewer
    \\                                  --exact-copies counts every copy on write
    \\  squidc debug [PATH] [-- ARGS]  hold it, step, look inside  --dap for editors
    \\  squidc fmt [PATHS]            lay the code out           --check only says which files differ
    \\  squidc fix [PATH]             apply the fixes that `check` suggests
    \\  squidc doc std/NAME [ITEM]    what a module offers       also ./file.sq; alone it lists the modules
    \\  squidc guide [TOPIC]          the language on one page  a topic is a chapter: types, errors, threads, web ...
    \\  squidc lsp                    the language server for editors
    \\  squidc add NAME --path DIR    use a package              or --git URL --rev TAG
    \\  squidc fetch                  download the git packages
    \\  squidc version
    \\
    \\PATH is a .sq file or a folder with a squid.toml. Without one, it is the project you are in.
    \\
;

const App = struct {
    a: Allocator,
    io: Io,
    env: *std.process.Environ.Map,
    diags: diag.Diags,
    path: ?[]const u8 = null,
    paths: std.ArrayList([]const u8) = .empty,
    check: bool = false,
    json: bool = false,
    emit_c: bool = false,
    release: bool = false,
    out: ?[]const u8 = null,
    filter: ?[]const u8 = null,
    folded: ?[]const u8 = null,
    exact_copies: bool = false,
    names: std.StringHashMapUnmanaged(codegen.Name) = .empty,
    thread_sanitize: bool = false,
    sanitize: bool = false,
    /// `--confined`: it stops where the kernel cannot hold it to what `main` says. `--unconfined`: nobody holds it.
    confined: bool = false,
    unconfined: bool = false,
    target: types.Target = .native,
    dep_path: ?[]const u8 = null,
    dep_git: ?[]const u8 = null,
    dep_rev: ?[]const u8 = null,
    sampling: std.ArrayList([]const u8) = .empty,
    rest: []const []const u8 = &.{},

    fn fatal(comptime fmt: []const u8, args: anytype) noreturn {
        std.debug.print("squidc: " ++ fmt ++ "\n", args);
        std.process.exit(2);
    }

    fn cacheDir(app: *App) []const u8 {
        if (app.env.get("SQUID_CACHE")) |x| return x;
        const home = app.env.get("HOME") orelse "/tmp";
        if (@import("builtin").os.tag == .macos) return std.fs.path.join(app.a, &.{ home, "Library/Caches/squid" }) catch unreachable;
        if (app.env.get("XDG_CACHE_HOME")) |x| return std.fs.path.join(app.a, &.{ x, "squid" }) catch unreachable;
        return std.fs.path.join(app.a, &.{ home, ".cache/squid" }) catch unreachable;
    }

    /// Reads everything and checks it. Prints what is wrong and leaves if anything is.
    fn front(app: *App, tests: bool) !Program {
        const f = try app.analyse(tests);
        try app.report();
        return f;
    }

    const Program = struct { p: *project.Project, s: *sema.Sema };

    fn analyse(app: *App, tests: bool) !Program {
        const p = try app.a.create(project.Project);
        p.* = try .init(app.a, app.io, &app.diags, app.cacheDir());
        try app.locate(p, tests);
        const s = try app.a.create(sema.Sema);
        s.* = try .init(app.a, &app.diags, p.packages.items, p.modules.items, p.root);
        s.target = app.target;
        // A file that does not parse would only add confusion.
        if (app.diags.errors == 0) try s.run();
        return .{ .p = p, .s = s };
    }

    fn locate(app: *App, p: *project.Project, tests: bool) !void {
        const given = p.join(&.{ p.cwd, app.path orelse "." });
        const stat = app.statFile(given) catch fatal("there is no {s}", .{app.path orelse "."});
        if (stat.kind != .directory) {
            const dir = std.fs.path.dirname(given).?;
            const pkg = try p.openPackage(p.findRoot(dir) orelse dir, null);
            p.root = try p.load(given, pkg) orelse fatal("cannot read {s}", .{given});
            return;
        }
        const dir = p.findRoot(given) orelse fatal("there is no squid.toml in {s} or above it; name a .sq file, or start a project with `squidc new NAME`", .{app.path orelse "this folder"});
        const pkg = try p.openPackage(dir, null);
        const m = p.manifests.items[pkg];
        for ([_][]const u8{ m.entry, m.lib }) |e| if (try p.load(p.join(&.{ dir, e }), pkg)) |id| {
            p.root = id;
            break;
        };
        if (p.root == 0 and app.diags.errors == 0) fatal("the project has neither {s} nor {s}", .{ m.entry, m.lib });
        if (!tests) return;
        // Files that only tests use.
        for ([_][]const u8{ "src", "tests" }) |sub| try app.loadAll(p, pkg, p.join(&.{ dir, sub }), "");
    }

    fn loadAll(app: *App, p: *project.Project, pkg: u32, dir: []const u8, but: []const u8) !void {
        var d = Io.Dir.cwd().openDir(app.io, dir, .{ .iterate = true }) catch return;
        defer d.close(app.io);
        var w = try d.walk(app.a);
        var names: std.ArrayList([]const u8) = .empty;
        while (try w.next(app.io)) |e| if (e.kind == .file and std.mem.endsWith(u8, e.basename, ".sq")) try names.append(app.a, try app.a.dupe(u8, e.path));
        // A folder has them in an order of its own, on Linux another one on each machine.
        std.mem.sort([]const u8, names.items, {}, byName);
        for (names.items) |name| {
            const file = p.join(&.{ dir, name });
            if (!std.mem.eql(u8, file, but)) _ = try p.load(file, pkg);
        }
    }

    fn byName(_: void, x: []const u8, y: []const u8) bool {
        return std.mem.lessThan(u8, x, y);
    }

    fn writeJson(app: *App, w: *Io.Writer) !void {
        try app.diags.json(w);
        try w.flush();
    }

    fn report(app: *App) !void {
        app.diags.sort();
        var buf: [4096]u8 = undefined;
        if (app.json) {
            var w = Io.File.stdout().writerStreaming(app.io, &buf);
            app.writeJson(&w.interface) catch |e| {
                if (w.err == null or w.err.? != error.BrokenPipe) return e;
            };
        } else {
            var w = Io.File.stderr().writerStreaming(app.io, &buf);
            try app.diags.text(&w.interface);
            if (app.diags.errors > 0) try w.interface.print("{d} error{s}\n", .{ app.diags.errors, if (app.diags.errors == 1) "" else "s" });
            try w.interface.flush();
        }
        if (app.diags.errors > 0) std.process.exit(1);
    }

    /// The whole program as one C file.
    fn cCode(app: *App, p: *project.Project, s: *sema.Sema, options: codegen.Options) !struct { code: []const u8, libs: []const []const u8 } {
        const out = codegen.generate(s, options);
        app.names = out.names;
        var c: std.ArrayList(u8) = .empty;
        var libs: std.ArrayList([]const u8) = .empty;
        try libs.appendSlice(app.a, out.libs);
        try c.appendSlice(app.a, project.runtime_h);
        if (options.target == .native) try c.appendSlice(app.a, noInclude(project.trace_c));
        try c.appendSlice(app.a, noInclude(project.runtime_c));
        if (options.lines) try c.appendSlice(app.a, noInclude(project.profile_c));
        const dials = for (p.modules.items) |m| {
            if (std.mem.eql(u8, m.name, "std/net") or std.mem.eql(u8, m.name, "std/postgres")) break true;
        } else false;
        if (options.target == .native and (dials or out.may >= 64)) try c.appendSlice(app.a, noInclude(project.dial_c));
        if (out.may >= 64) try c.appendSlice(app.a, noInclude(project.gate_c));
        if (options.target == .native) try c.appendSlice(app.a, noInclude(project.confine_c));
        try c.appendSlice(app.a, "\n// native modules\n");
        const runtime_end = c.items.len;
        // The inner ones last: `_h2.c` knows what is in http.c.
        for ([_]bool{ false, true }) |inner| for (p.modules.items) |m| if (std.mem.startsWith(u8, m.name, "std/") and (m.name[4] == '_') == inner) for (project.libs) |l| if (std.mem.eql(u8, l.name, m.name[4..]) and l.c.len > 0) {
            // `// link: curl` on the first line.
            if (std.mem.startsWith(u8, l.c, "// link: ")) {
                var it = std.mem.tokenizeScalar(u8, l.c[9 .. std.mem.indexOfScalar(u8, l.c, '\n') orelse l.c.len], ' ');
                while (it.next()) |x| try libs.append(app.a, x);
            }
            try c.appendSlice(app.a, noInclude(l.c));
        };
        for (libs.items) |lib| {
            if (std.mem.eql(u8, lib, "curl")) {
                try c.insertSlice(app.a, runtime_end, noInclude(@embedFile("lib/runtime/tls.c")));
                break;
            }
        }
        // A server with a certificate. After the modules, since it knows what is in http.c.
        for (out.libs) |lib| if (std.mem.eql(u8, lib, "ssl")) {
            try c.appendSlice(app.a, noInclude(@embedFile("lib/runtime/ssl.c")));
            try c.appendSlice(app.a, noInclude(@embedFile("lib/runtime/quic.c")));
        };
        try c.appendSlice(app.a, out.code);
        return .{ .code = c.items, .libs = libs.items };
    }

    fn noInclude(c: []const u8) []const u8 {
        const line = "#include \"squid.h\"\n";
        const i = std.mem.indexOf(u8, c, line) orelse return c;
        return c[i + line.len ..];
    }

    fn findInPath(app: *App, name: []const u8) ?[]const u8 {
        const path = app.env.get("PATH") orelse return null;
        var it = std.mem.splitScalar(u8, path, ':');
        while (it.next()) |dir| {
            if (dir.len == 0) continue;
            const full = std.fs.path.join(app.a, &.{ dir, name }) catch @panic("out of memory");
            const stat = app.statFile(full) catch continue;
            if (stat.kind == .file) {
                Io.Dir.cwd().access(app.io, full, .{ .execute = true }) catch continue;
                return full;
            }
        }
        return null;
    }

    fn wasmCompiler(app: *App, argv: *std.ArrayList([]const u8)) !struct { name: []const u8, is_zig: bool } {
        if (app.env.get("SQUID_WASM_CC")) |x| if (x.len > 0) {
            var it = std.mem.tokenizeScalar(u8, x, ' ');
            const first = it.next() orelse fatal("SQUID_WASM_CC is empty", .{});
            try argv.append(app.a, first);
            while (it.next()) |tok| try argv.append(app.a, tok);
            return .{ .name = first, .is_zig = std.mem.eql(u8, std.fs.path.basename(first), "zig") };
        };
        if (app.findInPath("zig") != null) {
            try argv.appendSlice(app.a, &.{ "zig", "cc", "-target", "wasm32-wasi" });
            return .{ .name = "zig", .is_zig = true };
        }
        if (app.env.get("WASI_SDK_PATH")) |sdk| if (sdk.len > 0) {
            const sdk_cc = try std.fs.path.join(app.a, &.{ sdk, "bin", "clang" });
            const cc = if (Io.Dir.cwd().access(app.io, sdk_cc, .{ .execute = true })) |_| sdk_cc else |_| fatal("there is no compiler at {s}; look at WASI_SDK_PATH", .{sdk_cc});
            const sysroot = app.diags.print("--sysroot={s}/share/wasi-sysroot", .{sdk});
            try argv.appendSlice(app.a, &.{ cc, "--target=wasm32-wasip1", sysroot });
            return .{ .name = cc, .is_zig = false };
        };
        fatal("no WebAssembly C compiler found; install zig or wasi-sdk (set WASI_SDK_PATH), or set SQUID_WASM_CC", .{});
    }

    /// The C compiler that came with squidc, LLVM in a folder of its own. It knows no libraries of the system, only C itself.
    fn ownCc(app: *App, p: *project.Project) ?[]const u8 {
        const home = app.env.get("SQUID_HOME") orelse p.diags.print("{s}/.local/share/squid", .{app.env.get("HOME") orelse ""});
        const cc = p.diags.print("{s}/cc", .{home});
        return if (p.exists(cc)) cc else null;
    }

    /// What the C compiler defines by itself, or nothing if it does not know one of the flags.
    fn defines(app: *App, cc: []const u8, extra: []const []const u8) ?[]const u8 {
        var argv: std.ArrayList([]const u8) = .empty;
        argv.appendSlice(app.a, &.{ cc, "-Werror", "-Wno-unused-command-line-argument" }) catch return null;
        argv.appendSlice(app.a, extra) catch return null;
        // Its own flags may name another system.
        var it = std.mem.tokenizeScalar(u8, app.env.get("SQUID_CFLAGS") orelse "", ' ');
        while (it.next()) |f| argv.append(app.a, f) catch return null;
        argv.appendSlice(app.a, &.{ "-dM", "-E", "-x", "c", "/dev/null" }) catch return null;
        const r = std.process.run(app.a, app.io, .{ .argv = argv.items }) catch return null;
        return if (r.term == .exited and r.term.exited == 0) r.stdout else null;
    }

    /// Runs the C compiler unless the same code was built before. Gives the program's path.
    fn compile(app: *App, p: *project.Project, s: *sema.Sema, options: codegen.Options) ![]const u8 {
        var opts = options;
        opts.target = app.target;
        const c = try app.cCode(p, s, opts);
        var argv: std.ArrayList([]const u8) = .empty;
        // C may assume that every loop ends. A `while true` that only computes would become a trap.
        var cc_name: []const u8 = undefined;
        var link: std.ArrayList([]const u8) = .empty;
        if (app.target.isWasm()) {
            const wcc = try app.wasmCompiler(&argv);
            cc_name = wcc.name;
            try argv.appendSlice(app.a, &.{ "-std=gnu17", "-fno-strict-aliasing", "-fno-finite-loops", "-ffp-contract=off", "-w", "-Wl,-z,stack-size=8388608" });
            if (!wcc.is_zig) try argv.append(app.a, "-Wl,--stack-first");
            if (app.target == .web) {
                try argv.appendSlice(app.a, &.{ "-Oz", "-DSQ_WEB", "-mexec-model=reactor", "-ffunction-sections", "-fdata-sections", "-Wl,--gc-sections", "-s" });
            } else {
                try argv.append(app.a, if (app.release) "-O2" else "-O1");
                if (app.release) try argv.appendSlice(app.a, &.{ "-ffunction-sections", "-fdata-sections", "-Wl,--gc-sections", "-s" });
            }
            if (app.sanitize) try argv.append(app.a, "-DSQ_LEAKS");
        } else {
            const alone = c.libs.len == 0 and !app.sanitize and !app.thread_sanitize and !options.lines;
            cc_name = app.env.get("SQUID_CC") orelse app.env.get("CC") orelse (if (alone) app.ownCc(p) else null) orelse "cc";
            try argv.appendSlice(app.a, &.{ cc_name, "-std=gnu17", if (app.release) "-O3" else "-O1", "-fno-strict-aliasing", "-fno-finite-loops", "-ffp-contract=off", "-w", "-pthread", "-fno-omit-frame-pointer" });
            if (!app.release) try argv.appendSlice(app.a, &.{ "-DSQ_DEV", "-fno-optimize-sibling-calls" });
            // On a Mac, Apple's Clang makes a function of its own of each path that ends in a trap, and the linker keeps one of those that are alike.
            // A trace then names a function that never ran.
            const wanted: []const []const u8 = if (@import("builtin").os.tag == .macos) &.{ "-Xclang", "-fno-split-cold-code" } else &.{"-fstack-clash-protection"};
            // It also says what it builds for, which need not be this system.
            var known = app.defines(cc_name, wanted);
            if (known != null) try argv.appendSlice(app.a, wanted) else known = app.defines(cc_name, &.{});
            // What nobody calls stays out of the program. The tools below bring code of their own, which only they know the use of.
            // `-Wl,--no-gc-sections` in SQUID_CFLAGS keeps it, for C that finds its own sections.
            if (app.release and !app.sanitize and !app.thread_sanitize and !options.lines) if (known) |m| {
                if (std.mem.indexOf(u8, m, "#define __APPLE__ ") != null) try link.append(app.a, "-Wl,-dead_strip");
                if (std.mem.indexOf(u8, m, "#define __ELF__ ") != null and std.mem.indexOf(u8, app.env.get("SQUID_CFLAGS") orelse "", "gc-sections") == null) {
                    try argv.appendSlice(app.a, &.{ "-ffunction-sections", "-fdata-sections" });
                    try link.append(app.a, "-Wl,--gc-sections"); // Only here: `zig cc -c` would leave out everything.
                }
            };
            // The reports need the lines. With all about the variables too, Clang on Linux took 40 seconds for a program that now takes 6.
            if (app.thread_sanitize) try argv.appendSlice(app.a, &.{ "-g1", "-DSQ_TSAN", "-fsanitize=thread" });
            if (app.sanitize) try argv.appendSlice(app.a, &.{ "-g1", "-DSQ_LEAKS", "-fsanitize=address,undefined", "-fno-sanitize-recover=all" });
            if (options.lines) try argv.appendSlice(app.a, &.{ "-g", "-DSQ_PROFILE", "-fno-optimize-sibling-calls" });
            if (options.lines and app.exact_copies) try argv.append(app.a, "-DSQ_EXACT_COPIES");
            // The sanitizers and the profiler open files and start programs themselves.
            if (app.unconfined or options.lines or app.sanitize or app.thread_sanitize) try argv.append(app.a, "-DSQ_UNCONFINED");
            if (app.confined) try argv.append(app.a, "-DSQ_CONFINED");
        }
        if (app.env.get("SQUID_CFLAGS")) |x| {
            var it = std.mem.tokenizeScalar(u8, x, ' ');
            while (it.next()) |f| try argv.append(app.a, f);
        }
        for (c.libs) |l| {
            if (std.mem.endsWith(u8, l, ".framework")) {
                try link.appendSlice(app.a, &.{ "-framework", l[0 .. l.len - ".framework".len] });
                continue;
            }
            if (std.mem.eql(u8, l, "pq")) if (app.pqLibDir(p)) |lib_dir| {
                try link.append(app.a, p.diags.print("-L{s}", .{lib_dir}));
                // A Mac library knows its own place.
                if (@import("builtin").os.tag != .macos) try link.append(app.a, p.diags.print("-Wl,-rpath,{s}", .{lib_dir}));
            };
            if (std.mem.eql(u8, l, "ssl")) for ([_][]const u8{ "/opt/homebrew/opt/openssl@3/lib", "/usr/local/opt/openssl@3/lib" }) |dir| {
                if (p.exists(dir)) try link.append(app.a, p.diags.print("-L{s}", .{dir}));
            };
            try link.append(app.a, p.diags.print("-l{s}", .{l}));
            if (std.mem.eql(u8, l, "ssl")) try link.append(app.a, "-lcrypto");
        }
        if (options.lines and @import("builtin").os.tag == .linux) try link.appendSlice(app.a, &.{ "-ldl", "-lrt" });
        if (!app.target.isWasm()) {
            const dir = p.join(&.{ app.cacheDir(), "build", "objects" });
            Io.Dir.cwd().createDirPath(app.io, dir) catch |e| fatal("cannot make {s}: {t}", .{ dir, e });
            const nf = argv.items.len;
            try argv.append(app.a, "-lm");
            try argv.appendSlice(app.a, link.items);
            const args = try app.a.alloc([*:0]const u8, argv.items.len);
            for (argv.items, args) |arg, *dest| dest.* = try app.a.dupeZ(u8, arg);
            const raw = sq_native(try app.a.dupeZ(u8, dir), try app.a.dupeZ(u8, c.code), args.ptr, @intCast(nf), args.ptr + nf, @intCast(args.len - nf));
            defer std.c.free(raw);
            const result = std.mem.span(raw);
            const msg = result[1..];
            if (result[0] == '=') return try app.a.dupe(u8, msg);
            if (result[0] == '!') fatal("{s}", .{msg});
            const hint = missingLibHint(c.libs, msg) orelse p.diags.print("the C compiler failed. If it is not about a missing library, this is a bug in squidc; the code is in {s}", .{dir});
            std.debug.print("{s}\nsquidc: {s}\n", .{ msg, hint });
            std.process.exit(3);
        }
        const where = p.modules.items[p.root];
        const tag = switch (app.target) {
            .native => "",
            .wasm => "-wasm",
            .web => "-web",
        };
        const name = p.diags.print("{s}-{x:0>16}{s}{s}", .{ std.fs.path.basename(where.name), std.hash.Wyhash.hash(1, p.join(&.{ p.packages.items[where.package].dir, where.name })), tag, if (options.tests) "-test" else if (options.lines) "-profile" else if (app.release) "-release" else "" });
        const dir = p.join(&.{ app.cacheDir(), "build", name });
        Io.Dir.cwd().createDirPath(app.io, dir) catch |e| fatal("cannot make {s}: {t}", .{ dir, e });
        const c_path = p.join(&.{ dir, "main.c" });
        const bin = p.join(&.{ dir, if (app.target.isWasm()) "program.wasm" else "program" });
        const key_path = p.join(&.{ dir, "key" });
        var h: std.hash.Wyhash = .init(2);
        for (argv.items) |x| {
            h.update(x);
            h.update("\x00");
        }
        h.update(c.code);
        const key = p.diags.print("{x:0>16}", .{h.final()});
        const old = Io.Dir.cwd().readFileAlloc(app.io, key_path, app.a, .limited(64)) catch "";
        if (std.mem.eql(u8, old, key) and p.exists(bin)) return bin;
        Io.Dir.cwd().deleteFile(app.io, key_path) catch {};
        const pid = std.posix.system.getpid();
        const temp_c = p.diags.print("{s}.{d}", .{ c_path, pid });
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = temp_c, .data = c.code });
        try Io.Dir.rename(Io.Dir.cwd(), temp_c, Io.Dir.cwd(), c_path, app.io);
        // Built aside, so that a program that is running stays whole.
        // The Mac keeps line numbers in a folder with the program's name, so there the name must be right.
        const fresh = if (options.lines) bin else if (app.target.isWasm()) p.diags.print("{s}/program.{d}.wasm", .{ dir, pid }) else p.diags.print("{s}.{d}", .{ bin, pid });
        if (options.lines) Io.Dir.cwd().deleteFile(app.io, bin) catch {};
        try argv.appendSlice(app.a, &.{ "-o", fresh, c_path, "-lm" });
        try argv.appendSlice(app.a, link.items);
        const r = std.process.run(app.a, app.io, .{ .argv = argv.items }) catch |e| fatal("cannot run the C compiler `{s}`: {t}; set {s} to another one", .{ cc_name, e, if (app.target.isWasm()) "SQUID_WASM_CC" else "SQUID_CC" });
        if (r.term != .exited or r.term.exited != 0) {
            if (missingLibHint(c.libs, r.stderr)) |hint| {
                std.debug.print("{s}\nsquidc: {s}\n", .{ r.stderr, hint });
            } else {
                std.debug.print("{s}\nsquidc: the C compiler failed. If it is not about a missing library, this is a bug in squidc; the code is in {s}\n", .{ r.stderr, c_path });
            }
            std.process.exit(3);
        }
        if (!options.lines) try Io.Dir.rename(Io.Dir.cwd(), fresh, Io.Dir.cwd(), bin, app.io);
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = key_path, .data = key });
        return bin;
    }

    fn pqLibDir(app: *App, p: *project.Project) ?[]const u8 {
        if (std.process.run(app.a, app.io, .{ .argv = &.{ "pg_config", "--libdir" } })) |res| {
            if (res.term == .exited and res.term.exited == 0) {
                const dir = std.mem.trim(u8, res.stdout, " \t\r\n");
                if (dir.len > 0) return dir;
            }
        } else |_| {}
        for ([_][]const u8{ "/opt/homebrew/opt/libpq/lib", "/usr/local/opt/libpq/lib" }) |dir| {
            if (p.exists(dir)) return dir;
        }
        return null;
    }

    fn missingLibHint(libs: []const []const u8, stderr: []const u8) ?[]const u8 {
        const hints = [_][4][]const u8{
            .{ "pq", "-lpq", "libpq", "libpq was not found; install it with `brew install libpq` (macOS) or `apt install libpq-dev` (Debian/Ubuntu)" },
            .{ "curl", "-lcurl", "curl/curl.h", "libcurl was not found; install it with `brew install curl` (macOS) or `apt install libcurl4-openssl-dev` (Debian/Ubuntu)" },
            .{ "sqlite3", "-lsqlite3", "sqlite3.h", "libsqlite3 was not found; install it with `brew install sqlite` (macOS) or `apt install libsqlite3-dev` (Debian/Ubuntu)" },
            .{ "ssl", "-lssl", "library 'crypto'", "OpenSSL was not found; install it with `brew install openssl@3` (macOS) or `apt install libssl-dev` (Debian/Ubuntu)" },
            .{ "z", "-lz", "zlib.h", "zlib was not found; install it with `brew install zlib` (macOS) or `apt install zlib1g-dev` (Debian/Ubuntu)" },
        };
        for (libs) |l| {
            for (hints) |h| {
                if (!std.mem.eql(u8, l, h[0])) continue;
                var quoted_buf: [32]u8 = undefined;
                const quoted = std.fmt.bufPrint(&quoted_buf, "library '{s}'", .{l}) catch continue;
                if (std.mem.indexOf(u8, stderr, h[1]) != null or
                    std.mem.indexOf(u8, stderr, h[2]) != null or
                    std.mem.indexOf(u8, stderr, quoted) != null)
                {
                    return h[3];
                }
            }
        }
        return null;
    }
    const node_wasi_loader =
        \\import { existsSync, readFileSync } from "node:fs";
        \\import { tmpdir } from "node:os";
        \\import { WASI } from "node:wasi";
        \\
        \\const [wasmPath, ...rest] = process.argv.slice(2);
        \\const preopens = { ".": process.cwd() };
        \\const tmp = process.env.TMPDIR || tmpdir();
        \\if (existsSync(tmp)) preopens["/tmp"] = tmp;
        \\const wasi = new WASI({
        \\  version: "preview1",
        \\  args: [wasmPath, ...rest],
        \\  env: process.env,
        \\  preopens,
        \\  returnOnExit: true,
        \\});
        \\const mod = await WebAssembly.compile(readFileSync(wasmPath));
        \\const inst = await WebAssembly.instantiate(mod, wasi.getImportObject());
        \\try {
        \\  process.exit(wasi.start(inst));
        \\} catch (e) {
        \\  const msg = String(e && e.message || e);
        \\  if (msg === "unreachable") {
        \\    // Squid already wrote the trap message to stderr.
        \\  } else if (e instanceof RangeError || msg.includes("out of bounds") || msg.includes("call stack")) {
        \\    process.stderr.write("trap: stack overflow, most likely a function that calls itself without end\n");
        \\  } else {
        \\    process.stderr.write(`trap: ${msg}\n`);
        \\  }
        \\  process.exit(134);
        \\}
        \\
    ;

    fn exec(app: *App, bin: []const u8) noreturn {
        var argv: std.ArrayList([]const u8) = .empty;
        if (app.target == .wasm) {
            if (app.env.get("SQUID_WASM")) |x| if (x.len > 0) {
                var it = std.mem.tokenizeScalar(u8, x, ' ');
                while (it.next()) |tok| argv.append(app.a, tok) catch unreachable;
                argv.append(app.a, bin) catch unreachable;
                argv.appendSlice(app.a, app.rest) catch unreachable;
                fatal("cannot start WebAssembly runtime: {t}", .{std.process.replace(app.io, .{ .argv = argv.items })});
            };
            if (app.findInPath("wasmtime") != null) {
                argv.appendSlice(app.a, &.{ "wasmtime", "run", "-W", "max-wasm-stack=7000000", "-S", "inherit-env", "--dir=." }) catch unreachable;
                const own = app.env.get("TMPDIR") orelse "";
                const tmp = if (own.len > 0) own else "/tmp";
                if (Io.Dir.cwd().access(app.io, tmp, .{})) |_| {
                    argv.append(app.a, if (std.mem.eql(u8, tmp, "/tmp")) "--dir=/tmp" else app.diags.print("--dir={s}::/tmp", .{tmp})) catch unreachable;
                } else |_| {}
                argv.append(app.a, bin) catch unreachable;
                argv.appendSlice(app.a, app.rest) catch unreachable;
                app.runWasmtime(argv.items, bin);
            }
            if (app.findInPath("node") != null) {
                const cache = app.cacheDir();
                Io.Dir.cwd().createDirPath(app.io, cache) catch {};
                const loader = std.fs.path.join(app.a, &.{ cache, "run-wasi.mjs" }) catch unreachable;
                const old = Io.Dir.cwd().readFileAlloc(app.io, loader, app.a, .limited(4096)) catch "";
                if (!std.mem.eql(u8, old, node_wasi_loader)) {
                    Io.Dir.cwd().writeFile(app.io, .{ .sub_path = loader, .data = node_wasi_loader }) catch |e| fatal("cannot write {s}: {t}", .{ loader, e });
                }
                // Node 20 and 22 call the functions of WASI straight from WebAssembly, and their garbage collector
                // must not start inside such a call: Node 22 then takes the caller for JavaScript and crashes at
                // once, Node 20 crashes when the program has ended. A collection becomes due as the memory of the
                // program grows, and can start in any call that follows. Without the shortcut the call is an ordinary
                // one. The collector on one thread was the first answer: it helped some programs and not others.
                argv.appendSlice(app.a, &.{ "node", "--no-warnings", "--single-threaded-gc", "--no-turbo-fast-api-calls", "--stack-size=7000", loader, bin }) catch unreachable;
                argv.appendSlice(app.a, app.rest) catch unreachable;
                fatal("cannot start node: {t}", .{std.process.replace(app.io, .{ .argv = argv.items })});
            }
            fatal("no WebAssembly runtime found; install wasmtime or node, or set SQUID_WASM", .{});
        }
        argv.append(app.a, bin) catch unreachable;
        argv.appendSlice(app.a, app.rest) catch unreachable;
        fatal("cannot start the program: {t}", .{std.process.replace(app.io, .{ .argv = argv.items })});
    }

    /// Leaves out what wasmtime says after a trap of the program, which has said why and where itself.
    fn runWasmtime(app: *App, argv: []const []const u8, bin: []const u8) noreturn {
        var child = std.process.spawn(app.io, .{ .argv = argv, .stdin = .inherit, .stdout = .inherit, .stderr = .pipe }) catch |e| fatal("cannot start wasmtime: {t}", .{e});
        Stop.with(child.id.?);
        const marker = app.diags.print("Error: failed to run main module `{s}`\n\nCaused by:\n", .{bin});
        // Everything goes out as it comes, up to where wasmtime has begun to speak. It says nothing after that,
        // but can list each call of an endless recursion. If even more comes, that was the program.
        var held: std.ArrayList(u8) = .empty;
        var tmp: [4096]u8 = undefined;
        var r = child.stderr.?.readerStreaming(app.io, &tmp);
        while (r.interface.peekGreedy(1)) |new| {
            const from = held.items.len -| marker.len; // Before that, all has been looked at.
            const begun = std.mem.startsWith(u8, held.items, marker);
            held.appendSlice(app.a, new) catch unreachable;
            r.interface.tossBuffered();
            var keep = if (std.mem.lastIndexOf(u8, held.items[from..], marker)) |i| from + i else if (begun) 0 else for (held.items.len -| marker.len..held.items.len) |i| {
                if (std.mem.startsWith(u8, marker, held.items[i..])) break i;
            } else held.items.len;
            if (held.items.len - keep > 1 << 24) keep = held.items.len;
            Io.File.stderr().writeStreamingAll(app.io, held.items[0..keep]) catch {};
            held.replaceRangeAssumeCapacity(0, keep, "");
        } else |_| {}
        const term = child.wait(app.io) catch |e| fatal("wasmtime failed: {t}", .{e});
        const code: u8 = switch (term) {
            .exited => |c| c,
            .signal => |s| @truncate(128 +% @intFromEnum(s)),
            else => 1,
        };
        const has = struct {
            fn has(text: []const u8, part: []const u8) bool {
                return std.mem.indexOf(u8, text, part) != null;
            }
        }.has;
        if (has(held.items, "invalid exit status")) {
            std.debug.print("squidc: wasmtime does not pass on an exit code above 125; this was one\n", .{});
        } else if (has(held.items, "call stack exhausted") or has(held.items, "out of bounds memory access")) {
            std.debug.print("trap: stack overflow, most likely a function that calls itself without end\n", .{});
        } else if (code != 134 or !has(held.items, "wasm trap: wasm `unreachable` instruction executed"))
            Io.File.stderr().writeStreamingAll(app.io, held.items) catch {};
        std.process.exit(code);
    }

    fn cmdBuild(app: *App) !void {
        app.release = true;
        const f = try app.front(false);
        if (app.target != .web and f.s.main == null) fatal("there is no `main` in {s}", .{f.p.modules.items[f.p.root].name});
        const m = f.p.manifests.items[1];
        const base = if (m.name.len > 0) m.name else std.fs.path.basename(f.p.modules.items[f.p.root].name);
        const name = if (app.target.isWasm()) f.p.diags.print("{s}.wasm", .{base}) else base;
        if (app.emit_c) {
            const out = app.out orelse f.p.diags.print("{s}.c", .{base});
            app.checkOutput(out);
            const c = try app.cCode(f.p, f.s, .{ .target = app.target });
            // Whoever compiles it does not know what was asked for here.
            const held = if (app.target.isWasm()) "" else if (app.confined) "#define SQ_CONFINED 1\n" else if (app.unconfined) "#define SQ_UNCONFINED 1\n" else "";
            Io.Dir.cwd().writeFile(app.io, .{ .sub_path = out, .data = f.p.diags.print("{s}{s}", .{ held, c.code }) }) catch |e| app.cannotWrite(out, e);
            return;
        }
        const out = app.out orelse if (m.name.len > 0) blk: {
            const dir = f.p.join(&.{ f.p.packages.items[1].dir, "build" });
            try Io.Dir.cwd().createDirPath(app.io, dir);
            break :blk f.p.join(&.{ dir, name });
        } else name;
        app.checkOutput(out);
        const bin = try app.compile(f.p, f.s, .{});
        Io.Dir.copyFile(Io.Dir.cwd(), bin, Io.Dir.cwd(), out, app.io, .{}) catch |e| app.cannotWrite(out, e);
        if (app.target == .web) {
            const stem = if (std.mem.endsWith(u8, out, ".wasm")) out[0 .. out.len - 5] else out;
            const js_path = f.p.diags.print("{s}.js", .{stem});
            const dts_path = f.p.diags.print("{s}.d.ts", .{stem});
            var js: std.Io.Writer.Allocating = .init(app.a);
            try web.writeJs(&js.writer, f.s, std.fs.path.basename(out));
            Io.Dir.cwd().writeFile(app.io, .{ .sub_path = js_path, .data = js.written() }) catch |e| app.cannotWrite(js_path, e);
            var dts: std.Io.Writer.Allocating = .init(app.a);
            try web.writeDts(&dts.writer, f.s);
            Io.Dir.cwd().writeFile(app.io, .{ .sub_path = dts_path, .data = dts.written() }) catch |e| app.cannotWrite(dts_path, e);
        }
        std.debug.print("{s}\n", .{f.p.short(out)});
    }

    /// On Linux, Zig 0.16 takes a name that is too long for a mistake of the program and stops.
    fn statFile(app: *App, path: []const u8) !Io.File.Stat {
        var parts = std.mem.splitScalar(u8, path, '/');
        while (parts.next()) |part| if (part.len > 255) return error.NameTooLong;
        return Io.Dir.cwd().statFile(app.io, path, .{});
    }

    fn checkOutput(app: *App, out: []const u8) void {
        const stat = app.statFile(out) catch |e| return if (e == error.NameTooLong) app.cannotWrite(out, e);
        if (stat.kind == .directory) fatal("cannot write {s}: it is a folder", .{out});
    }

    fn cannotWrite(app: *App, out: []const u8, e: anyerror) noreturn {
        const dir = std.fs.path.dirname(out) orelse ".";
        Io.Dir.cwd().access(app.io, dir, .{}) catch fatal("cannot write {s}: there is no folder {s}", .{ out, dir });
        fatal("cannot write {s}: {t}", .{ out, e });
    }

    fn cmdRun(app: *App) !void {
        if (app.target == .web) fatal("--target web builds a module for browsers; use `squidc build --target web` or `--target wasm` to run", .{});
        const f = try app.front(false);
        if (f.s.main == null) fatal("there is no `main` in {s}", .{f.p.modules.items[f.p.root].name});
        app.exec(try app.compile(f.p, f.s, .{}));
    }

    fn cmdProfile(app: *App) !void {
        if (app.target != .native) fatal("`squidc profile` works for native programs only", .{});
        app.release = true;
        const f = try app.front(false);
        if (f.s.main == null) fatal("there is no `main` in {s}", .{f.p.modules.items[f.p.root].name});
        const bin = try app.compile(f.p, f.s, .{ .lines = true });
        const file = f.p.diags.print("{s}.{d}", .{ bin, std.posix.system.getpid() });
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = file, .data = "" });
        const addresses = f.p.diags.print("{s}.at", .{file});
        var env = try app.env.clone(app.a);
        try env.put("SQUID_PROFILE_FILE", file);
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.append(app.a, bin);
        try argv.appendSlice(app.a, app.rest);
        var child = std.process.spawn(app.io, .{ .argv = argv.items, .environ_map = &env }) catch |e| {
            app.remove(file);
            fatal("cannot start the program: {t}", .{e});
        };
        // Ctrl-C ends the program, and then comes the report.
        Stop.with(child.id.?);
        const term = try child.wait(app.io);
        Stop.with(null);
        const d = Io.Dir.cwd().openFile(app.io, file, .{}) catch |e| fatal("cannot read the profile: {t}", .{e});
        app.remove(file); // It is large, and open. Whatever happens from here on, it is gone.
        defer d.close(app.io);
        var head: [16]u8 align(8) = undefined;
        const n = d.readPositionalAll(app.io, &head, 0) catch 0;
        const used: usize = if (n == 16) @intCast(@max(0, @min(1 << 28, std.mem.bytesToValue(i64, head[8..16])))) else 0;
        const data = try app.a.alignedAlloc(u8, .@"8", used);
        _ = d.readPositionalAll(app.io, data, 0) catch 0;
        var p: profile.Profile = .{
            .a = app.a,
            .io = app.io,
            .names = &app.names,
            .header = @intCast(std.mem.count(u8, project.runtime_h, "\n")),
            .want_folded = app.folded != null,
            .exact_copies = app.exact_copies,
        };
        const read = p.read(data, bin, addresses);
        app.remove(addresses);
        read catch |e| switch (e) {
            error.NotProfiled => fatal("the program left no profile", .{}),
            error.NoSymbolizer => fatal("the profile needs {s}", .{if (@import("builtin").os.tag == .macos) "`atos`, which comes with Apple's command line tools: xcode-select --install" else "`addr2line`, which is in the package binutils"}),
            else => |x| return x,
        };
        const ctx: ProfileText = .{ .app = app, .p = f.p };
        var buf: [4096]u8 = undefined;
        if (app.folded) |x| {
            const o = Io.Dir.cwd().createFile(app.io, x, .{}) catch |e| app.cannotWrite(x, e);
            defer o.close(app.io);
            var w = o.writerStreaming(app.io, &buf);
            try p.writeFolded(&w.interface);
            try w.interface.flush();
        }
        // What the program prints stays apart from the report, unless a tool wants the report.
        var w = (if (app.json) Io.File.stdout() else Io.File.stderr()).writerStreaming(app.io, &buf);
        if (app.json) try p.json(&w.interface, ctx) else try p.report(&w.interface, ctx);
        try w.interface.flush();
        if (term == .signal and (term.signal == .SEGV or term.signal == .BUS))
            std.debug.print("\nThis may happen only here: while it is profiled, a program needs more room for deep calls.\n", .{});
        const code: u8 = switch (term) {
            .exited => |c| c,
            .signal => |s| @truncate(128 + @intFromEnum(s)),
            else => 1,
        };
        std.process.exit(code);
    }

    fn remove(app: *App, path: []const u8) void {
        Io.Dir.cwd().deleteFile(app.io, path) catch {};
    }

    const Stop = struct {
        var child: std.posix.pid_t = 0;
        var typed = false;
        /// The terminal sends Ctrl-C to the program too; other signals come only here.
        fn on(sig: std.posix.SIG) callconv(.c) void {
            if (sig != .INT or !typed) std.posix.kill(child, sig) catch {};
        }
        /// Whether Ctrl-C in the terminal `fd` comes to this program and to those that it starts.
        fn inFront(fd: c_int) bool {
            const linux = std.os.linux;
            if (@import("builtin").os.tag != .linux) return c.tcgetpgrp(fd) == c.getpgrp();
            var group: linux.pid_t = 0;
            return linux.errno(linux.tcgetpgrp(fd, &group)) == .SUCCESS and group == linux.getpgid(0);
        }
        const c = struct {
            extern "c" fn tcgetpgrp(c_int) c_int;
            extern "c" fn getpgrp() c_int;
        };
        /// Passes signals on to a program, or to none any more.
        fn with(id: ?std.posix.pid_t) void {
            if (id) |x| child = x;
            typed = for (0..3) |fd| {
                if (inFront(@intCast(fd))) break true;
            } else false;
            const act: std.posix.Sigaction = .{ .handler = .{ .handler = if (id == null) std.posix.SIG.DFL else on }, .mask = std.posix.sigemptyset(), .flags = std.posix.SA.RESTART };
            for ([_]std.posix.SIG{ .INT, .TERM, .HUP }) |s| std.posix.sigaction(s, &act, null);
        }
    };

    const ProfileText = struct {
        app: *App,
        p: *project.Project,

        pub fn short(c: ProfileText, path: []const u8) []const u8 {
            return if (std.mem.startsWith(u8, path, "std/")) path else c.p.short(path);
        }

        /// The text of a line, cut to fit.
        pub fn source(c: ProfileText, path: []const u8, line: u32) []const u8 {
            const files = c.app.diags.files.items;
            for (files, 0..) |f, i| if (line > 0 and std.mem.eql(u8, f.path, path)) {
                if (line > f.line_starts.len) return "";
                const rest = f.source[files[i].line_starts[line - 1]..];
                const text = std.mem.trim(u8, std.mem.sliceTo(rest, '\n'), " \t\r");
                var n = @min(text.len, 60);
                while (n < text.len and n > 0 and text[n] & 0xC0 == 0x80) n -= 1;
                return text[0..n];
            };
            return "";
        }
    };

    fn cmdTest(app: *App) !void {
        if (app.target == .web) fatal("--target web builds a module for browsers; use `--target wasm` to run tests in WebAssembly", .{});
        const f = try app.front(true);
        if (app.emit_c) {
            const out = app.out orelse "tests.c";
            app.checkOutput(out);
            const c = try app.cCode(f.p, f.s, .{ .tests = true, .filter = app.filter, .target = app.target });
            Io.Dir.cwd().writeFile(app.io, .{ .sub_path = out, .data = c.code }) catch |e| app.cannotWrite(out, e);
            return;
        }
        if (app.json) try app.sampling.append(app.a, "--json");
        try app.sampling.appendSlice(app.a, app.rest);
        app.rest = app.sampling.items;
        app.exec(try app.compile(f.p, f.s, .{ .tests = true, .filter = app.filter }));
    }

    /// The .sq files named, or all those in the folders named.
    fn sources(app: *App) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        const given: []const []const u8 = if (app.paths.items.len == 0) &.{"."} else app.paths.items;
        for (given) |g| {
            const stat = app.statFile(g) catch fatal("there is no {s}", .{g});
            if (stat.kind != .directory) {
                try out.append(app.a, g);
                continue;
            }
            var d = try Io.Dir.cwd().openDir(app.io, g, .{ .iterate = true });
            defer d.close(app.io);
            var w = try d.walk(app.a);
            while (try w.next(app.io)) |e| {
                if (e.kind == .directory and e.basename[0] == '.') w.leave(app.io);
                if (e.kind == .file and std.mem.endsWith(u8, e.basename, ".sq") and std.mem.indexOf(u8, e.path, "/.") == null) try out.append(app.a, try std.fs.path.join(app.a, &.{ g, e.path }));
            }
        }
        std.mem.sort([]const u8, out.items, {}, byName);
        return out.items;
    }

    fn cmdFmt(app: *App) !void {
        var bad = false;
        for (try app.sources()) |path| {
            const src = try Io.Dir.cwd().readFileAlloc(app.io, path, app.a, .limited(16 << 20));
            const file: u32 = @intCast(app.diags.files.items.len);
            try app.diags.files.append(app.a, .{ .path = path, .source = src, .line_starts = try diag.lineStarts(app.a, src) });
            const before = app.diags.errors;
            _ = try parser.parse(app.a, &app.diags, file);
            if (app.diags.errors > before) continue;
            const new = try format.format(app.a, src) orelse continue;
            if (std.mem.eql(u8, src, new)) continue;
            if (app.check) {
                std.debug.print("{s}\n", .{path});
                bad = true;
            } else try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = path, .data = new });
        }
        try app.report();
        if (bad) std.process.exit(1);
    }

    /// Applies what `check` suggests until nothing is left to suggest.
    fn cmdFix(app: *App) !void {
        var n: usize = 0;
        for (0..20) |_| {
            app.diags = .{ .arena = app.a };
            const f = try app.analyse(true);
            app.diags.sort();
            var files = f.p.by_path.iterator();
            const before = n;
            while (files.next()) |e| {
                const m = f.p.modules.items[e.value_ptr.*];
                if (m.package != 1) continue;
                const src = app.diags.files.items[m.file].source;
                var out: std.ArrayList(u8) = .empty;
                var at: usize = 0;
                for (app.diags.list.items) |x| if (x.span.file == m.file) if (x.fix) |fix| {
                    // Overlapping ones wait for the next round.
                    if (fix.span.start < at) continue;
                    try out.appendSlice(app.a, src[at..fix.span.start]);
                    try out.appendSlice(app.a, fix.text);
                    at = fix.span.end;
                    n += 1;
                };
                if (at == 0 and out.items.len == 0) continue;
                try out.appendSlice(app.a, src[at..]);
                try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = e.key_ptr.*, .data = out.items });
            }
            if (n == before) break;
        }
        if (n > 0) std.debug.print("{d} fixed\n", .{n});
        try app.report();
    }

    /// Without a topic the language on one page, with one the chapter of the book.
    fn cmdGuide(app: *App) !void {
        var text: std.ArrayList(u8) = .empty;
        if (app.paths.items.len == 0) try text.appendSlice(app.a, @embedFile("guide"));
        next: for (app.paths.items) |topic| {
            inline for (topics.all) |chapter| if (std.mem.eql(u8, topic, chapter[3..])) {
                if (text.items.len > 0) try text.append(app.a, '\n');
                try text.appendSlice(app.a, @embedFile("guide/" ++ chapter));
                continue :next;
            };
            comptime var names: []const u8 = topics.all[0][3..];
            inline for (topics.all[1..]) |chapter| names = names ++ ", " ++ comptime chapter[3..];
            fatal("the guide has no topic {s}. There are {s}", .{ topic, names });
        }
        try Io.File.stdout().writeStreamingAll(app.io, text.items);
    }

    /// Also a link that leads nowhere: writing would follow it out of the folder.
    fn isThere(io: Io, path: []const u8) bool {
        _ = Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch return false;
        return true;
    }

    fn cmdNew(app: *App) !void {
        const path = app.path orelse fatal("name the project: `squidc new NAME`", .{});
        const name = std.fs.path.basename(path);
        const cwd = Io.Dir.cwd();
        if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) fatal("a project needs a name; the folder may be there: `squidc new NAME`, from outside of it", .{});
        for ([_][]const u8{ "squid.toml", "src/main.sq" }) |file| {
            const there = try std.fs.path.join(app.a, &.{ path, file });
            if (isThere(app.io, there)) fatal("{s} is already there", .{there});
        }
        const src = try std.fs.path.join(app.a, &.{ path, "src" });
        cwd.createDirPath(app.io, src) catch |e| fatal("cannot make {s}: {t}", .{ src, e });
        for ([_][2][]const u8{
            .{ "squid.toml", app.diags.print("[package]\nname = \"{s}\"\nversion = \"0.1.0\"\n", .{name}) },
            .{ ".gitignore", "/build/\n" },
            .{ "AGENTS.md", "This project is written in Squid. `squidc guide` prints the language on one page, `squidc guide TOPIC`\nmore about one thing, `squidc doc std/NAME` a module of its library. After a change: `squidc fix`, `squidc fmt`, `squidc test`.\n" },
            .{
                "src/main.sq",
                \\fn greeting(name: str) !alloc -> str { "hello, ${name}" }
                \\
                \\fn main() !io !alloc {
                \\    print(greeting("world"))
                \\}
                \\
                \\test "greeting" {
                \\    assert_eq(greeting("squid"), "hello, squid")
                \\}
                \\
            },
        }) |f| {
            // What somebody has put into the folder before stays.
            const file = try std.fs.path.join(app.a, &.{ path, f[0] });
            if (isThere(app.io, file)) continue;
            try cwd.writeFile(app.io, .{ .sub_path = file, .data = f[1] });
        }
        std.debug.print("{s} is ready: `cd {s} && squidc run`\n", .{ name, path });
    }

    fn git(app: *App, argv: []const []const u8) []const u8 {
        const r = std.process.run(app.a, app.io, .{ .argv = argv }) catch |e| fatal("cannot run git: {t}", .{e});
        if (r.term != .exited or r.term.exited != 0) fatal("git failed: {s}", .{std.mem.trim(u8, r.stderr, "\n")});
        return std.mem.trim(u8, r.stdout, " \n");
    }

    /// Downloads every git package, those of packages too, and writes down which commits they are.
    fn cmdFetch(app: *App) !void {
        const p = try app.a.create(project.Project);
        p.* = try .init(app.a, app.io, &app.diags, app.cacheDir());
        const dir = p.findRoot(p.join(&.{ p.cwd, app.path orelse "." })) orelse fatal("there is no squid.toml here", .{});
        _ = try p.openPackage(dir, null);
        var lines: std.ArrayList(u8) = .empty;
        try lines.appendSlice(app.a, "# Written by `squidc fetch`. Keep it under version control.\n");
        var i: usize = 1;
        while (i < p.packages.items.len) : (i += 1) {
            for (p.manifests.items[i].deps) |d| {
                if (d.path) |x| {
                    _ = try p.openPackage(p.join(&.{ p.packages.items[i].dir, x }), d.name);
                    continue;
                }
                const url = d.git.?;
                const rev = d.rev.?;
                for ([_][]const u8{ url, rev }) |x| if (x.len == 0 or x[0] == '-' or std.mem.indexOfAny(u8, x, " \n\t") != null) fatal("`{s}` is not something git can fetch", .{x});
                const key = p.diags.print("{s} {s}", .{ url, rev });
                const at = p.gitDir(d);
                if (at == null or !p.exists(at.?)) {
                    const tmp = p.join(&.{ p.cache, "git", p.diags.print("tmp-{s}", .{d.name}) });
                    try Io.Dir.cwd().createDirPath(app.io, p.join(&.{ p.cache, "git" }));
                    Io.Dir.cwd().deleteTree(app.io, tmp) catch {};
                    _ = app.git(&.{ "git", "clone", "--quiet", "--", url, tmp });
                    const locked = p.lock.get(key);
                    _ = app.git(&.{ "git", "-C", tmp, "checkout", "--quiet", "--detach", locked orelse rev });
                    const commit = app.git(&.{ "git", "-C", tmp, "rev-parse", "HEAD" });
                    try p.lock.put(app.a, key, commit);
                    const final = p.gitDir(d).?;
                    if (!p.exists(final)) try Io.Dir.rename(Io.Dir.cwd(), tmp, Io.Dir.cwd(), final, app.io) else Io.Dir.cwd().deleteTree(app.io, tmp) catch {};
                    std.debug.print("{s} {s} is {s}\n", .{ d.name, rev, commit[0..12] });
                }
                const line = p.diags.print("{s} {s} {s}\n", .{ d.name, key, p.lock.get(key).? });
                if (std.mem.indexOf(u8, lines.items, line) == null) try lines.appendSlice(app.a, line);
                _ = try p.openPackage(p.gitDir(d).?, d.name);
            }
        }
        try app.report();
        const lock = p.join(&.{ dir, "squid.lock" });
        // Nothing from git: nothing to pin.
        if (std.mem.count(u8, lines.items, "\n") > 1 or p.exists(lock)) try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = lock, .data = lines.items });
    }

    fn cmdAdd(app: *App) !void {
        const name = app.path orelse fatal("name the package: `squidc add NAME --path DIR`", .{});
        const p = try app.a.create(project.Project);
        p.* = try .init(app.a, app.io, &app.diags, app.cacheDir());
        const dir = p.findRoot(p.cwd) orelse fatal("there is no squid.toml here", .{});
        const file = p.join(&.{ dir, "squid.toml" });
        const old = try Io.Dir.cwd().readFileAlloc(app.io, file, app.a, .limited(1 << 20));
        const value = if (app.dep_path) |x| blk: {
            if (!p.exists(p.join(&.{ p.cwd, x, "squid.toml" }))) fatal("there is no package in {s}", .{x});
            break :blk p.diags.print("{{ path = \"{s}\" }}", .{try std.fs.path.relative(app.a, p.cwd, null, dir, p.join(&.{ p.cwd, x }))});
        } else if (app.dep_git) |x| p.diags.print("{{ git = \"{s}\", rev = \"{s}\" }}", .{ x, app.dep_rev orelse fatal("say which version: `--rev TAG`", .{}) }) else fatal("say where it is: `--path DIR`, or `--git URL --rev TAG`", .{});
        // Nothing is allowed until we know what the package needs, even if we never get that far.
        const line = p.diags.print("{s} = {s}, effects = [] }}\n", .{ name, value[0 .. value.len - 2] });
        var failure: @import("manifest.zig").Failure = .{};
        const m = @import("manifest.zig").parse(app.a, old, &failure) catch fatal("squid.toml, line {d}: {s}", .{ failure.line, failure.message });
        if (m.dep(name) != null) fatal("`{s}` is already in squid.toml", .{name});
        const head = "[dependencies]\n";
        const new = if (lineAt(old, head)) |i|
            p.diags.print("{s}{s}{s}", .{ old[0 .. i + head.len], line, old[i + head.len ..] })
        else
            p.diags.print("{s}\n\n{s}{s}", .{ std.mem.trimEnd(u8, old, "\n"), head, line });
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = file, .data = new });
        app.path = null;
        // The package may need others from git, wherever it is itself.
        try app.cmdFetch();
        // What the package needs today is what it may do from now on. A later version that wants more is refused.
        const needed = try app.needs(dir, name);
        // Somebody may have changed the file while git was at work.
        const now = try Io.Dir.cwd().readFileAlloc(app.io, file, app.a, .limited(1 << 20));
        const at = lineAt(now, p.diags.print("{s}{s}", .{ head, line })) orelse fatal("squid.toml changed meanwhile, so it stays as it is; look at what it says about {s}", .{name});
        const effects = needed orelse return std.debug.print("{s} has mistakes, so squid.toml allows it nothing yet; `squidc check` in its folder shows them\n", .{name});
        const limited = p.diags.print("{s}{s} = {s}, effects = [{s}] }}\n{s}", .{ now[0 .. at + head.len], name, value[0 .. value.len - 2], effects.list, now[at + head.len + line.len ..] });
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = file, .data = limited });
        std.debug.print("{s} may use {s}, as squid.toml now says\n", .{ name, if (effects.shown.len > 0) effects.shown else "no effects" });
        const reads = std.mem.indexOf(u8, effects.list, "\"env\"") != null;
        const sends = std.mem.indexOf(u8, effects.list, "\"net\"") != null;
        if (reads) std.debug.print("with !env it can read every environment variable, passwords and tokens too{s}\n", .{if (sends) ", and with !net send them away" else ""});
        if (effects.believed) std.debug.print("it has code that the compiler cannot check, `trusted` or in C; read it, then add `trusted = true` to that line\n", .{});
    }

    /// Where `lines` stands in `text`, from the start of a line on: not in a comment.
    fn lineAt(text: []const u8, lines: []const u8) ?usize {
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, text, from, lines)) |i| : (from = i + 1) if (i == 0 or text[i - 1] == '\n') return i;
        return null;
    }

    /// The effects of all functions in the package `name` of the project in `dir`, whichever of its files is imported.
    fn needs(app: *App, dir: []const u8, name: []const u8) !?struct { list: []const u8, shown: []const u8, believed: bool } {
        const all = try app.a.create(project.Project);
        all.* = try .init(app.a, app.io, &app.diags, app.cacheDir());
        _ = try all.openPackage(dir, null);
        const dep = all.manifests.items[1].dep(name) orelse return null;
        const base = if (dep.path) |x| all.join(&.{ dir, x }) else all.gitDir(dep) orelse return null;
        var diags: diag.Diags = .{ .arena = app.a };
        const p = try app.a.create(project.Project);
        p.* = try .init(app.a, app.io, &diags, app.cacheDir());
        const pkg = try p.openPackage(base, null);
        // Which commit of the packages that it needs is for the program to say.
        p.lock = all.lock;
        const m = p.manifests.items[pkg];
        p.root = try p.load(p.join(&.{ base, m.lib }), pkg) orelse 0;
        try app.loadAll(p, pkg, p.join(&.{ base, "src" }), p.join(&.{ base, m.entry }));
        if (p.root == 0) p.root = if (p.modules.items.len > 1) 1 else return null;
        const s = try app.a.create(sema.Sema);
        s.* = try .init(app.a, &diags, p.packages.items, p.modules.items, p.root);
        if (diags.errors == 0) try s.run();
        if (diags.errors > 0) return null;
        var e: types.Effects = 0;
        var believed = false;
        for (s.fns.items) |f| if (s.modules[f.module].package == pkg) {
            e |= f.effects;
            believed = believed or f.is_extern or f.f.trusted;
        };
        var list: std.ArrayList([]const u8) = .empty;
        for (types.effect_names) |n| if (e & types.effect(n).? != 0) try list.append(app.a, diags.print("\"{s}\"", .{n}));
        return .{ .list = try std.mem.join(app.a, ", ", list.items), .shown = s.showEffects(e), .believed = believed };
    }

    fn cmdDoc(app: *App) !void {
        var buf: [4096]u8 = undefined;
        var w = Io.File.stdout().writerStreaming(app.io, &buf);
        if (app.paths.items.len == 0 or std.mem.eql(u8, app.paths.items[0], "std")) {
            for (project.libs) |l| {
                // Of no use to anyone but the compiler in Squid, or the library itself.
                if (std.mem.eql(u8, l.name, "native") or l.name[0] == '_') continue;
                // The first sentence.
                var lines = std.mem.splitScalar(u8, l.source, '\n');
                var intro: []const u8 = "";
                while (lines.next()) |x| if (std.mem.startsWith(u8, x, "/// ")) {
                    intro = app.diags.print("{s} {s}", .{ intro, x[4..] });
                } else break;
                const end = if (std.mem.indexOf(u8, intro, ". ")) |i| i + 1 else intro.len;
                try w.interface.print("std/{s: <9} {s}\n", .{ l.name, std.mem.trimStart(u8, intro[0..end], " ") });
            }
            try w.interface.writeAll("std/core      What every file can use without an import.\n");
            return w.interface.flush();
        }
        const what = app.paths.items[0];
        const p = try app.a.create(project.Project);
        p.* = try .init(app.a, app.io, &app.diags, app.cacheDir());
        if (std.mem.eql(u8, what, "std/core")) p.root = 0 //
        else if (std.mem.startsWith(u8, what, "std/")) p.root = try p.standard(what[4..]) orelse fatal("the standard library has no {s}", .{what}) //
        else {
            app.path = what;
            try app.locate(p, false);
        }
        var s: sema.Sema = try .init(app.a, &app.diags, p.packages.items, p.modules.items, p.root);
        if (app.diags.errors == 0) try s.run();
        try app.report();
        const item = if (app.paths.items.len > 1) app.paths.items[1] else null;
        if (!try doc.write(&w.interface, &s, p.root, item)) fatal("{s} has no public `{s}`", .{ what, item orelse "items" });
        try w.interface.flush();
    }

    fn flags(app: *App, args: []const []const u8) void {
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const x = args[i];
            const next = struct {
                fn get(list: []const []const u8, j: *usize) []const u8 {
                    j.* += 1;
                    if (j.* >= list.len) fatal("{s} needs a value", .{list[j.* - 1]});
                    return list[j.*];
                }
            };
            if (std.mem.eql(u8, x, "--")) {
                app.rest = args[i + 1 ..];
                return;
            }
            if (std.mem.eql(u8, x, "--json")) app.json = true //
            else if (std.mem.eql(u8, x, "--emit-c")) app.emit_c = true //
            else if (std.mem.eql(u8, x, "--release")) app.release = true //
            else if (std.mem.eql(u8, x, "--check")) app.check = true //
            else if (std.mem.eql(u8, x, "--sanitize=thread")) app.thread_sanitize = true //
            else if (std.mem.eql(u8, x, "--sanitize")) app.sanitize = true //
            else if (std.mem.eql(u8, x, "--confined")) app.confined = true //
            else if (std.mem.eql(u8, x, "--unconfined")) app.unconfined = true //
            else if (std.mem.eql(u8, x, "-o")) app.out = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--path")) app.dep_path = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--git")) app.dep_git = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--rev")) app.dep_rev = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--folded")) app.folded = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--exact-copies")) app.exact_copies = true //
            else if (std.mem.eql(u8, x, "--seed") or std.mem.eql(u8, x, "--samples")) {
                app.sampling.append(app.a, x) catch unreachable;
                app.sampling.append(app.a, next.get(args, &i)) catch unreachable;
            } //
            else if (std.mem.eql(u8, x, "--filter")) app.filter = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--target")) {
                const v = next.get(args, &i);
                if (std.mem.eql(u8, v, "native")) app.target = .native //
                else if (std.mem.eql(u8, v, "wasm")) app.target = .wasm //
                else if (std.mem.eql(u8, v, "web")) app.target = .web //
                else fatal("unknown target `{s}`; use native, wasm or web", .{v});
            } //
            else if (std.mem.startsWith(u8, x, "-")) fatal("there is no option {s}; see `squidc help`", .{x}) //
            else app.paths.append(app.a, x) catch @panic("out of memory");
        }
    }
};

/// Long chains (a thousand `+`, `else if` after `else if`) are deep trees, so the work is done on a
/// large stack. Untouched pages of it cost nothing.
pub fn main(init: std.process.Init) !void {
    const t = try std.Thread.spawn(.{ .stack_size = 512 << 20 }, start, .{init});
    t.join();
}

fn start(init: std.process.Init) void {
    run(init) catch |e| App.fatal("{s}", .{@errorName(e)});
}

fn run(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var app: App = .{ .a = a, .io = init.io, .env = init.environ_map, .diags = .{ .arena = a } };
    if (args.len < 2) {
        std.debug.print(usage, .{version});
        std.process.exit(2);
    }
    const cmd = args[1];
    app.flags(@ptrCast(args[2..]));
    if (app.exact_copies and !std.mem.eql(u8, cmd, "profile")) App.fatal("--exact-copies requires `squidc profile`", .{});
    if (app.thread_sanitize and app.target.isWasm()) App.fatal("--sanitize=thread requires a native target (no threads in WebAssembly)", .{});
    if (app.thread_sanitize and app.sanitize) App.fatal("choose either --sanitize or --sanitize=thread", .{});
    if (app.confined and (app.unconfined or app.thread_sanitize or app.sanitize)) App.fatal("--confined does not go with --unconfined or --sanitize", .{});
    const is = struct {
        fn f(x: []const u8, y: []const u8) bool {
            return std.mem.eql(u8, x, y);
        }
    }.f;
    if (is(cmd, "fmt")) return app.cmdFmt();
    if (is(cmd, "doc")) return app.cmdDoc();
    if (is(cmd, "guide")) return app.cmdGuide();
    if (is(cmd, "lsp")) return lsp.run(init.gpa, init.io, app.cacheDir());
    if (app.paths.items.len > 1) App.fatal("one path at most; the program's own arguments go after `--`", .{});
    if (app.paths.items.len == 1) app.path = app.paths.items[0];
    if (is(cmd, "check")) {
        _ = try app.front(true);
    } else if (is(cmd, "new")) try app.cmdNew() //
    else if (is(cmd, "fix")) try app.cmdFix() //
    else if (is(cmd, "add")) try app.cmdAdd() //
    else if (is(cmd, "fetch")) try app.cmdFetch() //
    else if (is(cmd, "build")) try app.cmdBuild() //
    else if (is(cmd, "run")) try app.cmdRun() //
    else if (is(cmd, "test")) try app.cmdTest() //
    else if (is(cmd, "prove")) App.fatal("this is the compiler that builds the first one; `prove` is in the compiler written in Squid: squidc build self --release -o squidc", .{})
    else if (is(cmd, "debug")) App.fatal("this is the compiler that builds the first one; `debug` is in the compiler written in Squid: squidc build self --release -o squidc", .{})
    else if (is(cmd, "profile")) try app.cmdProfile() //
    else if (is(cmd, "version") or is(cmd, "--version")) return Io.File.stdout().writeStreamingAll(init.io, "squidc " ++ version ++ "\n") //
    else if (is(cmd, "help") or is(cmd, "--help")) return Io.File.stdout().writeStreamingAll(init.io, app.diags.print(usage, .{version})) //
    else App.fatal("there is no command `{s}`; see `squidc help`", .{cmd});
}

test {
    _ = @import("manifest.zig");
    _ = @import("format.zig");
    _ = @import("lsp.zig");
    _ = @import("profile.zig");
}
