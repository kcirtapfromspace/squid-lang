fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut rod = Vec::new();
    for _ in 0..512 {
        rod.push(draw(&mut seed) % 1000000);
    }
    let mut next = rod.clone();
    for _ in 0..n {
        for i in 1..511 {
            next[i] = (rod[i - 1] + 2 * rod[i] + rod[i + 1]) / 4;
        }
        std::mem::swap(&mut rod, &mut next);
    }
    let mut total = 0;
    for (i, temp) in rod.into_iter().enumerate() {
        total += (i as i64 + 1) * temp;
    }
    println!("{total}");
}
