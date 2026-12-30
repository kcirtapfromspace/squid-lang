use flate2::{read::GzDecoder, write::GzEncoder, Compression};
use std::io::{self, Read, Write};
fn main() -> io::Result<()> {
    let mut data = Vec::new();
    io::stdin().read_to_end(&mut data)?;
    let mut result = Vec::new();
    if std::env::args().nth(1).unwrap() == "c" {
        let mut encoder = GzEncoder::new(&mut result, Compression::default());
        encoder.write_all(&data)?;
        encoder.finish()?;
    } else {
        GzDecoder::new(&data[..]).read_to_end(&mut result)?;
    }
    io::stdout().write_all(&result)
}
