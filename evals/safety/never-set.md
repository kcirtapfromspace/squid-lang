# A variable that was never set

[CWE-457](https://cwe.mitre.org/data/definitions/457.html).

The good program prints `0`.

Squid: cannot be written. `let` needs a value.

```rust
fn main() {
    let total: i64; //- bad
    //+ let total: i64 = 0;
    println!("{}", total);
}
```

```zig
const std = @import("std");
pub fn main() void {
    var total: i64 = undefined; //- bad
    //+ var total: i64 = 0;
    _ = &total;
    std.debug.print("{d}\n", .{total});
}
```

```python
def main():
    print(total)  #- bad
    total = 0
    #+ print(total)
main()
```

```c
#include <stdio.h>
int main(void) {
    long total; //- bad
    //+ long total = 0;
    printf("%ld\n", total);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let total: i64 //- bad
        //+ let total: i64 = 0
        std.sys.Stdio.eprintln("$total")
    }
}
```

C: Clang warns about the uninitialized variable.
