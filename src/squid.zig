const token_mod = @import("token.zig");
const lexer_mod = @import("lexer.zig");
const ast_mod = @import("ast.zig");
const parser_mod = @import("parser.zig");
const builtins_mod = @import("builtins.zig");
const effect_check_mod = @import("effect_check.zig");
const type_check_mod = @import("type_check.zig");
const interpreter_mod = @import("interpreter.zig");
const codegen_mod = @import("codegen.zig");

pub const Token = token_mod.Token;
pub const TokenKind = token_mod.TokenKind;
pub const Span = token_mod.Span;
pub const LexError = token_mod.LexError;
pub const LexErrorKind = token_mod.LexErrorKind;

pub const LexResult = lexer_mod.LexResult;
pub const tokenize = lexer_mod.tokenize;

pub const Module = ast_mod.Module;
pub const Decl = ast_mod.Decl;
pub const FnDecl = ast_mod.FnDecl;
pub const EnumDecl = ast_mod.EnumDecl;
pub const EnumVariant = ast_mod.EnumVariant;
pub const Param = ast_mod.Param;
pub const EffectRef = ast_mod.EffectRef;
pub const ContractKind = ast_mod.ContractKind;
pub const ContractClause = ast_mod.ContractClause;
pub const TypeExpr = ast_mod.TypeExpr;
pub const Block = ast_mod.Block;
pub const Stmt = ast_mod.Stmt;
pub const LetStmt = ast_mod.LetStmt;
pub const ReturnStmt = ast_mod.ReturnStmt;
pub const DeferStmt = ast_mod.DeferStmt;
pub const IfStmt = ast_mod.IfStmt;
pub const ElseBranch = ast_mod.ElseBranch;
pub const WhileStmt = ast_mod.WhileStmt;
pub const AssignStmt = ast_mod.AssignStmt;
pub const ExprStmt = ast_mod.ExprStmt;
pub const Expr = ast_mod.Expr;
pub const IntLit = ast_mod.IntLit;
pub const BoolLit = ast_mod.BoolLit;
pub const StrLit = ast_mod.StrLit;
pub const Ident = ast_mod.Ident;
pub const ResultRef = ast_mod.ResultRef;
pub const BinaryOp = ast_mod.BinaryOp;
pub const BinaryExpr = ast_mod.BinaryExpr;
pub const UnaryOp = ast_mod.UnaryOp;
pub const UnaryExpr = ast_mod.UnaryExpr;
pub const CallExpr = ast_mod.CallExpr;
pub const VariantCtorExpr = ast_mod.VariantCtorExpr;
pub const MatchExpr = ast_mod.MatchExpr;
pub const MatchArm = ast_mod.MatchArm;
pub const ArmBody = ast_mod.ArmBody;
pub const BlockArmBody = ast_mod.BlockArmBody;
pub const Pattern = ast_mod.Pattern;
pub const WildcardPattern = ast_mod.WildcardPattern;
pub const VariantPattern = ast_mod.VariantPattern;
pub const PatternBinding = ast_mod.PatternBinding;
pub const isSyntheticDecl = ast_mod.isSyntheticDecl;

pub const ParseError = parser_mod.ParseError;
pub const ParseErrorKind = parser_mod.ParseErrorKind;
pub const ParseResult = parser_mod.ParseResult;
pub const parse = parser_mod.parse;

pub const Effect = effect_check_mod.Effect;
pub const EffectSet = effect_check_mod.EffectSet;
pub const EffectErrorKind = effect_check_mod.EffectErrorKind;
pub const EffectError = effect_check_mod.EffectError;
pub const CheckResult = effect_check_mod.CheckResult;
pub const checkEffects = effect_check_mod.check;

pub const TypeKind = type_check_mod.TypeKind;
pub const Type = type_check_mod.Type;
pub const TypeErrorKind = type_check_mod.TypeErrorKind;
pub const TypeError = type_check_mod.TypeError;
pub const StaticCheckResult = type_check_mod.StaticCheckResult;
pub const formatType = type_check_mod.formatType;
pub const instantiate = type_check_mod.instantiate;
pub const check = type_check_mod.check;

pub const BuiltinTypeRef = builtins_mod.BuiltinTypeRef;
pub const StdlibEnumRef = builtins_mod.StdlibEnumRef;
pub const Builtin = builtins_mod.Builtin;
pub const lookup = builtins_mod.lookup;

pub const RuntimeError = interpreter_mod.RuntimeError;
pub const RuntimeErrorKind = interpreter_mod.RuntimeErrorKind;
pub const RunResult = interpreter_mod.RunResult;
pub const run = interpreter_mod.run;
pub const runWithIo = interpreter_mod.runWithIo;

pub const CodegenErrorKind = codegen_mod.CodegenErrorKind;
pub const CodegenError = codegen_mod.CodegenError;
pub const codegenSupported = codegen_mod.supported;
pub const compile = codegen_mod.compile;
pub const lastCodegenError = codegen_mod.lastError;
