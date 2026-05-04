use std::fs;

fn main() {
    let bytes = fs::read("bench/fnv1a/input.txt").unwrap();
    let mut h: u32 = 2166136261;
    for b in bytes {
        h ^= u32::from(b);
        h = h.wrapping_mul(16777619);
    }
    println!("{}", h);
}
