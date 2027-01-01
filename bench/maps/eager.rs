use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;

    // What a new key starts with has to be made: a list with the key in it. Nearly every key is there already.
    let mut seen: HashMap<i64, Vec<i64>> = HashMap::new();
    for _ in 0..n {
        let id = draw(&mut seed) % 2000;
        let value = draw(&mut seed) % 1000;
        seen.entry(id).or_insert_with(|| vec![id]).push(value);
    }
    let sum: i64 = seen.values().map(|values| values[0] + values[values.len() - 1]).sum();
    println!("{} {}", seen.len(), sum);
}
