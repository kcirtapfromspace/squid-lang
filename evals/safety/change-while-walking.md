# Changing a list while going through it

[CWE-1322](https://cwe.mitre.org/data/definitions/1322.html). Take the even numbers out of a list. The bad program does it in the loop itself.

The good program prints `[1, 3]`. So should the bad one, if it says anything.

```squid
fn main() !io !alloc {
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
    const a = std.heap.page_allocator;
    var xs: std.ArrayList(i64) = .empty;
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

C: cannot be written. There are no lists in the language; with arrays it is a case of reading past the end.
