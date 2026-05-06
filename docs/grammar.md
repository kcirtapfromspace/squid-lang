# Squid v0 Grammar

This is descriptive EBNF for the locked v0 parser. Source pointers name the parser entry that implements each production.

## Lexical Layer

Comments are `//` to end of line only (`src/lexer.zig:93`). Whitespace separates tokens; newlines are statement terminators outside parentheses.

Token kinds are defined by `src/token.zig`: `eof`, `newline`, `(`, `)`, `{`, `}`, `,`, `:`, `::`, `.`, `->`, `=>`, `!`, `=`, `==`, `!=`, `<`, `<=`, `>`, `>=`, `+`, `-`, `*`, `/`, `%`, `&`, `|`, `^`, `<<`, `>>`, `>>>`, `~`, integer, unsigned integer, float, string, keywords `extern fn enum trait impl for from import let return defer if else match while true false requires ensures result`, and identifiers.

String escapes: `\\`, `\"`, `\n`, `\t` (`src/lexer.zig:160`, `src/parser.zig:1828`). Numeric literals are decimal-only for ints/u64 and decimal/scientific for f64 (`src/lexer.zig:198`, `src/parser.zig:1677`).

## Module

```ebnf
Module     = Newline* ImportDecl* Decl* EOF
Decl       = FnDecl | ExternFnDecl | EnumDecl | TraitDecl | ImplDecl
ImportDecl = "import" String
```

Pointers: `Module` at `src/parser.zig:106`, `ImportDecl` at `src/parser.zig:159`.

## Declarations

```ebnf
FnDecl       = "fn" Ident TypeParams? "(" ParamList? ")" Effects? "->" Type Contracts? Block
ExternFnDecl = "extern" "fn" Ident "(" ParamList? ")" "->" Type Effects? "from" String
EnumDecl     = "enum" Ident EnumTypeParams? "{" EnumVariantList? "}"
TraitDecl    = "trait" Ident "{" TraitMethodSigList? "}"
ImplDecl     = "impl" Ident "for" Type "{" FnDecl* "}"
ConstDecl    = (* none in v0 *)
```

Pointers: `FnDecl` `src/parser.zig:231`, `ExternFnDecl` `src/parser.zig:179`, `EnumDecl` `src/parser.zig:299`, `TraitDecl` `src/parser.zig:319`, `ImplDecl` `src/parser.zig:420`.

```ebnf
TypeParams          = "<" TypeParam ("," TypeParam)* ","? ">"
TypeParam           = Ident (":" Ident ("+" Ident)*)?
EnumTypeParams      = "(" Ident ("," Ident)* ","? ")"
ParamList           = Param ("," Param)* ","?
Param               = Ident ":" Type
Effects             = ("!" Ident)*
Contracts           = (("requires" | "ensures") Expr Newline*)*
TraitMethodSigList  = TraitMethodSig (BraceSep TraitMethodSig)* BraceSep?
TraitMethodSig      = "fn" Ident TypeParams? "(" ParamList? ")" Effects? "->" Type
EnumVariantList     = EnumVariant (BraceSep EnumVariant)* BraceSep?
EnumVariant         = Ident ("(" TypeList? ")")?
BraceSep            = "," Newline* | Newline+
```

Pointers: params/effects `src/parser.zig:579`, `src/parser.zig:643`; type params `src/parser.zig:818`; contracts `src/parser.zig:270`; trait methods `src/parser.zig:376`; enum body `src/parser.zig:468`.

Trailing separators: parenthesized lists (`ParamList`, `ArgList`, `TypeList`, `PatternBindingList`, `EnumTypeParams`) accept a final comma. `TypeParams` accepts a final comma after at least one item; empty `<>` is a diagnostic. Brace lists for enum variants, trait methods, and match arms accept comma or newline separators and may end with a separator before `}`.

## Statements

```ebnf
Block     = "{" Newline* Stmt* "}"
Stmt      = LetStmt | ReturnStmt | DeferStmt | IfStmt | WhileStmt | AssignStmt | ExprStmt
LetStmt   = "let" Ident (":" Type)? "=" Expr
ReturnStmt = "return" Expr
DeferStmt = "defer" Expr
IfStmt    = "if" Expr Block ("else" (IfStmt | Block))?
WhileStmt = "while" Expr Block
AssignStmt = Ident "=" Expr
ExprStmt  = Expr
ForStmt   = (* none in v0, despite `for` keyword being used by impl syntax *)
```

Pointers: `Block` `src/parser.zig:898`, `Stmt` `src/parser.zig:943`, `LetStmt` `src/parser.zig:955`, `ReturnStmt` `src/parser.zig:998`, `DeferStmt` `src/parser.zig:1025`, `IfStmt` `src/parser.zig:1036`, `WhileStmt` `src/parser.zig:1070`, `AssignStmt` `src/parser.zig:980`, `ExprStmt` `src/parser.zig:1082`.

## Expressions

```ebnf
Expr        = Comparison
Comparison  = BitOr (("==" | "!=" | "<" | "<=" | ">" | ">=") BitOr)?
BitOr       = BitXor ("|" BitXor)*
BitXor      = BitAnd ("^" BitAnd)*
BitAnd      = Shift ("&" Shift)*
Shift       = Add (("<<" | ">>" | ">>>") Add)*
Add         = Mul (("+" | "-") Mul)*
Mul         = Unary (("*" | "/" | "%") Unary)*
Unary       = ("-" | "~") Unary | Postfix
Postfix     = Primary (IdentCall | IdentVariantCtor | IdentQualifiedCall)*
IdentCall   = "(" ArgList? ")"
IdentVariantCtor = "." Ident ("(" ArgList? ")")?
IdentQualifiedCall = "::" Ident "(" ArgList? ")"
ArgList     = Expr ("," Expr)* ","?
```

Pointers: precedence ladder starts at `src/parser.zig:1092`; comparison `src/parser.zig:1096`; bit ops `src/parser.zig:1123`; shifts `src/parser.zig:1197`; additive `src/parser.zig:1223`; multiplicative `src/parser.zig:1249`; unary `src/parser.zig:1275`; postfix/call/member/`::` `src/parser.zig:1292`.

Postfix suffixes are context-restricted by the parser: plain calls require the callee expression to be a bare identifier, `.` variant construction requires a bare identifier enum name on the left, and `::` qualified calls require a bare identifier trait name on the left. Calls on parenthesized or otherwise computed expressions are rejected in v0.

```ebnf
Primary    = IntLit | UIntLit | FloatLit | BoolLit | StringLit | Ident | "result"
           | Lambda | MatchExpr | "(" Expr ")"
Lambda     = "|" ParamList? "|" (Expr | BlockExpr)
MatchExpr  = "match" Expr "{" MatchArmList? "}"
MatchArmList = MatchArm (BraceSep MatchArm)* BraceSep?
MatchArm   = Pattern "=>" (Expr | BlockExpr)
Pattern    = "_" | Ident "." Ident ("(" PatternBindingList? ")")?
PatternBindingList = PatternBinding ("," PatternBinding)* ","?
PatternBinding = Ident | "_"
BlockExpr  = "{" Stmt* Expr "}"
IfExpr     = (* no standalone if-expression node; `if` is a statement *)
IndexExpr  = (* none in v0 *)
MemberExpr = (* enum variant construction only; no field/member access in v0 *)
```

Pointers: primary `src/parser.zig:1677`, lambda `src/parser.zig:1783`, match `src/parser.zig:1441`, match arms `src/parser.zig:1455`, block arm/value expression `src/parser.zig:1524`, patterns `src/parser.zig:1559`.

## Types

```ebnf
Type        = IdentType | FnType
IdentType   = Ident ("(" TypeList? ")")?
TypeList    = Type ("," Type)* ","?
FnType      = "fn" "(" TypeList? ")" "->" Type Effects?
Primitive   = "i64" | "u64" | "f64" | "bool" | "str" | "unit" | "ptr" | "allocator"
GenericType = "Vec" "(" Type ")" | "HashMap" "(" Type "," Type ")"
            | "Option" "(" Type ")" | "Result" "(" Type "," Type ")"
```

Pointers: type dispatch `src/parser.zig:661`, fn types `src/parser.zig:679`, type lists `src/parser.zig:730`.
