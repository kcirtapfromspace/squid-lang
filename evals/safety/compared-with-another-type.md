# Comparing things that can never be equal

[CWE-1024](https://cwe.mitre.org/data/definitions/1024.html). The number 1 and the text "1".

The good program prints `same`.

```squid
import "std/env"
fn main() !io !proc !alloc {
    let id = env.args().len() + 1
    print(if id == "1" { "same" } else { "different" }) //- bad
    //+ print(if id == 1 { "same" } else { "different" })
}
```

```rust
fn main() {
    let id = std::env::args().count();
    println!("{}", if id == "1" { "same" } else { "different" }); //- bad
    //+ println!("{}", if id == 1 { "same" } else { "different" });
}
```

```zig
const std = @import("std");
pub fn main() void {
    var id: i64 = 1;
    _ = &id;
    std.debug.print("{s}\n", .{if (id == "1") "same" else "different"}); //- bad
    //+ std.debug.print("{s}\n", .{if (id == 1) "same" else "different"});
}
```

```python
id = 1
print("same" if id == "1" else "different")  #- bad
#+ print("same" if id == 1 else "different")
```

```c
#include <stdio.h>
int main(int argc, char **argv) {
    int id = argc;
    puts(id == "1" ? "same" : "different"); //- bad
    //+ puts(id == 1 ? "same" : "different");
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        let id = std.os.args().len() + 1
        let same = id == "1" //- bad
        //+ let same = id == 1
        std.sys.Stdio.eprintln(if same { "same" } else { "different" })
    }
}
```

C: Clang warns about comparing an integer with a pointer.
