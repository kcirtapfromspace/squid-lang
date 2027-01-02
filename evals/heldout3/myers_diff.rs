const DOC_LEN: usize = 360;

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

enum EditOp {
    Keep(i64),
    Ins(i64),
    Del(i64),
}

struct DocPair {
    a: Vec<i64>,
    b: Vec<i64>,
}

fn generate_pair(rng: &mut Rng) -> DocPair {
    let mut a = Vec::with_capacity(DOC_LEN);
    for _ in 0..DOC_LEN {
        let line = if rng.next_range(5) == 0 {
            rng.next_range(16)
        } else {
            16 + rng.next_range(4000)
        };
        a.push(line);
    }

    let mut b = Vec::with_capacity(DOC_LEN + 32);
    let mut i = 0usize;
    while i < DOC_LEN {
        let roll = rng.next_range(100);
        if roll < 3 {
            let skip = (1 + rng.next_range(3)) as usize;
            i += skip;
        } else if roll < 6 {
            let add_n = 1 + rng.next_range(3);
            for _ in 0..add_n {
                b.push(5000 + rng.next_range(4000));
            }
            b.push(a[i]);
            i += 1;
        } else if roll < 9 {
            b.push(9000 + rng.next_range(4000));
            i += 1;
        } else {
            b.push(a[i]);
            i += 1;
        }
    }
    DocPair { a, b }
}

fn myers_diff(a: &[i64], b: &[i64], v: &mut Vec<i64>, trace: &mut Vec<i64>) -> Vec<EditOp> {
    let n = a.len() as i64;
    let m = b.len() as i64;
    let max_d = n + m;
    let need_v = (2 * max_d + 3) as usize;
    if v.len() < need_v {
        v.resize(need_v, 0);
    }
    let offset = max_d + 1;
    v[(offset + 1) as usize] = 0;
    trace.clear();

    let mut final_d: i64 = 0;
    let mut found = false;

    for d in 0..=max_d {
        let mut k = -d;
        while k <= d {
            let mut x = if k == -d
                || (k != d && v[(offset + k - 1) as usize] < v[(offset + k + 1) as usize])
            {
                v[(offset + k + 1) as usize]
            } else {
                v[(offset + k - 1) as usize] + 1
            };
            let mut y = x - k;
            while x < n && y < m && a[x as usize] == b[y as usize] {
                x += 1;
                y += 1;
            }
            v[(offset + k) as usize] = x;
            if x >= n && y >= m {
                final_d = d;
                found = true;
                break;
            }
            k += 2;
        }
        if found {
            break;
        }
        for j in -d..=d {
            trace.push(v[(offset + j) as usize]);
        }
    }

    let mut edits = Vec::with_capacity((n + final_d) as usize);
    let mut x = n;
    let mut y = m;
    let mut d = final_d;
    while d > 0 {
        let prev_d = d - 1;
        let base = prev_d * prev_d;
        let k = x - y;
        let prev_k = if k == -d
            || (k != d
                && trace[(base + (k - 1) + prev_d) as usize]
                    < trace[(base + (k + 1) + prev_d) as usize])
        {
            k + 1
        } else {
            k - 1
        };
        let prev_x = trace[(base + prev_k + prev_d) as usize];
        let prev_y = prev_x - prev_k;
        while x > prev_x && y > prev_y {
            x -= 1;
            y -= 1;
            edits.push(EditOp::Keep(a[x as usize]));
        }
        if x == prev_x {
            y -= 1;
            edits.push(EditOp::Ins(b[y as usize]));
        } else {
            x -= 1;
            edits.push(EditOp::Del(a[x as usize]));
        }
        d -= 1;
    }

    while x > 0 && y > 0 {
        x -= 1;
        y -= 1;
        edits.push(EditOp::Keep(a[x as usize]));
    }

    edits.reverse();
    edits
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut pairs = parse_size(1200);
    if pairs < 1 {
        pairs = 1;
    }
    let mut rng = Rng {
        state: 0x766a0abb3c77b2a8 ^ (pairs as u64),
    };
    let mut v_buf = vec![0i64; DOC_LEN * 5];
    let mut trace_buf: Vec<i64> = Vec::with_capacity(16384);
    let mut rebuilt: Vec<i64> = Vec::with_capacity(DOC_LEN + 64);

    let mut total_keeps: i64 = 0;
    let mut total_ins: i64 = 0;
    let mut total_del: i64 = 0;
    let mut mismatches: i64 = 0;
    let mut hash: u64 = 0xcbf29ce484222325;

    for _ in 0..pairs {
        let pair = generate_pair(&mut rng);
        let edits = myers_diff(&pair.a, &pair.b, &mut v_buf, &mut trace_buf);
        rebuilt.clear();
        let mut ai = 0usize;
        for op in edits {
            match op {
                EditOp::Keep(val) => {
                    if ai >= pair.a.len() || pair.a[ai] != val {
                        mismatches += 1;
                    }
                    ai += 1;
                    rebuilt.push(val);
                    total_keeps += 1;
                }
                EditOp::Ins(val) => {
                    rebuilt.push(val);
                    total_ins += 1;
                    hash = (hash ^ (val as u64) ^ 1).wrapping_mul(0x100000001b3);
                }
                EditOp::Del(val) => {
                    if ai >= pair.a.len() || pair.a[ai] != val {
                        mismatches += 1;
                    }
                    ai += 1;
                    total_del += 1;
                    hash = (hash ^ (val as u64) ^ 2).wrapping_mul(0x100000001b3);
                }
            }
        }
        if ai != pair.a.len() || rebuilt.len() != pair.b.len() {
            mismatches += 1;
        } else {
            for j in 0..rebuilt.len() {
                if rebuilt[j] != pair.b[j] {
                    mismatches += 1;
                }
            }
        }
    }

    println!(
        "myers_diff pairs={} keeps={} inserts={} deletes={} mismatches={} hash={}",
        pairs, total_keeps, total_ins, total_del, mismatches, hash
    );
}
