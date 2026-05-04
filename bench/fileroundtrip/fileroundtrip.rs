use std::fs;

fn fnv1a32(bytes: &[u8]) -> u32 {
    let mut h: u32 = 2166136261;
    for b in bytes {
        h ^= u32::from(*b);
        h = h.wrapping_mul(16777619);
    }
    h
}

fn main() {
    let source = fs::read("bench/fileroundtrip/input.txt").unwrap();
    fs::write(".zig-cache/bench/fileroundtrip.tmp", &source).unwrap();
    let roundtrip = fs::read(".zig-cache/bench/fileroundtrip.tmp").unwrap();
    println!("{}", fnv1a32(&roundtrip));
}
