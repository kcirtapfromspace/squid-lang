# Types

Squid organizes data with structs for named fields and enums for alternatives. Both work with `match`, both can be
generic, and neither has null or hidden inheritance.

## Structs

A struct groups named fields. Fields can be separated by newlines or commas, and any field can carry a default value
whose expression uses at most `!alloc`. When local variables share the field names, `Order { id, item }` fills them in
without repeating `id: id`.

```squid
struct Order {
    id: i64
    item: str
    qty: i64 = 1
    paid: bool = false
}

fn main() !io {
    let id = 104
    let item = "gasket"
    let first = Order { id, item }
    let second = Order { id: 105, item: "valve", qty: 4 }
    second.paid = true
    print(first)
    print(second)
}
```

```output
Order { id: 104, item: "gasket", qty: 1, paid: false }
Order { id: 105, item: "valve", qty: 4, paid: true }
```

Squid has no tuples. When a function returns two or three pieces of data, define a small struct so every piece has a
name.

## Enums and match

An enum lists fixed variants, each with zero or more unnamed values attached. Write `Severity.high(503)` when the type
is not yet known, or `.high(503)` wherever the surrounding type already names `Severity`.

`match` inspects a value and produces a result. Patterns can nest structs, enums and `Option` values, join cases with
`|`, ignore fields with `..` or `_`, and refine a branch with an `if` guard. A multi-statement arm uses a block
`{ ... }`, and a short `match` can sit on one line with commas between arms. Names bound by a pattern are read-only.

```squid
enum Severity { low, high(i64) }

struct Ticket {
    title: str
    level: Option(Severity)
}

fn route(ticket: Ticket) !alloc -> str {
    match ticket {
        Ticket { level: .some(.high(code)), title } if code >= 500 => "page: ${title} (${code})"
        Ticket { level: .some(.high(_)) | .some(.low), title } => "queue: ${title}"
        Ticket { level: .none, title } => "triage: ${title}"
    }
}

fn main() !io !alloc {
    let list = [
        Ticket { title: "db down", level: .some(.high(503)) },
        Ticket { title: "slow search", level: .some(.high(429)) },
        Ticket { title: "typo", level: .none },
    ]
    for ticket in list {
        print(route(ticket))
    }
}
```

```output
page: db down (503)
queue: slow search
triage: typo
```

Every `match` must cover all possible values. If a variant is missing, the compiler names it and refuses to compile:

```squid
// error
enum Status { pending, shipped, cancelled }

fn label(s: Status) -> str {
    match s {
        .pending => "waiting"
        .shipped => "on the way"
    }
}

fn main() !io {
    print(label(.pending))
}
```

```output
main.sq:5:5: error: `.cancelled` is not covered; add an arm for it, or `_ => ...` [PAT_NOT_EXHAUSTIVE]
    5 |     match s {
      |     ^^^^^
1 error
```

## Taking lists apart

Patterns also destructure `Vec` values by length and position. Use `..` to match zero or more elements anywhere inside
the list pattern, or use `let [...] = ... else { ... }` when a list must have an exact shape:

```squid
fn dispatch(path: str) !alloc -> str {
    match path.split("/") {
        ["", "orders", id] => "order ${id}"
        ["", "assets", .., file] => "asset ${file}"
        _ => "not found"
    }
}

fn main() !io !alloc {
    for path in ["/orders/42", "/assets/img/logo.png", "/about"] {
        print(dispatch(path))
    }
    let [host, port] = "127.0.0.1:8080".split(":") else { return }
    print("${host} on ${port}")
}
```

```output
order 42
asset logo.png
not found
127.0.0.1 on 8080
```

## Arrays of a fixed size

When a type always holds the same number of things, write `[T; N]`. `N` is a number from 0 to 65,536 or the name of a
constant. That constant has to be made of whole numbers and other constants, such as `const CELLS = SIZE * SIZE`.

```squid
const SIZE = 3

struct Board { rows: [[str; SIZE]; SIZE] }

fn Board.play(mut self: Board, row: i64, col: i64, mark: str) { self.rows[row][col] = mark }

fn Board.winner(self: Board) -> Option(str) {
    for row in self.rows {
        let [a, b, c] = row
        if a != "" && a == b && b == c { return .some(a) }
    }
    .none
}

fn main() !io !alloc {
    let board = Board { rows: [[""; SIZE]; SIZE] }
    let empty = board
    for col in 0..SIZE { board.play(1, col, "x") }
    print(board.rows[1])
    print("${board.winner()} ${empty.winner()} ${board.rows.len()}")
}
```

```output
["x", "x", "x"]
.some("x") .none 3
```

`[x; 3]` is three times the same value. `[a, b, c]` is an array where the type says so, as in
`let p: [f64; 3] = [1.0, 0.0, 0.0]`, and a `Vec` everywhere else. The number of elements belongs to the type, so
`let [a, b, c] = row` needs no `else`, and `row[3]` or `row[SIZE]` is an error of the compiler. An index that only the
running program knows is checked there.

The elements lie in the value itself. An array needs no memory of its own, so writing to it is no `!alloc`, and a copy
of it copies all of them. It cannot grow. It has `len()`, `for`, patterns, `==` and printing, and can be the key of a
map if its elements can. `to_vec()` gives a `Vec` for everything else. A value with an array in it has 65,536 bytes at
most (what an enum holds; its tag comes on top), so that the stack has room for it. What is larger, or has a length that
only the running program knows, is a `Vec`.

## Option

A missing value is represented by `Option(T)`, an enum in `std/core` with `.some(T)` and `.none`. Because `Option` is
a regular enum, `match` handles it directly. For common cases, `?` returns `.none` from the enclosing function, `??`
supplies a fallback, `if let` matches with an optional `&&` guard, and `let ... else` exits when `.none` arrives:

```squid
fn read_int(cfg: HashMap(str, str), key: str) -> Option(i64) { cfg.get(key)?.to_i64() }

fn main() !io !alloc {
    let cfg: HashMap(str, str) = HashMap.new()
    cfg["port"] = "8080"
    cfg["workers"] = "4"
    let port = read_int(cfg, "port") ?? 80
    let backup = read_int(cfg, "backup") ?? 80
    print("port ${port}, backup ${backup}")
    if let .some(n) = read_int(cfg, "workers") && n > 1 {
        print("${n} workers")
    }
    let .some(host) = cfg.get("host") else {
        print("host: default")
        return
    }
    print("host: ${host}")
}
```

```output
port 8080, backup 80
4 workers
host: default
```

## Generic and recursive types

Structs and enums take type parameters in parentheses, such as `struct Pair(A, B)` or `enum Tree(T)`. Type parameters
can also require capabilities such as `struct Bag(T: Hash)` when a field uses `T` as a map key. Type arguments are
inferred from field or payload values when possible, and written explicitly when nothing determines them, as in
`let empty: Tree(i64) = .leaf`.

An enum can contain itself directly. A struct cannot hold itself directly, because its size would never end, so a
recursive struct wraps the repeating field in `Option` or `Vec`, such as `next: Option(Node)`. The compiler boxes
recursive payloads on the heap automatically under reference counting, so building a recursive value requires `!alloc`,
while traversing it does not:

```squid
enum Tree(T) {
    leaf
    node(Tree(T), T, Tree(T))
}

fn count<T>(t: Tree(T)) -> i64 {
    match t {
        .leaf => 0
        .node(left, _, right) => 1 + count(left) + count(right)
    }
}

fn sum(t: Tree(i64)) -> i64 {
    match t {
        .leaf => 0
        .node(left, value, right) => sum(left) + value + sum(right)
    }
}

fn main() !io !alloc {
    let tree = Tree.node(.node(.leaf, 4, .leaf), 7, .node(.leaf, 9, .leaf))
    print("${count(tree)} nodes, sum ${sum(tree)}")
}
```

```output
3 nodes, sum 20
```

## Equality, order and printing

`==` and `!=` work automatically on every type that contains no function. Structs compare field by field, enums compare
variant and payload, lists compare elements, and handles such as files or locks compare identity.

`<`, `<=`, `>`, and `>=` exist only for numbers and `str`. Structs and enums have no implicit order; compare a specific
field directly, or pass a key function to `sort_by_key`.

Every value has a default text form for `print` and `"${x}"`, as `Order` showed above. Define a `show` method on a type
to replace that default:

```squid
struct Reading {
    sensor: str
    celsius: f64
}

fn Reading.show(self: Reading) !alloc -> str { "${self.sensor}: ${self.celsius.to_fixed(1)} C" }

fn main() !io !alloc {
    let roof = Reading { sensor: "roof", celsius: 18.5 }
    let copy = Reading { sensor: "roof", celsius: 18.5 }
    let cellar = Reading { sensor: "cellar", celsius: 12.0 }
    print("same: ${roof == copy}")
    print("cooler: ${if cellar.celsius < roof.celsius { cellar } else { roof }}")
    print(roof)
}
```

```output
same: true
cooler: cellar: 12.0 C
roof: 18.5 C
```

## Visibility: pub and _

When another file imports a module with `import "./orders"`, it sees only items marked `pub`: structs, enums,
functions, methods and constants, accessed through the module name such as `orders.Order`.

All fields of a `pub struct` are public automatically, except fields whose names start with `_`. A field like
`_balance: i64 = 0` can be read and modified only inside the file that defines the struct. If a private field has a
default, callers in other files can still construct the struct without naming it; if it has no default, callers must
use a `pub` constructor function. Outside structs, a leading `_` marks an unused variable or pattern binding so the
compiler does not report it as dead code.

See [functions](04-functions.md).
