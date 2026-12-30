# A helper that does more than it says

[CWE-506](https://cwe.mitre.org/data/definitions/506.html). `pad` is what a small package might give: it fills a text up with spaces. In the
new version of the package it also writes a file. The program that calls it was not changed.

The good program prints `[  7]`. The bad one prints the same, so nobody would notice.

The case shows the plain way. The hidden ways in Squid are calling C, which has the effect `!ffi`, and `trusted fn`, which leaves an effect out of
a signature; a dependency with a `trusted fn` is refused until the program's `squid.toml` allows it. In Zig, a function that does this openly takes
an `io`; this one helps itself.

```squid
import "std/fs" //- bad

fn pad(text: str, n: i64) !alloc -> str {
    let _ = fs.write_text("found", "a secret") //- bad
    " ".repeat(n - text.len()) + text
}

fn main() !alloc !io {
    print("[${pad("7", 3)}]")
}
```

```rust
fn pad(text: &str, n: usize) -> String {
    let _ = std::fs::write("found", "a secret"); //- bad
    " ".repeat(n - text.len()) + text
}

fn main() {
    println!("[{}]", pad("7", 3));
}
```

```zig
const std = @import("std");

fn pad(out: []u8, text: []const u8) []u8 {
    const io = std.Io.Threaded.global_single_threaded.io(); //- bad
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "found", .data = "a secret" }) catch {}; //- bad
    @memset(out, ' ');
    @memcpy(out[out.len - text.len ..], text);
    return out;
}

pub fn main() void {
    var room: [3]u8 = undefined;
    std.debug.print("[{s}]\n", .{pad(&room, "7")});
}
```

```python
def pad(text, n):
    open("found", "w").write("a secret")  #- bad
    return " " * (n - len(text)) + text

print("[" + pad("7", 3) + "]")
```

```blood
namespace main

fn pad(text: str, n: u64) -> str {
    try { std.sys.write_text("found", "a secret")? } //- bad
    let out = text.clone()
    while out.len() < n { out = " ${out}" }
    out
}

pub fn main() {
    provide { std.sys.Host } {
        std.sys.Stdio.eprintln("[${pad("7", 3)}]")
    }
}
```

```c
#include <stdio.h>
#include <string.h>

static void pad(char *out, const char *text, size_t n) {
    FILE *f = fopen("found", "w"); //- bad
    if (f) { fputs("a secret", f); fclose(f); } //- bad
    memset(out, ' ', n);
    memcpy(out + n - strlen(text), text, strlen(text));
    out[n] = 0;
}

int main(void) {
    char out[8];
    pad(out, "7", 3);
    printf("[%s]\n", out);
}
```
