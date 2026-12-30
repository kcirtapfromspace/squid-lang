use num_bigint::BigInt;
use std::io::{self, Write};

fn main() -> io::Result<()> {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut out = io::BufWriter::new(io::stdout().lock());
    let mut acc = BigInt::from(0);
    let mut den = BigInt::from(1);
    let mut num = BigInt::from(1);
    let mut line = String::new();
    let (mut i, mut k) = (0, 0u32);
    while i < n {
        k += 1;
        let odd = 2 * k + 1;
        acc += &num * 2u32;
        acc *= odd;
        den *= odd;
        num *= k;
        if num > acc {
            continue;
        }
        let three = &num * 3u32 + &acc;
        let digit = &three / &den;
        if digit != (three + &num) / &den {
            continue;
        }
        line += &digit.to_string();
        i += 1;
        if i % 10 == 0 || i == n {
            writeln!(out, "{line:<10}\t:{i}")?;
            line.clear();
        }
        acc -= &den * digit;
        acc *= 10u32;
        num *= 10u32;
    }
    out.flush()
}
