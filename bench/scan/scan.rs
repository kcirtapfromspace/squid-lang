use std::fs;

fn main() {
    let bytes = fs::read("bench/scan/fixture.txt").unwrap();
    let mut sum: i64 = 0;
    let mut current: i64 = 0;
    let mut in_number = false;
    for b in bytes {
        if b.is_ascii_digit() {
            current = current * 10 + i64::from(b - b'0');
            in_number = true;
        } else if in_number {
            sum += current;
            current = 0;
            in_number = false;
        }
    }
    if in_number {
        sum += current;
    }
    println!("{}", sum);
}
