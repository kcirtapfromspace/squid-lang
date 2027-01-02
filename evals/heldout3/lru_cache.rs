use std::collections::HashMap;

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
struct Entry {
    key: i64,
    val: i64,
    prev: i64,
    next: i64,
}

struct LruCache {
    cap: i64,
    head: i64,
    tail: i64,
    len: i64,
    nodes: Vec<Entry>,
    free_slots: Vec<i64>,
    index: HashMap<i64, i64>,
    evictions: i64,
}

impl LruCache {
    fn new(cap: i64) -> Self {
        Self {
            cap,
            head: -1,
            tail: -1,
            len: 0,
            nodes: Vec::with_capacity(cap as usize),
            free_slots: Vec::with_capacity((cap / 4 + 4) as usize),
            index: HashMap::new(),
            evictions: 0,
        }
    }

    fn unlink(&mut self, slot: i64) {
        let su = slot as usize;
        let p = self.nodes[su].prev;
        let n = self.nodes[su].next;
        if p != -1 {
            self.nodes[p as usize].next = n;
        } else {
            self.head = n;
        }
        if n != -1 {
            self.nodes[n as usize].prev = p;
        } else {
            self.tail = p;
        }
        self.nodes[su].prev = -1;
        self.nodes[su].next = -1;
    }

    fn push_front(&mut self, slot: i64) {
        let su = slot as usize;
        let old_head = self.head;
        self.nodes[su].prev = -1;
        self.nodes[su].next = old_head;
        if old_head != -1 {
            self.nodes[old_head as usize].prev = slot;
        } else {
            self.tail = slot;
        }
        self.head = slot;
    }

    fn get(&mut self, key: i64) -> Option<i64> {
        let slot = *self.index.get(&key)?;
        if slot != self.head {
            self.unlink(slot);
            self.push_front(slot);
        }
        Some(self.nodes[slot as usize].val)
    }

    fn put(&mut self, key: i64, val: i64) {
        if let Some(&slot) = self.index.get(&key) {
            self.nodes[slot as usize].val = val;
            if slot != self.head {
                self.unlink(slot);
                self.push_front(slot);
            }
            return;
        }

        if self.len == self.cap {
            let victim = self.tail;
            let victim_key = self.nodes[victim as usize].key;
            self.unlink(victim);
            self.index.remove(&victim_key);
            self.free_slots.push(victim);
            self.len -= 1;
            self.evictions += 1;
        }

        let slot = match self.free_slots.pop() {
            Some(s) => {
                self.nodes[s as usize] = Entry {
                    key,
                    val,
                    prev: -1,
                    next: -1,
                };
                s
            }
            None => {
                let s = self.nodes.len() as i64;
                self.nodes.push(Entry {
                    key,
                    val,
                    prev: -1,
                    next: -1,
                });
                s
            }
        };

        self.push_front(slot);
        self.index.insert(key, slot);
        self.len += 1;
    }

    fn remove(&mut self, key: i64) -> Option<i64> {
        let slot = self.index.remove(&key)?;
        let val = self.nodes[slot as usize].val;
        self.unlink(slot);
        self.free_slots.push(slot);
        self.len -= 1;
        Some(val)
    }
}

fn pick_key(rng: &mut Rng, hot_keys: i64, cold_keys: i64) -> i64 {
    if rng.next_range(100) < 65 {
        rng.next_range(hot_keys)
    } else {
        rng.next_range(cold_keys)
    }
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut ops = parse_size(300_000);
    if ops < 32 {
        ops = 32;
    }
    let cap = if ops >= 16384 {
        4096
    } else {
        (ops / 4).max(16)
    };
    let hot_keys = (cap * 3 / 4).max(8);
    let cold_keys = cap * 6;

    let mut rng = Rng {
        state: 0xbb67ae8584caa73b ^ (ops as u64),
    };
    let mut cache = LruCache::new(cap);

    let mut hits: i64 = 0;
    let mut misses: i64 = 0;
    let mut removed: i64 = 0;
    let mut op_hash: u64 = 0xcbf29ce484222325;

    for step in 0..ops {
        let roll = rng.next_range(100);
        let key = pick_key(&mut rng, hot_keys, cold_keys);
        if roll < 60 {
            match cache.get(key) {
                Some(v) => {
                    hits += 1;
                    op_hash = (op_hash ^ (v as u64)).wrapping_mul(0x100000001b3);
                }
                None => {
                    misses += 1;
                    if rng.next_range(2) == 0 {
                        let val = step * 31 + key * 17;
                        cache.put(key, val);
                    }
                }
            }
        } else if roll < 92 {
            let val = step * 13 + key * 7 + 5;
            cache.put(key, val);
        } else if let Some(v) = cache.remove(key) {
            removed += 1;
            op_hash = (op_hash ^ (v as u64)).wrapping_mul(0x100000001b3);
        }
    }

    let mut list_hash: u64 = 0xcbf29ce484222325;
    let mut fwd: i64 = 0;
    let mut cur = cache.head;
    while cur != -1 {
        let e = cache.nodes[cur as usize];
        list_hash = (list_hash ^ (e.key as u64)).wrapping_mul(0x100000001b3);
        list_hash = (list_hash ^ (e.val as u64)).wrapping_mul(0x100000001b3);
        cur = e.next;
        fwd += 1;
    }

    let mut bwd: i64 = 0;
    let mut rcur = cache.tail;
    while rcur != -1 {
        rcur = cache.nodes[rcur as usize].prev;
        bwd += 1;
    }

    println!(
        "lru_cache ops={} cap={} len={} walk={}/{} hits={} misses={} evicts={} removed={} op_hash={} list_hash={}",
        ops, cap, cache.len, fwd, bwd, hits, misses, cache.evictions, removed, op_hash, list_hash
    );
}
