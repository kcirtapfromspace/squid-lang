use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}
struct Account {
    balance: i64,
    reserve: i64,
}
fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut accounts = HashMap::new();
    for id in 0..65536 {
        accounts.insert(
            id,
            Account {
                balance: 1000,
                reserve: id % 100,
            },
        );
    }
    let mut total = 0;
    for _ in 0..n {
        let src = draw(&mut seed) % 65536;
        let dst = draw(&mut seed) % 65536;
        let amount = draw(&mut seed) % 500 + 1;
        let sender = &accounts[&src];
        if src != dst && sender.balance - amount >= sender.reserve {
            accounts.get_mut(&src).unwrap().balance -= amount;
            accounts.get_mut(&dst).unwrap().balance += amount;
            total += amount;
        }
    }
    for (id, account) in accounts {
        total += id * account.balance;
    }
    println!("{total}");
}
