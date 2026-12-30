fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
fn matrix(n: usize, seed: &mut u64) -> Vec<Vec<f64>> {
    (0..n)
        .map(|_| (0..n).map(|_| next(seed, 256) as f64 / 256.0).collect())
        .collect()
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let a = matrix(n, &mut seed);
    let b = matrix(n, &mut seed);
    let mut c = vec![vec![0.; n]; n];
    for i in 0..n {
        for k in 0..n {
            for j in 0..n {
                c[i][j] += a[i][k] * b[k][j];
            }
        }
    }
    let mut sum = 0.;
    for row in c {
        for (j, v) in row.iter().enumerate() {
            sum += v * (j + 1) as f64;
        }
    }
    println!("{}", sum as i64);
}
