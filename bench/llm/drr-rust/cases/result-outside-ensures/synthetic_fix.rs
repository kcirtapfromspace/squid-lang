// Not directly comparable: Squid contract result binding is language-specific
fn bad() -> i64 { let result = 0; assert!(result >= 0); result }
fn main() -> i64 { bad() }
