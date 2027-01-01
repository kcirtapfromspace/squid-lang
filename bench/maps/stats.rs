use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

struct Stat {
    count: i64,
    sum: i64,
    most: i64,
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;

    let mut stats: HashMap<i64, Stat> = HashMap::new();
    for _ in 0..n {
        let sensor = draw(&mut seed) % 40000;
        let reading = draw(&mut seed) % 1000;
        let stat = stats.entry(sensor).or_insert(Stat {
            count: 0,
            sum: 0,
            most: 0,
        });
        stat.count += 1;
        stat.sum += reading;
        if reading > stat.most {
            stat.most = reading;
        }
    }
    let mut total = 0;
    let mut peaks = 0;
    for stat in stats.values() {
        total += stat.sum / stat.count;
        peaks += stat.most;
    }
    println!("{} {} {}", stats.len(), total, peaks);
}
