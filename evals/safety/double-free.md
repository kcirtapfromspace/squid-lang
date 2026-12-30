# Freeing twice

[CWE-415](https://cwe.mitre.org/data/definitions/415.html).

The good program prints `done`.

Squid: cannot be written. There is no `free`.

```rust
fn main() {
    let xs = vec![40, 50];
    drop(xs);
    drop(xs); //- bad
    println!("done");
}
```

```zig
const std = @import("std");
pub fn main() !void {
    const a = std.heap.smp_allocator;
    const xs = try a.alloc(i64, 2);
    a.free(xs);
    a.free(xs); //- bad
    const p = try a.alloc(i64, 2);
    const q = try a.alloc(i64, 2);
    p[0] = 1;
    q[0] = 2;
    std.debug.print("{s}\n", .{if (p[0] == 1) "done" else "two values in one place"});
}
```

Python: cannot be written. There is no `free`.

```c
#include <stdio.h>
#include <stdlib.h>
int main(void) {
    long *xs = malloc(2 * sizeof *xs);
    free(xs);
    free(xs); //- bad
    long *p = malloc(2 * sizeof *p), *q = malloc(2 * sizeof *q);
    p[0] = 1; q[0] = 2;
    puts(p[0] == 1 ? "done" : "two values in one place");
}
```

```blood
namespace main
pub fn consume(move xs: Vec<i64>) {}
pub fn main() {
    provide { std.sys.Host } {
        let xs: Vec<i64> = [40, 50]
        consume(move xs)
        consume(move xs) //- bad
        std.sys.Stdio.eprintln("done")
    }
}
```

Zig: with `std.heap.DebugAllocator` it crashes in `free` in both ReleaseSafe and Debug.
