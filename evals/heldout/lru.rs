fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
use std::collections::HashMap;
// Slot zero links the most and least recently used ends.
#[derive(Default)]
struct Entry {
    key: usize,
    prev: usize,
    next: usize,
}
struct Cache {
    slots: Vec<Entry>,
    index: HashMap<usize, usize>,
    capacity: usize,
}
impl Cache {
    fn touch(&mut self, key: usize) -> bool {
        let found = self.index.get(&key).copied();
        let i = match found {
            Some(i) => i,
            None => {
                let i = if self.index.len() == self.capacity {
                    let i = self.slots[0].prev;
                    self.index.remove(&self.slots[i].key);
                    i
                } else {
                    self.slots.push(Entry::default());
                    self.slots.len() - 1
                };
                self.index.insert(key, i);
                i
            }
        };
        let a = self.slots[i].prev;
        let b = self.slots[i].next;
        if found.is_some() || a != 0 || b != 0 {
            self.slots[a].next = b;
            self.slots[b].prev = a;
        }
        let first = self.slots[0].next;
        self.slots[i] = Entry {
            key,
            prev: 0,
            next: first,
        };
        self.slots[first].prev = i;
        self.slots[0].next = i;
        found.is_some()
    }
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let mut cache = Cache {
        slots: vec![Entry::default()],
        index: HashMap::new(),
        capacity: 4096,
    };
    let mut hits = 0;
    for _ in 0..n {
        if cache.touch(next(&mut seed, 8192)) {
            hits += 1;
        }
    }
    println!("{hits}");
}
