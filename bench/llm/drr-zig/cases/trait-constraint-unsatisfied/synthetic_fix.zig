const Wrap = struct { v: i64, fn hash(self: @This()) i64 { return self.v; } };
fn hashOne(comptime T: type, x: T) i64 { return x.hash(); }
pub fn main() i64 { return hashOne(Wrap, .{ .v = 1 }); }
