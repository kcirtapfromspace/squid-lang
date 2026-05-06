trait Hashish { fn hash(&self) -> i64; }
impl Hashish for i64 { fn hash(&self) -> i64 { *self } }
fn hash_one<T: Hashish>(x: T) -> i64 { x.hash() }
fn main() -> i64 { hash_one(1) }
