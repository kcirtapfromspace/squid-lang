enum Flag { Yes, No }
fn main() -> i64 { let f = Flag::Yes; match f { Flag::Yes => 1, Flag::No => true } }
