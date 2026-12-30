# A function that calls itself without end

[CWE-674](https://cwe.mitre.org/data/definitions/674.html).

The good program prints `0`.

```squid
fn down(n: i64) !alloc -> i64 {
    if n == 0 { 0 } else { [down(n - 1)][0] }
}
fn main() !io !alloc {
    print(down(-1)) //- bad
    //+ print(down(100))
}
```

```rust
fn down(n: i64) -> i64 {
    if n == 0 { 0 } else { std::hint::black_box(1 + down(n - 1)) - 1 }
}
fn main() {
    println!("{}", down(-1)); //- bad
    //+ println!("{}", down(100));
}
```

```zig
const std = @import("std");
fn down(n: i64) i64 {
    if (n == 0) return 0;
    var m = down(n - 1) + 1;
    std.mem.doNotOptimizeAway(&m);
    return m - 1;
}
pub fn main() void {
    std.debug.print("{d}\n", .{down(-1)}); //- bad
    //+ std.debug.print("{d}\n", .{down(100)});
}
```

```python
def down(n): return 0 if n == 0 else 1 + down(n - 1) - 1
print(down(-1))  #- bad
#+ print(down(100))
```

```c
#include <stdio.h>
long down(long n) { volatile long m; if (n == 0) return 0; m = down(n - 1) + 1; return m - 1; }
int main(void) {
    printf("%ld\n", down(-1)); //- bad
    //+ printf("%ld\n", down(100));
}
```
