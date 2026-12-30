# Shifting by more bits than there are

[CWE-1335](https://cwe.mitre.org/data/definitions/1335.html).

The good program prints `256`. The bad one, if it says anything, should say `0`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let n = env.args().len() + 40 //- bad
    //+ let n = env.args().len() + 8
    let one: i32 = 1
    print(one << n.to_u32())
}
```

```rust
fn main() {
    let n = std::env::args().count() + 39; //- bad
    //+ let n = std::env::args().count() + 7;
    println!("{}", 1i32 << n);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var n: u32 = 40; //- bad
    //+ var n: u32 = 8;
    _ = &n;
    std.debug.print("{d}\n", .{@as(i32, 1) << @intCast(n)});
}
```

Python: cannot be written. Whole numbers have no size.

```c
#include <stdio.h>
int main(int argc, char **argv) {
    int n = argc + 39; //- bad
    //+ int n = argc + 7;
    printf("%d\n", 1 << n);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let n = std.os.args().len() + 40 //- bad
        //+ let n = std.os.args().len() + 8
        let one: i32 = 1
        std.sys.Stdio.eprintln("${one << n.to_i32()}")
    }
}
```

Rust: with `-C overflow-checks=yes` it stops.
