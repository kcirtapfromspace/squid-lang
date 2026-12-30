# A length that goes below zero

[CWE-191](https://cwe.mitre.org/data/definitions/191.html).

The good program prints `2`. The bad one, if it says anything, should say `-1`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let have: u64 = 3
    let took = (env.args().len() + 4).to_u64() //- bad
    //+ let took = (env.args().len() + 1).to_u64()
    print(have - took)
}
```

```rust
fn main() {
    let have: usize = 3;
    let took = std::env::args().count() + 3; //- bad
    //+ let took = std::env::args().count();
    println!("{}", have - took);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var have: usize = 3;
    var took: usize = 4; //- bad
    //+ var took: usize = 1;
    _ = .{ &have, &took };
    std.debug.print("{d}\n", .{have - took});
}
```

```python
have = 3
took = 4  #- bad
#+ took = 1
print(have - took)
```

```c
#include <stdio.h>
int main(int argc, char **argv) {
    size_t have = 3;
    size_t took = argc + 3; //- bad
    //+ size_t took = argc;
    printf("%zu\n", have - took);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let have: u64 = 3
        let took = std.os.args().len() + 4 //- bad
        //+ let took = std.os.args().len() + 1
        std.sys.Stdio.eprintln("${have - took}")
    }
}
```

Rust: with `-C overflow-checks=yes` it stops.
