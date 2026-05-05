fn main() {
    let values: [i64; 8] = [1, 2, 2, 3, 1, 4, 4, 5];
    let mut seen: Vec<i64> = Vec::new();
    for value in values {
        if !seen.contains(&value) {
            seen.push(value);
        }
    }
    println!("{}", seen.len());
}
