const ALPHA: usize = 16;
const NUM_PATTERNS: usize = 256;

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

struct AcNode {
    next: [i64; ALPHA],
    fail: usize,
    out_count: i64,
    out_weight: i64,
}

fn make_node() -> AcNode {
    AcNode {
        next: [-1; ALPHA],
        fail: 0,
        out_count: 0,
        out_weight: 0,
    }
}

fn insert_pattern(nodes: &mut Vec<AcNode>, pat: &str, weight: i64) {
    let mut cur = 0usize;
    for &b in pat.as_bytes() {
        let ch = (b - b'a') as usize;
        let nxt = nodes[cur].next[ch];
        if nxt == -1 {
            let id = nodes.len();
            nodes.push(make_node());
            nodes[cur].next[ch] = id as i64;
            cur = id;
        } else {
            cur = nxt as usize;
        }
    }
    nodes[cur].out_count += 1;
    nodes[cur].out_weight += weight;
}

fn build_failure_links(nodes: &mut Vec<AcNode>) {
    let mut queue = Vec::with_capacity(nodes.len());
    for c in 0..ALPHA {
        let child = nodes[0].next[c];
        if child != -1 {
            let cu = child as usize;
            nodes[cu].fail = 0;
            queue.push(cu);
        }
    }
    let mut head = 0usize;
    while head < queue.len() {
        let u = queue[head];
        head += 1;
        for c in 0..ALPHA {
            let v_raw = nodes[u].next[c];
            if v_raw != -1 {
                let v = v_raw as usize;
                let mut f = nodes[u].fail;
                while f != 0 && nodes[f].next[c] == -1 {
                    f = nodes[f].fail;
                }
                let target = nodes[f].next[c];
                let fail_state = if target != -1 { target as usize } else { 0 };
                nodes[v].fail = fail_state;
                let fc = nodes[fail_state].out_count;
                let fw = nodes[fail_state].out_weight;
                nodes[v].out_count += fc;
                nodes[v].out_weight += fw;
                queue.push(v);
            }
        }
    }
}

fn generate_patterns(rng: &mut Rng) -> Vec<String> {
    let mut patterns = Vec::with_capacity(NUM_PATTERNS);
    for _ in 0..NUM_PATTERNS {
        let plen = (4 + rng.next_range(7)) as usize;
        let mut buf = Vec::with_capacity(plen);
        for _ in 0..plen {
            buf.push((b'a' as i64 + rng.next_range(ALPHA as i64)) as u8);
        }
        patterns.push(String::from_utf8(buf).unwrap_or_default());
    }
    patterns
}

fn generate_haystack(size: usize, patterns: &[String], rng: &mut Rng) -> String {
    let mut buf = Vec::with_capacity(size);
    while buf.len() < size {
        if buf.len() % 73 == 0 && rng.next_range(4) == 0 {
            let pat = &patterns[rng.next_range(patterns.len() as i64) as usize];
            let rem = size - buf.len();
            let pb = pat.as_bytes();
            let take = pb.len().min(rem);
            buf.extend_from_slice(&pb[..take]);
        } else {
            buf.push((b'a' as i64 + rng.next_range(ALPHA as i64)) as u8);
        }
    }
    String::from_utf8(buf).unwrap_or_default()
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut size = parse_size(2_000_000);
    if size < 16 {
        size = 16;
    }
    let mut rng = Rng {
        state: 0x3c79ac492ba7b653 ^ (size as u64),
    };
    let patterns = generate_patterns(&mut rng);

    let mut nodes = Vec::with_capacity(NUM_PATTERNS * 8);
    nodes.push(make_node());
    for (idx, pat) in patterns.iter().enumerate() {
        insert_pattern(&mut nodes, pat, 1 + ((idx as i64) % 31));
    }
    build_failure_links(&mut nodes);

    let text = generate_haystack(size as usize, &patterns, &mut rng);
    let bytes = text.as_bytes();

    let mut state = 0usize;
    let mut total_matches: i64 = 0;
    let mut total_weight: i64 = 0;
    let mut hash: u64 = 0xcbf29ce484222325;

    for (i, &b) in bytes.iter().enumerate() {
        let ch = (b - b'a') as usize;
        while state != 0 && nodes[state].next[ch] == -1 {
            state = nodes[state].fail;
        }
        let nxt = nodes[state].next[ch];
        if nxt != -1 {
            state = nxt as usize;
        }
        let cnt = nodes[state].out_count;
        if cnt > 0 {
            let wt = nodes[state].out_weight;
            total_matches += cnt;
            total_weight += wt;
            let mix = ((i + 1) as u64).wrapping_mul(wt as u64);
            hash = (hash ^ mix).wrapping_mul(0x100000001b3);
        }
    }

    println!(
        "multi_pattern len={} nodes={} matches={} weight={} hash={}",
        bytes.len(),
        nodes.len(),
        total_matches,
        total_weight,
        hash
    );
}
