# Functions

A function signature in Squid states what goes in, which caller variables may change, which effects the body uses, and
what comes out. The last expression of a block is its return value, and `return` leaves earlier when needed.

## Parameters and mut

Parameters are read-only by default. Inside a function, reassigning a parameter or calling a mutating method on it does
not compile. To modify a local copy, bind a new variable with `let`.

When a function needs to change a caller's variable, mark the parameter `mut`. The caller must write `mut` at the call
site as well, so every mutation stands out where the call is read. One call cannot pass two `mut` arguments rooted in
the same variable.

```squid
fn keep_last(mut queue: Vec(str), limit: i64) !alloc {
    while queue.len() > limit {
        let _ = queue.remove(0)
    }
}

fn main() !io !alloc {
    let jobs = ["scan", "build", "sign", "upload"]
    keep_last(mut jobs, 2)
    print(jobs.join(", "))
}
```

```output
sign, upload
```

## Methods

A method is a function whose name begins with a type and a dot, with `self: Type` as its first parameter. Mark the
receiver `mut self: Type` when the method modifies the value. Unlike ordinary `mut` arguments, a method call omits
`mut` before the receiver because `room.step(2.5)` already places the modified variable up front.

A function named `Type.name` with no `self` parameter is called on the type itself, such as `Thermostat.cold_room()`
or `HashMap.new()`.

```squid
struct Thermostat {
    target: f64 = 20.0
    current: f64 = 20.0
}

fn Thermostat.cold_room() -> Thermostat { Thermostat { target: 21.0, current: 16.5 } }

fn Thermostat.step(mut self: Thermostat, delta: f64) { self.current += delta }

fn Thermostat.summary(self: Thermostat) !alloc -> str {
    "${self.current.to_fixed(1)} C -> ${self.target.to_fixed(1)} C"
}

fn main() !io !alloc {
    let room = Thermostat.cold_room()
    room.step(2.5)
    print(room.summary())
}
```

```output
19.0 C -> 21.0 C
```

## Returning a new value or changing the caller's

In languages where objects are shared by reference, passing a collection to a helper often mutates the caller's data
implicitly. Squid separates the two styles in the signature. A function either takes a read-only parameter and returns
a fresh value, or takes `mut` and updates the caller's variable directly.

The standard library follows this split. Methods such as `map`, `filter` and `join` return new values and leave the
original intact, so steps chain naturally. Methods such as `push`, `remove`, `sort` and `reverse` take `mut self` and
update a single variable in place, avoiding extra copies when nothing else shares the buffer.

```squid
fn positive_only(xs: Vec(f64)) !alloc -> Vec(f64) {
    xs.filter(|x| x > 0.0)
}

fn cap_high(mut xs: Vec(f64), limit: f64) !alloc {
    for i in 0..xs.len() {
        if xs[i] > limit { xs[i] = limit }
    }
}

fn main() !io !alloc {
    let raw = [-2.0, 14.0, 48.0, 22.0]
    let clean = positive_only(raw)
    cap_high(mut clean, 30.0)
    print("raw:   ${raw}")
    print("clean: ${clean}")
}
```

```output
raw:   [-2.0, 14.0, 48.0, 22.0]
clean: [14.0, 30.0, 22.0]
```

## Closures and functions as values

Closures are written `|x| expr`, or with types and a block as `|x: i64| -> i64 { ... }`. A closure captures outer
variables by copy rather than by reference. Changing `rate` after creating `add_tax` does not change what `add_tax`
computes, and assigning to a captured variable inside a closure is a compile error. Return a new value instead, or
share state across threads with a `Mutex`.

Creating a closure that captures variables allocates its environment and requires `!alloc`; a closure that captures
nothing does not allocate. `?` and `return` inside a closure leave the closure, not the surrounding function.
One that mentions only some fields of a struct, such as `self.width`, holds only those, and what of the rest can keep a file or a connection open.

Named functions and closures share function types such as `fn(i64) -> i64`, so both can be passed as arguments or
stored in a list:

```squid
fn discount(price: i64) -> i64 { price - 5 }

fn apply_all(start: i64, steps: Vec(fn(i64) -> i64)) -> i64 {
    let value = start
    for step in steps { value = step(value) }
    value
}

fn main() !io !alloc {
    let rate = 10
    let add_tax = |p: i64| p + p * rate / 100
    rate = 25
    let total = apply_all(100, [add_tax, discount])
    print("rate now ${rate}, total ${total}")
}
```

```output
rate now 25, total 105
```

## Generics and traits

Generic functions list type parameters in angle brackets after the function name, with optional bounds after a colon.
The built-in bounds are `Eq`, `Hash`, `Ord` and `Show`, and multiple bounds join with `+`, such as `<T: Eq + Show>`.
The compiler generates specialized code for each concrete type used at call sites.

Define custom capabilities with `trait` and implement them for specific types with `impl Trait for Type`. A trait
method can be called directly on a concrete value as well as inside a generic function constrained by that trait. If the
type has a method of that name itself, the direct call means that one, and the generic function calls the trait's:

```squid
trait Cost { fn cents(self) -> i64 }

struct Item { price: i64, qty: i64 = 1 }
struct Shipping { flat: i64 }

impl Cost for Item { fn cents(self) -> i64 { self.price * self.qty } }
impl Cost for Shipping { fn cents(self) -> i64 { self.flat } }

fn sum_cents<T: Cost>(xs: Vec(T)) -> i64 {
    let total = 0
    for x in xs { total += x.cents() }
    total
}

fn biggest<T: Ord>(xs: Vec(T)) -> Option(T) {
    let best = xs.first()?
    for x in xs {
        if x > best { best = x }
    }
    .some(best)
}

fn main() !io !alloc {
    let items = [Item { price: 15, qty: 4 }, Item { price: 10, qty: 6 }]
    let post = Shipping { flat: 450 }
    print("items: ${sum_cents(items)}, post: ${post.cents()}")
    print("peak: ${biggest([12, 45, 31]) ?? 0}")
}
```

```output
items: 120, post: 450
peak: 45
```

## Where types are inferred from

Type inference uses two local sources: the arguments passed to a call, and the type expected where the expression sits,
such as a variable annotation, struct field or function return type. A closure's return type follows from the first
`?`, `return` or final expression in its body that fixes it.

Lines that come later do not retroactively determine an earlier variable's type. An empty list with no type annotation
fails on its own line, even if the next line pushes a string into it:

```squid
// error
fn main() !io !alloc {
    let queue = []
    queue.push("build")
    print(queue)
}
```

```output
main.sq:3:17: error: the type is not clear here (`Vec(_)`); say it: `let x: T = ...` [TYP_CANNOT_INFER]
    3 |     let queue = []
      |                 ^^
1 error
```

When neither the arguments nor the surrounding type supply a generic function's type parameter, write it at the call
with `<` touching the name and `>` touching the opening parenthesis:

```squid
import "std/json"

struct Config {
    host: str
    port: i64
}

fn main() !io !alloc -> Result(unit) {
    let text = "{\"host\": \"127.0.0.1\", \"port\": 8080}"
    let cfg = json.decode<Config>(text)?
    let copy: Config = json.decode(text)?
    print("${cfg.host}:${copy.port}")
    .ok
}
```

```output
127.0.0.1:8080
```

See [effects](05-effects.md).
