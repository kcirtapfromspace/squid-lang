trait Hashish { fn hash(&self) -> i64; }
fn hash_one<T: Hashish>(x: T) -> i64 { x.hash() }
fn main() -> i64 { hash_one(true) }
