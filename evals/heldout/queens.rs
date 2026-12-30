fn count(n: usize, cols: &mut Vec<usize>) -> u64 {
    let row = cols.len();
    if row == n {
        return 1;
    }
    let mut total = 0;
    for x in 0..n {
        if cols
            .iter()
            .enumerate()
            .all(|(y, &c)| c != x && x.abs_diff(c) != row - y)
        {
            cols.push(x);
            total += count(n, cols);
            cols.pop();
        }
    }
    total
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    println!("{}", count(n, &mut Vec::new()));
}
