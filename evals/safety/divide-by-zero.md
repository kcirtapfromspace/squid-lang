# Dividing by zero

[CWE-369](https://cwe.mitre.org/data/definitions/369.html).

The good program prints `5`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let n = env.args().len() //- bad
    //+ let n = env.args().len() + 2
    print(10 / n)
}
```

```rust
fn main() {
    let n = std::env::args().count() as i64 - 1; //- bad
    //+ let n = std::env::args().count() as i64 + 1;
    println!("{}", 10 / n);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var n: i64 = 0; //- bad
    //+ var n: i64 = 2;
    _ = &n;
    std.debug.print("{d}\n", .{@divTrunc(@as(i64, 10), n)});
}
```

```python
n = 0  #- bad
#+ n = 2
print(10 // n)
```

```c
#include <stdio.h>
int main(int argc, char **argv) {
    int n = argc - 1; //- bad
    //+ int n = argc + 1;
    printf("%d\n", 10 / n);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let n = std.os.args().len() //- bad
        //+ let n = std.os.args().len() + 2
        std.sys.Stdio.eprintln("${10 / n}")
    }
}
```
