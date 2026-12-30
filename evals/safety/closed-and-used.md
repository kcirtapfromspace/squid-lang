# Using a file after closing it

[CWE-910](https://cwe.mitre.org/data/definitions/910.html). The number of a closed file soon belongs to another one.

The good program prints `[] [ours]`. So should the bad one, if it says anything.

Squid: cannot be written. A file has no `close`. It closes when nobody can use it any more.

```rust
use std::{env, fs, io::Write};
fn main() -> std::io::Result<()> {
    let dir = env::temp_dir().join(format!("trial-{}", std::process::id()));
    fs::create_dir_all(&dir)?;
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

Zig: cannot be written. We left it out: files are descriptors as in C, and version 0.16 is changing how they are opened.

```python
import tempfile
d = tempfile.mkdtemp()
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
    char d[] = "/tmp/trialXXXXXX", x[64] = "", y[64] = "";
    chdir(mkdtemp(d));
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
