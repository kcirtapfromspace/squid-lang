fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
use std::{cmp::Reverse, collections::BinaryHeap};
fn codes(nodes: &[(usize, usize)], id: usize, path: &mut Vec<bool>, table: &mut [Vec<bool>]) {
    if id < 26 {
        table[id] = if path.is_empty() {
            vec![false]
        } else {
            path.clone()
        };
        return;
    }
    let (left, right) = nodes[id - 26];
    path.push(false);
    codes(nodes, left, path, table);
    *path.last_mut().unwrap() = true;
    codes(nodes, right, path, table);
    path.pop();
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let text: Vec<u8> = (0..n)
        .map(|_| {
            let x = next(&mut seed, 26);
            b'a' + (x * x / 26) as u8
        })
        .collect();
    let mut freq = vec![0usize; 26];
    for &ch in &text {
        freq[(ch - b'a') as usize] += 1;
    }
    let mut q = BinaryHeap::new();
    for (id, &f) in freq.iter().enumerate() {
        if f > 0 {
            q.push(Reverse((f, id)));
        }
    }
    let mut nodes = Vec::new();
    while q.len() > 1 {
        let Reverse((a, left)) = q.pop().unwrap();
        let Reverse((b, right)) = q.pop().unwrap();
        q.push(Reverse((a + b, 26 + nodes.len())));
        nodes.push((left, right));
    }
    let Some(Reverse((_, root))) = q.pop() else {
        println!("0 0");
        return;
    };
    let mut table = vec![Vec::new(); 26];
    codes(&nodes, root, &mut Vec::new(), &mut table);
    let mut bits = Vec::new();
    for &ch in &text {
        bits.extend_from_slice(&table[(ch - b'a') as usize]);
    }
    let mut decoded = Vec::new();
    let mut id = root;
    for &bit in &bits {
        if id >= 26 {
            let (left, right) = nodes[id - 26];
            id = if bit { right } else { left };
        }
        if id < 26 {
            decoded.push(b'a' + id as u8);
            id = root;
        }
    }
    assert!(id == root && decoded == text);
    let sum: usize = table
        .iter()
        .enumerate()
        .map(|(i, c)| (i + 1) * c.len())
        .sum();
    println!("{} {sum}", bits.len());
}
