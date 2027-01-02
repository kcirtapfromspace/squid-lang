const WINDOW: usize = 4096;
const WINDOW_MASK: usize = 4095;
const HASH_SIZE: usize = 4096;
const HASH_MASK: usize = 4095;
const MIN_MATCH: usize = 3;
const MAX_MATCH: usize = 18;
const MAX_CHAIN: usize = 16;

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

fn push_str_bytes(dst: &mut Vec<u8>, s: &str, limit: usize) {
    let rem = limit - dst.len();
    let sb = s.as_bytes();
    let take = sb.len().min(rem);
    dst.extend_from_slice(&sb[..take]);
}

fn generate_input(size: usize) -> Vec<u8> {
    let templates = [
        "ts=2026-01-02T00:00:00Z svc=gateway status=200 region=us-east ",
        "ts=2026-01-02T00:00:01Z svc=billing status=200 region=eu-west ",
        "ts=2026-01-02T00:00:02Z svc=search  status=204 region=us-west ",
        "ts=2026-01-02T00:00:03Z svc=indexer status=503 region=ap-east ",
        "metric=cpu_usage host=worker-04 value=0.4218 unit=ratio\n",
        "metric=mem_bytes host=worker-04 value=842100 unit=bytes\n",
        "metric=req_delay host=worker-07 value=0.0124 unit=seconds\n",
        "event=cache_evict key=session:004812 reason=lru_full\n",
    ];
    let mut rng = Rng {
        state: 0x6a09e667f3bcc908 ^ (size as u64),
    };
    let mut buf = Vec::with_capacity(size);
    let mut seq: i64 = 0;
    while buf.len() < size {
        let mode = rng.next_range(10);
        if mode < 7 {
            let tpl = templates[rng.next_range(templates.len() as i64) as usize];
            push_str_bytes(&mut buf, tpl, size);
            if buf.len() < size {
                buf.push((48 + (seq % 10)) as u8);
            }
            if buf.len() < size {
                buf.push((48 + ((seq / 10) % 10)) as u8);
            }
            if buf.len() < size {
                buf.push(b'\n');
            }
            seq += 1;
        } else if mode < 9 {
            let run_ch = (65 + rng.next_range(26)) as u8;
            let run_len = 4 + rng.next_range(16);
            for _ in 0..run_len {
                if buf.len() < size {
                    buf.push(run_ch);
                }
            }
        } else {
            let burst = 8 + rng.next_range(16);
            for _ in 0..burst {
                if buf.len() < size {
                    buf.push((33 + rng.next_range(90)) as u8);
                }
            }
        }
    }
    buf
}

fn hash3(src: &[u8], pos: usize) -> usize {
    let a = src[pos] as usize;
    let b = src[pos + 1] as usize;
    let c = src[pos + 2] as usize;
    (((a * 257) ^ (b * 17)) * 31 + c) & HASH_MASK
}

fn insert_hash(src: &[u8], pos: usize, head: &mut [i64], prev: &mut [i64]) {
    let h = hash3(src, pos);
    prev[pos & WINDOW_MASK] = head[h];
    head[h] = pos as i64;
}

fn compress(src: &[u8]) -> Vec<u8> {
    let n = src.len();
    let mut out = Vec::with_capacity(n / 2 + 16);

    let nu = n as u32;
    out.push((nu & 255) as u8);
    out.push(((nu >> 8) & 255) as u8);
    out.push(((nu >> 16) & 255) as u8);
    out.push(((nu >> 24) & 255) as u8);

    let mut head = vec![-1i64; HASH_SIZE];
    let mut prev = vec![-1i64; WINDOW];

    let mut pos = 0usize;
    while pos < n {
        let flag_pos = out.len();
        out.push(0);
        let mut flags: u32 = 0;
        let mut bit: u32 = 0;

        while bit < 8 && pos < n {
            let mut best_len = 0usize;
            let mut best_dist = 0usize;

            if pos + MIN_MATCH <= n {
                let h = hash3(src, pos);
                let mut cand = head[h];
                let mut steps = 0usize;
                let mut limit = n - pos;
                if limit > MAX_MATCH {
                    limit = MAX_MATCH;
                }
                while cand != -1 && (pos as i64) - cand <= (WINDOW as i64) && steps < MAX_CHAIN {
                    let cu = cand as usize;
                    if src[cu + best_len] == src[pos + best_len] {
                        let mut mlen = 0usize;
                        while mlen < limit && src[cu + mlen] == src[pos + mlen] {
                            mlen += 1;
                        }
                        if mlen > best_len {
                            best_len = mlen;
                            best_dist = pos - cu;
                            if best_len == limit {
                                break;
                            }
                        }
                    }
                    let next_cand = prev[cu & WINDOW_MASK];
                    if next_cand >= cand {
                        break;
                    }
                    cand = next_cand;
                    steps += 1;
                }
            }

            if best_len >= MIN_MATCH {
                flags |= 1 << bit;
                let packed = ((best_dist - 1) << 4) | (best_len - MIN_MATCH);
                out.push((packed & 255) as u8);
                out.push(((packed >> 8) & 255) as u8);
                for k in 0..best_len {
                    if pos + k + MIN_MATCH <= n {
                        insert_hash(src, pos + k, &mut head, &mut prev);
                    }
                }
                pos += best_len;
            } else {
                out.push(src[pos]);
                if pos + MIN_MATCH <= n {
                    insert_hash(src, pos, &mut head, &mut prev);
                }
                pos += 1;
            }
            bit += 1;
        }
        out[flag_pos] = flags as u8;
    }
    out
}

fn decompress(comp: &[u8]) -> Vec<u8> {
    if comp.len() < 4 {
        return Vec::new();
    }
    let orig_len = (comp[0] as usize)
        | ((comp[1] as usize) << 8)
        | ((comp[2] as usize) << 16)
        | ((comp[3] as usize) << 24);
    let mut out = Vec::with_capacity(orig_len);
    let mut ip = 4usize;
    let clen = comp.len();

    while out.len() < orig_len && ip < clen {
        let flags = comp[ip] as u32;
        ip += 1;
        let mut bit: u32 = 0;
        while bit < 8 && out.len() < orig_len && ip < clen {
            if (flags & (1 << bit)) != 0 {
                let lo = comp[ip] as usize;
                let hi = comp[ip + 1] as usize;
                ip += 2;
                let packed = lo | (hi << 8);
                let mlen = (packed & 15) + MIN_MATCH;
                let dist = (packed >> 4) + 1;
                let start = out.len() - dist;
                for k in 0..mlen {
                    let b = out[start + k];
                    out.push(b);
                }
            } else {
                out.push(comp[ip]);
                ip += 1;
            }
            bit += 1;
        }
    }
    out
}

fn fnv1a(data: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for &b in data {
        h = (h ^ (b as u64)).wrapping_mul(0x100000001b3);
    }
    h
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut size = parse_size(300_000);
    if size < 16 {
        size = 16;
    }
    let raw = generate_input(size as usize);
    let comp = compress(&raw);
    let dec = decompress(&comp);

    let mut mismatches: i64 = if dec.len() != raw.len() { 1 } else { 0 };
    let check_len = dec.len().min(raw.len());
    for i in 0..check_len {
        if dec[i] != raw[i] {
            mismatches += 1;
        }
    }

    let comp_hash = fnv1a(&comp);
    let dec_hash = fnv1a(&dec);
    println!(
        "lz77_codec raw={} comp={} mismatches={} comp_hash={} dec_hash={}",
        raw.len(),
        comp.len(),
        mismatches,
        comp_hash,
        dec_hash
    );
}
