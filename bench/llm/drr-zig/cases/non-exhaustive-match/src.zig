const Light = enum { red, green };
fn score(l: Light) i64 { return switch (l) { .red => 1 }; }
pub fn main() i64 { return score(.green); }
