pub const Span = @import("token.zig").Span;

pub const Module = struct {
    decls: []const FnDecl,
};

pub const FnDecl = struct {
    name: []const u8,
    name_span: Span,
    params: []const Param,
    effects: []const EffectRef,
    return_type: TypeExpr,
    body: Block,
    span: Span,
};

pub const Param = struct {
    name: []const u8,
    name_span: Span,
    type_ann: TypeExpr,
};

pub const EffectRef = struct {
    name: []const u8,
    span: Span,
};

pub const TypeExpr = struct {
    name: []const u8,
    span: Span,
};

pub const Block = struct {
    stmts: []const Stmt,
    span: Span,
};

pub const Stmt = union(enum) {
    let_: LetStmt,
    return_: ReturnStmt,
    if_: IfStmt,
    while_: WhileStmt,
    assign: AssignStmt,
    expr: ExprStmt,
};

pub const LetStmt = struct {
    name: []const u8,
    name_span: Span,
    value: *const Expr,
    span: Span,
};

pub const ReturnStmt = struct {
    value: *const Expr,
    span: Span,
};

pub const IfStmt = struct {
    cond: *const Expr,
    then_block: Block,
    else_branch: ?ElseBranch,
    span: Span,
};

pub const ElseBranch = union(enum) {
    block: Block,
    if_: *const IfStmt,
};

pub const WhileStmt = struct {
    cond: *const Expr,
    body: Block,
    span: Span,
};

pub const AssignStmt = struct {
    target: []const u8,
    target_span: Span,
    value: *const Expr,
    span: Span,
};

pub const ExprStmt = struct {
    expr: *const Expr,
    span: Span,
};

pub const Expr = union(enum) {
    int_lit: IntLit,
    bool_lit: BoolLit,
    str_lit: StrLit,
    ident: Ident,
    binary: BinaryExpr,
    unary: UnaryExpr,
    call: CallExpr,
    field: FieldExpr,
};

pub const IntLit = struct {
    value: i64,
    span: Span,
};

pub const BoolLit = struct {
    value: bool,
    span: Span,
};

pub const StrLit = struct {
    raw: []const u8,
    span: Span,
};

pub const Ident = struct {
    name: []const u8,
    span: Span,
};

pub const BinaryOp = enum {
    add,
    sub,
    eq,
    neq,
    lt,
    lte,
    gt,
    gte,
};

pub const BinaryExpr = struct {
    op: BinaryOp,
    op_span: Span,
    lhs: *const Expr,
    rhs: *const Expr,
    span: Span,
};

pub const UnaryOp = enum {
    neg,
};

pub const UnaryExpr = struct {
    op: UnaryOp,
    op_span: Span,
    operand: *const Expr,
    span: Span,
};

pub const CallExpr = struct {
    callee: Ident,
    args: []const *const Expr,
    span: Span,
};

pub const FieldExpr = struct {
    receiver: *const Expr,
    name: []const u8,
    name_span: Span,
    span: Span,
};
