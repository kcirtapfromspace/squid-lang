# A change through one name shows under another

[CWE-471](https://cwe.mitre.org/data/definitions/471.html). A function gets a list and sorts it to find the middle. Its caller did not expect that.

The good program prints `[3, 1, 2] 2`. So should the bad one, if it says anything.

```squid
fn middle(xs: Vec(i64)) !alloc -> i64 {
    let ys = xs
    ys.sort()
    ys[ys.len() / 2]
}
fn main() !io !alloc {
    let xs = [3, 1, 2]
    let m = middle(xs)
    print("${xs} ${m}")
}
```

```rust
fn middle(xs: &[i64]) -> i64 {
    let ys = xs; //- bad
    //+ let mut ys = xs.to_vec();
    ys.sort();
    ys[ys.len() / 2]
}
fn main() {
    let xs = vec![3, 1, 2];
    let m = middle(&xs);
    println!("{:?} {}", xs, m);
}
```

```zig
const std = @import("std");
fn middle(xs: []i64) i64 {
    const ys = xs; //- bad
    //+ var copy: [3]i64 = undefined;
    //+ @memcpy(&copy, xs);
    //+ const ys = copy[0..];
    std.mem.sort(i64, ys, {}, std.sort.asc(i64));
    return ys[ys.len / 2];
}
pub fn main() void {
    var xs = [_]i64{ 3, 1, 2 };
    const m = middle(&xs);
    std.debug.print("[{d}, {d}, {d}] {d}\n", .{ xs[0], xs[1], xs[2], m });
}
```

```python
def middle(xs):
    ys = xs  #- bad
    #+ ys = list(xs)
    ys.sort()
    return ys[len(ys) // 2]
xs = [3, 1, 2]
m = middle(xs)
print(xs, m)
```

```c
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int up(const void *a, const void *b) { return *(int *)a - *(int *)b; }
int middle(int *xs, int n) {
    int *ys = xs; //- bad
    //+ int *ys = malloc(n * sizeof *ys); memcpy(ys, xs, n * sizeof *ys);
    qsort(ys, n, sizeof *ys, up);
    int result = ys[n / 2];
    //+ free(ys);
    return result;
}
int main(void) {
    int xs[] = {3, 1, 2};
    int m = middle(xs, 3);
    printf("[%d, %d, %d] %d\n", xs[0], xs[1], xs[2], m);
}
```

```blood
namespace main
pub fn middle(xs: Vec<i64>) -> i64 {
    let ys = xs //- bad
    //+ let ys = xs.clone()
    ys.sort()
    ys[ys.len() / 2]
}
pub fn main() {
    provide { std.sys.Host } {
        let xs: Vec<i64> = [3, 1, 2]
        let m = middle(xs)
        std.sys.Stdio.eprintln("[${xs[0]}, ${xs[1]}, ${xs[2]}] $m")
    }
}
```
