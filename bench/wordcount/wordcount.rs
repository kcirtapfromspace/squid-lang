use std::fs;

fn is_sep(b: u8) -> bool {
    b == b' ' || b == b'\n'
}

fn main() {
    let bytes = fs::read("bench/wordcount/fixture.txt").unwrap();
    let mut count: i64 = 0;
    let mut in_word = false;
    for b in bytes {
        if is_sep(b) {
            if in_word {
                count += 1;
                in_word = false;
            }
        } else if !in_word {
            in_word = true;
        }
    }
    if in_word {
        count += 1;
    }
    println!("{}", count);
}
