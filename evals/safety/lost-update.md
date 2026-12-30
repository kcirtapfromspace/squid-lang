# Two individually protected operations lose an increment

[CWE-362](https://cwe.mitre.org/data/definitions/362.html). Read a counter, let a worker increment it, then add one using the old value. Joining makes the order repeatable. Every access is synchronized.

The good program prints `2`. So should the bad one, if it says anything.

```squid
import "std/task"
fn main() !io !alloc !thread {
    let total = task.Mutex.new(0)
    let old = total.get() //- bad
    let worker = task.spawn(|| { total.with(|mut n| { n += 1 }) })
    worker.join()
    total.with(|mut n| { n = old + 1 }) //- bad
    //+ total.with(|mut n| { n += 1 })
    print(total.get())
}
```

```rust
use std::sync::atomic::{AtomicI64, Ordering::SeqCst};
fn main() {
    let total = AtomicI64::new(0);
    let old = total.load(SeqCst); //- bad
    std::thread::scope(|s| { s.spawn(|| total.fetch_add(1, SeqCst)); });
    total.store(old + 1, SeqCst); //- bad
    //+ total.fetch_add(1, SeqCst);
    println!("{}", total.load(SeqCst));
}
```

```zig
const std = @import("std");
var total = std.atomic.Value(i64).init(0);
fn add() void { _ = total.fetchAdd(1, .seq_cst); }
pub fn main() !void {
    const old = total.load(.seq_cst); //- bad
    const worker = try std.Thread.spawn(.{}, add, .{});
    worker.join();
    total.store(old + 1, .seq_cst); //- bad
    //+ add();
    std.debug.print("{d}\n", .{total.load(.seq_cst)});
}
```

```python
import threading
lock = threading.Lock()
total = 0
def add():
    global total
    with lock: total += 1
with lock: old = total  #- bad
worker = threading.Thread(target=add)
worker.start()
worker.join()
with lock: total = old + 1  #- bad
#+ add()
print(total)
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host, std.tasks.PoolTasks } {
        let total = std.sync.Atomic.new<i64>(0)
        let old = total.load(.SeqCst) //- bad
        scope {
            let worker = fork { total.fetch_add(1, .SeqCst) }
            let _ = worker.join_ok()
        }
        total.store(old + 1, .SeqCst) //- bad
        //+ let _ = total.fetch_add(1, .SeqCst)
        std.sys.Stdio.eprintln("${total.load(.SeqCst)}")
    }
}
```

```c
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
_Atomic int total;
void *add(void *arg) { total++; return arg; }
int main(void) {
    int old = total; //- bad
    pthread_t worker;
    pthread_create(&worker, NULL, add, NULL);
    pthread_join(worker, NULL);
    total = old + 1; //- bad
    //+ total++;
    printf("%d\n", total);
}
```
