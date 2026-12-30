use std::io::{self, Read, Write};
use liblzma::read::{XzDecoder, XzEncoder};
fn main() -> io::Result<()> {
    let mut data = Vec::new();
    io::stdin().read_to_end(&mut data)?;
    let result = if std::env::args().nth(1).unwrap() == "c" {
        let mut out = Vec::new();
        XzEncoder::new(&data[..], 3).read_to_end(&mut out)?;
        out
    } else {
        let mut out = Vec::new();
        XzDecoder::new(&data[..]).read_to_end(&mut out)?;
        out
    };
    io::stdout().write_all(&result)
}
