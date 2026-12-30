fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
use std::collections::HashMap;
struct Record {
    word: String,
    source: String,
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let mut records = Vec::new();
    for _ in 0..n {
        let word = next(&mut seed, 24);
        let source = next(&mut seed, 5);
        records.push(Record {
            word: format!("Word{word}"),
            source: format!("feed{source}"),
        });
    }
    let counts = records
        .iter()
        .filter(|r| r.source != "feed0")
        .map(|r| r.word.to_lowercase())
        .fold(HashMap::new(), |mut m, w| {
            *m.entry(w).or_insert(0i64) += 1;
            m
        });
    let mut keys: Vec<_> = counts.keys().collect();
    keys.sort();
    let report = keys
        .iter()
        .map(|w| format!("{w}={}", counts[*w]))
        .collect::<Vec<_>>()
        .join(", ");
    println!("{report}");
}
