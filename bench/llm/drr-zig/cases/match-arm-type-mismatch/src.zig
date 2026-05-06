const Flag = enum { yes, no };
pub fn main() i64 { const f: Flag = .yes; return switch (f) { .yes => 1, .no => true }; }
