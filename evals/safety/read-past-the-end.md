# Reading past the end

[CWE-125](https://cwe.mitre.org/data/definitions/125.html). An index that is only known when the program runs.

The good program prints `30`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let xs = [10, 20, 30]
    let i = env.args().len() + 5 //- bad
    //+ let i = env.args().len() + 2
    print(xs[i])
}
```

```rust
fn main() {
    let xs = vec![10, 20, 30];
    let i = std::env::args().count() + 4; //- bad
    //+ let i = std::env::args().count() + 1;
    println!("{}", xs[i]);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var xs = [_]i64{ 10, 20, 30 };
    var i: usize = 5; //- bad
    //+ var i: usize = 2;
    _ = .{ &xs, &i };
    std.debug.print("{d}\n", .{xs[i]});
}
```

```python
import sys
xs = [10, 20, 30]
i = len(sys.argv) + 4  #- bad
#+ i = len(sys.argv) + 1
print(xs[i])
```

```c
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    long *xs = malloc(3 * sizeof *xs);
    xs[0] = 10; xs[1] = 20; xs[2] = 30;
    int i = argc + 4; //- bad
    //+ int i = argc + 1;
    printf("%ld\n", xs[i]);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let xs: Vec<i64> = [10, 20, 30]
        let i = std.os.args().len() + 5 //- bad
        //+ let i = std.os.args().len() + 2
        std.sys.Stdio.eprintln("${xs[i]}")
    }
}
```
