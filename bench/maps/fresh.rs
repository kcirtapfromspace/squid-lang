use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;

    // Every key is new: the map grows all the way.
    let mut counts: HashMap<i64, i64> = HashMap::new();
    for _ in 0..n {
        let id = draw(&mut seed);
        *counts.entry(id).or_insert(0) += id % 10;
    }
    let sum: i64 = counts.values().sum();
    println!("{} {}", counts.len(), sum);
}
