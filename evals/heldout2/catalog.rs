use std::collections::HashMap;

fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}
struct Product {
    price: i64,
    threshold: i64,
}
fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut products = HashMap::new();
    for sku in 0..100000 {
        let price = draw(&mut seed) % 10000 + 1;
        let threshold = draw(&mut seed) % 20 + 2;
        products.insert(sku, Product { price, threshold });
    }
    let mut total = 0;
    for _ in 0..n {
        let sku = draw(&mut seed) % 110000;
        let qty = draw(&mut seed) % 30 + 1;
        if let Some(p) = products.get(&sku) {
            let gross = qty * p.price;
            total += if qty >= p.threshold {
                gross * 9 / 10
            } else {
                gross
            }
        }
    }
    println!("{total}");
}
