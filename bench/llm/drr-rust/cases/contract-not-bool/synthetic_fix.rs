// Not directly comparable: contracts are Squid-specific in this form
fn positive(n: i64) -> i64 { assert!(n > 0); n }
fn main() -> i64 { positive(1) }
