use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let words: Vec<String> = (0..50000).map(|i| format!("word{i}")).collect();

    let mut counts: HashMap<&str, i64> = HashMap::new();
    for _ in 0..n {
        let word = words[(draw(&mut seed) % 50000) as usize].as_str();
        *counts.entry(word).or_insert(0) += 1;
    }
    let mut most = 0;
    for count in counts.values() {
        if *count > most {
            most = *count;
        }
    }
    println!("{} {} {}", counts.len(), most, counts["word7"]);
}
