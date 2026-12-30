use std::io::{self, Write};
fn main() -> io::Result<()> {
    let mut table = [0; 256];
    for (a, b) in b"ACGTUMRWSYKVHDBN".iter().zip(b"TGCAAKYWSRMBDHVN") {
        table[*a as usize] = *b;
        table[a.to_ascii_lowercase() as usize] = *b;
    }
    let text = io::read_to_string(io::stdin())?;
    let mut out = io::BufWriter::new(io::stdout().lock());
    for record in text.split('>').skip(1) {
        let (header, data) = record.split_once('\n').unwrap();
        writeln!(out, ">{header}")?;
        let seq: Vec<_> = data
            .bytes()
            .rev()
            .filter(|&b| b != 10)
            .map(|b| table[b as usize])
            .collect();
        for chunk in seq.chunks(60) {
            out.write_all(chunk)?;
            writeln!(out)?;
        }
    }
    out.flush()
}
