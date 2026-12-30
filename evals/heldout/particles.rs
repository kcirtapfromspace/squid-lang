fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
struct Particle {
    x: f64,
    y: f64,
    vx: f64,
    vy: f64,
    id: usize,
}
fn sample(seed: &mut u64) -> f64 {
    (next(seed, 2048) as f64 - 1024.) / 1024.
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let mut points: Vec<_> = (0..n)
        .map(|id| Particle {
            x: sample(&mut seed),
            y: sample(&mut seed),
            vx: sample(&mut seed),
            vy: sample(&mut seed),
            id,
        })
        .collect();
    let mut sum = 0i64;
    for _ in 0..50 {
        for p in &mut points {
            p.x += p.vx / 16.;
            p.y += p.vy / 16.;
        }
        points.sort_by(|a, b| a.x.partial_cmp(&b.x).unwrap().then(a.id.cmp(&b.id)));
        for (i, p) in points.iter().enumerate() {
            sum += ((i + 1) * (p.id + 1)) as i64 + (p.y * 16384.) as i64;
        }
    }
    println!("{sum}");
}
