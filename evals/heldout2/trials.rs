fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn simulate(days: i64, mut seed: i64) -> i64 {
    let mut stock = 100;
    let mut due = -1;
    let mut cost = 0;
    for day in 0..days {
        if day == due {
            stock += 80;
            due = -1;
        }
        stock -= draw(&mut seed) % 25;
        if stock < 0 {
            cost -= stock * 20;
            stock = 0;
        }
        cost += stock;
        if stock < 40 && due == -1 {
            due = day + 3;
        }
    }
    cost
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut jobs = Vec::new();
    for worker in 0..4 {
        jobs.push(std::thread::spawn(move || simulate(n, worker + 17)));
    }
    let mut total = 0;
    for job in jobs {
        total += job.join().unwrap();
    }
    println!("{total}");
}
