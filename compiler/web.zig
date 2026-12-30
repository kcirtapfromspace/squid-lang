//! WebAssembly browser/Node exports (`--target web`): checks which `pub fn`s cross the JS boundary,
//! and writes the zero-dependency ES module (`.js`) and TypeScript declarations (`.d.ts`).
const std = @import("std");
const sema = @import("sema.zig");
const types = @import("types.zig");
const Sema = sema.Sema;
const Type = types.Type;

pub const Base = enum {
    unit,
    bool_,
    i8,
    i16,
    i32,
    i64,
    u8,
    u16,
    u32,
    u64,
    f64,
    str,
    bytes,

    pub fn cType(b: Base) []const u8 {
        return switch (b) {
            .unit => "void",
            .bool_ => "bool",
            .i8 => "int8_t",
            .i16 => "int16_t",
            .i32 => "int32_t",
            .i64 => "int64_t",
            .u8 => "uint8_t",
            .u16 => "uint16_t",
            .u32 => "uint32_t",
            .u64 => "uint64_t",
            .f64 => "double",
            .str => "SqStr",
            .bytes => "SqVec *",
        };
    }

    pub fn wasmCType(b: Base) []const u8 {
        return switch (b) {
            .unit => "void",
            .bool_, .i8, .i16, .i32, .u8, .u16, .u32 => "int32_t",
            .i64, .u64 => "int64_t",
            .f64 => "double",
            .str, .bytes => "void",
        };
    }

    pub fn tsType(b: Base) []const u8 {
        return switch (b) {
            .unit => "void",
            .bool_ => "boolean",
            .i8, .i16, .i32, .u8, .u16, .u32, .f64 => "number",
            .i64, .u64 => "bigint",
            .str => "string",
            .bytes => "Uint8Array",
        };
    }

    pub fn isBuf(b: Base) bool {
        return b == .str or b == .bytes;
    }
};

pub const Ret = struct {
    wrap: enum { plain, option, result } = .plain,
    base: Base,
    err_ty: Type = .unit,

    pub fn direct(r: Ret) bool {
        return r.wrap == .plain and !r.base.isBuf();
    }
};

pub const Param = struct {
    name: []const u8,
    base: Base,
};

pub const Export = struct {
    fn_id: u32,
    name: []const u8,
    params: []const Param,
    ret: Ret,
};

pub const Class = union(enum) {
    ok: Export,
    skip: []const u8,
};

fn baseOf(s: *const Sema, ty: Type) ?Base {
    return switch (s.types.kind(ty)) {
        .simple => switch (ty) {
            .unit => .unit,
            .bool_ => .bool_,
            .i8 => .i8,
            .i16 => .i16,
            .i32 => .i32,
            .i64 => .i64,
            .u8 => .u8,
            .u16 => .u16,
            .u32 => .u32,
            .u64 => .u64,
            .f64 => .f64,
            .str => .str,
            else => null,
        },
        .vec => |e| if (e == .u8) .bytes else null,
        else => null,
    };
}

pub fn classify(s: *Sema, fn_id: u32) Class {
    const f = s.fns.items[fn_id];
    if (f.type_params.len > 0) {
        return .{ .skip = s.diags.print("`{s}` cannot be exported to JavaScript because it is generic", .{f.name}) };
    }
    if (f.is_extern) return .{ .skip = s.diags.print("`{s}` cannot be exported to JavaScript because it is C code; wrap it in a `pub fn`", .{f.name}) };
    // `await load()` gives back an object with these functions, and JavaScript takes one with `then` for a promise.
    if (std.mem.eql(u8, f.name, "then")) return .{ .skip = "`then` cannot be exported to JavaScript because promises have a function with that name" };
    var params = s.arena.alloc(Param, f.params.len) catch @panic("out of memory");
    for (f.params, 0..) |p, i| {
        if (p.is_mut) {
            return .{ .skip = s.diags.print("`{s}` cannot be exported to JavaScript because parameter `{s}` is `mut`", .{ f.name, p.name }) };
        }
        const b = baseOf(s, p.ty) orelse {
            return .{ .skip = s.diags.print("`{s}` cannot be exported to JavaScript because parameter `{s}` has type {s}", .{ f.name, p.name, s.show(p.ty) }) };
        };
        if (b == .unit) {
            return .{ .skip = s.diags.print("`{s}` cannot be exported to JavaScript because parameter `{s}` has type `unit`", .{ f.name, p.name }) };
        }
        params[i] = .{ .name = p.name, .base = b };
    }
    const ret: Ret = blk: {
        if (baseOf(s, f.ret)) |b| break :blk .{ .wrap = .plain, .base = b };
        if (s.adtOf(f.ret)) |a| {
            if (a.id == s.option) {
                if (baseOf(s, a.args[0])) |b| break :blk .{ .wrap = .option, .base = b };
            } else if (a.id == s.result) {
                if (baseOf(s, a.args[0])) |b| break :blk .{ .wrap = .result, .base = b, .err_ty = a.args[1] };
            }
        }
        return .{ .skip = s.diags.print("`{s}` cannot be exported to JavaScript because it returns {s}", .{ f.name, s.show(f.ret) }) };
    };
    return .{ .ok = .{ .fn_id = fn_id, .name = f.name, .params = params, .ret = ret } };
}

/// Warns on every `pub fn` in the main file that cannot be exported to JavaScript.
pub fn checkExports(s: *Sema) void {
    for (s.fns.items, 0..) |f, i| {
        const id: u32 = @intCast(i);
        if (f.module != s.root or f.f.owner != null or !f.is_pub or s.main == id) continue;
        switch (classify(s, id)) {
            .ok => {},
            .skip => |why| s.diags.add(.{ .severity = .warning, .code = "TGT_EXPORT", .span = f.decl.name.span, .message = why }),
        }
    }
}

/// Exportable top-level `pub fn`s of the main file (excluding `main`).
pub fn collect(s: *Sema) []const Export {
    var out: std.ArrayList(Export) = .empty;
    for (s.fns.items, 0..) |f, i| {
        const id: u32 = @intCast(i);
        if (f.module != s.root or f.f.owner != null or !f.is_pub or s.main == id) continue;
        switch (classify(s, id)) {
            .ok => |ex| out.append(s.arena, ex) catch @panic("out of memory"),
            .skip => {},
        }
    }
    return out.items;
}

fn isReserved(name: []const u8) bool {
    for ([_][]const u8{
        "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do",
        "else", "enum", "export", "extends", "false", "finally", "for", "function", "if", "import",
        "in", "instanceof", "new", "null", "return", "super", "switch", "this", "throw", "true",
        "try", "typeof", "var", "void", "while", "with", "yield", "let", "static", "implements",
        "interface", "package", "private", "protected", "public", "await",
    }) |kw| if (std.mem.eql(u8, name, kw)) return true;
    return false;
}

/// Writes the zero-dependency ES module loader for `--target web`.
pub fn writeJs(w: *std.Io.Writer, s: *Sema, wasm_name: []const u8) !void {
    const list = collect(s);
    try w.print(
        \\// Generated by squidc --target web.
        \\const enc = new TextEncoder();
        \\const utf8 = () => new TextDecoder("utf-8", {{ ignoreBOM: true }});
        \\
        \\// What does not fit is an error here, not another number over there.
        \\function want(type, x) {{
        \\  if (typeof x !== type) throw new TypeError(`expected a ${{type}}, got ${{x === null ? "null" : typeof x}}`);
        \\  return x;
        \\}}
        \\function text(x) {{
        \\  if (want("string", x).isWellFormed?.() === false) throw new TypeError("expected text, got half a character (a surrogate alone)");
        \\  return x;
        \\}}
        \\function int(x, low, high) {{
        \\  if (!Number.isInteger(want("number", x)) || x < low || x > high) throw new RangeError(`expected a whole number from ${{low}} to ${{high}}, got ${{x}}`);
        \\  return x;
        \\}}
        \\function big(x, low, high) {{
        \\  const n = Number.isSafeInteger(x) ? BigInt(x) : want("bigint", x);
        \\  if (n < low || n > high) throw new RangeError(`expected a whole number from ${{low}} to ${{high}}, got ${{n}}`);
        \\  return n;
        \\}}
        \\
        \\export default async function load(options = {{}}) {{
        \\  const src = options.wasm ?? new URL({f}, import.meta.url);
        \\  let bytes;
        \\  if (src instanceof Uint8Array || src instanceof ArrayBuffer) {{
        \\    bytes = src;
        \\  }} else if (typeof process !== "undefined" && process.versions?.node && !/^https?:/.test(String(src))) {{
        \\    const {{ readFile }} = await import("node:fs/promises");
        \\    bytes = await readFile(/^file:/.test(String(src)) ? new URL(src) : src);
        \\  }} else {{
        \\    const res = await fetch(src);
        \\    if (!res.ok) throw new Error(`failed to load ${{src}}: ${{res.status}}`);
        \\    bytes = await res.arrayBuffer();
        \\  }}
        \\
        \\  const printOpt = options.print;
        \\  const dec1 = utf8();
        \\  const dec2 = utf8();
        \\  const bufs = ["", "", ""];
        \\  let memory;
        \\  let ex;
        \\  let dead = null;
        \\  let busy = false;
        \\  let thrown = null;
        \\
        \\  function emit(fd, text) {{
        \\    if (printOpt) {{
        \\      try {{ printOpt(text); }} catch (error) {{ thrown ??= {{ error }}; }}
        \\      return;
        \\    }}
        \\    bufs[fd] += text;
        \\    let i;
        \\    while ((i = bufs[fd].indexOf("\n")) >= 0) {{
        \\      const line = bufs[fd].slice(0, i);
        \\      bufs[fd] = bufs[fd].slice(i + 1);
        \\      (fd === 2 ? console.error : console.log)(line);
        \\    }}
        \\  }}
        \\
        \\  const wasiImpl = {{
        \\    fd_write(fd, iovs, len, nwritten) {{
        \\      if (fd !== 1 && fd !== 2) return 8;
        \\      const dv = new DataView(memory.buffer);
        \\      let total = 0;
        \\      const dec = fd === 2 ? dec2 : dec1;
        \\      let out = "";
        \\      for (let i = 0; i < len; i++) {{
        \\        const ptr = dv.getUint32(iovs + i * 8, true);
        \\        const n = dv.getUint32(iovs + i * 8 + 4, true);
        \\        if (n) out += dec.decode(new Uint8Array(memory.buffer, ptr, n), {{ stream: true }});
        \\        total += n;
        \\      }}
        \\      if (out) emit(fd, out);
        \\      dv.setUint32(nwritten, total, true);
        \\      return 0;
        \\    }},
        \\    fd_read(fd, iovs, len, nread) {{
        \\      if (fd !== 0) return 8;
        \\      new DataView(memory.buffer).setUint32(nread, 0, true);
        \\      return 0;
        \\    }},
        \\    fd_close() {{ return 0; }},
        \\    fd_seek() {{ return 70; }},
        \\    fd_fdstat_get(fd, stat) {{
        \\      if (fd > 2) return 8;
        \\      const dv = new DataView(memory.buffer);
        \\      dv.setUint8(stat, 0);
        \\      dv.setUint16(stat + 2, 0, true);
        \\      dv.setBigUint64(stat + 8, 0n, true);
        \\      dv.setBigUint64(stat + 16, 0n, true);
        \\      return 0;
        \\    }},
        \\    fd_prestat_get() {{ return 8; }},
        \\    fd_prestat_dir_name() {{ return 8; }},
        \\    path_open() {{ return 44; }},
        \\    path_filestat_get() {{ return 44; }},
        \\    path_create_directory() {{ return 44; }},
        \\    path_unlink_file() {{ return 44; }},
        \\    path_remove_directory() {{ return 44; }},
        \\    path_rename() {{ return 44; }},
        \\    path_symlink() {{ return 44; }},
        \\    path_readlink() {{ return 44; }},
        \\    environ_sizes_get(c, s) {{
        \\      const dv = new DataView(memory.buffer);
        \\      dv.setUint32(c, 0, true);
        \\      dv.setUint32(s, 0, true);
        \\      return 0;
        \\    }},
        \\    environ_get() {{ return 0; }},
        \\    args_sizes_get(c, s) {{
        \\      const dv = new DataView(memory.buffer);
        \\      dv.setUint32(c, 0, true);
        \\      dv.setUint32(s, 0, true);
        \\      return 0;
        \\    }},
        \\    args_get() {{ return 0; }},
        \\    clock_time_get(id, _prec, out) {{
        \\      const ns = id === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.round(performance.now() * 1e6));
        \\      new DataView(memory.buffer).setBigUint64(out, ns, true);
        \\      return 0;
        \\    }},
        \\    clock_res_get(_id, out) {{
        \\      new DataView(memory.buffer).setBigUint64(out, 1000000n, true);
        \\      return 0;
        \\    }},
        \\    random_get(ptr, len) {{
        \\      let off = 0;
        \\      while (off < len) {{
        \\        const n = Math.min(len - off, 65536);
        \\        crypto.getRandomValues(new Uint8Array(memory.buffer, ptr + off, n));
        \\        off += n;
        \\      }}
        \\      return 0;
        \\    }},
        \\    poll_oneoff(inPtr, outPtr, nsubs, nevents) {{
        \\      const dv = new DataView(memory.buffer);
        \\      if (nsubs > 0 && dv.getUint8(inPtr + 8) === 0) {{
        \\        const ns = Number(dv.getBigUint64(inPtr + 24, true));
        \\        const flags = dv.getUint16(inPtr + 40, true);
        \\        const end = performance.now() + (flags & 1 ? 0 : ns / 1e6);
        \\        try {{ Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, end - performance.now()); }} catch {{}}
        \\        while (performance.now() < end) {{}} // The page itself is not allowed to sleep.
        \\        dv.setBigUint64(outPtr, dv.getBigUint64(inPtr, true), true);
        \\        dv.setUint16(outPtr + 8, 0, true);
        \\        dv.setUint8(outPtr + 10, 0);
        \\        dv.setUint32(nevents, 1, true);
        \\        return 0;
        \\      }}
        \\      dv.setUint32(nevents, 0, true);
        \\      return 0;
        \\    }},
        \\    sched_yield() {{ return 0; }},
        \\    proc_exit(code) {{ throw new Error(`exit ${{code}}`); }},
        \\  }};
        \\
        \\  // An address beyond 2 GB arrives as a negative number.
        \\  const wasi = new Proxy(wasiImpl, {{ get: (t, k) => (...a) => (k in t ? t[k](...a.map((x) => (typeof x === "number" ? x >>> 0 : x))) : 52) }});
        \\  const {{ instance }} = await WebAssembly.instantiate(bytes, {{ wasi_snapshot_preview1: wasi }});
        \\  ex = instance.exports;
        \\  memory = ex.memory;
        \\  try {{
        \\    if (ex._initialize) ex._initialize();
        \\    ex.sq_web_init();
        \\  }} catch (e) {{ fail(e); }}
        \\
        \\  function readStr(ptr, len) {{
        \\    return len ? utf8().decode(new Uint8Array(memory.buffer, ptr >>> 0, len >>> 0)) : "";
        \\  }}
        \\  function readBytes(ptr, len) {{
        \\    return len ? new Uint8Array(memory.buffer, ptr >>> 0, len >>> 0).slice() : new Uint8Array(0);
        \\  }}
        \\  function putBytes(b) {{
        \\    if (!b.length) return [0, 0];
        \\    const p = ex.sq_web_alloc(b.length);
        \\    new Uint8Array(memory.buffer, p >>> 0, b.length).set(b);
        \\    return [p, b.length];
        \\  }}
        \\  // One call at a time: `print` must not call back into the module that is printing.
        \\  function enter() {{
        \\    if (dead !== null) throw new Error(`module has trapped: ${{dead}}`);
        \\    if (busy) throw new Error("`print` cannot call the module that prints");
        \\    busy = true;
        \\  }}
        \\  // An error of the caller's own `print` waits until the call is over.
        \\  function leave() {{
        \\    // Half a character that was written last does not begin the next text.
        \\    for (const [fd, dec] of [[1, dec1], [2, dec2]]) {{
        \\      const rest = dec.decode();
        \\      if (rest) emit(fd, rest);
        \\      if (bufs[fd]) emit(fd, "\n");
        \\    }}
        \\    busy = false;
        \\    const own = thrown;
        \\    thrown = null;
        \\    // After a trap, that is what the caller has to know.
        \\    if (own && dead === null) throw own.error;
        \\  }}
        \\  function fail(e) {{
        \\    const n = ex.sq_web_trap_len();
        \\    let msg;
        \\    if (n > 0) {{
        \\      msg = readStr(ex.sq_web_trap_ptr(), n);
        \\    }} else {{
        \\      const raw = String(e && e.message || e);
        \\      msg = (e instanceof RangeError || raw.includes("out of bounds") || raw.includes("call stack"))
        \\        ? "trap: stack overflow, most likely a function that calls itself without end"
        \\        : `trap: ${{raw}}`;
        \\    }}
        \\    dead = msg;
        \\    throw new Error(msg);
        \\  }}
        \\
        \\  return {{
        \\
    , .{std.json.fmt(std.fmt.allocPrint(s.arena, "./{f}", .{std.fmt.alt(@as(std.Uri.Component, .{ .raw = wasm_name }), .formatEscaped)}) catch @panic("out of memory"), .{})});

    for (list) |ex| {
        if (isReserved(ex.name)) {
            try w.print("    [{f}](", .{std.json.fmt(ex.name, .{})});
        } else {
            try w.print("    {s}(", .{ex.name});
        }
        for (ex.params, 0..) |_, i| {
            if (i > 0) try w.writeAll(", ");
            try w.print("a{d}", .{i});
        }
        try w.writeAll(") {\n");
        // Validate and encode in JS before allocating anything in Wasm memory.
        for (ex.params, 0..) |p, i| {
            switch (p.base) {
                .str => try w.print("      const b{d} = enc.encode(text(a{d}));\n", .{ i, i }),
                .bytes => try w.print("      if (!(a{d} instanceof Uint8Array)) throw new TypeError(\"expected Uint8Array\");\n      const b{d} = a{d};\n", .{ i, i, i }),
                .bool_ => try w.print("      const b{d} = want(\"boolean\", a{d}) ? 1 : 0;\n", .{ i, i }),
                .f64 => try w.print("      const b{d} = want(\"number\", a{d});\n", .{ i, i }),
                .i64 => try w.print("      const b{d} = big(a{d}, {d}n, {d}n);\n", .{ i, i, std.math.minInt(i64), std.math.maxInt(i64) }),
                .u64 => try w.print("      const b{d} = big(a{d}, 0n, {d}n);\n", .{ i, i, std.math.maxInt(u64) }),
                inline .i8, .i16, .i32, .u8, .u16, .u32 => |b| {
                    const T = switch (b) {
                        .i8 => i8,
                        .i16 => i16,
                        .i32 => i32,
                        .u8 => u8,
                        .u16 => u16,
                        .u32 => u32,
                        else => comptime unreachable,
                    };
                    try w.print("      const b{d} = int(a{d}, {d}, {d});\n", .{ i, i, std.math.minInt(T), std.math.maxInt(T) });
                },
                .unit => unreachable,
            }
        }
        try w.writeAll("      enter();\n");
        if (ex.ret.direct()) {
            try w.writeAll("      try {\n");
            for (ex.params, 0..) |p, i| {
                if (p.base.isBuf()) try w.print("        const [p{d}, n{d}] = putBytes(b{d});\n", .{ i, i, i });
            }
            try w.print("        const r = ex.sqw_{s}(", .{ex.name});
            for (ex.params, 0..) |p, i| {
                if (i > 0) try w.writeAll(", ");
                try writeJsArg(w, p.base, i);
            }
            try w.writeAll(");\n");
            switch (ex.ret.base) {
                .unit => try w.writeAll("        return undefined;\n"),
                .bool_ => try w.writeAll("        return Boolean(r);\n"),
                .u32 => try w.writeAll("        return r >>> 0;\n"),
                .u64 => try w.writeAll("        return BigInt.asUintN(64, r);\n"),
                else => try w.writeAll("        return r;\n"),
            }
            try w.writeAll("      } catch (e) { fail(e); } finally { leave(); }\n    },\n");
        } else {
            try w.writeAll("      let out, err;\n      try {\n");
            for (ex.params, 0..) |p, i| {
                if (p.base.isBuf()) try w.print("        const [p{d}, n{d}] = putBytes(b{d});\n", .{ i, i, i });
            }
            try w.print("        const r = ex.sqw_{s}(", .{ex.name});
            for (ex.params, 0..) |p, i| {
                if (i > 0) try w.writeAll(", ");
                try writeJsArg(w, p.base, i);
            }
            try w.writeAll(");\n        try {\n");
            switch (ex.ret.wrap) {
                .plain => try writeReadRet(w, ex.ret.base),
                .option => {
                    try w.writeAll("          if (r === 2) { out = null; } else {\n");
                    try writeReadRet(w, ex.ret.base);
                    try w.writeAll("          }\n");
                },
                .result => {
                    try w.writeAll("          if (r === 1) { err = readStr(ex.sq_web_ptr(), ex.sq_web_len()); } else {\n");
                    try writeReadRet(w, ex.ret.base);
                    try w.writeAll("          }\n");
                },
            }
            try w.writeAll("        } finally { ex.sq_web_clear(); }\n      } catch (e) { fail(e); } finally { leave(); }\n");
            if (ex.ret.wrap == .result) {
                try w.writeAll("      if (err !== undefined) throw new Error(err);\n");
            }
            try w.writeAll("      return out;\n    },\n");
        }
    }

    if (s.main != null) {
        try w.writeAll(
            \\    main(args = []) {
            \\      const list = ["app", ...args].map((x) => enc.encode(text(x)));
            \\      if (list.some((x) => x.includes(0))) throw new TypeError("an argument cannot contain the character 0");
            \\      enter();
            \\      try {
            \\        ex.sq_web_arg_init(list.length);
            \\        for (let i = 0; i < list.length; i++) {
            \\          const [p, n] = putBytes(list[i]);
            \\          ex.sq_web_arg_set(i, p, n);
            \\        }
            \\        return ex.sqw_main();
            \\      } catch (e) { fail(e); } finally { leave(); }
            \\    },
            \\
        );
    }

    try w.writeAll("  };\n}\n");
}

fn writeJsArg(w: *std.Io.Writer, base: Base, i: usize) !void {
    switch (base) {
        .str, .bytes => try w.print("p{d}, n{d}", .{ i, i }),
        else => try w.print("b{d}", .{i}),
    }
}

fn writeReadRet(w: *std.Io.Writer, base: Base) !void {
    switch (base) {
        .unit => try w.writeAll("          out = undefined;\n"),
        .bool_ => try w.writeAll("          out = ex.sq_web_i64() !== 0n;\n"),
        .i8, .i16, .i32, .u8, .u16, .u32 => try w.writeAll("          out = Number(ex.sq_web_i64());\n"),
        .i64 => try w.writeAll("          out = ex.sq_web_i64();\n"),
        .u64 => try w.writeAll("          out = BigInt.asUintN(64, ex.sq_web_i64());\n"),
        .f64 => try w.writeAll("          out = ex.sq_web_f64();\n"),
        .str => try w.writeAll("          out = readStr(ex.sq_web_ptr(), ex.sq_web_len());\n"),
        .bytes => try w.writeAll("          out = readBytes(ex.sq_web_ptr(), ex.sq_web_len());\n"),
    }
}

/// Writes the TypeScript declaration file (`.d.ts`) beside the `.js` loader.
pub fn writeDts(w: *std.Io.Writer, s: *Sema) !void {
    const list = collect(s);
    try w.writeAll(
        \\export interface Options {
        \\  print?: (text: string) => void;
        \\  wasm?: URL | string | ArrayBuffer | Uint8Array;
        \\}
        \\
        \\export interface Module {
        \\
    );
    for (list) |ex| {
        if (isReserved(ex.name)) {
            try w.print("  {f}(", .{std.json.fmt(ex.name, .{})});
        } else {
            try w.print("  {s}(", .{ex.name});
        }
        for (ex.params, 0..) |p, i| {
            if (i > 0) try w.writeAll(", ");
            // `new` becomes `new_`, or `new__` if there is a `new_` too.
            var name: []const u8 = p.name;
            var taken = isReserved(name);
            while (taken) {
                name = std.fmt.allocPrint(s.arena, "{s}_", .{name}) catch @panic("out of memory");
                taken = for (ex.params) |o| {
                    if (std.mem.eql(u8, o.name, name)) break true;
                } else false;
            }
            try w.print("{s}: {s}", .{ name, if (p.base == .i64 or p.base == .u64) "bigint | number" else p.base.tsType() });
        }
        try w.writeAll("): ");
        // What comes back has its own memory, which a `Blob` asks for; before TypeScript 5.7 there is no other word for it.
        try w.writeAll(if (ex.ret.base == .bytes) "ReturnType<Uint8Array[\"slice\"]>" else ex.ret.base.tsType());
        if (ex.ret.wrap == .option) try w.writeAll(" | null");
        try w.writeAll(";\n");
    }
    if (s.main != null) {
        try w.writeAll("  main(args?: string[]): number;\n");
    }
    try w.writeAll(
        \\}
        \\
        \\export default function load(options?: Options): Promise<Module>;
        \\
    );
}
