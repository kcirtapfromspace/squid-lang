enum OptionI64 {
    Some(i64),
    None,
}

fn add(opt: OptionI64, acc: i64) -> i64 {
    match opt {
        OptionI64::Some(n) => acc + n,
        OptionI64::None => acc,
    }
}

fn main() {
    let mut acc: i64 = 0;
    let mut take = true;
    let mut i: i64 = 0;
    while i <= 1_000_000 {
        if take {
            acc = add(OptionI64::Some(i), acc);
            take = false;
        } else {
            acc = add(OptionI64::None, acc);
            take = true;
        }
        i += 1;
    }
    println!("{}", acc);
}
