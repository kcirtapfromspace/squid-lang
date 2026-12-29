enum Tree { Leaf, Node(Box<Tree>, Box<Tree>) }
fn build(d: i64) -> Tree { if d == 0 { Tree::Leaf } else { Tree::Node(Box::new(build(d-1)), Box::new(build(d-1))) } }
impl Tree { fn count(&self) -> i64 { match self { Tree::Leaf => 1, Tree::Node(l, r) => 1 + l.count() + r.count() } } }
fn sieve(n: usize) -> i64 { let mut f = vec![true; n+1]; let mut c = 0; for i in 2..n+1 { if !f[i] { continue } c += 1; let mut j = i*i; while j <= n { f[j] = false; j += i; } } c }
fn main() { let mut t = 0; for _ in 0..40 { t += build(16).count(); } println!("{}", t); println!("{}", sieve(20000000)); let mut xs: Vec<i64> = vec![]; let mut x: u64 = 88172645463325252; for _ in 0..3000000 { x ^= x << 13; x ^= x >> 7; x ^= x << 17; xs.push((x >> 1) as i64); } xs.sort_by(|a, b| a.cmp(b)); println!("{}", xs[xs.len()/2]); }
