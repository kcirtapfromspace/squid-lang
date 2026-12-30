fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}
#[derive(Clone, Copy)]
struct Node {
    next: [usize; 2],
    route: i64,
}
fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut first = 0;
    let empty = Node {
        next: [0, 0],
        route: 0,
    };
    let mut nodes = vec![empty];
    for i in 0..n {
        let address = draw(&mut seed) % 16777216;
        if i == 0 {
            first = address;
        }
        let length = 8 + draw(&mut seed) % 17;
        let mut pos = 0;
        for depth in 0..length {
            let bit = ((address >> (23 - depth)) & 1) as usize;
            if nodes[pos].next[bit] == 0 {
                let index = nodes.len();
                nodes.push(empty);
                nodes[pos].next[bit] = index;
            }
            pos = nodes[pos].next[bit];
        }
        nodes[pos].route = i + 1;
    }
    let mut total = 0;
    for i in 0..n {
        let address = if i == 0 {
            first
        } else {
            draw(&mut seed) % 16777216
        };
        let mut pos = 0;
        let mut best = 0;
        for depth in 0..24 {
            let bit = ((address >> (23 - depth)) & 1) as usize;
            pos = nodes[pos].next[bit];
            if pos == 0 {
                break;
            }
            if nodes[pos].route != 0 {
                best = nodes[pos].route;
            }
        }
        total += best;
    }
    println!("{total}");
}
