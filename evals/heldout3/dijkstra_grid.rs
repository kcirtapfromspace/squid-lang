const INF: i64 = 1_000_000_000_000_000_000;

struct Rng {
    state: u64,
}

impl Rng {
    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9e3779b97f4a7c15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
        z ^ (z >> 31)
    }

    fn next_range(&mut self, bound: i64) -> i64 {
        (self.next_u64() % (bound as u64)) as i64
    }
}

#[derive(Clone, Copy)]
struct HeapItem {
    dist: i64,
    node: i64,
}

fn heap_less(a: HeapItem, b: HeapItem) -> bool {
    a.dist < b.dist || (a.dist == b.dist && a.node < b.node)
}

struct MinHeap {
    data: Vec<HeapItem>,
}

impl MinHeap {
    fn new() -> Self {
        Self { data: Vec::new() }
    }

    fn push(&mut self, item: HeapItem) {
        self.data.push(item);
        let mut i = self.data.len() - 1;
        while i > 0 {
            let p = (i - 1) / 2;
            if heap_less(self.data[i], self.data[p]) {
                self.data.swap(i, p);
                i = p;
            } else {
                break;
            }
        }
    }

    fn pop(&mut self) -> Option<HeapItem> {
        let n = self.data.len();
        if n == 0 {
            return None;
        }
        let top = self.data[0];
        let last = match self.data.pop() {
            Some(v) => v,
            None => return Some(top),
        };
        if !self.data.is_empty() {
            self.data[0] = last;
            let len = self.data.len();
            let mut i = 0;
            loop {
                let left = i * 2 + 1;
                if left >= len {
                    break;
                }
                let right = left + 1;
                let mut smallest = left;
                if right < len && heap_less(self.data[right], self.data[left]) {
                    smallest = right;
                }
                if heap_less(self.data[smallest], self.data[i]) {
                    self.data.swap(i, smallest);
                    i = smallest;
                } else {
                    break;
                }
            }
        }
        Some(top)
    }
}

struct Graph {
    n: usize,
    row_ptr: Vec<usize>,
    edge_to: Vec<usize>,
    edge_w: Vec<i64>,
}

fn build_graph(side: i64) -> Graph {
    let n = (side * side) as usize;
    let mut rng = Rng {
        state: 0x123456789abcdef0 ^ (side as u64),
    };
    let mut row_ptr = Vec::with_capacity(n + 1);
    let mut edge_to = Vec::with_capacity(n * 5);
    let mut edge_w = Vec::with_capacity(n * 5);

    for r in 0..side {
        for c in 0..side {
            let u = r * side + c;
            row_ptr.push(edge_to.len());
            if r > 0 {
                edge_to.push(((r - 1) * side + c) as usize);
                edge_w.push(1 + rng.next_range(50));
            }
            if r + 1 < side {
                edge_to.push(((r + 1) * side + c) as usize);
                edge_w.push(1 + rng.next_range(50));
            }
            if c > 0 {
                edge_to.push((r * side + (c - 1)) as usize);
                edge_w.push(1 + rng.next_range(50));
            }
            if c + 1 < side {
                edge_to.push((r * side + (c + 1)) as usize);
                edge_w.push(1 + rng.next_range(50));
            }
            if (r + c) % 3 == 0 {
                let stride = 1 + rng.next_range(side * side - 1);
                let target = (u + stride) % (side * side);
                edge_to.push(target as usize);
                edge_w.push(20 + rng.next_range(80));
            }
        }
    }
    row_ptr.push(edge_to.len());
    Graph {
        n,
        row_ptr,
        edge_to,
        edge_w,
    }
}

fn dijkstra(g: &Graph, src: usize) -> Vec<i64> {
    let mut dist = vec![INF; g.n];
    dist[src] = 0;
    let mut heap = MinHeap::new();
    heap.data.reserve(g.n);
    heap.push(HeapItem {
        dist: 0,
        node: src as i64,
    });

    while let Some(cur) = heap.pop() {
        let u = cur.node as usize;
        if cur.dist > dist[u] {
            continue;
        }
        let start = g.row_ptr[u];
        let end = g.row_ptr[u + 1];
        for e in start..end {
            let v = g.edge_to[e];
            let nd = cur.dist + g.edge_w[e];
            if nd < dist[v] {
                dist[v] = nd;
                heap.push(HeapItem {
                    dist: nd,
                    node: v as i64,
                });
            }
        }
    }
    dist
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut side = parse_size(320);
    if side < 4 {
        side = 4;
    }
    let g = build_graph(side);
    let sources = [0usize, ((side / 2) * side + (side / 2)) as usize];
    let mut reachable: i64 = 0;
    let mut max_d: i64 = 0;
    let mut hash: u64 = 0xcbf29ce484222325;

    for &src in &sources {
        let dist = dijkstra(&g, src);
        for i in 0..g.n {
            let d = dist[i];
            if d < INF {
                reachable += 1;
                if d > max_d {
                    max_d = d;
                }
                hash = (hash ^ ((d as u64) ^ (i as u64))).wrapping_mul(0x100000001b3);
            }
        }
    }
    println!(
        "dijkstra_grid side={} edges={} reachable={} max={} hash={}",
        side,
        g.edge_to.len(),
        reachable,
        max_d,
        hash
    );
}
