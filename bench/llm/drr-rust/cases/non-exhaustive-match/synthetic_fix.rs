enum Light { Red, Green }
fn score(l: Light) -> i64 { match l { Light::Red => 1, Light::Green => 2 } }
fn main() -> i64 { score(Light::Green) }
