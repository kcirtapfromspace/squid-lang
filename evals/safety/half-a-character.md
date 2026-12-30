# Cutting a text in the middle of a character

[CWE-176](https://cwe.mitre.org/data/definitions/176.html).

The good program prints `é`.

```squid
fn main() !io !alloc {
    let s = "né"
    print(s[1..2]) //- bad
    //+ print(s[1..3])
}
```

```rust
fn main() {
    let s = String::from("né");
    println!("{}", &s[1..2]); //- bad
    //+ println!("{}", &s[1..3]);
}
```

```zig
const std = @import("std");
pub fn main() void {
    const s: []const u8 = "né";
    std.debug.print("{s}\n", .{s[1..2]}); //- bad
    //+ std.debug.print("{s}\n", .{s[1..3]});
}
```

Python: cannot be written. Its texts are lists of characters.

```c
#include <stdio.h>
int main(void) {
    const char *s = "né";
    printf("%.1s\n", s + 1); //- bad
    //+ printf("%.2s\n", s + 1);
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let s = "né"
        std.sys.Stdio.eprintln(s[1..2]) //- bad
        //+ std.sys.Stdio.eprintln(s[1..3])
    }
}
```
