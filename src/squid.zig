const token_mod = @import("token.zig");
const lexer_mod = @import("lexer.zig");

pub const Token = token_mod.Token;
pub const TokenKind = token_mod.TokenKind;
pub const Span = token_mod.Span;
pub const LexError = token_mod.LexError;
pub const LexErrorKind = token_mod.LexErrorKind;

pub const LexResult = lexer_mod.LexResult;
pub const tokenize = lexer_mod.tokenize;
