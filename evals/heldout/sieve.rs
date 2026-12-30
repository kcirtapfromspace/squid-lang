fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut prime = vec![true; n];
    let mut count = 0;
    for i in 2..n {
        if prime[i] {
            count += 1;
            for j in (i * i..n).step_by(i) {
                prime[j] = false;
            }
        }
    }
    println!("{count}");
}
