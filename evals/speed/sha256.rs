use sha2::{Digest, Sha256};
use std::io::{self, Read};
fn main() -> io::Result<()> {
    let mut data = Vec::new();
    io::stdin().read_to_end(&mut data)?;
    println!("{:x}", Sha256::digest(data));
    Ok(())
}
