// Not directly comparable: Squid exposes closure allocation in signatures
fn main() -> i64 { let base = 40; let add = |x: i64| x + base; add(2) }
