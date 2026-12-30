fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
fn word(seed: &mut u64) -> String {
    (0..8 + next(seed, 25))
        .map(|_| (b'a' + next(seed, 26) as u8) as char)
        .collect()
}
fn distance(a: &str, b: &str) -> usize {
    let mut prev: Vec<_> = (0..=b.len()).collect();
    let mut row = vec![0; b.len() + 1];
    for (i, x) in a.bytes().enumerate() {
        row[0] = i + 1;
        for (j, y) in b.bytes().enumerate() {
            let sub = prev[j] + usize::from(x != y);
            row[j + 1] = sub.min(row[j] + 1).min(prev[j + 1] + 1);
        }
        std::mem::swap(&mut prev, &mut row);
    }
    prev[b.len()]
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let mut total = 0;
    for _ in 0..n {
        let a = word(&mut seed);
        let b = word(&mut seed);
        total += distance(&a, &b);
    }
    println!("{total}");
}
