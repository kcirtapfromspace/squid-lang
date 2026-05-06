const std = @import("std");
const ast = @import("ast.zig");
const lexer = @import("lexer.zig");
const parser = @import("parser.zig");
const token = @import("token.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Span = token.Span;

pub const FileId = u32;

pub const FileSpan = struct {
    span: Span,
    file: FileId,
};

pub const ParsedFile = struct {
    id: FileId,
    path: []const u8,
    canonical_path: []const u8,
    source: []const u8,
    lex_result: lexer.LexResult,
    parse_result: ?parser.ParseResult,
};

pub const ImportEdge = struct {
    from: FileId,
    to: FileId,
    import_span: FileSpan,
};

pub const ImportErrorKind = enum {
    not_found,
    circular,
    path_escapes_root,
    unused_import,
};

pub const ImportError = union(ImportErrorKind) {
    not_found: struct {
        import_span: FileSpan,
        importing_file: []const u8,
        requested_path: []const u8,
    },
    circular: struct {
        import_span: FileSpan,
        importing_file: []const u8,
        cycle_files: []const []const u8,
    },
    path_escapes_root: struct {
        import_span: FileSpan,
        importing_file: []const u8,
        requested_path: []const u8,
        canonical_path: []const u8,
        root_dir: []const u8,
    },
    unused_import: struct {
        import_span: FileSpan,
        importing_file: []const u8,
        requested_path: []const u8,
    },
};

pub const GraphContext = struct {
    files: []const ParsedFile,
    decl_files: []const FileId,
    file_imports: []const []const FileId,
    file_import_decls: []const []const ImportDeclRef,
};

pub const ImportDeclRef = struct {
    to: FileId,
    import_span: FileSpan,
    requested_path: []const u8,
};

pub const GraphParseResult = struct {
    files: []ParsedFile,
    import_edges: []const ImportEdge,
    import_errors: []const ImportError,
    topo_order: []const FileId,
    root_dir: []const u8,
    arena: *std.heap.ArenaAllocator,
    gpa: Allocator,

    pub fn deinit(self: *GraphParseResult) void {
        for (self.files) |*file| {
            if (file.parse_result) |*parse_result| parse_result.deinit();
            file.lex_result.deinit(self.gpa);
            self.gpa.free(file.source);
        }
        self.arena.deinit();
        self.gpa.destroy(self.arena);
        self.* = undefined;
    }
};

pub const SourceOverlay = struct {
    paths: []const []const u8,
    sources: []const []const u8,
};

pub const MergeResult = struct {
    module: ast.Module,
    graph: GraphContext,
};

const StackEntry = struct {
    file_id: FileId,
    path: []const u8,
    display_path: []const u8,
};

const ResolvedImport = struct {
    canonical_path: []const u8,
    display_path: []const u8,
};

const Driver = struct {
    io: Io,
    gpa: Allocator,
    arena: Allocator,
    root_dir: []const u8,
    files: std.ArrayList(ParsedFile) = .empty,
    import_edges: std.ArrayList(ImportEdge) = .empty,
    import_errors: std.ArrayList(ImportError) = .empty,
    topo_order: std.ArrayList(FileId) = .empty,
    loaded: std.StringHashMap(FileId),
    stack: std.ArrayList(StackEntry) = .empty,
    overlay: ?SourceOverlay = null,

    fn init(io: Io, gpa: Allocator, arena: Allocator, root_dir: []const u8, overlay: ?SourceOverlay) Driver {
        return .{
            .io = io,
            .gpa = gpa,
            .arena = arena,
            .root_dir = root_dir,
            .loaded = std.StringHashMap(FileId).init(arena),
            .overlay = overlay,
        };
    }

    fn loadAndParseFile(
        self: *Driver,
        canonical_path: []const u8,
        display_path: []const u8,
        importing_file: ?FileId,
        import_decl: ?ast.ImportDecl,
    ) anyerror!?FileId {
        if (self.stackIndex(canonical_path)) |cycle_start| {
            if (importing_file != null and import_decl != null) {
                try self.addCircularError(importing_file.?, import_decl.?, cycle_start);
            }
            return null;
        }

        if (self.loaded.get(canonical_path)) |existing| return existing;

        const source = self.readSource(canonical_path, importing_file, import_decl) catch |err| return err;
        if (source == null) return null;
        const source_bytes = source.?;
        errdefer self.gpa.free(source_bytes);

        var lex_result = try lexer.tokenize(self.gpa, source_bytes);
        errdefer lex_result.deinit(self.gpa);

        var parse_result: ?parser.ParseResult = null;
        if (lex_result.errors.len == 0) {
            parse_result = if (self.files.items.len == 0)
                try parser.parse(self.gpa, source_bytes, lex_result.tokens)
            else
                try parser.parseFile(self.gpa, source_bytes, lex_result.tokens);
        }
        errdefer if (parse_result) |*result| result.deinit();

        const file_id: FileId = @intCast(self.files.items.len);
        try self.files.append(self.arena, .{
            .id = file_id,
            .path = display_path,
            .canonical_path = canonical_path,
            .source = source_bytes,
            .lex_result = lex_result,
            .parse_result = parse_result,
        });
        try self.loaded.put(canonical_path, file_id);

        try self.stack.append(self.arena, .{
            .file_id = file_id,
            .path = canonical_path,
            .display_path = display_path,
        });
        defer _ = self.stack.pop();

        if (parse_result) |result| {
            if (result.errors.len == 0) {
                try self.loadImports(file_id, result.module);
            }
        }

        try self.topo_order.append(self.arena, file_id);
        return file_id;
    }

    fn readSource(
        self: *Driver,
        canonical_path: []const u8,
        importing_file: ?FileId,
        import_decl: ?ast.ImportDecl,
    ) !?[]u8 {
        if (self.overlay) |overlay| {
            for (overlay.paths, overlay.sources) |path, source| {
                if (std.mem.eql(u8, path, canonical_path)) {
                    return try self.gpa.dupe(u8, source);
                }
            }
        }

        return Io.Dir.cwd().readFileAlloc(
            self.io,
            canonical_path,
            self.gpa,
            .limited(std.math.maxInt(u32)),
        ) catch |err| {
            if (importing_file != null and import_decl != null and err == error.FileNotFound) {
                try self.import_errors.append(self.arena, .{
                    .not_found = .{
                        .import_span = fileSpan(import_decl.?.span, importing_file.?),
                        .importing_file = self.files.items[importing_file.?].path,
                        .requested_path = import_decl.?.path,
                    },
                });
                return null;
            }
            return err;
        };
    }

    fn loadImports(self: *Driver, file_id: FileId, module: ast.Module) anyerror!void {
        for (module.decls) |decl| {
            const import_decl = switch (decl) {
                .import => |node| node,
                else => continue,
            };

            const resolved = (try self.canonicalizePath(file_id, import_decl)) orelse continue;
            const imported_id = (try self.loadAndParseFile(
                resolved.canonical_path,
                resolved.display_path,
                file_id,
                import_decl,
            )) orelse continue;

            try self.import_edges.append(self.arena, .{
                .from = file_id,
                .to = imported_id,
                .import_span = fileSpan(import_decl.span, file_id),
            });
        }
    }

    fn canonicalizePath(self: *Driver, file_id: FileId, import_decl: ast.ImportDecl) !?ResolvedImport {
        if (!std.mem.startsWith(u8, import_decl.path, "./") and
            !std.mem.startsWith(u8, import_decl.path, "../"))
        {
            try self.import_errors.append(self.arena, .{
                .not_found = .{
                    .import_span = fileSpan(import_decl.span, file_id),
                    .importing_file = self.files.items[file_id].path,
                    .requested_path = import_decl.path,
                },
            });
            return null;
        }

        const path_with_ext = if (std.mem.endsWith(u8, import_decl.path, ".sq"))
            import_decl.path
        else
            try std.fmt.allocPrint(self.arena, "{s}.sq", .{import_decl.path});

        const importing_dir = std.fs.path.dirname(self.files.items[file_id].canonical_path) orelse ".";
        const canonical_path = try std.fs.path.resolve(self.arena, &.{ importing_dir, path_with_ext });
        if (!pathInsideRoot(canonical_path, self.root_dir)) {
            try self.import_errors.append(self.arena, .{
                .path_escapes_root = .{
                    .import_span = fileSpan(import_decl.span, file_id),
                    .importing_file = self.files.items[file_id].path,
                    .requested_path = import_decl.path,
                    .canonical_path = canonical_path,
                    .root_dir = self.root_dir,
                },
            });
            return null;
        }

        return .{
            .canonical_path = canonical_path,
            .display_path = try displayPath(self.arena, self.root_dir, canonical_path),
        };
    }

    fn stackIndex(self: *const Driver, canonical_path: []const u8) ?usize {
        for (self.stack.items, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.path, canonical_path)) return i;
        }
        return null;
    }

    fn addCircularError(self: *Driver, importing_file: FileId, import_decl: ast.ImportDecl, cycle_start: usize) !void {
        var cycle_files: std.ArrayList([]const u8) = .empty;
        for (self.stack.items[cycle_start..]) |entry| {
            try cycle_files.append(self.arena, entry.display_path);
        }
        try cycle_files.append(self.arena, self.stack.items[cycle_start].display_path);

        try self.import_errors.append(self.arena, .{
            .circular = .{
                .import_span = fileSpan(import_decl.span, importing_file),
                .importing_file = self.files.items[importing_file].path,
                .cycle_files = try cycle_files.toOwnedSlice(self.arena),
            },
        });
    }
};

pub fn parseGraph(io: Io, gpa: Allocator, root_path: []const u8) anyerror!GraphParseResult {
    return parseGraphWithOverlay(io, gpa, root_path, null);
}

pub fn parseGraphWithOverlay(
    io: Io,
    gpa: Allocator,
    root_path: []const u8,
    overlay: ?SourceOverlay,
) anyerror!GraphParseResult {
    const arena_state = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena_state);
    arena_state.* = std.heap.ArenaAllocator.init(gpa);
    errdefer arena_state.deinit();
    const arena = arena_state.allocator();

    const cwd_z = try std.process.currentPathAlloc(io, arena);
    const cwd = cwd_z[0..cwd_z.len];
    const canonical_root = try std.fs.path.resolve(arena, &.{ cwd, root_path });
    const root_dir = std.fs.path.dirname(canonical_root) orelse cwd;

    var driver = Driver.init(io, gpa, arena, root_dir, overlay);
    _ = try driver.loadAndParseFile(
        canonical_root,
        try arena.dupe(u8, root_path),
        null,
        null,
    );

    return .{
        .files = try driver.files.toOwnedSlice(arena),
        .import_edges = try driver.import_edges.toOwnedSlice(arena),
        .import_errors = try driver.import_errors.toOwnedSlice(arena),
        .topo_order = try driver.topo_order.toOwnedSlice(arena),
        .root_dir = root_dir,
        .arena = arena_state,
        .gpa = gpa,
    };
}

pub fn mergeModules(alloc: Allocator, files: []const ParsedFile, topo_order: []const FileId) !MergeResult {
    var decls: std.ArrayList(ast.Decl) = .empty;
    var decl_files: std.ArrayList(FileId) = .empty;

    if (files.len != 0) {
        if (files[0].parse_result) |root_parse| {
            for (root_parse.module.decls) |decl| {
                if (!ast.isSyntheticDecl(decl)) continue;
                try decls.append(alloc, decl);
                try decl_files.append(alloc, 0);
            }
        }
    }

    for (topo_order) |file_id| {
        const file = files[file_id];
        const parse_result = file.parse_result orelse continue;
        for (parse_result.module.decls) |decl| {
            switch (decl) {
                .import => continue,
                else => {},
            }
            if (ast.isSyntheticDecl(decl)) continue;
            try decls.append(alloc, decl);
            try decl_files.append(alloc, file_id);
        }
    }

    const file_imports, const file_import_decls = try buildFileImports(alloc, files);
    return .{
        .module = .{ .decls = try decls.toOwnedSlice(alloc) },
        .graph = .{
            .files = files,
            .decl_files = try decl_files.toOwnedSlice(alloc),
            .file_imports = file_imports,
            .file_import_decls = file_import_decls,
        },
    };
}

fn buildFileImports(alloc: Allocator, files: []const ParsedFile) !struct {
    []const []const FileId,
    []const []const ImportDeclRef,
} {
    var by_file = try alloc.alloc([]const FileId, files.len);
    var refs_by_file = try alloc.alloc([]const ImportDeclRef, files.len);
    for (by_file) |*slot| slot.* = &.{};
    for (refs_by_file) |*slot| slot.* = &.{};

    for (files) |file| {
        const parse_result = file.parse_result orelse continue;
        if (parse_result.errors.len != 0) continue;

        var imports: std.ArrayList(FileId) = .empty;
        var import_refs: std.ArrayList(ImportDeclRef) = .empty;
        for (parse_result.module.decls) |decl| {
            const import_decl = switch (decl) {
                .import => |node| node,
                else => continue,
            };
            const importing_dir = std.fs.path.dirname(file.canonical_path) orelse ".";
            const path_with_ext = if (std.mem.endsWith(u8, import_decl.path, ".sq"))
                import_decl.path
            else
                try std.fmt.allocPrint(alloc, "{s}.sq", .{import_decl.path});
            const canonical_path = try std.fs.path.resolve(alloc, &.{ importing_dir, path_with_ext });
            const id = fileIdForPath(files, canonical_path) orelse continue;
            try imports.append(alloc, id);
            try import_refs.append(alloc, .{
                .to = id,
                .import_span = fileSpan(import_decl.span, file.id),
                .requested_path = import_decl.path,
            });
        }
        by_file[file.id] = try imports.toOwnedSlice(alloc);
        refs_by_file[file.id] = try import_refs.toOwnedSlice(alloc);
    }
    return .{ by_file, refs_by_file };
}

fn fileIdForPath(files: []const ParsedFile, canonical_path: []const u8) ?FileId {
    for (files) |file| {
        if (std.mem.eql(u8, file.canonical_path, canonical_path)) return file.id;
    }
    return null;
}

fn fileSpan(span: Span, file: FileId) FileSpan {
    return .{ .span = span, .file = file };
}

fn pathInsideRoot(path: []const u8, root_dir: []const u8) bool {
    if (root_dir.len == 1 and std.fs.path.isSep(root_dir[0])) return std.fs.path.isAbsolute(path);
    if (std.mem.eql(u8, path, root_dir)) return true;
    if (!std.mem.startsWith(u8, path, root_dir)) return false;
    if (path.len <= root_dir.len) return false;
    return std.fs.path.isSep(path[root_dir.len]);
}

fn displayPath(alloc: Allocator, root_dir: []const u8, canonical_path: []const u8) ![]const u8 {
    if (std.mem.startsWith(u8, canonical_path, root_dir) and
        canonical_path.len > root_dir.len and
        std.fs.path.isSep(canonical_path[root_dir.len]))
    {
        return alloc.dupe(u8, canonical_path[root_dir.len + 1 ..]);
    }
    return alloc.dupe(u8, canonical_path);
}
