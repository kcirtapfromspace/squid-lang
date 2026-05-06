fn hashOne(comptime T: type, x: T) i64 { return x.hash(); }
pub fn main() i64 { return hashOne(bool, true); }
