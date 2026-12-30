Public surface.

A record.
```squid
struct File {
    /// Byte count.
    size: i64 = 0
}
fn File.read(self) -> i64
enum Kind {
    text
    binary(i64)
}
fn read_text() -> str
    proved
const LIMIT: i64 = 4
trait Size {
    fn size(self) -> i64
}
```
