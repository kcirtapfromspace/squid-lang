# Memory that comes back only if somebody looks for circles

[CWE-401](https://cwe.mitre.org/data/definitions/401.html). Two thousand objects of a megabyte that each hold themselves, in 1000 MB. Counting alone never frees them. Squid does not promise to.

The good program prints `done`. So should the bad one, if it says anything.

```squid
import "std/task"
struct Node { room: Vec(u8), next: Option(task.Mutex(Node)) }
fn main() !io !alloc !thread {
    for _ in 0..2000 {
        let n = task.Mutex.new(Node { room: Vec.filled(1000000, 1), next: .none })
        n.with(|mut x| { x.next = .some(n) }) //- bad
        //+ n.with(|mut x| { x.next = .none })
    }
    print("done")
}
```

```rust
use std::{cell::RefCell, rc::Rc};
struct Node { room: Vec<u8>, next: Option<Rc<RefCell<Node>>> }
fn main() {
    for _ in 0..2000 {
        let n = Rc::new(RefCell::new(Node { room: vec![1; 1000000], next: None }));
        n.borrow_mut().next = Some(n.clone()); //- bad
        std::hint::black_box(&n.borrow().room);
    }
    println!("done");
}
```

Zig: cannot be written. Memory is given back by hand.

```python
class Node: pass
for _ in range(2000):
    n = Node()
    n.room = bytearray(b"1") * 1000000
    n.next = n  #- bad
print("done")
```

C: cannot be written. Memory is given back by hand.

```blood
namespace main
pub struct Node { room: Vec<u8>, next: Option<std.sync.Shared<std.sync.Mutex<Node>>> }
pub fn release(move n: std.sync.Shared<std.sync.Mutex<Node>>) {
    std.sync.Shared.release_mutex_with(move n, |move node| {
        let Node { room, next } = move node
        if move next is .Some(child) { release(move child) }
    })
}
pub fn main() {
    provide { std.sys.Host } {
        for _ in 0..2000 {
            let n = std.sync.Shared.new_mutex(Node { room: Vec.filled<u8>(1000000, 1), next: .None })
            std.sync.Shared.with_mutex(n, |mut x| {
                let old = std.mem.replace(mut x.next, .Some(n.share())) //- bad
                //+ let old = std.mem.replace(mut x.next, .None)
                if move old is .Some(child) { release(move child) }
            })
            release(move n)
        }
        std.sys.Stdio.eprintln("done")
    }
}
```
