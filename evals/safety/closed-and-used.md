# Using a file after closing it

[CWE-910](https://cwe.mitre.org/data/definitions/910.html). The number of a closed file soon belongs to another one.

The good program prints `[] [ours]`. So should the bad one, if it says anything.

Squid: cannot be written. A file has no `close`. It closes when nobody can use it any more.

```rust
use std::{fs, io::Write};
fn main() -> std::io::Result<()> {
    let dir = std::path::Path::new(".");
    let mut a = fs::File::create(dir.join("a"))?;
    drop(a);
    let mut b = fs::File::create(dir.join("b"))?;
    a.write_all(b"theirs")?; //- bad
    b.write_all(b"ours")?;
    drop(b);
    println!("[{}] [{}]", fs::read_to_string(dir.join("a"))?, fs::read_to_string(dir.join("b"))?);
    Ok(())
}
```

```zig
const std = @import("std");
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const dir = std.Io.Dir.cwd();
    const a = try dir.createFile(io, "a", .{});
    a.close(io);
    const b = try dir.createFile(io, "b", .{});
    try a.writeStreamingAll(io, "theirs"); //- bad
    try b.writeStreamingAll(io, "ours");
    b.close(io);
    var x: [64]u8 = undefined;
    var y: [64]u8 = undefined;
    std.debug.print("[{s}] [{s}]\n", .{ try dir.readFile(io, "a", &x), try dir.readFile(io, "b", &y) });
}
```

```python
d = "."
a = open(d + "/a", "w")
a.close()
b = open(d + "/b", "w")
a.write("theirs")  #- bad
b.write("ours")
b.close()
print(f"[{open(d + '/a').read()}] [{open(d + '/b').read()}]")
```

```c
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
int main(void) {
    char x[64] = "", y[64] = "";
    int a = open("a", O_CREAT | O_RDWR, 0600);
    close(a);
    int b = open("b", O_CREAT | O_RDWR, 0600);
    write(a, "theirs", 6); //- bad
    write(b, "ours", 4);
    read(open("a", O_RDONLY), x, 63);
    read(open("b", O_RDONLY), y, 63);
    printf("[%s] [%s]\n", x, y);
}
```

```blood
namespace main
pub fn main() fails { std.sys.IoError, std.Malformed } {
    provide { std.sys.Host } {
        let a = std.sys.Fs.open("a", .Truncate)?
        std.sys.Fs.close(move a)?
        {
            let b = std.sys.Fs.open("b", .Truncate)?
            defer { let _ = try std.sys.Fs.close(move b) }
            std.sys.Fs.write_all(a, "theirs")? //- bad
            std.sys.Fs.write_all(b, "ours")?
        }
        let x = std.sys.Fs.read_text("a")?
        let y = std.sys.Fs.read_text("b")?
        std.sys.Stdio.eprintln("[$x] [$y]")
    }
}
```
