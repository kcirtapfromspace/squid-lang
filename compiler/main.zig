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
const Allocator = std.mem.Allocator;

pub const version = "1.0.0-dev";

const usage =
    \\squidc {s}: the Squid compiler
    \\
    \\  squidc new NAME               start a project
    \\  squidc check [PATH]           look for mistakes          --json for one JSON object a line
    \\  squidc run [PATH] [-- ARGS]   build and run
    \\  squidc test [PATH]            run the tests              --filter TEXT for some of them
    \\  squidc build [PATH] [-o OUT]  an optimised program       in build/ without -o; --emit-c for its C code
    \\  squidc profile [PATH] [-- ARGS]  where the time goes   --folded FILE for a flame graph viewer; --json
    \\  squidc fmt [PATHS]            lay the code out           --check only says which files differ
    \\  squidc fix [PATH]             apply the fixes that `check` suggests
    \\  squidc doc std/NAME [ITEM]    what a module offers       also ./file.sq; alone it lists the modules
    \\  squidc guide                  the language on one page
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
    names: std.StringHashMapUnmanaged(codegen.Name) = .empty,
    sanitize: bool = false,
    dep_path: ?[]const u8 = null,
    dep_git: ?[]const u8 = null,
    dep_rev: ?[]const u8 = null,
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
        // A file that does not parse would only add confusion.
        if (app.diags.errors == 0) try s.run();
        return .{ .p = p, .s = s };
    }

    fn locate(app: *App, p: *project.Project, tests: bool) !void {
        const given = p.join(&.{ p.cwd, app.path orelse "." });
        const stat = Io.Dir.cwd().statFile(app.io, given, .{}) catch fatal("there is no {s}", .{app.path orelse "."});
        if (stat.kind != .directory) {
            const dir = std.fs.path.dirname(given).?;
            const pkg = try p.openPackage(p.findRoot(dir) orelse dir, null);
            p.root = (try p.load(given, pkg)).?;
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
        for ([_][]const u8{ "src", "tests" }) |sub| {
            var d = Io.Dir.cwd().openDir(app.io, p.join(&.{ dir, sub }), .{ .iterate = true }) catch continue;
            defer d.close(app.io);
            var w = try d.walk(app.a);
            while (try w.next(app.io)) |e| if (e.kind == .file and std.mem.endsWith(u8, e.basename, ".sq")) {
                _ = try p.load(p.join(&.{ dir, sub, e.path }), pkg);
            };
        }
    }

    fn report(app: *App) !void {
        app.diags.sort();
        var buf: [4096]u8 = undefined;
        if (app.json) {
            var w = Io.File.stdout().writerStreaming(app.io, &buf);
            try app.diags.json(&w.interface);
            try w.interface.flush();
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
        try c.appendSlice(app.a, noInclude(project.runtime_c));
        if (options.lines) try c.appendSlice(app.a, noInclude(project.profile_c));
        for (p.modules.items) |m| if (std.mem.startsWith(u8, m.name, "std/")) for (project.libs) |l| if (std.mem.eql(u8, l.name, m.name[4..]) and l.c.len > 0) {
            // `// link: curl` on the first line.
            if (std.mem.startsWith(u8, l.c, "// link: ")) {
                var it = std.mem.tokenizeScalar(u8, l.c[9 .. std.mem.indexOfScalar(u8, l.c, '\n') orelse l.c.len], ' ');
                while (it.next()) |x| try libs.append(app.a, x);
            }
            try c.appendSlice(app.a, noInclude(l.c));
        };
        try c.appendSlice(app.a, out.code);
        return .{ .code = c.items, .libs = libs.items };
    }

    fn noInclude(c: []const u8) []const u8 {
        const line = "#include \"squid.h\"\n";
        const i = std.mem.indexOf(u8, c, line) orelse return c;
        return c[i + line.len ..];
    }

    /// Runs the C compiler unless the same code was built before. Gives the program's path.
    fn compile(app: *App, p: *project.Project, s: *sema.Sema, options: codegen.Options) ![]const u8 {
        const c = try app.cCode(p, s, options);
        const cc = app.env.get("SQUID_CC") orelse "cc";
        var argv: std.ArrayList([]const u8) = .empty;
        // C may assume that every loop ends. A `while true` that only computes would become a trap.
        try argv.appendSlice(app.a, &.{ cc, "-std=gnu17", if (app.release) "-O2" else "-O1", "-fno-strict-aliasing", "-fno-finite-loops", "-ffp-contract=off", "-w", "-pthread" });
        if (app.sanitize) try argv.appendSlice(app.a, &.{ "-g", "-DSQ_LEAKS", "-fsanitize=address,undefined", "-fno-sanitize-recover=all" });
        if (options.lines) try argv.appendSlice(app.a, &.{ "-g", "-DSQ_PROFILE", "-fno-omit-frame-pointer", "-fno-optimize-sibling-calls" });
        if (app.env.get("SQUID_CFLAGS")) |x| {
            var it = std.mem.tokenizeScalar(u8, x, ' ');
            while (it.next()) |f| try argv.append(app.a, f);
        }
        const where = p.modules.items[p.root];
        const name = p.diags.print("{s}-{x:0>16}{s}", .{ std.fs.path.basename(where.name), std.hash.Wyhash.hash(1, p.join(&.{ p.packages.items[where.package].dir, where.name })), if (options.tests) "-test" else if (options.lines) "-profile" else if (app.release) "-release" else "" });
        const dir = p.join(&.{ app.cacheDir(), "build", name });
        Io.Dir.cwd().createDirPath(app.io, dir) catch |e| fatal("cannot make {s}: {t}", .{ dir, e });
        const c_path = p.join(&.{ dir, "main.c" });
        const bin = p.join(&.{ dir, "program" });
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
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = c_path, .data = c.code });
        // Built aside, so that a program that is running stays whole.
        // The Mac keeps line numbers in a folder with the program's name, so there the name must be right.
        const fresh = if (options.lines) bin else p.diags.print("{s}.new", .{bin});
        if (options.lines) Io.Dir.cwd().deleteFile(app.io, bin) catch {};
        try argv.appendSlice(app.a, &.{ "-o", fresh, c_path, "-lm" });
        for (c.libs) |l| try argv.append(app.a, p.diags.print("-l{s}", .{l}));
        if (options.lines and @import("builtin").os.tag == .linux) try argv.appendSlice(app.a, &.{ "-ldl", "-lrt" });
        const r = std.process.run(app.a, app.io, .{ .argv = argv.items }) catch |e| fatal("cannot run the C compiler `{s}`: {t}; set SQUID_CC to another one", .{ cc, e });
        if (r.term != .exited or r.term.exited != 0) {
            std.debug.print("{s}\nsquidc: the C compiler failed. If it is not about a missing library, this is a bug in squidc; the code is in {s}\n", .{ r.stderr, c_path });
            std.process.exit(3);
        }
        if (!options.lines) try Io.Dir.rename(Io.Dir.cwd(), fresh, Io.Dir.cwd(), bin, app.io);
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = key_path, .data = key });
        return bin;
    }

    fn exec(app: *App, bin: []const u8) noreturn {
        var argv: std.ArrayList([]const u8) = .empty;
        argv.append(app.a, bin) catch unreachable;
        argv.appendSlice(app.a, app.rest) catch unreachable;
        fatal("cannot start the program: {t}", .{std.process.replace(app.io, .{ .argv = argv.items })});
    }

    fn cmdBuild(app: *App) !void {
        app.release = true;
        const f = try app.front(false);
        if (f.s.main == null) fatal("there is no `main` in {s}", .{f.p.modules.items[f.p.root].name});
        const m = f.p.manifests.items[1];
        const name = if (m.name.len > 0) m.name else std.fs.path.basename(f.p.modules.items[f.p.root].name);
        if (app.emit_c) {
            const out = app.out orelse f.p.diags.print("{s}.c", .{name});
            const c = try app.cCode(f.p, f.s, .{});
            Io.Dir.cwd().writeFile(app.io, .{ .sub_path = out, .data = c.code }) catch |e| app.cannotWrite(out, e);
            return;
        }
        const bin = try app.compile(f.p, f.s, .{});
        const out = app.out orelse if (m.name.len > 0) blk: {
            const dir = f.p.join(&.{ f.p.packages.items[1].dir, "build" });
            try Io.Dir.cwd().createDirPath(app.io, dir);
            break :blk f.p.join(&.{ dir, name });
        } else name;
        Io.Dir.copyFile(Io.Dir.cwd(), bin, Io.Dir.cwd(), out, app.io, .{}) catch |e| app.cannotWrite(out, e);
        std.debug.print("{s}\n", .{f.p.short(out)});
    }

    fn cannotWrite(app: *App, out: []const u8, e: anyerror) noreturn {
        const dir = std.fs.path.dirname(out) orelse ".";
        Io.Dir.cwd().access(app.io, dir, .{}) catch fatal("cannot write {s}: there is no folder {s}", .{ out, dir });
        fatal("cannot write {s}: {t}", .{ out, e });
    }

    fn cmdRun(app: *App) !void {
        const f = try app.front(false);
        if (f.s.main == null) fatal("there is no `main` in {s}", .{f.p.modules.items[f.p.root].name});
        app.exec(try app.compile(f.p, f.s, .{}));
    }

    fn cmdProfile(app: *App) !void {
        app.release = true;
        const f = try app.front(false);
        if (f.s.main == null) fatal("there is no `main` in {s}", .{f.p.modules.items[f.p.root].name});
        const bin = try app.compile(f.p, f.s, .{ .lines = true });
        const file = f.p.diags.print("{s}.{d}", .{ bin, std.posix.system.getpid() });
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = file, .data = "" });
        const addresses = f.p.diags.print("{s}.at", .{file});
        defer for ([_][]const u8{ file, addresses }) |x| Io.Dir.cwd().deleteFile(app.io, x) catch {};
        var env = try app.env.clone(app.a);
        try env.put("SQUID_PROFILE_FILE", file);
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.append(app.a, bin);
        try argv.appendSlice(app.a, app.rest);
        var child = std.process.spawn(app.io, .{ .argv = argv.items, .environ_map = &env }) catch |e| fatal("cannot start the program: {t}", .{e});
        // Ctrl-C ends the program, and then comes the report.
        Stop.child = child.id.?;
        const act: std.posix.Sigaction = .{ .handler = .{ .handler = Stop.on }, .mask = std.posix.sigemptyset(), .flags = std.posix.SA.RESTART };
        for ([_]std.posix.SIG{ .INT, .TERM }) |s| std.posix.sigaction(s, &act, null);
        const term = try child.wait(app.io);
        const d = Io.Dir.cwd().openFile(app.io, file, .{}) catch |e| fatal("cannot read the profile: {t}", .{e});
        defer d.close(app.io);
        var head: [16]u8 align(8) = undefined;
        const n = d.readPositionalAll(app.io, &head, 0) catch 0;
        const used: usize = if (n == 16) @intCast(@max(0, @min(1 << 28, std.mem.bytesToValue(i64, head[8..16])))) else 0;
        const data = try app.a.alignedAlloc(u8, .@"8", used);
        _ = d.readPositionalAll(app.io, data, 0) catch 0;
        var p: profile.Profile = .{ .a = app.a, .io = app.io, .names = &app.names, .header = @intCast(std.mem.count(u8, project.runtime_h, "\n")) };
        p.read(data, bin, addresses) catch |e| switch (e) {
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
        const code: u8 = switch (term) {
            .exited => |c| c,
            .signal => |s| @truncate(128 + @intFromEnum(s)),
            else => 1,
        };
        for ([_][]const u8{ file, addresses }) |x| Io.Dir.cwd().deleteFile(app.io, x) catch {};
        std.process.exit(code);
    }

    const Stop = struct {
        var child: std.posix.pid_t = 0;
        /// The terminal sends Ctrl-C to the program too; other signals come only here.
        fn on(sig: std.posix.SIG) callconv(.c) void {
            if (sig != .INT) std.posix.kill(child, sig) catch {};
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
        const f = try app.front(true);
        app.exec(try app.compile(f.p, f.s, .{ .tests = true, .filter = app.filter }));
    }

    /// The .sq files named, or all those in the folders named.
    fn sources(app: *App) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        const given: []const []const u8 = if (app.paths.items.len == 0) &.{"."} else app.paths.items;
        for (given) |g| {
            const stat = Io.Dir.cwd().statFile(app.io, g, .{}) catch fatal("there is no {s}", .{g});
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
        std.mem.sort([]const u8, out.items, {}, struct {
            fn f(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.f);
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

    fn cmdNew(app: *App) !void {
        const path = app.path orelse fatal("name the project: `squidc new NAME`", .{});
        const name = std.fs.path.basename(path);
        const cwd = Io.Dir.cwd();
        if (cwd.access(app.io, path, .{})) |_| fatal("{s} is already there", .{path}) else |_| {}
        const src = try std.fs.path.join(app.a, &.{ path, "src" });
        cwd.createDirPath(app.io, src) catch |e| fatal("cannot make {s}: {t}", .{ src, e });
        for ([_][2][]const u8{
            .{ "squid.toml", app.diags.print("[package]\nname = \"{s}\"\nversion = \"0.1.0\"\n", .{name}) },
            .{ ".gitignore", "/build/\n" },
            .{ "AGENTS.md", "This project is written in Squid. `squidc guide` prints the language on one page, `squidc doc std/NAME`\na module of its library. After a change: `squidc fix`, `squidc fmt`, `squidc test`.\n" },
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
        }) |f| try cwd.writeFile(app.io, .{ .sub_path = try std.fs.path.join(app.a, &.{ path, f[0] }), .data = f[1] });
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
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = p.join(&.{ dir, "squid.lock" }), .data = lines.items });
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
        const line = p.diags.print("{s} = {s}\n", .{ name, value });
        var failure: @import("manifest.zig").Failure = .{};
        const m = @import("manifest.zig").parse(app.a, old, &failure) catch fatal("squid.toml, line {d}: {s}", .{ failure.line, failure.message });
        if (m.dep(name) != null) fatal("`{s}` is already in squid.toml", .{name});
        const head = "[dependencies]\n";
        const new = if (std.mem.indexOf(u8, old, head)) |i|
            p.diags.print("{s}{s}{s}", .{ old[0 .. i + head.len], line, old[i + head.len ..] })
        else
            p.diags.print("{s}\n\n{s}{s}", .{ std.mem.trimEnd(u8, old, "\n"), head, line });
        try Io.Dir.cwd().writeFile(app.io, .{ .sub_path = file, .data = new });
        app.path = null;
        if (app.dep_git != null) try app.cmdFetch();
    }

    fn cmdDoc(app: *App) !void {
        var buf: [4096]u8 = undefined;
        var w = Io.File.stdout().writerStreaming(app.io, &buf);
        if (app.paths.items.len == 0 or std.mem.eql(u8, app.paths.items[0], "std")) {
            for (project.libs) |l| {
                // The first sentence.
                var lines = std.mem.splitScalar(u8, l.source, '\n');
                var intro: []const u8 = "";
                while (lines.next()) |x| if (std.mem.startsWith(u8, x, "/// ")) {
                    intro = app.diags.print("{s} {s}", .{ intro, x[4..] });
                } else break;
                const end = if (std.mem.indexOf(u8, intro, ". ")) |i| i + 1 else intro.len;
                try w.interface.print("std/{s: <8} {s}\n", .{ l.name, std.mem.trimStart(u8, intro[0..end], " ") });
            }
            try w.interface.writeAll("std/core     What every file can use without an import.\n");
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
            else if (std.mem.eql(u8, x, "--sanitize")) app.sanitize = true //
            else if (std.mem.eql(u8, x, "-o")) app.out = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--path")) app.dep_path = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--git")) app.dep_git = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--rev")) app.dep_rev = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--folded")) app.folded = next.get(args, &i) //
            else if (std.mem.eql(u8, x, "--filter")) app.filter = next.get(args, &i) //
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
    const is = struct {
        fn f(x: []const u8, y: []const u8) bool {
            return std.mem.eql(u8, x, y);
        }
    }.f;
    if (is(cmd, "fmt")) return app.cmdFmt();
    if (is(cmd, "doc")) return app.cmdDoc();
    if (is(cmd, "guide")) return Io.File.stdout().writeStreamingAll(init.io, @embedFile("guide"));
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
    else if (is(cmd, "profile")) try app.cmdProfile() //
    else if (is(cmd, "version") or is(cmd, "--version")) return Io.File.stdout().writeStreamingAll(init.io, "squidc " ++ version ++ "\n") //
    else if (is(cmd, "help") or is(cmd, "--help")) return Io.File.stdout().writeStreamingAll(init.io, app.diags.print(usage, .{version})) //
    else App.fatal("there is no command `{s}`; see `squidc help`", .{cmd});
}

test {
    _ = @import("manifest.zig");
    _ = @import("format.zig");
    _ = @import("lsp.zig");
}
