enum Tree {
    Empty,
    Node(Box<(Tree, Tree)>),
}
fn build(d: usize) -> Tree {
    if d == 0 {
        Tree::Node(Box::new((Tree::Empty, Tree::Empty)))
    } else {
        Tree::Node(Box::new((build(d - 1), build(d - 1))))
    }
}
fn count(tree: &Tree) -> usize {
    match tree {
        Tree::Empty => 0,
        Tree::Node(pair) => 1 + count(&pair.0) + count(&pair.1),
    }
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    println!(
        "stretch tree of depth {}\t check: {}",
        n + 1,
        count(&build(n + 1))
    );
    let tree = build(n);
    let check = move |d: usize| {
        let times: usize = 1 << (n + 4 - d);
        let sum: usize = (0..times).map(|_| count(&build(d))).sum();
        format!("{times}\t trees of depth {d}\t check: {sum}")
    };
    let depths = (4..=n).step_by(2);
    if std::env::args().len() > 2 {
        let handles: Vec<_> = depths
            .map(|d| std::thread::spawn(move || check(d)))
            .collect();
        for h in handles {
            println!("{}", h.join().unwrap());
        }
    } else {
        for d in depths {
            println!("{}", check(d));
        }
    }
    println!("long lived tree of depth {n}\t check: {}", count(&tree));
}
