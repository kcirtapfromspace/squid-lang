# A sum that does not fit

[CWE-190](https://cwe.mitre.org/data/definitions/190.html). The size of a picture, worked out in 32 bits.

The good program prints `4000000`. The bad one, if it says anything, should say `4000000000`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let wide = (env.args().len() + 50000).to_i32() //- bad
    let high: i32 = 80000 //- bad
    //+ let wide = (env.args().len() + 2000).to_i32()
    //+ let high: i32 = 2000
    print(wide * high)
}
```

```rust
fn main() {
    let wide = std::env::args().count() as i32 + 49999; //- bad
    let high: i32 = 80000; //- bad
    //+ let wide = std::env::args().count() as i32 + 1999;
    //+ let high: i32 = 2000;
    println!("{}", wide * high);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var wide: i32 = 50000; //- bad
    var high: i32 = 80000; //- bad
    //+ var wide: i32 = 2000;
    //+ var high: i32 = 2000;
    _ = .{ &wide, &high };
    std.debug.print("{d}\n", .{wide * high});
}
```

```python
wide, high = 50000, 80000  #- bad
#+ wide, high = 2000, 2000
print(wide * high)
```

```c
#include <stdio.h>
int main(int argc, char **argv) {
    int wide = argc + 49999, high = 80000; //- bad
    //+ int wide = argc + 1999, high = 2000;
    printf("%d\n", wide * high);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let wide = (std.os.args().len() + 50000).to_i32() //- bad
        let high: i32 = 80000 //- bad
        //+ let wide = (std.os.args().len() + 2000).to_i32()
        //+ let high: i32 = 2000
        std.sys.Stdio.eprintln("${wide * high}")
    }
}
```

Rust: with `-C overflow-checks=yes` it stops.
