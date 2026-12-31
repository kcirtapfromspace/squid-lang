# In the browser

Squid compiles to WebAssembly in two forms: `--target web` produces an ES module for browsers and Node, and
`--target wasm` produces a standalone WASI program. Both use the same C backend compiled with `zig cc`, a WASI SDK, or
`$SQUID_WASM_CC`.

## Exporting functions with --target web

Building with `--target web` requires no `main` function and writes three files: `app.wasm`, `app.js` (a
zero-dependency ES module loader), and `app.d.ts` (TypeScript declarations). Every top-level `pub fn` in the main file
whose types can cross the JavaScript boundary is exported on the object returned by `load()`.

```squid
pub fn slug(title: str) !alloc -> str {
    let out = ""
    let dash = false
    for ch in title.lower().chars() {
        let b = ch.byte(0)
        let ok = (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9')
        if ok {
            if dash && !out.is_empty() { out += "-" }
            out += ch
            dash = false
        } else { dash = true }
    }
    out
}

fn main() !io !alloc {
    print(slug("Hello, Squid 1.0"))
}
```

```output
hello-squid-1-0
```

Build the web bundle with:

```sh
squidc build --target web -o site/slug.wasm slug.sq
```

When a file also defines `main`, the loader exports `main(args)` returning the exit code alongside the `pub fn` exports.

## Which types go in and out

Only flat scalar values, UTF-8 text and byte arrays cross the WebAssembly boundary directly:

- `bool` maps to `boolean`.
- `i8`, `i16`, `i32`, `u8`, `u16`, `u32` and `f64` map to `number`; integer arguments are range-checked before entering
  WebAssembly.
- `i64` and `u64` map to `bigint`; inputs also accept safe JavaScript integers, while return values are always `bigint`.
- `str` maps to `string` (lone UTF-16 surrogates are rejected with `TypeError`).
- `Vec(u8)` maps to `Uint8Array`, copied across linear memory.
- `unit` is valid as a return type (`undefined`), not as a parameter.
- `Option(T)` returns `T` or `null`; `Result(T, E)` returns `T` or throws a JavaScript `Error`.

Structs, enums, maps and other lists cannot cross directly. Any `pub fn` in the main file that takes or returns them, is
generic, is a method, has a `mut` parameter, is `extern fn`, or is named `then` (which JavaScript treats as a promise)
is skipped with a `TGT_EXPORT` warning. Pass structured data across the boundary as JSON text or binary bytes.

```squid
import "std/json"

struct LineItem { sku: str, qty: i64, cents: i64 }

pub fn order_total(body: str) !alloc -> Result(i64) {
    let items = json.decode<Vec(LineItem)>(body)?
    .ok(items.fold(0, |sum, item| sum + item.qty * item.cents))
}

pub fn parse_port(text: str) -> Option(u16) {
    let n = text.trim().to_i64()?
    if n >= 1 && n <= 65535 { .some(n.to_u16()) } else { .none }
}

pub fn reverse_bytes(data: Vec(u8)) !alloc -> Vec(u8) {
    let out = data
    out.reverse()
    out
}

fn main() !io !alloc -> Result(unit) {
    let total = order_total("[{\"sku\":\"A\",\"qty\":2,\"cents\":350}]")?
    print("total=${total} port=${parse_port("8080")} bytes=${reverse_bytes([1, 2, 3])}")
    .ok
}
```

```output
total=700 port=.some(8080) bytes=[3, 2, 1]
```

## The JavaScript around it

Import the generated `.js` file and await `load()`. Each call instantiates an independent WebAssembly memory, so two
instances never interfere.

```js
import load from "./order.js"

const log = []
const app = await load({ print: text => log.push(text) })
console.log(app.order_total('[{"sku":"A","qty":2,"cents":350}]'))
console.log(app.parse_port("8080"), app.parse_port("bad"))
```

`load` fetches `./order.wasm` relative to the `.js` file in browsers, or reads it from disk in Node; pass
`wasm: bytes` or a `URL` to load from elsewhere. Without a `print` callback, output from `print` and `eprint` goes to
`console.log` and `console.error` line by line. A `print` callback cannot call back into the same module while a call
is active.

## Errors and traps

JavaScript sees ordinary `Result` errors and traps differently. Returning `.err(e)` throws `new Error("${e}")` and
leaves the instance ready for more calls. Bad JavaScript arguments throw `TypeError` or `RangeError` before entering
WebAssembly and also leave the instance alive. A trap (such as an out-of-range index, overflow, `panic`, or stack
overflow) throws an `Error` with the trap location and marks that instance dead permanently, because linear memory may
be half changed.

```squid
pub fn divide(a: i64, b: i64) -> Result(i64) {
    if b == 0 { return .err(error("division by zero")) }
    .ok(a / b)
}

pub fn field_at(csv: str, index: i64) !alloc -> str {
    let parts = csv.split(",")
    parts[index]
}

fn main() !io !alloc {
    print(divide(20, 4))
    print(divide(20, 0))
    print(field_at("red,green,blue", 1))
}
```

```output
.ok(5)
.err(division by zero)
green
```

Calling `app.divide(20n, 0n)` throws `Error: division by zero` and leaves `app` usable. Calling
`app.field_at("red,green", 5n)` traps; every call on `app` after that throws `Error: module has trapped: ...` until you
call `load()` again.

## Standalone WASI with --target wasm

`--target wasm` builds a WASI preview 1 command with a `main` function. `squidc run --target wasm` and
`squidc test --target wasm` execute it through `$SQUID_WASM`, `wasmtime`, or Node's built-in WASI support, preopening
the current directory and `/tmp`.

```squid
import "std/fs"
import "std/path"

fn main() !io !fs !alloc -> Result(unit) {
    let dir = fs.temp_dir()?
    defer { let _ = fs.remove_all(dir) }
    let file = path.join(dir, "note.txt")
    fs.write_text(file, "stored from wasi")?
    print(fs.read_text(file)?)
    .ok
}
```

```output
stored from wasi
```

Build a standalone binary and run it under a WASI runtime such as `wasmtime`:

```sh
squidc build --target wasm -o tool.wasm tool.sq
wasmtime run -S inherit-env --dir=. --dir=/tmp tool.wasm
```

## What is missing

WebAssembly has no raw sockets, subprocesses, system C libraries or threads. Importing `std/http`, `std/net`, `std/ws`,
`std/sqlite`, `std/postgres`, `std/gzip` or `std/proc`, calling `task.spawn`, or declaring an `extern fn` from any
library other than `"c"` or `"m"` fails at compile time. So does importing a module that needs one of them, such as
`std/png`, and the error names both. `std/term` and `std/tui` can draw their tables and screens, but there is no terminal
to read keys from. Single-threaded parts of `std/task` (`Mutex`, `Channel`,
`Event`, `task.cores`, and `task.map`) still compile and run on one thread, though blocking on a full or empty channel
traps because no other thread can wake it.

```squid
import "std/task"

fn main() !io !alloc !thread {
    let scores = task.map([12, 18, 25], |n| n * 2)
    let count = task.Mutex.new(0)
    count.with(|mut n| n += scores.len())
    print("scores=${scores} count=${count.get()}")
}
```

```output
scores=[24, 36, 50] count=3
```

Under `--target web`, there is no filesystem (`std/fs` calls return errors, and `time.Zone.load` has no zoneinfo files),
`time.sleep` busy-waits and blocks the browser page (run slow work in a Web Worker), and recursion depth follows the
browser's stack limit. Transcendental functions such as `exp` and `tan` may differ in their last digit across platforms.

## Sizes

`squidc build` turns on `--release` by default: `--target web` compiles with `-Oz` and strips symbols, while
`--target wasm` compiles with `-O2`, removes unused sections and strips symbols. Measured with
`squidc build --release`:

| Program | Target | `.wasm` | `.wasm` gzipped | `.js` |
|---|---|---|---|---|
| Print one line | `wasm` | 6.2 KiB | 2.8 KiB | — |
| `slug` above | `web` | 32 KiB | 14 KiB | 8.3 KiB |
| Markdown to HTML (`examples/web`) | `web` | 55 KiB | 21 KiB | 7.8 KiB |
| `order_total` with `std/json` | `web` | 70 KiB | 28 KiB | 9.3 KiB |
| Temp-file tool with `std/fs` | `wasm` | 78 KiB | 29 KiB | — |

Next: [speed](14-speed.md).
