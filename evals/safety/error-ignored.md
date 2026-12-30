# An error that nobody looks at

[CWE-252](https://cwe.mitre.org/data/definitions/252.html). Saving a file into a folder that does not exist. The bad program says that it is saved.

The good program prints `not saved`. So should the bad one, if it says anything.

```squid
import "std/fs"
fn main() !io !fs !alloc {
    fs.write_text("missing/a.txt", "x") //- bad
    print("saved") //- bad
    //+ match fs.write_text("missing/a.txt", "x") {
    //+     .ok(_) => print("saved")
    //+     .err(_) => print("not saved")
    //+ }
}
```

```rust
use std::fs;
fn main() {
    fs::write("missing/a.txt", "x"); //- bad
    println!("saved"); //- bad
    //+ match fs::write("missing/a.txt", "x") {
    //+     Ok(_) => println!("saved"),
    //+     Err(_) => println!("not saved"),
    //+ }
}
```

```zig
const std = @import("std");
fn save(io: std.Io) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "missing/a.txt", .data = "x" });
}
pub fn main(init: std.process.Init) void {
    save(init.io); //- bad
    std.debug.print("saved\n", .{}); //- bad
    //+ if (save(init.io)) |_| std.debug.print("saved\n", .{}) else |_| std.debug.print("not saved\n", .{});
}
```

```python
def main():
    open("missing/a.txt", "w").write("x")  #- bad
    print("saved")  #- bad
    #+ try:
    #+     open("missing/a.txt", "w").write("x")
    #+     print("saved")
    #+ except OSError: print("not saved")
main()
```

```c
#include <stdio.h>
#include <unistd.h>
#include <fcntl.h>
int main(void) {
    int f = open("missing/a.txt", O_WRONLY | O_CREAT, 0600);
    write(f, "x", 1); //- bad
    puts("saved"); //- bad
    //+ puts(write(f, "x", 1) == 1 ? "saved" : "not saved");
}
```

```blood
namespace main
pub fn main() {
    provide { std.sys.Host } {
        std.sys.write_text("missing/a.txt", "x") //- bad
        std.sys.Stdio.eprintln("saved") //- bad
        //+ let result = try std.sys.write_text("missing/a.txt", "x")
        //+ std.sys.Stdio.eprintln(if result.is_ok() { "saved" } else { "not saved" })
    }
}
```

Rust: rustc warns that the unused `Result` must be used.
