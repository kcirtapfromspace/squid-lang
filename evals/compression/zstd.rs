use std::io::{self, Read, Write};

fn main() -> io::Result<()> {
    let mut data = Vec::new();
    io::stdin().read_to_end(&mut data)?;
    let result = if std::env::args().nth(1).unwrap() == "c" {
        zstd::encode_all(&data[..], 3)?
    } else {
        zstd::decode_all(&data[..])?
    };
    io::stdout().write_all(&result)
}
