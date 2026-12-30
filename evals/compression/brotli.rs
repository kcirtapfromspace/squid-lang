use std::io::{self, Read, Write};

fn main() -> io::Result<()> {
    let mut data = Vec::new();
    io::stdin().read_to_end(&mut data)?;
    let result = if std::env::args().nth(1).unwrap() == "c" {
        let mut out = Vec::new();
        brotli::CompressorReader::new(&data[..], 65536, 5, 22).read_to_end(&mut out)?;
        out
    } else {
        let mut out = Vec::new();
        brotli::Decompressor::new(&data[..], 65536).read_to_end(&mut out)?;
        out
    };
    io::stdout().write_all(&result)
}
