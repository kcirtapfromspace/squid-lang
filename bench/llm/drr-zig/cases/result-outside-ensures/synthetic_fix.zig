// Not directly comparable: Squid contract result binding is language-specific
pub fn bad() i64 { const result = 0; if (!(result >= 0)) unreachable; return result; }
