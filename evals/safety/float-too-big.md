# A float that no whole number can hold

[CWE-681](https://cwe.mitre.org/data/definitions/681.html).

The good program prints `1000`.

```squid
fn main() !io !alloc {
    let x = "1e30".to_f64() ?? 0.0 //- bad
    //+ let x = "1e3".to_f64() ?? 0.0
    print(x.to_i64())
}
```

```rust
fn main() {
    let x: f64 = "1e30".parse().unwrap(); //- bad
    //+ let x: f64 = "1e3".parse().unwrap();
    println!("{}", x as i64);
}
```

```zig
const std = @import("std");
pub fn main() !void {
    const x = try std.fmt.parseFloat(f64, "1e30"); //- bad
    //+ const x = try std.fmt.parseFloat(f64, "1e3");
    const n: i64 = @intFromFloat(x);
    std.debug.print("{d}\n", .{n});
}
```

```python
x = float("inf")  #- bad
#+ x = float("1e3")
print(int(x))
```

```c
#include <stdio.h>
#include <stdlib.h>
int main(void) {
    double x = atof("1e30"); //- bad
    //+ double x = atof("1e3");
    printf("%ld\n", (long)x);
}
```
