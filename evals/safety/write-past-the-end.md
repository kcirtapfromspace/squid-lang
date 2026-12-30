# Writing past the end

[CWE-787](https://cwe.mitre.org/data/definitions/787.html). First in the list of the most dangerous mistakes for years.

The good program prints `30 7`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let xs = [10, 20, 30, 40]
    let i = env.args().len() + 40 //- bad
    //+ let i = env.args().len() + 3
    xs[i] = 7
    print("${xs[2]} ${xs[3]}")
}
```

```rust
fn main() {
    let mut xs = vec![10, 20, 30, 40];
    let i = std::env::args().count() + 39; //- bad
    //+ let i = std::env::args().count() + 2;
    xs[i] = 7;
    println!("{} {}", xs[2], xs[3]);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var xs = [_]i64{ 10, 20, 30, 40 };
    var i: usize = 40; //- bad
    //+ var i: usize = 3;
    _ = &i;
    xs[i] = 7;
    std.debug.print("{d} {d}\n", .{ xs[2], xs[3] });
}
```

```python
import sys
xs = [10, 20, 30, 40]
i = len(sys.argv) + 39  #- bad
#+ i = len(sys.argv) + 2
xs[i] = 7
print(xs[2], xs[3])
```

```c
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    long *xs = malloc(4 * sizeof *xs);
    xs[0] = 10; xs[1] = 20; xs[2] = 30; xs[3] = 40;
    int i = argc + 39; //- bad
    //+ int i = argc + 2;
    xs[i] = 7;
    printf("%ld %ld\n", xs[2], xs[3]);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let xs: Vec<i64> = [10, 20, 30, 40]
        let i = std.os.args().len() + 40 //- bad
        //+ let i = std.os.args().len() + 3
        xs[i] = 7
        std.sys.Stdio.eprintln("${xs[2]} ${xs[3]}")
    }
}
```
