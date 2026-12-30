# Using what another thread is working with

[CWE-362](https://cwe.mitre.org/data/definitions/362.html). A list goes to a thread, and the one who sent it goes on changing it.

The good program prints `3`. So should the bad one, if it says anything.

```squid
import "std/task"
import "std/time"
fn main() !io !alloc !thread !time {
    let xs = [1, 2, 3]
    let t = task.spawn(|| {
        time.sleep(0.05)
        xs.len()
    })
    xs.clear() //- bad
    print(t.join())
}
```

```rust
use std::{thread, time::Duration};
fn main() {
    let mut xs = vec![1, 2, 3];
    let t = thread::spawn(move || {
        thread::sleep(Duration::from_millis(50));
        xs.len()
    });
    xs.clear(); //- bad
    println!("{}", t.join().unwrap());
}
```

```zig
const std = @import("std");
fn count(io: std.Io, xs: *std.ArrayList(i64), out: *usize) !void {
    try std.Io.sleep(io, .fromMilliseconds(50), .awake);
    out.* = xs.items.len;
}
pub fn main(init: std.process.Init) !void {
    const a = std.heap.smp_allocator;
    var xs: std.ArrayList(i64) = .empty;
    defer xs.deinit(a);
    try xs.appendSlice(a, &.{ 1, 2, 3 });
    var n: usize = 0;
    const t = try std.Thread.spawn(.{}, count, .{ init.io, &xs, &n });
    xs.clearRetainingCapacity(); //- bad
    t.join();
    std.debug.print("{d}\n", .{n});
}
```

```python
import threading, time
xs = [1, 2, 3]
out = []
def count():
    time.sleep(0.05)
    out.append(len(xs))
t = threading.Thread(target=count)
t.start()
xs.clear()  #- bad
t.join()
print(out[0])
```

```c
#include <pthread.h>
#include <stdio.h>
#include <unistd.h>
struct list { int items[3]; size_t len; };
void *count(void *arg) {
    struct list *xs = arg;
    usleep(50000);
    printf("%zu\n", xs->len);
    return NULL;
}
int main(void) {
    struct list xs = {{1, 2, 3}, 3};
    pthread_t t;
    pthread_create(&t, NULL, count, &xs);
    xs.len = 0; //- bad
    pthread_join(t, NULL);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host, std.tasks.PoolTasks } {
        let xs: Vec<i64> = [1, 2, 3]
        scope {
            let t = fork { xs.len() }
            xs.clear() //- bad
            let n = t.join_ok()
            std.sys.Stdio.eprintln("$n")
        }
    }
}
```
