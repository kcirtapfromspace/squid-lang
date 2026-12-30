# Using what has been freed

[CWE-416](https://cwe.mitre.org/data/definitions/416.html).

The good program prints `40`. So should the bad one, if it says anything.

Squid: cannot be written. There is no `free`, and no reference that could outlive its value.

```rust
fn main() {
    let xs = vec![40, 50];
    let first = &xs[0];
    drop(xs); //- bad
    println!("{}", first);
}
```

```zig
const std = @import("std");
pub fn main() !void {
    const a = std.heap.smp_allocator;
    const xs = try a.alloc(i64, 2);
    xs[0] = 40;
    const first = &xs[0];
    a.free(xs); //- bad
    const ys = try a.alloc(i64, 2);
    ys[0] = 99;
    std.debug.print("{d}\n", .{first.*});
}
```

Python: cannot be written. Memory goes back when nothing refers to it.

```c
#include <stdio.h>
#include <stdlib.h>
int main(void) {
    long *xs = malloc(2 * sizeof *xs);
    xs[0] = 40;
    long *first = xs;
    free(xs); //- bad
    long *ys = malloc(2 * sizeof *ys);
    ys[0] = 99;
    printf("%ld\n", *first);
}
```

```blood
namespace main
pub fn consume(move xs: Vec<str>) {}
pub fn main() {
    provide { std.sys.Host } {
        let xs: Vec<str> = ["40", "50"]
        let first = xs[0]
        consume(move xs) //- bad
        std.sys.Stdio.eprintln(first)
    }
}
```

Zig: with `std.heap.DebugAllocator` it still printed 99 in ReleaseSafe and Debug.
