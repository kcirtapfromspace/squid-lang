# A function that calls itself without end

[CWE-674](https://cwe.mitre.org/data/definitions/674.html).

The good program prints `0`.

```squid
fn down(n: i64) !alloc -> i64 {
    if n == 0 { 0 } else { down(n - 1) % 7 }
}
fn main() !io !alloc {
    print(down(-1)) //- bad
    //+ print(down(100))
}
```

```rust
fn down(n: i64) -> i64 {
    if n == 0 { 0 } else { down(n - 1) % 7 }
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
    return @rem(down(n - 1), 7);
}
pub fn main() void {
    std.debug.print("{d}\n", .{down(-1)}); //- bad
    //+ std.debug.print("{d}\n", .{down(100)});
}
```

```python
def down(n): return 0 if n == 0 else down(n - 1) % 7
print(down(-1))  #- bad
#+ print(down(100))
```

```c
#include <stdio.h>
long down(long n) { if (n == 0) return 0; return down(n - 1) % 7; }
int main(void) {
    printf("%ld\n", down(-1)); //- bad
    //+ printf("%ld\n", down(100));
}
```

```blood
namespace main
pub fn down(n: i64) -> i64 {
    if n == 0 { 0 } else { down(n - 1) % 7 }
}
pub fn main() {
    provide { std.sys.Host } {
        std.sys.Stdio.eprintln("${down(-1)}") //- bad
        //+ std.sys.Stdio.eprintln("${down(100)}")
    }
}
```

Rust: with `-C overflow-checks=yes` it stops.
