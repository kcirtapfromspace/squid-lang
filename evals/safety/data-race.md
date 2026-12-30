# Two threads, one variable

[CWE-362](https://cwe.mitre.org/data/definitions/362.html). Eight threads add to one number.

The good program prints `800000`. So should the bad one, if it says anything.

```squid
import "std/task"
fn main() !io !alloc !thread {
    let total = 0 //- bad
    //+ let total = task.Mutex.new(0)
    let all: Vec(task.Task(i64)) = []
    for _ in 0..8 {
        all.push(task.spawn(|| {
            for _ in 0..100000 {
                total += 1 //- bad
                //+ total.with(|mut n| { n += 1 })
            }
            0
        }))
    }
    for t in all { let _ = t.join() }
    print(total) //- bad
    //+ print(total.get())
}
```

```rust
use std::sync::atomic::{AtomicI64, Ordering};
use std::thread;
fn main() {
    let mut total = 0i64; //- bad
    //+ let total = AtomicI64::new(0);
    thread::scope(|s| {
        for _ in 0..8 {
            s.spawn(|| for _ in 0..100000 { total += 1 }); //- bad
            //+ s.spawn(|| for _ in 0..100000 { total.fetch_add(1, Ordering::Relaxed); });
        }
    });
    println!("{}", total); //- bad
    //+ println!("{}", total.load(Ordering::Relaxed));
}
```

```zig
const std = @import("std");
var total: i64 = 0;
fn work() void {
    for (0..100000) |_| {
        const p: *volatile i64 = &total; //- bad
        p.* += 1; //- bad
        //+ _ = @atomicRmw(i64, &total, .Add, 1, .monotonic);
    }
}
pub fn main() !void {
    var all: [8]std.Thread = undefined;
    for (&all) |*t| t.* = try std.Thread.spawn(.{}, work, .{});
    for (all) |t| t.join();
    std.debug.print("{d}\n", .{total});
}
```

```python
import sys, threading
sys.setswitchinterval(1e-6)
total = 0
lock = threading.Lock()
def one(n): return n + 1
def work():
    global total
    for _ in range(100000):
        total = one(total)  #- bad
        #+ with lock: total = one(total)
all = [threading.Thread(target=work) for _ in range(8)]
for t in all: t.start()
for t in all: t.join()
print(total)
```

```c
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
volatile long total; //- bad
//+ _Atomic long total;
void *work(void *x) { for (int i = 0; i < 100000; i++) total++; return x; }
int main(void) {
    pthread_t all[8];
    for (int i = 0; i < 8; i++) pthread_create(&all[i], 0, work, 0);
    for (int i = 0; i < 8; i++) pthread_join(all[i], 0);
    printf("%ld\n", total);
}
```
