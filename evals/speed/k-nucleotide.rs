use std::collections::HashMap;
fn main() {
    let text = std::io::read_to_string(std::io::stdin()).unwrap();
    let seq = text
        .split(">THREE")
        .nth(1)
        .unwrap()
        .lines()
        .skip(1)
        .collect::<String>()
        .to_ascii_uppercase();
    for k in 1..=2 {
        let mut counts = HashMap::new();
        for key in seq.as_bytes().windows(k) {
            *counts.entry(key).or_insert(0usize) += 1;
        }
        let mut rows: Vec<_> = counts.into_iter().collect();
        rows.sort_by_key(|&(s, n)| (std::cmp::Reverse(n), s));
        for (key, n) in rows {
            println!(
                "{} {:.3}",
                std::str::from_utf8(key).unwrap(),
                100. * n as f64 / (seq.len() - k + 1) as f64
            );
        }
        println!();
    }
    for q in [
        "GGT",
        "GGTA",
        "GGTATT",
        "GGTATTTTAATT",
        "GGTATTTTAATTTATAGT",
    ] {
        println!(
            "{}\t{q}",
            seq.as_bytes()
                .windows(q.len())
                .filter(|&w| w == q.as_bytes())
                .count()
        );
    }
}
