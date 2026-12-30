fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut pixels = Vec::new();
    for _ in 0..n {
        let gray = (draw(&mut seed) % 16 * 17) as u8;
        let count = draw(&mut seed) % 32 + 1;
        for _ in 0..count {
            pixels.push(gray);
        }
    }
    let mut encoded = Vec::new();
    let mut i = 0;
    while i < pixels.len() {
        let start = i;
        let gray = pixels[i];
        while i < pixels.len() && pixels[i] == gray && i - start < 255 {
            i += 1;
        }
        encoded.push((i - start) as u8);
        encoded.push(gray);
    }
    let mut total = 0;
    for (i, byte) in encoded.into_iter().enumerate() {
        total += (i as i64 + 1) * byte as i64;
    }
    println!("{total}");
}
