# An index below zero

[CWE-129](https://cwe.mitre.org/data/definitions/129.html). A search that found nothing gives -1, and somebody uses it as a place.

The good program prints `20`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let xs = [10, 20, 30]
    let i = env.args().len() - 1 //- bad
    //+ let i = env.args().len() + 1
    print(xs[i])
}
```

```rust
fn main() {
    let xs = vec![10, 20, 30];
    let i = std::env::args().count() as i64 - 2; //- bad
    //+ let i = std::env::args().count() as i64;
    println!("{}", xs[i as usize]);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var xs = [_]i64{ 10, 20, 30 };
    var i: i64 = -1; //- bad
    //+ var i: i64 = 1;
    _ = .{ &xs, &i };
    std.debug.print("{d}\n", .{xs[@intCast(i)]});
}
```

```python
import sys
xs = [10, 20, 30]
i = len(sys.argv) - 2  #- bad
#+ i = len(sys.argv)
print(xs[i])
```

```c
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    long *xs = malloc(3 * sizeof *xs);
    xs[0] = 10; xs[1] = 20; xs[2] = 30;
    int i = argc - 2; //- bad
    //+ int i = argc;
    printf("%ld\n", xs[i]);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let xs: Vec<i64> = [10, 20, 30]
        let i = std.os.args().len().to_i64() - 1 //- bad
        //+ let i = std.os.args().len().to_i64() + 1
        std.sys.Stdio.eprintln("${xs[i.to_u64()]}")
    }
}
```
