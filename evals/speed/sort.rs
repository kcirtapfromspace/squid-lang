use std::io::{self, Write};
fn main() -> io::Result<()> {
    let text = io::read_to_string(io::stdin())?;
    let mut rows: Vec<(u32, u32)> = text
        .lines()
        .map(|line| {
            let (a, b) = line.split_once(' ').unwrap();
            (a.parse().unwrap(), b.parse().unwrap())
        })
        .collect();
    rows.sort_unstable();
    let mut out = io::BufWriter::new(io::stdout().lock());
    for (a, b) in rows {
        writeln!(out, "{a} {b}")?;
    }
    out.flush()
}
