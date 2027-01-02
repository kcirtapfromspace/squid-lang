use std::sync::Arc;
use std::thread;

const WORKERS: i64 = 4;
const SEG_SIZE: usize = 32768;

struct WorkerResult {
    count: i64,
    twins: i64,
    first_prime: i64,
    last_prime: i64,
    sum_primes: i64,
    xor_hash: u64,
}

fn isqrt(n: i64) -> i64 {
    let mut x = (n as f64).sqrt() as i64;
    while (x + 1) * (x + 1) <= n {
        x += 1;
    }
    while x * x > n {
        x -= 1;
    }
    x
}

fn compute_base_primes(root: i64) -> Vec<i64> {
    let ru = root as usize;
    let mut is_comp = vec![false; ru + 1];
    let mut p = 3usize;
    while p * p <= ru {
        if !is_comp[p] {
            let mut m = p * p;
            while m <= ru {
                is_comp[m] = true;
                m += p * 2;
            }
        }
        p += 2;
    }
    let mut primes = Vec::new();
    let mut q = 3usize;
    while q <= ru {
        if !is_comp[q] {
            primes.push(q as i64);
        }
        q += 2;
    }
    primes
}

fn sieve_range(chunk_start: i64, chunk_end: i64, base_primes: &[i64]) -> WorkerResult {
    let mut seg = vec![0u8; SEG_SIZE];
    let mut count: i64 = 0;
    let mut twins: i64 = 0;
    let mut first_prime: i64 = 0;
    let mut last_prime: i64 = 0;
    let mut sum_primes: i64 = 0;
    let mut xor_hash: u64 = 0;

    let mut blk_start = chunk_start;
    while blk_start < chunk_end {
        let mut blk_end = blk_start + (SEG_SIZE as i64);
        if blk_end > chunk_end {
            blk_end = chunk_end;
        }
        let blen = (blk_end - blk_start) as usize;
        for b in &mut seg[..blen] {
            *b = 0;
        }

        let lo_val = blk_start * 2 + 3;
        let hi_val = (blk_end - 1) * 2 + 3;

        for &p in base_primes {
            let p2 = p * p;
            if p2 > hi_val {
                break;
            }
            let first = if p2 >= lo_val {
                p2
            } else {
                let m = ((lo_val + p - 1) / p) * p;
                if m % 2 == 0 {
                    m + p
                } else {
                    m
                }
            };
            let mut k = ((first - lo_val) / 2) as usize;
            let step = p as usize;
            while k < blen {
                seg[k] = 1;
                k += step;
            }
        }

        for k in 0..blen {
            if seg[k] == 0 {
                let val = lo_val + (k as i64) * 2;
                count += 1;
                if first_prime == 0 {
                    first_prime = val;
                }
                if last_prime != 0 && val - last_prime == 2 {
                    twins += 1;
                }
                last_prime = val;
                sum_primes += val;
                xor_hash ^= (val as u64).wrapping_mul(0x9e3779b97f4a7c15);
            }
        }

        blk_start = blk_end;
    }

    WorkerResult {
        count,
        twins,
        first_prime,
        last_prime,
        sum_primes,
        xor_hash,
    }
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut limit = parse_size(24_000_000);
    if limit < 100 {
        limit = 100;
    }
    let root = isqrt(limit);
    let base_primes = Arc::new(compute_base_primes(root));
    let total_odds = (limit - 1) / 2;

    let mut handles = Vec::with_capacity(WORKERS as usize);
    for w in 0..WORKERS {
        let start = (total_odds * w) / WORKERS;
        let end = (total_odds * (w + 1)) / WORKERS;
        let bp = Arc::clone(&base_primes);
        handles.push(thread::spawn(move || sieve_range(start, end, &bp)));
    }

    let mut results = Vec::with_capacity(WORKERS as usize);
    for h in handles {
        results.push(h.join().expect("worker panicked"));
    }

    let mut total_count: i64 = 1;
    let mut total_twins: i64 = 0;
    let mut total_sum: i64 = 2;
    let mut total_xor: u64 = 2u64.wrapping_mul(0x9e3779b97f4a7c15);
    let mut prev_last: i64 = 2;

    for r in results {
        if r.count > 0 {
            if r.first_prime - prev_last == 2 {
                total_twins += 1;
            }
            prev_last = r.last_prime;
        }
        total_count += r.count;
        total_twins += r.twins;
        total_sum += r.sum_primes;
        total_xor ^= r.xor_hash;
    }

    println!(
        "par_prime_sieve limit={} workers={} primes={} twins={} last={} sum={} xor={}",
        limit, WORKERS, total_count, total_twins, prev_last, total_sum, total_xor
    );
}
