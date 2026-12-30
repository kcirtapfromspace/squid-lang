fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut taps = Vec::new();
    for _ in 0..32 {
        taps.push(draw(&mut seed) % 129 - 64);
    }
    let mut samples = Vec::new();
    for _ in 0..n + 31 {
        samples.push(draw(&mut seed) % 65536 - 32768);
    }
    let mut total = 0;
    for i in 0..n as usize {
        let mut output = 0;
        for j in 0..32 {
            output += taps[j] * samples[i + j];
        }
        total += output / 256;
    }
    println!("{total}");
}
