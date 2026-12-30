# An integer ID takes a trip through a double

[CWE-681](https://cwe.mitre.org/data/definitions/681.html). The bad program stores an ID in binary64 and converts back. Its two neighbours fit exactly.

The good program prints `9007199254740993`. So should the bad one, if it says anything.

```squid
fn main() !io {
    let id: i64 = 9007199254740993
    print(id.to_f64().to_i64()) //- bad
    //+ print(id)
}
```

```rust
fn main() {
    let id: i64 = 9007199254740993;
    println!("{}", id as f64 as i64); //- bad
    //+ println!("{id}");
}
```

```zig
const std = @import("std");
pub fn main() void {
    const id: i64 = 9007199254740993;
    const stored: f64 = @floatFromInt(id); //- bad
    const result: i64 = @intFromFloat(stored); //- bad
    //+ const result = id;
    std.debug.print("{d}\n", .{result});
}
```

```python
key = 9007199254740993
print(int(float(key)))  #- bad
#+ print(key)
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let id: i64 = 9007199254740993
        std.sys.Stdio.eprintln("${id.to_f64().to_i64()}") //- bad
        //+ std.sys.Stdio.eprintln("$id")
    }
}
```

```c
#include <stdio.h>
int main(void) {
    long long id = 9007199254740993LL;
    printf("%lld\n", (long long)(double)id); //- bad
    //+ printf("%lld\n", id);
}
```
