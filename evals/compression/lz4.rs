use std::io::{self, Read, Write};
use lz4_flex::frame::{FrameDecoder, FrameEncoder};
fn main() -> io::Result<()> {
    let mut data = Vec::new();
    io::stdin().read_to_end(&mut data)?;
    let result = if std::env::args().nth(1).unwrap() == "c" {
        let mut encoder = FrameEncoder::new(Vec::new());
        encoder.write_all(&data)?;
        encoder.finish().unwrap()
    } else {
        let mut out = Vec::new();
        FrameDecoder::new(&data[..]).read_to_end(&mut out)?;
        out
    };
    io::stdout().write_all(&result)
}
