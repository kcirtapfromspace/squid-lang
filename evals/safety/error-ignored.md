# An error that nobody looks at

[CWE-252](https://cwe.mitre.org/data/definitions/252.html). Saving a file into a folder that does not exist. The bad program says that it is saved.

The good program prints `not saved`. So should the bad one, if it says anything.

```squid
import "std/fs"
fn main() !io !fs !alloc {
    fs.write_text("/no/such/folder/a.txt", "x") //- bad
    print("saved") //- bad
    //+ match fs.write_text("/no/such/folder/a.txt", "x") {
    //+     .ok(_) => print("saved")
    //+     .err(_) => print("not saved")
    //+ }
}
```

```rust
use std::fs;
fn main() {
    fs::write("/no/such/folder/a.txt", "x"); //- bad
    println!("saved"); //- bad
    //+ match fs::write("/no/such/folder/a.txt", "x") {
    //+     Ok(_) => println!("saved"),
    //+     Err(_) => println!("not saved"),
    //+ }
}
```

```zig
const std = @import("std");
fn save() error{NoFolder}!void { return error.NoFolder; }
pub fn main() void {
    save(); //- bad
    std.debug.print("saved\n", .{}); //- bad
    //+ if (save()) |_| std.debug.print("saved\n", .{}) else |_| std.debug.print("not saved\n", .{});
}
```

```python
def main():
    open("/no/such/folder/a.txt", "w").write("x")  #- bad
    print("saved")  #- bad
    #+ try:
    #+     open("/no/such/folder/a.txt", "w").write("x")
    #+     print("saved")
    #+ except OSError: print("not saved")
main()
```

```c
#include <stdio.h>
#include <unistd.h>
#include <fcntl.h>
int main(void) {
    int f = open("/no/such/folder/a.txt", O_WRONLY | O_CREAT, 0600);
    write(f, "x", 1); //- bad
    puts("saved"); //- bad
    //+ puts(write(f, "x", 1) == 1 ? "saved" : "not saved");
}
```
