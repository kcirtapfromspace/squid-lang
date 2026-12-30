use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}
struct Record {
    version: i64,
    value: i64,
}
fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut replica: HashMap<i64, Record> = HashMap::new();
    for tick in 0..n {
        let key = draw(&mut seed) % 100000;
        let version = tick - draw(&mut seed) % 300000;
        let value = draw(&mut seed) % 1000000;
        if matches!(replica.get(&key), Some(old) if old.version >= version) {
            continue;
        }
        replica.insert(key, Record { version, value });
    }
    let mut total = 0;
    for (key, row) in replica {
        total += key * row.value + row.version;
    }
    println!("{total}");
}
