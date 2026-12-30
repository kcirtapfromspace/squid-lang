# Changing a list while going through it

[CWE-1322](https://cwe.mitre.org/data/definitions/1322.html). Take the even numbers out of a list. The bad program does it in the loop itself.

The good program prints `[1, 3]`. So should the bad one, if it says anything.

```squid
fn main() !io !alloc !panic {
    let xs = [2, 4, 1, 3]
    for x in xs { //- bad
        if x % 2 == 0 { let _ = xs.remove(xs.index_of(x).unwrap()) } //- bad
    } //- bad
    //+ xs = xs.filter(|x| x % 2 != 0)
    print(xs)
}
```

```rust
fn main() {
    let mut xs = vec![2, 4, 1, 3];
    for x in &xs { //- bad
        if x % 2 == 0 { let i = xs.iter().position(|y| y == x).unwrap(); xs.remove(i); } //- bad
    } //- bad
    //+ xs.retain(|x| x % 2 != 0);
    println!("{:?}", xs);
}
```

```zig
const std = @import("std");
pub fn main() !void {
    const a = std.heap.smp_allocator;
    var xs: std.ArrayList(i64) = .empty;
    defer xs.deinit(a);
    try xs.appendSlice(a, &.{ 2, 4, 1, 3 });
    for (xs.items, 0..) |x, i| { //- bad
        if (@mod(x, 2) == 0) _ = xs.orderedRemove(i); //- bad
    } //- bad
    //+ var i: usize = 0;
    //+ while (i < xs.items.len) { if (@mod(xs.items[i], 2) == 0) _ = xs.orderedRemove(i) else i += 1; }
    std.debug.print("[", .{});
    for (xs.items, 0..) |x, k| std.debug.print("{s}{d}", .{ if (k > 0) ", " else "", x });
    std.debug.print("]\n", .{});
}
```

```python
xs = [2, 4, 1, 3]
for x in xs:  #- bad
    if x % 2 == 0: xs.remove(x)  #- bad
#+ xs = [x for x in xs if x % 2 != 0]
print(xs)
```

```c
#include <stdio.h>
#include <string.h>
int main(void) {
    int xs[] = {2, 4, 1, 3};
    size_t n = 4;
    for (size_t i = 0; i < n; i++) { //- bad
    //+ for (size_t i = 0; i < n;) {
        if (xs[i] % 2 == 0) {
            n--;
            memmove(xs + i, xs + i + 1, (n - i) * sizeof *xs);
        }
        //+ else i++;
    }
    printf("[");
    for (size_t i = 0; i < n; i++) printf("%s%d", i ? ", " : "", xs[i]);
    puts("]");
}
```

```blood
namespace main
pub fn main() fails { std.NotFound } {
    provide { std.sys.Host } {
        let xs: Vec<i64> = [2, 4, 1, 3]
        for x in xs { //- bad
            if x % 2 == 0 { let i = xs.index_of(x)?; let _ = xs.remove(i)? } //- bad
        } //- bad
        //+ xs.retain(|x| x % 2 != 0)
        std.sys.Stdio.eprintln("$xs")
    }
}
```
