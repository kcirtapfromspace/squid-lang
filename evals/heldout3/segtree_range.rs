const NEG_INF: i64 = -4_000_000_000_000_000_000;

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
struct SegNode {
    sum: i64,
    max_val: i64,
    lazy: i64,
}

struct SegTree {
    n: i64,
    nodes: Vec<SegNode>,
}

impl SegTree {
    fn new(init: &[i64]) -> Self {
        let n = init.len() as i64;
        let mut tree = Self {
            n,
            nodes: vec![
                SegNode {
                    sum: 0,
                    max_val: 0,
                    lazy: 0,
                };
                init.len() * 4 + 4
            ],
        };
        tree.build(init, 1, 0, n - 1);
        tree
    }

    fn pull_up(&mut self, idx: usize) {
        let left = self.nodes[idx * 2];
        let right = self.nodes[idx * 2 + 1];
        self.nodes[idx].sum = left.sum + right.sum;
        self.nodes[idx].max_val = left.max_val.max(right.max_val);
    }

    fn build(&mut self, init: &[i64], idx: usize, l: i64, r: i64) {
        if l == r {
            let v = init[l as usize];
            self.nodes[idx] = SegNode {
                sum: v,
                max_val: v,
                lazy: 0,
            };
            return;
        }
        let mid = l + (r - l) / 2;
        self.build(init, idx * 2, l, mid);
        self.build(init, idx * 2 + 1, mid + 1, r);
        self.pull_up(idx);
    }

    fn apply(&mut self, idx: usize, len: i64, delta: i64) {
        self.nodes[idx].sum += delta * len;
        self.nodes[idx].max_val += delta;
        self.nodes[idx].lazy += delta;
    }

    fn push_down(&mut self, idx: usize, l: i64, r: i64) {
        let lz = self.nodes[idx].lazy;
        if lz != 0 {
            let mid = l + (r - l) / 2;
            self.apply(idx * 2, mid - l + 1, lz);
            self.apply(idx * 2 + 1, r - mid, lz);
            self.nodes[idx].lazy = 0;
        }
    }

    fn range_add(&mut self, idx: usize, l: i64, r: i64, ql: i64, qr: i64, delta: i64) {
        if ql <= l && r <= qr {
            self.apply(idx, r - l + 1, delta);
            return;
        }
        self.push_down(idx, l, r);
        let mid = l + (r - l) / 2;
        if ql <= mid {
            self.range_add(idx * 2, l, mid, ql, qr, delta);
        }
        if qr > mid {
            self.range_add(idx * 2 + 1, mid + 1, r, ql, qr, delta);
        }
        self.pull_up(idx);
    }

    fn point_set(&mut self, idx: usize, l: i64, r: i64, pos: i64, val: i64) {
        if l == r {
            self.nodes[idx] = SegNode {
                sum: val,
                max_val: val,
                lazy: 0,
            };
            return;
        }
        self.push_down(idx, l, r);
        let mid = l + (r - l) / 2;
        if pos <= mid {
            self.point_set(idx * 2, l, mid, pos, val);
        } else {
            self.point_set(idx * 2 + 1, mid + 1, r, pos, val);
        }
        self.pull_up(idx);
    }

    fn query_sum(&mut self, idx: usize, l: i64, r: i64, ql: i64, qr: i64) -> i64 {
        if ql <= l && r <= qr {
            return self.nodes[idx].sum;
        }
        self.push_down(idx, l, r);
        let mid = l + (r - l) / 2;
        let mut res = 0;
        if ql <= mid {
            res += self.query_sum(idx * 2, l, mid, ql, qr);
        }
        if qr > mid {
            res += self.query_sum(idx * 2 + 1, mid + 1, r, ql, qr);
        }
        res
    }

    fn query_max(&mut self, idx: usize, l: i64, r: i64, ql: i64, qr: i64) -> i64 {
        if ql <= l && r <= qr {
            return self.nodes[idx].max_val;
        }
        self.push_down(idx, l, r);
        let mid = l + (r - l) / 2;
        let mut best = NEG_INF;
        if ql <= mid {
            let lv = self.query_max(idx * 2, l, mid, ql, qr);
            if lv > best {
                best = lv;
            }
        }
        if qr > mid {
            let rv = self.query_max(idx * 2 + 1, mid + 1, r, ql, qr);
            if rv > best {
                best = rv;
            }
        }
        best
    }
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut n = parse_size(80_000);
    if n < 4 {
        n = 4;
    }
    let mut rng = Rng {
        state: 0x3c6ef372fe94f82b ^ (n as u64),
    };
    let mut init = Vec::with_capacity(n as usize);
    for _ in 0..n {
        init.push(rng.next_range(1001) - 500);
    }

    let mut tree = SegTree::new(&init);
    let ops = n * 2;
    let mut sum_queries: i64 = 0;
    let mut max_queries: i64 = 0;
    let mut sum_hash: u64 = 0xcbf29ce484222325;
    let mut max_hash: u64 = 0xcbf29ce484222325;

    for _ in 0..ops {
        let roll = rng.next_range(100);
        let mut l = rng.next_range(n);
        let r = if rng.next_range(2) == 0 {
            let span = rng.next_range(64.min(n));
            (n - 1).min(l + span)
        } else {
            let b = rng.next_range(n);
            if b < l {
                let tmp = l;
                l = b;
                tmp
            } else {
                b
            }
        };

        if roll < 30 {
            let delta = rng.next_range(101) - 50;
            tree.range_add(1, 0, n - 1, l, r, delta);
        } else if roll < 45 {
            let val = rng.next_range(4001) - 2000;
            tree.point_set(1, 0, n - 1, l, val);
        } else if roll < 75 {
            let ans = tree.query_sum(1, 0, n - 1, l, r);
            sum_queries += 1;
            sum_hash = (sum_hash ^ (ans as u64)).wrapping_mul(0x100000001b3);
        } else {
            let ans = tree.query_max(1, 0, n - 1, l, r);
            max_queries += 1;
            max_hash = (max_hash ^ (ans as u64)).wrapping_mul(0x100000001b3);
        }
    }

    let total_sum = tree.query_sum(1, 0, n - 1, 0, n - 1);
    let global_max = tree.query_max(1, 0, n - 1, 0, n - 1);
    println!(
        "segtree_range n={} ops={} sq={} mq={} total={} gmax={} sum_hash={} max_hash={}",
        tree.n, ops, sum_queries, max_queries, total_sum, global_max, sum_hash, max_hash
    );
}
