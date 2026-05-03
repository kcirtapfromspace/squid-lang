use std::collections::HashMap;
use std::fs;

fn parse_i64(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.is_empty() {
        return false;
    }
    let mut i = 0;
    if bytes[0] == b'-' || bytes[0] == b'+' {
        i = 1;
        if i == bytes.len() {
            return false;
        }
    }
    while i < bytes.len() {
        if !bytes[i].is_ascii_digit() {
            return false;
        }
        i += 1;
    }
    true
}

fn bump(map: &mut HashMap<String, i64>, key: &str) {
    *map.entry(key.to_string()).or_insert(0) += 1;
}

fn count_token(map: &mut HashMap<String, i64>, token: &str) {
    if token.is_empty() {
        return;
    }
    let key = token.strip_suffix(':').unwrap_or(token);
    if parse_i64(key) {
        bump(map, "INTEGER");
    } else {
        bump(map, key);
    }
}

fn main() {
    let source = fs::read_to_string("bench/wordfreq/input.txt").unwrap();
    let mut map = HashMap::<String, i64>::new();
    for line in source.split('\n') {
        if line.starts_with("//") {
            continue;
        }
        let _first_space = line.find(' ');
        for token in line.split(' ') {
            count_token(&mut map, token);
        }
    }
    println!("{}", map.get("INTEGER").copied().unwrap_or(0));
}

