use std::collections::HashMap;
fn main() {
    let mut x: u32 = 12345;
    let mut words: Vec<String> = vec![];
    for _ in 0..2000000 { x ^= x << 13; x ^= x >> 17; x ^= x << 5; words.push(format!("w{}", x % 5000)); }
    let mut counts: HashMap<String, i64> = HashMap::new();
    for w in &words { *counts.entry(w.clone()).or_insert(0) += 1; }
    let mut top: Vec<&String> = counts.keys().collect();
    top.sort_by(|a, b| counts[*b].cmp(&counts[*a]).then(a.cmp(b)));
    for w in &top[0..3] { println!("{} {}", w, counts[*w]); }
}
