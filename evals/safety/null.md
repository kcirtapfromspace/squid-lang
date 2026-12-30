# Nothing where something was expected

[CWE-476](https://cwe.mitre.org/data/definitions/476.html). A search without a result, used as if there were one.

The good program prints `7`.

```squid
import "std/env"
struct User { name: str, age: i64 }
fn find(users: Vec(User), name: str) !alloc -> Option(User) { users.find(|u| u.name == name) }
fn main() !io !proc !alloc {
    let users = [User { name: "ann", age: 7 }]
    let name = if env.args().len() == 0 { "bob" } else { "ann" } //- bad
    //+ let name = if env.args().len() == 0 { "ann" } else { "bob" }
    print(find(users, name).age) //- bad
    //+ if let .some(u) = find(users, name) { print(u.age) }
}
```

```rust
struct User { name: String, age: i64 }
fn find<'a>(users: &'a [User], name: &str) -> Option<&'a User> { users.iter().find(|u| u.name == name) }
fn main() {
    let users = vec![User { name: "ann".into(), age: 7 }];
    let name = if std::env::args().count() == 1 { "bob" } else { "ann" }; //- bad
    //+ let name = if std::env::args().count() == 1 { "ann" } else { "bob" };
    println!("{}", find(&users, name).age); //- bad
    //+ if let Some(u) = find(&users, name) { println!("{}", u.age) }
}
```

```zig
const std = @import("std");
const User = struct { name: []const u8, age: i64 };
fn find(users: []const User, name: []const u8) ?*const User {
    for (users) |*u| if (std.mem.eql(u8, u.name, name)) return u;
    return null;
}
pub fn main() void {
    const users = [_]User{.{ .name = "ann", .age = 7 }};
    std.debug.print("{d}\n", .{find(&users, "bob").age}); //- bad
    //+ if (find(&users, "ann")) |u| std.debug.print("{d}\n", .{u.age});
}
```

```python
import sys
class User:
    def __init__(self, name, age): self.name, self.age = name, age
def find(users, name): return next((u for u in users if u.name == name), None)
users = [User("ann", 7)]
print(find(users, "bob").age)  #- bad
#+ print(find(users, "ann").age)
```

```c
#include <stdio.h>
#include <string.h>
typedef struct { const char *name; long age; } User;
User *find(User *u, const char *name) { return strcmp(u->name, name) ? NULL : u; }
int main(void) {
    User users[1] = {{"ann", 7}};
    printf("%ld\n", find(users, "bob")->age); //- bad
    //+ printf("%ld\n", find(users, "ann")->age);
}
```

```blood
namespace main
pub struct User { name: str, age: i64 }
pub fn find(users: [User], name: str) -> Option<view User> {
    for u in users { if u.name == name { return .Some(u) } }
    .None
}
pub fn main() {
    provide { std.sys.Host } {
        let users = [User { name: "ann", age: 7 }]
        let u = find(users, "bob") //- bad
        std.sys.Stdio.eprintln("${u.age}") //- bad
        //+ if find(users, "ann") is .Some(u) { std.sys.Stdio.eprintln("${u.age}") }
    }
}
```
