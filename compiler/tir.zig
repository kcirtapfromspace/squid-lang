//! The checked program: every name resolved, every type known, all sugar gone except what the
//! C backend can do better by knowing about it.
const ast = @import("ast.zig");
const types = @import("types.zig");
const Type = types.Type;
const Span = ast.Span;

pub const LocalKind = enum { let_, param, param_mut, bind, captured, result };

pub const Local = struct {
    name: []const u8,
    ty: Type,
    kind: LocalKind,
    span: Span,
    used: bool = false, written: bool = false,
};

pub const Arg = struct { node: *const Node, is_mut: bool };

pub const Capture = struct { outer: u32, inner: u32 };

/// What an `ensures` needs from before: all of a parameter, or the part that `value` reads. `path` names the part.
pub const Snapshot = struct { outer: u32, inner: u32, value: ?*const Node = null, path: []const u8 = "" };

pub const Body = struct {
    /// For names in the C file and in trap messages.
    name: []const u8,
    locals: []const Local,
    params: []const u32,
    captures: []const Capture = &.{},
    ret: Type,
    proved: bool = false,
    snapshots: []const Snapshot = &.{},
    requires: []const *const Node = &.{},
    ensures: []const *const Node = &.{},
    result_local: ?u32 = null,
    /// A parameter that belongs to the function; its first statement takes it.
    given: ?u32 = null,
    body: *const Node,
};

pub const BinOp = enum { add, sub, mul, div, rem, bit_and, bit_or, bit_xor, shl, shr, eq, ne, lt, le, gt, ge };

pub const Convert = union(enum) {
    /// The error goes out as it is.
    none,
    /// In this variant of the function's error enum.
    wrap: u32,
    /// Shown, as `Error`.
    show,
    /// `.none` goes out as `.none`.
    option,
};

pub const Part = union(enum) { text: []const u8, node: *const Node };

pub const Cond = struct { pattern: ?*const Pattern, node: *const Node };

pub const Arm = struct { pattern: *const Pattern, guard: ?*const Node, body: *const Node };

pub const FieldInit = struct { index: u32, node: *const Node };

pub const Pair = struct { lhs: *const Node, rhs: *const Node };

pub const Node = struct {
    open_end: bool = false,
    ty: Type,
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        bad,
        unit,
        /// Two's complement, in the type's width.
        int: u64,
        float: f64,
        bool_: bool,
        str: []const u8,
        local: u32,
        const_: u32,
        field: struct { obj: *const Node, index: u32 },
        /// An element of a `Vec`, or the value of a key that must be in a `HashMap`.
        index: struct { obj: *const Node, index: *const Node },
        /// `m.entry(key, start)` or `m.entry_with(key, make)` where it is changed: as `index`, but a missing key gets its value first.
        entry: struct { obj: *const Node, key: *const Node, start: *const Node, lazy: bool = false },
        /// What a `Mutex` guards. Only `std/task` can write this.
        cell: *const Node,
        call: struct { inst: u32, args: []const Arg },
        call_value: struct { callee: *const Node, args: []const Arg },
        fn_ref: u32,
        lambda: *const Body,
        struct_new: []const FieldInit,
        enum_new: struct { variant: u32, args: []const *const Node },
        /// `[a, b]`: a `Vec` or an array, as the type says.
        vec_new: []const *const Node,
        /// An array with this in every place.
        repeat: *const Node,
        neg: *const Node,
        not: *const Node,
        bit_not: *const Node,
        binary: struct { op: BinOp, lhs: *const Node, rhs: *const Node },
        and_: Pair,
        or_: Pair,
        coalesce: struct { value: *const Node, other: *const Node },
        /// Between number types. Checked, except `wrap`.
        convert: struct { node: *const Node, wrap: bool },
        interp: []const Part,
        try_: struct { value: *const Node, convert: Convert },
        block: struct { stmts: []const Stmt, value: ?*const Node },
        if_: struct { conds: []const Cond, then: *const Node, else_: ?*const Node },
        match_: struct { subject: *const Node, arms: []const Arm },
        return_: ?*const Node,
        break_,
        continue_,
    };
};

pub const Stmt = union(enum) {
    let_: struct { local: u32, value: *const Node },
    /// `let` with a pattern. What does not match goes to `else_`, which never comes back.
    let_pattern: struct { pattern: *const Pattern, value: *const Node, else_: ?*const Node },
    assign: struct { target: *const Node, op: ?BinOp, value: *const Node, span: Span },
    expr: *const Node,
    while_: struct { conds: []const Cond, invariants: []const *const Node, body: *const Node },
    for_range: struct { local: u32, from: *const Node, to: *const Node, invariants: []const *const Node, body: *const Node },
    /// `first` is the index or key when there are two names.
    for_each: struct { first: ?u32, second: ?u32, iter: *const Node, invariants: []const *const Node, body: *const Node },
    defer_: *const Node,
};

pub const Pattern = struct {
    ty: Type,
    kind: union(enum) {
        wildcard,
        bind: u32,
        int: u64,
        bool_: bool,
        str: []const u8,
        variant: struct { index: u32, args: []const *const Pattern },
        struct_: []const FieldPattern,
        or_: []const *const Pattern,
        list: struct { front: []const *const Pattern, back: []const *const Pattern, rest: bool },
    },
};

pub const FieldPattern = struct { index: u32, pattern: *const Pattern };

/// Calls `ctx.visit` for every expression below and including `n`, closures' bodies too. Goes no
/// deeper where it returns false. `ctx.assigned` and `ctx.declares`, if there, get targets and new names.
pub fn walk(n: *const Node, ctx: anytype) void {
    if (!ctx.visit(n)) return;
    switch (n.kind) {
        .bad, .unit, .int, .float, .bool_, .str, .local, .const_, .fn_ref, .break_, .continue_ => {},
        .field => |f| walk(f.obj, ctx),
        .index => |x| {
            walk(x.obj, ctx);
            walk(x.index, ctx);
        },
        .entry => |x| {
            walk(x.obj, ctx);
            walk(x.key, ctx);
            walk(x.start, ctx);
        },
        .cell, .neg, .not, .bit_not, .repeat => |x| walk(x, ctx),
        .call => |c| for (c.args) |a| walk(a.node, ctx),
        .call_value => |c| {
            walk(c.callee, ctx);
            for (c.args) |a| walk(a.node, ctx);
        },
        .lambda => |b| walk(b.body, ctx),
        .struct_new => |fs| for (fs) |f| walk(f.node, ctx),
        .enum_new => |e| for (e.args) |x| walk(x, ctx),
        .vec_new => |xs| for (xs) |x| walk(x, ctx),
        .binary => |b| {
            walk(b.lhs, ctx);
            walk(b.rhs, ctx);
        },
        .and_, .or_ => |b| {
            walk(b.lhs, ctx);
            walk(b.rhs, ctx);
        },
        .coalesce => |b| {
            walk(b.value, ctx);
            walk(b.other, ctx);
        },
        .convert => |c| walk(c.node, ctx),
        .interp => |ps| for (ps) |p| if (p == .node) walk(p.node, ctx),
        .try_ => |t| walk(t.value, ctx),
        .block => |b| {
            for (b.stmts) |s| walkStmt(s, ctx);
            if (b.value) |v| walk(v, ctx);
        },
        .if_ => |f| {
            walkConds(f.conds, ctx);
            walk(f.then, ctx);
            if (f.else_) |e| walk(e, ctx);
        },
        .match_ => |m| {
            walk(m.subject, ctx);
            for (m.arms) |a| {
                declares(a.pattern, ctx);
                if (a.guard) |g| walk(g, ctx);
                walk(a.body, ctx);
            }
        },
        .return_ => |r| if (r) |x| walk(x, ctx),
    }
}

pub fn walkConds(conds: []const Cond, ctx: anytype) void {
    for (conds) |c| {
        if (c.pattern) |p| declares(p, ctx);
        walk(c.node, ctx);
    }
}

fn declares(p: *const Pattern, ctx: anytype) void {
    if (!@hasDecl(@TypeOf(ctx.*), "declares")) return;
    switch (p.kind) {
        .bind => |id| ctx.declares(id),
        .list => |l| for ([_][]const *const Pattern{ l.front, l.back }) |part| for (part) |x| declares(x, ctx),
        .variant => |v| for (v.args) |a| declares(a, ctx),
        .struct_ => |fs| for (fs) |x| declares(x.pattern, ctx),
        else => {},
    }
}

pub fn walkStmt(s: Stmt, ctx: anytype) void {
    const names = @hasDecl(@TypeOf(ctx.*), "declares");
    switch (s) {
        .let_ => |l| {
            if (names) ctx.declares(l.local);
            walk(l.value, ctx);
        },
        .let_pattern => |l| {
            declares(l.pattern, ctx);
            walk(l.value, ctx);
            if (l.else_) |e| walk(e, ctx);
        },
        .assign => |a| {
            if (@hasDecl(@TypeOf(ctx.*), "assigned")) ctx.assigned(a.target);
            walk(a.target, ctx);
            walk(a.value, ctx);
        },
        .expr, .defer_ => |e| walk(e, ctx),
        .while_ => |w| {
            walkConds(w.conds, ctx);
            for (w.invariants) |v| walk(v, ctx);
            walk(w.body, ctx);
        },
        .for_range => |f| {
            if (names) ctx.declares(f.local);
            walk(f.from, ctx);
            walk(f.to, ctx);
            for (f.invariants) |v| walk(v, ctx);
            walk(f.body, ctx);
        },
        .for_each => |f| {
            if (names) for ([_]?u32{ f.first, f.second }) |x| if (x) |id| ctx.declares(id);
            walk(f.iter, ctx);
            for (f.invariants) |v| walk(v, ctx);
            walk(f.body, ctx);
        },
    }
}
