const DAMPING: f64 = 0.85;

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

struct CsrGraph {
    n: usize,
    edges: usize,
    row_ptr: Vec<usize>,
    col_idx: Vec<usize>,
    out_deg: Vec<i64>,
    inv_out: Vec<f64>,
}

fn build_csr(n: i64) -> CsrGraph {
    let nu = n as usize;
    let mut rng = Rng {
        state: 0x243f6a8885a308d3 ^ (n as u64),
    };
    let est_edges = nu * 8;
    let mut src = Vec::with_capacity(est_edges);
    let mut dst = Vec::with_capacity(est_edges);
    let mut out_deg = vec![0i64; nu];
    let mut in_deg = vec![0usize; nu];

    for u in 0..n {
        if u % 25 == 0 {
            continue;
        }
        let h1_lim = 1 + rng.next_range(n);
        let h1 = rng.next_range(h1_lim);
        let h2_lim = 1 + rng.next_range(n);
        let h2 = rng.next_range(h2_lim);
        let targets: [i64; 8] = [
            (u + 1) % n,
            (u + 7) % n,
            h1,
            h2,
            rng.next_range(n),
            rng.next_range(n),
            rng.next_range(n),
            rng.next_range(n),
        ];
        for &v in &targets {
            src.push(u as usize);
            dst.push(v as usize);
            out_deg[u as usize] += 1;
            in_deg[v as usize] += 1;
        }
    }

    let m = src.len();
    let mut row_ptr = vec![0usize; nu + 1];
    let mut acc = 0usize;
    for v in 0..nu {
        row_ptr[v] = acc;
        acc += in_deg[v];
    }
    row_ptr[nu] = acc;

    let mut cursor = row_ptr[..nu].to_vec();
    let mut col_idx = vec![0usize; m];
    for e in 0..m {
        let v = dst[e];
        let pos = cursor[v];
        col_idx[pos] = src[e];
        cursor[v] = pos + 1;
    }

    let mut inv_out = vec![0.0f64; nu];
    for u in 0..nu {
        if out_deg[u] > 0 {
            inv_out[u] = 1.0 / (out_deg[u] as f64);
        }
    }

    CsrGraph {
        n: nu,
        edges: m,
        row_ptr,
        col_idx,
        out_deg,
        inv_out,
    }
}

fn spmv_step(g: &CsrGraph, rank: &[f64], next: &mut [f64], contrib: &mut [f64]) -> f64 {
    let n = g.n;
    let mut dangling = 0.0f64;
    for u in 0..n {
        if g.out_deg[u] == 0 {
            dangling += rank[u];
            contrib[u] = 0.0;
        } else {
            contrib[u] = rank[u] * g.inv_out[u];
        }
    }

    let base = (1.0 - DAMPING + DAMPING * dangling) / (n as f64);
    let mut diff = 0.0f64;
    for v in 0..n {
        let start = g.row_ptr[v];
        let end = g.row_ptr[v + 1];
        let mut sum = 0.0f64;
        for e in start..end {
            sum += contrib[g.col_idx[e]];
        }
        let nv = base + DAMPING * sum;
        diff += (nv - rank[v]).abs();
        next[v] = nv;
    }
    diff
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut n = parse_size(40_000);
    if n < 16 {
        n = 16;
    }
    let g = build_csr(n);
    let nu = n as usize;
    let init = 1.0 / (n as f64);
    let mut rank = vec![init; nu];
    let mut next = vec![0.0f64; nu];
    let mut contrib = vec![0.0f64; nu];

    let mut last_diff = 0.0f64;
    for _ in 0..12 {
        let _ = spmv_step(&g, &rank, &mut next, &mut contrib);
        last_diff = spmv_step(&g, &next, &mut rank, &mut contrib);
    }

    let mut top_node = 0usize;
    let mut max_rank = rank[0];
    let mut sum_rank = 0.0f64;
    let mut weighted = 0.0f64;
    for v in 0..nu {
        let r = rank[v];
        sum_rank += r;
        weighted += (((v % 97) + 1) as f64) * r;
        if r > max_rank {
            max_rank = r;
            top_node = v;
        }
    }

    let sum_scaled = (sum_rank * 1_000_000.0).round() as i64;
    let weighted_scaled = (weighted * 1_000_000.0).round() as i64;
    let max_scaled = (max_rank * 100_000_000.0).round() as i64;
    let diff_scaled = (last_diff * 1_000_000_000.0).round() as i64;

    println!(
        "pagerank_csr n={} edges={} top={} max={} sum={} weighted={} diff={}",
        n, g.edges, top_node, max_scaled, sum_scaled, weighted_scaled, diff_scaled
    );
}
