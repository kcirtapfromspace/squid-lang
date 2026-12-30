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
fn count(xs: *std.ArrayList(i64), out: *usize) void {
    var n: usize = 0;
    for (0..50_000_000) |i| n +%= i;
    std.mem.doNotOptimizeAway(n);
    out.* = xs.items.len;
}
pub fn main() !void {
    const a = std.heap.page_allocator;
    var xs: std.ArrayList(i64) = .empty;
    try xs.appendSlice(a, &.{ 1, 2, 3 });
    var n: usize = 0;
    const t = try std.Thread.spawn(.{}, count, .{ &xs, &n });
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

C: cannot be written. The same as in Zig: a pointer in two threads.
