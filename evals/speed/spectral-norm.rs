fn multiply(x: &[f64], y: &mut [f64], transpose: bool) {
    for (i, v) in y.iter_mut().enumerate() {
        *v = x
            .iter()
            .enumerate()
            .map(|(j, a)| {
                let k = i + j;
                a / (k * (k + 1) / 2 + if transpose { j } else { i } + 1) as f64
            })
            .sum();
    }
}
fn main() {
    let n = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut u = vec![1.; n];
    let mut v = vec![0.; n];
    let mut tmp = vec![0.; n];
    for _ in 0..10 {
        multiply(&u, &mut tmp, false);
        multiply(&tmp, &mut v, true);
        multiply(&v, &mut tmp, false);
        multiply(&tmp, &mut u, true);
    }
    let dot = |x: &[f64]| x.iter().zip(&v).map(|(a, b)| a * b).sum::<f64>();
    println!("{:.9}", (dot(&u) / dot(&v)).sqrt());
}
