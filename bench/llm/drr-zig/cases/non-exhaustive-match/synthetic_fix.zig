const Light = enum { red, green };
fn score(l: Light) i64 { return switch (l) { .red => 1, .green => 2 }; }
pub fn main() i64 { return score(.green); }
