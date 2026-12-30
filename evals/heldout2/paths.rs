fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let parts = ["src", "..", "bin", ".", "etc", "lib", "", "tmp"];
    let mut total = 0;
    for _ in 0..n {
        let mut path = String::new();
        for _ in 0..12 {
            let index = draw(&mut seed) % 8;
            path.push('/');
            path.push_str(parts[index as usize]);
        }
        let mut stack = Vec::new();
        for part in path.split('/') {
            if part == ".." {
                let _ = stack.pop();
            } else if part != "" && part != "." {
                stack.push(part);
            }
        }
        let normalized = format!("/{}", stack.join("/"));
        for byte in normalized.bytes() {
            total += byte as i64;
        }
    }
    println!("{total}");
}
