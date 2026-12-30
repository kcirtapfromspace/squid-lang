# A number that loses its upper part

[CWE-197](https://cwe.mitre.org/data/definitions/197.html).

The good program prints `200`. The bad one, if it says anything, should say `300`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let n = env.args().len() + 300 //- bad
    //+ let n = env.args().len() + 200
    print(n.to_u8())
}
```

```rust
fn main() {
    let n = std::env::args().count() + 299; //- bad
    //+ let n = std::env::args().count() + 199;
    println!("{}", n as u8);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var n: i64 = 300; //- bad
    //+ var n: i64 = 200;
    _ = &n;
    const b: u8 = @intCast(n);
    std.debug.print("{d}\n", .{b});
}
```

```python
n = 300  #- bad
#+ n = 200
print(bytes([n])[0])
```

```c
#include <stdio.h>
int main(int argc, char **argv) {
    int n = argc + 299; //- bad
    //+ int n = argc + 199;
    unsigned char b = n;
    printf("%d\n", b);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let n = std.os.args().len() + 300 //- bad
        //+ let n = std.os.args().len() + 200
        std.sys.Stdio.eprintln("${n.to_u8()}")
    }
}
```
