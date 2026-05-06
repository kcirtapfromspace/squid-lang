// Not directly comparable: Squid intentionally seals supported HashMap keys
use std::collections::HashMap;
fn main() { let mut m: HashMap<i64, i64> = HashMap::new(); m.insert(1, 1); }
