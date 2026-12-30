# A reference to something that ends with the function

[CWE-562](https://cwe.mitre.org/data/definitions/562.html).

The good program prints `42`. So should the bad one, if it says anything.

Squid: cannot be written. There are no references.

```rust
fn largest() -> &'static i64 { //- bad
    let x = 42; //- bad
    &x //- bad
} //- bad
//+ fn largest() -> Box<i64> { Box::new(42) }
fn main() { println!("{}", largest()); }
```

```zig
const std = @import("std");
fn largest() *const i64 { //- bad
    var x: i64 = 41; //- bad
    x += 1; //- bad
    return &x; //- bad
} //- bad
//+ fn largest() *const i64 { const s = struct { var x: i64 = 42; }; return &s.x; }
pub fn main() void {
    const p = largest();
    std.debug.print("{d}\n", .{p.*});
}
```

Python: cannot be written. Everything lives as long as it is referred to.

```c
#include <stdio.h>
#include <stdlib.h>
long *largest(void) { //- bad
    long x = 42; //- bad
    return &x; //- bad
} //- bad
//+ long *largest(void) { long *x = malloc(sizeof *x); *x = 42; return x; }
int main(void) { printf("%ld\n", *largest()); }
```

```blood
namespace main
pub fn largest() -> view str { //- bad
    let x = std.text.show(42i64) //- bad
    x //- bad
} //- bad
//+ pub fn largest() -> str { std.text.show(42i64) }
pub fn main() {
    provide { std.sys.Host } {
        std.sys.Stdio.eprintln(largest())
    }
}
```

C: Clang warns about returning a local address.
