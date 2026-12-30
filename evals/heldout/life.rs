fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let mut grid: Vec<_> = (0..n * n).map(|_| next(&mut seed, 2) as i64).collect();
    let mut out = vec![0; n * n];
    for _ in 0..100 {
        for y in 0..n {
            for x in 0..n {
                let i = y * n + x;
                let mut neighbors = -grid[i];
                for dy in -1..=1 {
                    for dx in -1..=1 {
                        neighbors += grid[((y as isize + dy + n as isize) as usize % n) * n
                            + (x as isize + dx + n as isize) as usize % n];
                    }
                }
                out[i] = i64::from(neighbors == 3 || (neighbors == 2 && grid[i] == 1));
            }
        }
        std::mem::swap(&mut grid, &mut out);
    }
    println!("{}", grid.iter().sum::<i64>());
}
