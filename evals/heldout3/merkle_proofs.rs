const SHA256_K: [u32; 64] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

const SHA256_H0: [u32; 8] = [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
];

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

fn rotr(x: u32, n: u32) -> u32 {
    (x >> n) | (x << (32 - n))
}

fn sha256_compress(state: [u32; 8], block: &[u8; 64]) -> [u32; 8] {
    let mut w = [0u32; 64];
    for i in 0..16 {
        let j = i * 4;
        w[i] = ((block[j] as u32) << 24)
            | ((block[j + 1] as u32) << 16)
            | ((block[j + 2] as u32) << 8)
            | (block[j + 3] as u32);
    }
    for i in 16..64 {
        let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
        let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16]
            .wrapping_add(s0)
            .wrapping_add(w[i - 7])
            .wrapping_add(s1);
    }

    let mut a = state[0];
    let mut b = state[1];
    let mut c = state[2];
    let mut d = state[3];
    let mut e = state[4];
    let mut f = state[5];
    let mut g = state[6];
    let mut h = state[7];

    for i in 0..64 {
        let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        let ch = (e & f) ^ ((e ^ 0xffffffff) & g);
        let temp1 = h
            .wrapping_add(s1)
            .wrapping_add(ch)
            .wrapping_add(SHA256_K[i])
            .wrapping_add(w[i]);
        let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        let maj = (a & b) ^ (a & c) ^ (b & c);
        let temp2 = s0.wrapping_add(maj);

        h = g;
        g = f;
        f = e;
        e = d.wrapping_add(temp1);
        d = c;
        c = b;
        b = a;
        a = temp1.wrapping_add(temp2);
    }

    [
        state[0].wrapping_add(a),
        state[1].wrapping_add(b),
        state[2].wrapping_add(c),
        state[3].wrapping_add(d),
        state[4].wrapping_add(e),
        state[5].wrapping_add(f),
        state[6].wrapping_add(g),
        state[7].wrapping_add(h),
    ]
}

fn sha256_65(tag: u8, payload: &[u8; 64]) -> [u32; 8] {
    let mut b0 = [0u8; 64];
    b0[0] = tag;
    b0[1..64].copy_from_slice(&payload[..63]);
    let st = sha256_compress(SHA256_H0, &b0);

    let mut b1 = [0u8; 64];
    b1[0] = payload[63];
    b1[1] = 0x80;
    b1[62] = 0x02;
    b1[63] = 0x08;
    sha256_compress(st, &b1)
}

fn hash_leaf(leaf: &[u8; 64]) -> [u32; 8] {
    sha256_65(0x00, leaf)
}

fn hash_node(left: [u32; 8], right: [u32; 8]) -> [u32; 8] {
    let mut buf = [0u8; 64];
    for i in 0..8 {
        let lw = left[i];
        let o = i * 4;
        buf[o] = ((lw >> 24) & 0xff) as u8;
        buf[o + 1] = ((lw >> 16) & 0xff) as u8;
        buf[o + 2] = ((lw >> 8) & 0xff) as u8;
        buf[o + 3] = (lw & 0xff) as u8;

        let rw = right[i];
        let ro = 32 + i * 4;
        buf[ro] = ((rw >> 24) & 0xff) as u8;
        buf[ro + 1] = ((rw >> 16) & 0xff) as u8;
        buf[ro + 2] = ((rw >> 8) & 0xff) as u8;
        buf[ro + 3] = (rw & 0xff) as u8;
    }
    sha256_65(0x01, &buf)
}

#[derive(Clone, Copy)]
struct ProofStep {
    sibling: [u32; 8],
    is_right: bool,
}

fn build_proof(levels: &[Vec<[u32; 8]>], leaf_idx: usize) -> Vec<ProofStep> {
    let height = levels.len() - 1;
    let mut proof = Vec::with_capacity(height);
    let mut idx = leaf_idx;
    for lvl in 0..height {
        let layer_len = levels[lvl].len();
        if idx % 2 == 0 {
            let sib_idx = if idx + 1 < layer_len { idx + 1 } else { idx };
            proof.push(ProofStep {
                sibling: levels[lvl][sib_idx],
                is_right: true,
            });
        } else {
            proof.push(ProofStep {
                sibling: levels[lvl][idx - 1],
                is_right: false,
            });
        }
        idx /= 2;
    }
    proof
}

fn verify_proof(leaf: &[u8; 64], proof: &[ProofStep], root: [u32; 8]) -> bool {
    let mut cur = hash_leaf(leaf);
    for step in proof {
        cur = if step.is_right {
            hash_node(cur, step.sibling)
        } else {
            hash_node(step.sibling, cur)
        };
    }
    cur == root
}

fn generate_leaves(count: usize) -> Vec<[u8; 64]> {
    let mut rng = Rng {
        state: 0x1f83d9abfb41bd6b ^ (count as u64),
    };
    let mut leaves = Vec::with_capacity(count);
    for i in 0..count {
        let mut rec = [0u8; 64];
        for w in 0..8 {
            let v = rng.next_u64() ^ (i as u64);
            let off = w * 8;
            rec[off] = (v & 0xff) as u8;
            rec[off + 1] = ((v >> 8) & 0xff) as u8;
            rec[off + 2] = ((v >> 16) & 0xff) as u8;
            rec[off + 3] = ((v >> 24) & 0xff) as u8;
            rec[off + 4] = ((v >> 32) & 0xff) as u8;
            rec[off + 5] = ((v >> 40) & 0xff) as u8;
            rec[off + 6] = ((v >> 48) & 0xff) as u8;
            rec[off + 7] = ((v >> 56) & 0xff) as u8;
        }
        leaves.push(rec);
    }
    leaves
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut count = parse_size(16384);
    if count < 2 {
        count = 2;
    }
    let cu = count as usize;
    let leaves = generate_leaves(cu);

    let mut level0 = Vec::with_capacity(cu);
    for leaf in &leaves {
        level0.push(hash_leaf(leaf));
    }

    let mut levels: Vec<Vec<[u32; 8]>> = vec![level0];
    while levels.last().unwrap().len() > 1 {
        let prev = levels.last().unwrap();
        let plen = prev.len();
        let next_len = (plen + 1) / 2;
        let mut next_layer = Vec::with_capacity(next_len);
        for j in 0..next_len {
            let l_idx = j * 2;
            let r_idx = if l_idx + 1 < plen { l_idx + 1 } else { l_idx };
            next_layer.push(hash_node(prev[l_idx], prev[r_idx]));
        }
        levels.push(next_layer);
    }

    let root = levels[levels.len() - 1][0];
    let height = levels.len() - 1;
    let queries = if count <= 4096 { count } else { count / 4 };
    let mut qrng = Rng {
        state: 0x5be0cd19137e2179 ^ (count as u64),
    };

    let mut valid_ok: i64 = 0;
    let mut tamper_rejected: i64 = 0;
    let mut proof_hash: u64 = 0xcbf29ce484222325;

    for q in 0..queries {
        let idx = qrng.next_range(count) as usize;
        let proof = build_proof(&levels, idx);
        if verify_proof(&leaves[idx], &proof, root) {
            valid_ok += 1;
        }
        if !proof.is_empty() {
            proof_hash = (proof_hash ^ (proof[0].sibling[0] as u64)).wrapping_mul(0x100000001b3);
        }
        if q % 8 == 0 {
            let mut tampered = leaves[idx];
            let pos = (q % 64) as usize;
            tampered[pos] ^= 0x01;
            if !verify_proof(&tampered, &proof, root) {
                tamper_rejected += 1;
            }
        }
    }

    let mut root_mix: u64 = 0xcbf29ce484222325;
    for &w in &root {
        root_mix = (root_mix ^ (w as u64)).wrapping_mul(0x100000001b3);
    }

    println!(
        "merkle_proofs leaves={} height={} queries={} valid={} rejected={} root0={} root7={} root_mix={} proof_hash={}",
        count, height, queries, valid_ok, tamper_rejected, root[0], root[7], root_mix, proof_hash
    );
}
