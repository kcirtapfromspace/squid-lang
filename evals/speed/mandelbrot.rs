use std::io::{self, Write};
fn row(y: usize, n: usize) -> Vec<u8> {
    let mut bits = vec![0; n / 8];
    let ci = 2. * y as f64 / n as f64 - 1.;
    'pixel: for x in 0..n {
        let cr = 2. * x as f64 / n as f64 - 1.5;
        let (mut a, mut b) = (0., 0.);
        for _ in 0..50 {
            (a, b) = (a * a - b * b + cr, 2. * a * b + ci);
            if a * a + b * b > 4. {
                continue 'pixel;
            }
        }
        bits[x / 8] |= 128 >> (x % 8);
    }
    bits
}
fn main() -> io::Result<()> {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut out = io::BufWriter::new(io::stdout().lock());
    writeln!(out, "P4\n{n} {n}")?;
    if std::env::args().len() > 2 {
        let handles: Vec<_> = (0..4)
            .map(|k| {
                std::thread::spawn(move || {
                    (k * n / 4..(k + 1) * n / 4)
                        .flat_map(|y| row(y, n))
                        .collect::<Vec<_>>()
                })
            })
            .collect();
        for h in handles {
            out.write_all(&h.join().unwrap())?;
        }
    } else {
        for y in 0..n {
            out.write_all(&row(y, n))?;
        }
    }
    out.flush()
}
