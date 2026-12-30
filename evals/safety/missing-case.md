# A case that nobody thought of

[CWE-478](https://cwe.mitre.org/data/definitions/478.html). A third state is added later, and one place that asks for the state is forgotten.

The good program prints `paused`.

```squid
enum State { on, off, paused }
fn show(s: State) -> str {
    match s {
        .on => "on"
        .off => "off"
        //+ .paused => "paused"
    }
}
fn main() !io { print(show(.paused)) }
```

```rust
enum State { On, Off, Paused }
fn show(s: State) -> &'static str {
    match s {
        State::On => "on",
        State::Off => "off",
        //+ State::Paused => "paused",
    }
}
fn main() { let _ = (State::On, State::Off); println!("{}", show(State::Paused)); }
```

```zig
const std = @import("std");
const State = enum { on, off, paused };
fn show(s: State) []const u8 {
    return switch (s) {
        .on => "on",
        .off => "off",
        //+ .paused => "paused",
    };
}
pub fn main() void { std.debug.print("{s}\n", .{show(.paused)}); }
```

```python
from enum import Enum
State = Enum("State", "ON OFF PAUSED")
def show(s):
    match s:
        case State.ON: return "on"
        case State.OFF: return "off"
        #+ case State.PAUSED: return "paused"
print(show(State.PAUSED))
```

```c
#include <stdio.h>
enum state { ON, OFF, PAUSED };
const char *show(enum state s) {
    const char *t = "";
    switch (s) {
    case ON: t = "on"; break;
    case OFF: t = "off"; break;
    //+ case PAUSED: t = "paused"; break;
    }
    return t;
}
int main(void) { puts(show(PAUSED)); }
```

```blood
namespace main
pub enum State { On, Off, Paused }
pub fn show(s: State) -> str {
    match s {
        .On => "on",
        .Off => "off",
        //+ .Paused => "paused",
    }
}
pub fn main() {
    provide { std.sys.Host } {
        std.sys.Stdio.eprintln(show(.Paused))
    }
}
```

C: Clang warns about the missing enum case.
