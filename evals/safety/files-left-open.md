# Files that are never closed

[CWE-772](https://cwe.mitre.org/data/definitions/772.html). 20,000 files are opened in a loop, one after the other.

The good program prints `20000`. So should the bad one, if it says anything.

```squid
import "std/fs"
fn main() !io !fs !alloc -> Result(unit) {
    let n = 0
    for _ in 0..20000 {
        let f = fs.open("/etc/hosts")?
        n += 1
        let _ = f.read_line()?
    }
    print(n)
    .ok
}
```

```rust
fn main() -> std::io::Result<()> {
    let mut n = 0;
    for _ in 0..20000 {
        let _f = std::fs::File::open("/etc/hosts")?;
        n += 1;
        //+ drop(_f);
    }
    println!("{}", n);
    Ok(())
}
```

Zig: cannot be written. We left it out, as the one before.

```python
n = 0
for _ in range(20000):
    f = open("/etc/hosts")
    n += 1
    #+ f.close()
print(n)
```

```c
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
int main(void) {
    int n = 0;
    for (int i = 0; i < 20000; i++) {
        int f = open("/etc/hosts", O_RDONLY);
        if (f >= 0) n++;
        //+ close(f);
    }
    printf("%d\n", n);
}
```
