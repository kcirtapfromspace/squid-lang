pub const Span = struct {
    start: u32,
    end: u32,
};

pub const TokenKind = enum {
    eof,
    newline,

    lparen,
    rparen,
    lbrace,
    rbrace,
    comma,
    colon,
    colon_colon,
    dot,
    arrow,
    fat_arrow,
    bang,

    eq,
    eqeq,
    bangeq,
    lt,
    lteq,
    gt,
    gteq,
    plus,
    minus,
    star,
    slash,
    percent,
    amp,
    pipe,
    caret,
    lshift,
    rshift,
    rshift_logical,
    tilde,

    int_lit,
    int_lit_unsigned,
    float_lit,
    str_lit,

    kw_extern,
    kw_fn,
    kw_enum,
    kw_trait,
    kw_impl,
    kw_for,
    kw_from,
    kw_import,
    kw_let,
    kw_return,
    kw_defer,
    kw_if,
    kw_else,
    kw_match,
    kw_while,
    kw_true,
    kw_false,
    kw_requires,
    kw_ensures,
    kw_result,

    ident,
};

pub const Token = struct {
    kind: TokenKind,
    span: Span,
};

pub const Comment = struct {
    span: Span,
};

pub const LexErrorKind = enum {
    unterminated_string,
    invalid_char,
    invalid_escape,
    source_too_large,
};

pub const LexError = struct {
    kind: LexErrorKind,
    span: Span,
};
