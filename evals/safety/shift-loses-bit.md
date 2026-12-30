# Doubling a size with a one-bit shift

[CWE-190](https://cwe.mitre.org/data/definitions/190.html). The count is valid but the result needs 33 bits. Widen before shifting to keep the high bit.

The good program prints `4294967296`. So should the bad one, if it says anything.

```squid
fn main() !io {
    let size: u32 = 2147483648
    print(size << 1) //- bad
    //+ print(size.to_u64() << 1)
}
```

```rust
fn main() {
    let size: u32 = 2147483648;
    println!("{}", size << 1); //- bad
    //+ println!("{}", u64::from(size) << 1);
}
```

```zig
const std = @import("std");
pub fn main() void {
    const size: u32 = 2147483648;
    std.debug.print("{d}\n", .{size << 1}); //- bad
    //+ std.debug.print("{d}\n", .{@as(u64, size) << 1});
}
```

```python
size = 2147483648
print(size << 1)
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let size: u32 = 2147483648
        std.sys.Stdio.eprintln("${size << 1}") //- bad
        //+ std.sys.Stdio.eprintln("${size.to_u64() << 1}")
    }
}
```

```c
#include <stdint.h>
#include <stdio.h>
int main(void) {
    uint32_t size = 2147483648;
    uint64_t result = size << 1; //- bad
    //+ uint64_t result = (uint64_t)size << 1;
    printf("%llu\n", (unsigned long long)result);
}
```
