# Text from outside as a format

[CWE-134](https://cwe.mitre.org/data/definitions/134.html). A name that is really a format: it reaches what the program did not mean to show.

The good program prints `hello {u.secret} %lx`. So should the bad one, if it says anything.

Squid: cannot be written. Only a literal in the source has `${...}`.

Rust: cannot be written. A format has to be a literal in the source.

Zig: cannot be written. A format has to be known when compiling.

```python
class User: secret = "s3cret"
name = "{u.secret} %lx"
print(("hello " + name).format(u=User))  #- bad
#+ print("hello {}".format(name))
```

```c
#include <stdio.h>
int main(void) {
    const char *name = "{u.secret} %lx";
    printf("hello "); printf(name); puts(""); //- bad
    //+ printf("hello %s\n", name);
}
```

Blood: cannot be written. Interpolation is parsed in source literals.

C: Clang warns about the nonliteral format string.
