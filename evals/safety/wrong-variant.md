# Reading one kind of value as another

[CWE-843](https://cwe.mitre.org/data/definitions/843.html). A value is a number or a text.

The good program prints `7`.

```squid
enum Value { number(i64), text(str) }
fn main() !io {
    let v = Value.text("abc") //- bad
    //+ let v = Value.number(7)
    let .number(n) = v //- bad
    //+ let .number(n) = v else { return }
    print(n)
}
```

```rust
enum Value { Number(i64), Text(String) }
fn main() {
    let v = Value::Text("abc".into()); //- bad
    //+ let v = Value::Number(7);
    let Value::Number(n) = v; //- bad
    //+ let Value::Number(n) = v else { return };
    println!("{}", n);
}
```

```zig
const std = @import("std");
const Value = union(enum) { number: i64, text: []const u8 };
pub fn main() void {
    var v = Value{ .text = "abc" }; //- bad
    //+ var v = Value{ .number = 7 };
    _ = &v;
    std.debug.print("{d}\n", .{v.number});
}
```

```python
v = "abc"  #- bad
#+ v = 3
print(v + 4)
```

```c
#include <stdio.h>
union value { long number; const char *text; };
int main(void) {
    union value v = {.text = "abc"}; //- bad
    //+ union value v = {.number = 7};
    printf("%ld\n", v.number);
}
```

```blood
namespace main
pub enum Value { Number(i64), Text(str) }
pub fn main() {
    provide { std.sys.Host } {
        let v = Value.Text("abc") //- bad
        //+ let v = Value.Number(7)
        let .Number(n) = v //- bad
        //+ let .Number(n) = v else { return }
        std.sys.Stdio.eprintln("$n")
    }
}
```
