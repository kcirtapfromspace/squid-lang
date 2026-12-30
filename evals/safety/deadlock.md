# Two locks in two orders

[CWE-833](https://cwe.mitre.org/data/definitions/833.html). Squid does not promise anything here. `std/explore` can find it in a model.

The good program prints `done`.

```squid
import "std/task"
import "std/time"
fn main() !io !alloc !thread !time {
    let a = task.Mutex.new(1)
    let b = task.Mutex.new(2)
    let t = task.spawn(|| {
        a.with(|mut x| {
            time.sleep(0.1)
            x += b.get()
        })
    })
    b.with(|mut y| { //- bad
        time.sleep(0.1) //- bad
        y += a.get() //- bad
    }) //- bad
    t.join()
    print("done")
}
```

```rust
use std::{sync::Mutex, thread, time::Duration};
fn main() {
    let (a, b) = (Mutex::new(1), Mutex::new(2));
    thread::scope(|s| {
        s.spawn(|| { let mut x = a.lock().unwrap(); thread::sleep(Duration::from_millis(100)); *x += *b.lock().unwrap(); });
        s.spawn(|| { let mut y = b.lock().unwrap(); thread::sleep(Duration::from_millis(100)); *y += *a.lock().unwrap(); }); //- bad
    });
    println!("done");
}
```

```zig
const std = @import("std");
fn one(io: std.Io, first: *std.Io.Mutex, second: *std.Io.Mutex) !void {
    first.lockUncancelable(io);
    defer first.unlock(io);
    try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    second.lockUncancelable(io);
    defer second.unlock(io);
}
pub fn main(init: std.process.Init) !void {
    var a: std.Io.Mutex = .init;
    var b: std.Io.Mutex = .init;
    const t = try std.Thread.spawn(.{}, one, .{ init.io, &a, &b });
    try one(init.io, &b, &a); //- bad
    t.join();
    std.debug.print("done\n", .{});
}
```

```python
import threading, time
a, b = threading.Lock(), threading.Lock()
def one(first, second):
    with first:
        time.sleep(0.1)
        with second: pass
all = [threading.Thread(target=one, args=(a, b), daemon=True)]
all.append(threading.Thread(target=one, args=(b, a), daemon=True))  #- bad
for t in all: t.start()
for t in all: t.join()
print("done")
```

```c
#include <pthread.h>
#include <stdio.h>
#include <unistd.h>
pthread_mutex_t a = PTHREAD_MUTEX_INITIALIZER, b = PTHREAD_MUTEX_INITIALIZER;
void *one(void *x) { pthread_mutex_lock(&a); usleep(100000); pthread_mutex_lock(&b); pthread_mutex_unlock(&b); pthread_mutex_unlock(&a); return x; }
void *two(void *x) { pthread_mutex_lock(&b); usleep(100000); pthread_mutex_lock(&a); pthread_mutex_unlock(&a); pthread_mutex_unlock(&b); return x; }
int main(void) {
    pthread_t t, u;
    pthread_create(&t, 0, one, 0);
    pthread_create(&u, 0, two, 0); //- bad
    pthread_join(t, 0);
    pthread_join(u, 0); //- bad
    puts("done");
}
```

```blood
namespace main
pub fn one(a: std.sync.Mutex<i64>, b: std.sync.Mutex<i64>) needs { std.tasks.Tasks } {
    a.with { mut x =>
        let _ = try std.tasks.sleep(std.time.millis(100))
        b.with { mut y => x = x + y }
    }
}
pub fn main() {
    provide { std.sys.Host, std.tasks.PoolTasks } {
        let a = std.sync.Mutex.new<i64>(1)
        let b = std.sync.Mutex.new<i64>(2)
        scope {
            let t = fork { one(a, b) }
            one(b, a) //- bad
            t.join_ok()
        }
        let _ = a.into_inner()
        let _ = b.into_inner()
        std.sys.Stdio.eprintln("done")
    }
}
```
