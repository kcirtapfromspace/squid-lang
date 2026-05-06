// Not directly comparable: Squid exposes closure allocation in signatures
pub fn main() i64 { const base = 40; const add = struct { fn f(x: i64) i64 { return x + base; } }.f; return add(2); }
