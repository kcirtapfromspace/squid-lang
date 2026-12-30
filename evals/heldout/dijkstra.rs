fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
use std::{cmp::Reverse, collections::BinaryHeap};
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let weights: Vec<_> = (0..n * n).map(|_| 1 + next(&mut seed, 99)).collect();
    let mut dist = vec![usize::MAX; n * n];
    let mut queue = BinaryHeap::new();
    if n > 0 {
        dist[0] = 0;
        queue.push(Reverse((0, 0usize)));
    }
    while let Some(Reverse((d, i))) = queue.pop() {
        if d != dist[i] {
            continue;
        }
        for j in [i.wrapping_sub(n), i + n, i.wrapping_sub(1), i + 1] {
            if j >= n * n || (j / n != i / n && j % n != i % n) {
                continue;
            }
            let cost = d + weights[j];
            if cost < dist[j] {
                dist[j] = cost;
                queue.push(Reverse((cost, j)));
            }
        }
    }
    println!("{}", dist.iter().sum::<usize>());
}
