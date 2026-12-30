use std::{
    collections::HashMap,
    io::{self, Write},
};
fn main() -> io::Result<()> {
    let text = io::read_to_string(io::stdin())?;
    let mut counts = HashMap::new();
    for key in text.split_ascii_whitespace() {
        *counts.entry(key).or_insert(0usize) += 1;
    }
    let mut pairs: Vec<_> = counts.into_iter().collect();
    pairs.sort_unstable();
    let mut out = io::BufWriter::new(io::stdout().lock());
    for (word, n) in pairs {
        writeln!(out, "{word} {n}")?;
    }
    out.flush()
}
