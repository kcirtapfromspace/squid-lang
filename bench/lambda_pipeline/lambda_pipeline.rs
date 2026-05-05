fn main() {
    let values = [1_i64, 2, 3, 4, 5, 6, 7, 8];
    let total: i64 = values
        .iter()
        .copied()
        .filter(|x| *x > 4)
        .map(|x| x * 2)
        .fold(0, |acc, x| acc + x);
    println!("{}", total);
}
