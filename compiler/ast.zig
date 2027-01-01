//! The syntax tree. Everything lives in one arena and is never changed after parsing.
const std = @import("std");

pub const Span = struct {
    file: u32 = 0,
    start: u32 = 0,
    end: u32 = 0,

    pub fn to(a: Span, b: Span) Span {
        return .{ .file = a.file, .start = a.start, .end = b.end };
    }
};

pub const Name = struct { text: []const u8, span: Span };

pub const Module = struct {
    imports: []const Import,
    decls: []const Decl,
};

pub const Import = struct {
    path: []const u8,
    path_span: Span,
    name: Name,
    span: Span,
};

pub const Decl = struct {
    span: Span,
    name: Name,
    is_pub: bool,
    doc: []const u8,
    kind: union(enum) {
        fn_: Fn,
        struct_: Struct,
        enum_: Enum,
        const_: Const,
        trait_: Trait,
        impl_: Impl,
        test_: Test,
    },
};

pub const TypeParam = struct { name: Name, bounds: []const Bound };
pub const Bound = struct { module: ?Name, name: Name };

pub const Param = struct {
    name: Name,
    is_mut: bool,
    /// Missing only in lambdas.
    ty: ?*const TypeExpr,
};

pub const Effect = Name;

pub const Contract = struct { ensures: bool, expr: *const Expr, span: Span };

pub const Fn = struct {
    /// `fn Flight.label(...)`: the type it belongs to.
    owner: ?Name = null,
    type_params: []const TypeParam = &.{},
    params: []const Param,
    effects: []const Effect,
    ret: ?*const TypeExpr,
    proved: bool = false,
    contracts: []const Contract = &.{},
    /// Missing in trait declarations and `extern fn`.
    body: ?*const Block,
    trusted: bool = false,
    extern_lib: ?Name = null,
    /// `as "name"`: what C calls it, if not the same.
    symbol: ?Name = null,
    sig_span: Span,
    /// Where another effect would be written.
    effects_end: u32,
};

pub const Field = struct {
    name: Name,
    ty: *const TypeExpr,
    default: ?*const Expr,
    doc: []const u8,
};

pub const Struct = struct { type_params: []const TypeParam, fields: []const Field };

pub const Variant = struct { name: Name, payload: []const *const TypeExpr, doc: []const u8 };

pub const Enum = struct { type_params: []const TypeParam, variants: []const Variant };

pub const Const = struct { ty: ?*const TypeExpr, value: *const Expr };

pub const Trait = struct { methods: []const Decl };

pub const Impl = struct { trait: Name, trait_module: ?Name, target: *const TypeExpr, methods: []const Decl };

pub const Test = struct { title: []const u8, params: []const Param, contracts: []const Contract, body: *const Block };

pub const TypeExpr = struct {
    span: Span,
    kind: union(enum) {
        named: struct { module: ?Name, name: Name, args: []const *const TypeExpr },
        fn_: struct { params: []const FnTypeParam, effects: []const Effect, ret: ?*const TypeExpr },
        array: struct { elem: *const TypeExpr, len: *const Expr },
    },
};

pub const FnTypeParam = struct { is_mut: bool, ty: *const TypeExpr };

pub const Block = struct {
    stmts: []const Stmt,
    /// The last expression, when it is the block's value.
    value: ?*const Expr,
    span: Span,
};

pub const Stmt = struct {
    span: Span,
    kind: union(enum) {
        let_: struct { pattern: *const Pattern, ty: ?*const TypeExpr, value: *const Expr, else_: ?*const Block },
        assign: struct { target: *const Expr, op: ?BinOp, value: *const Expr },
        expr: *const Expr,
        while_: struct { conds: []const Cond, invariants: []const *const Expr, body: *const Block },
        for_: struct { first: Name, second: ?Name, iter: *const Expr, invariants: []const *const Expr, body: *const Block },
        defer_: *const Expr,
    },
};

/// `if`, `while`: conditions joined by `&&`, each a test or a `let` pattern.
pub const Cond = struct { pattern: ?*const Pattern, expr: *const Expr };

pub const Arg = struct { is_mut: bool, expr: *const Expr };

pub const FieldInit = struct { name: Name, value: *const Expr };

pub const Part = union(enum) { text: []const u8, expr: *const Expr };

pub const Arm = struct { pattern: *const Pattern, guard: ?*const Expr, body: *const Expr, span: Span };

pub const Lambda = struct { params: []const Param, ret: ?*const TypeExpr, body: *const Expr };

pub const BinOp = enum {
    add,
    sub,
    mul,
    div,
    rem,
    bit_and,
    bit_or,
    bit_xor,
    shl,
    shr,
    eq,
    ne,
    lt,
    le,
    gt,
    ge,
    and_,
    or_,
    coalesce,

    pub fn text(op: BinOp) []const u8 {
        return switch (op) {
            .add => "+",
            .sub => "-",
            .mul => "*",
            .div => "/",
            .rem => "%",
            .bit_and => "&",
            .bit_or => "|",
            .bit_xor => "^",
            .shl => "<<",
            .shr => ">>",
            .eq => "==",
            .ne => "!=",
            .lt => "<",
            .le => "<=",
            .gt => ">",
            .ge => ">=",
            .and_ => "&&",
            .or_ => "||",
            .coalesce => "??",
        };
    }
};

pub const Expr = struct {
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        int: u64,
        /// `'a'`: a number like any other, but a `u8` when nothing asks for another type.
        byte: u8,
        float: f64,
        bool_: bool,
        str: []const u8,
        interp: []const Part,
        ident: []const u8,
        field: struct { obj: *const Expr, name: Name },
        index: struct { obj: *const Expr, index: *const Expr },
        /// Only in `for` headers and inside an index.
        range: struct { open_end: bool = false, from: *const Expr, to: *const Expr },
        call: struct { callee: *const Expr, args: []const Arg, types: []const *const TypeExpr = &.{} },
        /// `.some(x)`: the enum comes from the context.
        dot: struct { name: Name, args: ?[]const Arg },
        struct_lit: struct { path: *const Expr, fields: []const FieldInit },
        vec_lit: []const *const Expr,
        /// `[value; len]`
        repeat: struct { value: *const Expr, len: *const Expr },
        lambda: Lambda,
        neg: *const Expr,
        not: *const Expr,
        bit_not: *const Expr,
        binary: struct { op: BinOp, op_span: Span, lhs: *const Expr, rhs: *const Expr },
        try_: *const Expr,
        block: *const Block,
        if_: struct { conds: []const Cond, then: *const Block, else_: ?*const Expr },
        match_: struct { subject: *const Expr, arms: []const Arm },
        return_: ?*const Expr,
        break_,
        continue_,
    };
};

pub const Pattern = struct {
    span: Span,
    kind: union(enum) {
        wildcard,
        bind: []const u8,
        int: struct { value: u64, negative: bool },
        bool_: bool,
        str: []const u8,
        /// `.some(p)`, or `Option.some(p)` with the enum's name kept for checking.
        variant: struct { enum_name: ?Name, name: Name, args: []const *const Pattern },
        struct_: struct { name: Name, fields: []const FieldPattern, rest: bool },
        or_: []const *const Pattern,
        /// `[a, b]`, or with `..` for any number between `front` and `back`.
        list: struct { front: []const *const Pattern, back: []const *const Pattern, rest: bool },
    },
};

pub const FieldPattern = struct { name: Name, pattern: *const Pattern };
