fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
use std::{collections::HashMap, fmt::Write};
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let mut csv = String::new();
    for _ in 0..n {
        let name = next(&mut seed, 6);
        let city = next(&mut seed, 3);
        let amount = next(&mut seed, 10000);
        writeln!(csv, "user{name},city{city},{amount}").unwrap();
    }
    let mut sums = HashMap::new();
    for line in csv.lines() {
        let fields: Vec<_> = line.split(',').collect();
        let key = (fields[0], fields[1]);
        *sums.entry(key).or_insert(0i64) += fields[2].parse::<i64>().unwrap();
    }
    let mut keys: Vec<_> = sums.keys().copied().collect();
    keys.sort_by(|a, b| sums[b].cmp(&sums[a]).then(a.cmp(b)));
    for k in keys {
        println!("{},{},{}", k.0, k.1, sums[&k]);
    }
}
