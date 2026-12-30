fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut stream = Vec::new();
    for _ in 0..n {
        let mut value = draw(&mut seed) % 1000000;
        while value >= 128 {
            stream.push((128 + value % 128) as u8);
            value /= 128;
        }
        stream.push(value as u8);
    }
    let mut total = 0;
    let mut value = 0;
    let mut scale = 1;
    for byte in stream {
        value += (byte as i64 % 128) * scale;
        if byte < 128 {
            total += value;
            value = 0;
            scale = 1;
        } else {
            scale *= 128;
        }
    }
    println!("{total}");
}
