pub const Span = @import("token.zig").Span;

pub const Module = struct {
    decls: []const Decl,
};

pub const Decl = union(enum) {
    fn_: FnDecl,
    extern_fn: ExternFnDecl,
    enum_: EnumDecl,
    trait_: TraitDecl,
    impl: ImplDecl,
    import: ImportDecl,
};

pub const ImportDecl = struct {
    path: []const u8,
    path_span: Span,
    span: Span,
};

pub const FnDecl = struct {
    name: []const u8,
    name_span: Span,
    type_params: []const Ident,
    params: []const Param,
    effects: []const EffectRef,
    return_type: TypeExpr,
    contracts: []const ContractClause,
    body: Block,
    span: Span,
    synthetic: bool = false,
};

pub const ExternFnDecl = struct {
    name: []const u8,
    name_span: Span,
    params: []const Param,
    return_type: TypeExpr,
    effects: []const EffectRef,
    library: []const u8,
    library_span: Span,
    span: Span,
};

pub const EnumDecl = struct {
    name: []const u8,
    name_span: Span,
    type_params: []const Ident,
    variants: []const EnumVariant,
    span: Span,
    synthetic: bool = false,
};

pub const TraitDecl = struct {
    name: []const u8,
    name_span: Span,
    methods: []const TraitMethodSig,
    span: Span,
    synthetic: bool = false,
};

pub const TraitMethodSig = struct {
    name: []const u8,
    name_span: Span,
    type_params: []const Ident,
    params: []const Param,
    effects: []const EffectRef,
    return_type: TypeExpr,
    span: Span,
};

pub const ImplDecl = struct {
    trait_name: []const u8,
    trait_name_span: Span,
    type_expr: TypeExpr,
    methods: []const FnDecl,
    span: Span,
    synthetic: bool = false,
};

pub const EnumVariant = struct {
    name: []const u8,
    name_span: Span,
    payload_types: []const TypeExpr,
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

pub const ContractKind = enum {
    requires_,
    ensures_,
};

pub const ContractClause = struct {
    kind: ContractKind,
    expr: *const Expr,
    span: Span,
};

pub const TypeExpr = union(enum) {
    ident: IdentTypeExpr,
    fn_: FnTypeExpr,
};

pub const IdentTypeExpr = struct {
    name: []const u8,
    name_span: Span,
    args: []const TypeExpr,
    span: Span,
};

pub const FnTypeExpr = struct {
    params: []const TypeExpr,
    return_type: *const TypeExpr,
    effects: []const EffectRef,
    effect_polymorphic: bool = false,
    span: Span,
};

pub const Block = struct {
    stmts: []const Stmt,
    span: Span,
};

pub const Stmt = union(enum) {
    let_: LetStmt,
    return_: ReturnStmt,
    defer_: DeferStmt,
    if_: IfStmt,
    while_: WhileStmt,
    assign: AssignStmt,
    expr: ExprStmt,
};

pub const LetStmt = struct {
    name: []const u8,
    name_span: Span,
    type_ann: ?TypeExpr,
    value: *const Expr,
    span: Span,
};

pub const ReturnStmt = struct {
    value: *const Expr,
    span: Span,
};

pub const DeferStmt = struct {
    expr: *const Expr,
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
    float_lit: FloatLit,
    bool_lit: BoolLit,
    str_lit: StrLit,
    ident: Ident,
    result_ref: ResultRef,
    lambda: LambdaExpr,
    binary: BinaryExpr,
    unary: UnaryExpr,
    call: CallExpr,
    qualified_call: QualifiedCallExpr,
    variant_ctor: VariantCtorExpr,
    match_: MatchExpr,
};

pub const IntLit = struct {
    value: u64,
    is_unsigned: bool = false,
    span: Span,
};

pub const FloatLit = struct {
    value: f64,
    span: Span,
};

pub const BoolLit = struct {
    value: bool,
    span: Span,
};

pub const StrLit = struct {
    value: []const u8,
    span: Span,
};

pub const Ident = struct {
    name: []const u8,
    span: Span,
    constraints: []const Ident = &.{},
};

pub const ResultRef = struct {
    span: Span,
};

pub const LambdaExpr = struct {
    params: []const Param,
    body: LambdaBody,
    span: Span,
    name_span: Span,
};

pub const LambdaBody = union(enum) {
    expr: *const Expr,
    block: BlockArmBody,
};

pub const BinaryOp = enum {
    add,
    sub,
    mul_,
    div_,
    rem_,
    bit_and_,
    bit_or_,
    bit_xor_,
    shl_,
    shr_,
    lshr_,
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
    bitnot,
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

pub const QualifiedCallExpr = struct {
    trait_name: Ident,
    method_name: Ident,
    args: []const *const Expr,
    span: Span,
};

pub const VariantCtorExpr = struct {
    enum_name: []const u8,
    enum_name_span: Span,
    variant_name: []const u8,
    variant_name_span: Span,
    args: []const *const Expr,
    span: Span,
};

pub const MatchExpr = struct {
    scrutinee: *const Expr,
    arms: []const MatchArm,
    span: Span,
};

pub const MatchArm = struct {
    pattern: Pattern,
    body: ArmBody,
    span: Span,
};

pub const ArmBody = union(enum) {
    expr: *const Expr,
    block: BlockArmBody,
};

pub const BlockArmBody = struct {
    stmts: []const Stmt,
    value: *const Expr,
    span: Span,
};

pub const Pattern = union(enum) {
    wildcard: WildcardPattern,
    variant: VariantPattern,
};

pub const WildcardPattern = struct {
    span: Span,
};

pub const VariantPattern = struct {
    enum_name: []const u8,
    enum_name_span: Span,
    variant_name: []const u8,
    variant_name_span: Span,
    bindings: []const PatternBinding,
    span: Span,
};

pub const PatternBinding = union(enum) {
    ident: Ident,
    wildcard: Span,
};

pub fn isSyntheticDecl(decl: Decl) bool {
    return switch (decl) {
        .enum_ => |enum_decl| enum_decl.synthetic,
        .fn_ => |fn_decl| fn_decl.synthetic,
        .extern_fn => false,
        .trait_ => |trait_decl| trait_decl.synthetic,
        .impl => |impl_decl| impl_decl.synthetic,
        .import => false,
    };
}
