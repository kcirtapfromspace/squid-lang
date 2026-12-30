fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut p: Vec<_> = (0..n).collect();
    let mut tmp = p.clone();
    let mut count = vec![0; n];
    let (mut best, mut sum, mut sign) = (0, 0, 1);
    loop {
        if p[0] != 0 {
            tmp.copy_from_slice(&p);
            let mut flips = 0;
            while tmp[0] != 0 {
                let k = tmp[0];
                tmp[..=k].reverse();
                flips += 1;
            }
            best = best.max(flips);
            sum += sign * flips;
        }
        sign = -sign;
        let mut r = 1;
        while r < n {
            p[..=r].rotate_left(1);
            count[r] += 1;
            if count[r] <= r {
                break;
            }
            count[r] = 0;
            r += 1;
        }
        if r == n {
            break;
        }
    }
    println!("{sum}\nPfannkuchen({n}) = {best}");
}
