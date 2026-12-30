fn draw(seed: &mut i64) -> i64 {
    *seed = *seed * 48271 % 2147483647;
    *seed
}

struct Folder {
    bytes: i64,
    children: Vec<usize>,
}

fn usage(tree: &[Folder], id: usize, total: &mut i64) -> i64 {
    let mut size = tree[id].bytes;
    for &child in &tree[id].children {
        size += usage(tree, child, total);
    }
    *total += size;
    size
}

fn main() {
    let n: i64 = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 17;
    let mut tree = vec![Folder {
        bytes: 0,
        children: Vec::new(),
    }];
    for i in 0..n {
        let parent = (draw(&mut seed) % (i + 1)) as usize;
        let bytes = draw(&mut seed) % 65536;
        tree[parent].children.push(i as usize + 1);
        tree.push(Folder {
            bytes,
            children: Vec::new(),
        });
    }
    let mut total = 0;
    usage(&tree, 0, &mut total);
    println!("{total}");
}
