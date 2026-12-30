use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}
struct Bucket {
    tokens: i64,
    last: i64,
}
fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut clients = HashMap::new();
    let mut total = 0;
    for now in 0..n {
        let id = draw(&mut seed) % 32768;
        let cost = draw(&mut seed) % 8 + 1;
        let bucket = clients.entry(id).or_insert(Bucket {
            tokens: 16,
            last: now,
        });
        bucket.tokens += (now - bucket.last) / 8000;
        if bucket.tokens > 16 {
            bucket.tokens = 16;
        }
        bucket.last = now;
        if bucket.tokens >= cost {
            bucket.tokens -= cost;
            total += cost;
        }
    }
    println!("{total}");
}
