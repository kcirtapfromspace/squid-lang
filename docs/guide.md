# Squid in one page

Squid is a small compiled language for services and tools. Two ideas carry it:

1. **A signature tells you what a function can do.** Effects such as `!io` or `!net` stand between the
   parameters and the return type. The compiler rejects a function that does more than it says.
2. **Everything is a value.** Assigning a list copies it, as far as you can tell. There are no
   references, no lifetimes, no garbage collector and no `free`. Memory errors and data races cannot
   be written.

```squid
import "std/fs"

struct Flight {
    callsign: str
    altitude: Option(i64)
    trail: Vec(i64) = []
}

fn parse(line: str) !alloc -> Result(Flight) {
    let parts = line.split(",")
    if parts.len() != 2 { return .err(error("expected two columns: ${line}")) }
    .ok(Flight { callsign: parts[0].trim(), altitude: parts[1].to_i64() })
}

fn main() !fs !io !alloc -> Result(unit) {
    for i, line in fs.read_text("flights.csv")?.lines() {
        let f = parse(line).context("line ${i + 1}")?
        print("${f.callsign} at ${f.altitude ?? 0} ft")
    }
    .ok
}

test "parse" {
    assert_eq(parse("UAL1, 3000".replace(" ", ""))?.altitude, .some(3000))
}
```

`squidc run file.sq`, `squidc test`, `squidc check --json`, `squidc fix` (applies the fixes the
compiler suggests, such as missing effects), `squidc fmt`, `squidc doc std/fs`. `squidc profile file.sq`
runs a program and says which functions and lines take the time and the memory, where a value was copied
because something else held it, and which `Mutex` threads wait for; stop a server with Ctrl-C to read it.
`squidc debug file.sq` holds a program at a trap, at a breakpoint (`break 12 if n > 3`) or on Ctrl-C, steps through it and
prints what its variables have; `squidc debug --dap` does it for [editors](../editors/README.md).

## Tests with inputs

```squid
test "an index points at an element" (xs: Vec(i64), i: i64)
    requires 0 <= i && i < xs.len()
{ assert(xs.contains(xs[i])) }
```

`squidc test` tries 100 inputs per parameterized test. It skips inputs that fail
`requires` and reports when ten attempts per requested input are too few.
A failure shows a smaller example and a command to repeat it. Use `--samples N`
to change the count, `--seed HEX` to override the seed derived from the test's
source, and `--json` for one object per test. Inputs can nest and recurse but
cannot contain functions, pointers or handles such as a mutex.
For native programs, add `--sanitize` to `run`, `test` or `build` to check addresses, undefined
behaviour and leaks. Use `--sanitize=thread` separately to catch data races.

## Statements

One statement a line. No semicolons. A line goes on on the next one only if that is indented further
and starts with `.` or an operator, or inside brackets. Comments are `//`; `///` documents what follows.

```squid
let x = 1                      // every `let` can be changed later; there is no other kind
let xs: Vec(i64) = []          // the type is needed only when nothing else tells it
x += 1
let _ = map.remove("k")        // a value must be used, or dropped like this
if x > 3 { ... } else if x == 0 { ... } else { ... }
while x > 0 { x -= 1 }
for item in list { }
for i, item in list { }
for key, value in map { }
for i in 0..n { }              // n is not included
if let .some(v) = maybe && v > 3 { }
while let .some(job) = queue.pop() { }
let .some(v) = maybe else { return }
defer print("runs when this block ends, however it ends")
```

`if`, `match` and `{ ... }` have a value: that of their last line. So does a function body. `return`,
`break` and `continue` work as usual. There are no global variables, only `const NAME = ...`.

A name that is never read is an error; start it with `_` if that is on purpose. So is a second `let` of
the same name in the same block.

## Types

`i8 i16 i32 i64 u8 u16 u32 u64 f64 bool str unit`, `Vec(T)`, `[T; N]`, `HashMap(K, V)`, `HashSet(T)`,
`Option(T)`, `Result(T, E)`, `fn(A, B) !io -> R`. `Result(T)` means `Result(T, Error)`.

- Lengths and indexes are `i64`. Number types never mix by themselves: `x.to_f64()`, `x.to_i64()`,
  `n.to_u8()` stops the program if it does not fit; `n.wrap_u8()` cuts bits off. A literal takes the
  type that is needed. `7 / 2` is `3`. `+ - *` that overflow stop the program, and `<<` of a signed number;
  `a.checked_add(b)`, `checked_sub`, `checked_mul` and `checked_div` of an `i64` give `.none` instead, and `a.wrapping_add(b)` goes round.
- `str` is UTF-8 and cannot be changed in place. Lengths and positions count bytes. `s[a..b]` is a
  piece of it, and either end can be left out. `+` joins; `s += x` is fast in a loop.
  `"${any_value} \n \" \${"`. There is no char type: `s.chars()` gives one-character strings,
  `s.byte(i)` a `u8`, and `'a'` is the number 97 (`'\n'`, `'\''`), so `s.byte(i) == '/'`. `"..."` stays on
  one line; `"""` starts text over several, and the indent of the closing `"""` is taken off every line.
- `[T; N]` is an array: N elements that lie in the value itself, in a struct for instance. N is a number up to 65,536
  or a constant made of numbers. `[x; N]` makes one, and so does `[a, b]` where the type is known: `let p: [i64; 2] = [1, 2]`.
  It has `a[i]`, `a.len()`, `for`, patterns, `==` and `a.to_vec()`, never grows, and asks for no memory.
- A missing value is `.none`. Nothing is ever null.

```squid
struct Point { x: f64, y: f64 = 0.0 }        // commas or line ends between fields
let p = Point { x: 1.0 }                     // `Point { x, y }` when variables have those names

enum Shape { circle(f64), rect(f64, f64), empty }
let s = Shape.circle(2.0)
let t: Shape = .empty                        // the enum's name can go where the type is known

match s {
    .circle(r) if r > 10.0 => "big"
    .circle(_) | .empty => "small"
    .rect(w, h) => {
        let area = w * h
        "${area}"
    }
}                                            // every case must be covered; `_ =>` for the rest
match s { .empty => 0, _ => 1 }              // on one line, with commas

match path.split("/") {                      // lists come apart too
    ["", "flights", id] => show(id)
    ["", "static", ..] => file(path)         // `..` is any number of elements: `[first, .., last]`
    _ => missing()
}
let [host, port] = address.split(":") else { return .err(error("expected host:port")) }

struct Pair(A, B) { a: A, b: B }             // generic types; an enum may contain itself
```

Fields and functions are visible in other files when marked `pub`; all fields of a `pub struct` are,
except those that start with `_`.

`==` works on everything that holds no function: two lists are equal when their elements are, two sockets,
locks or databases when they are the same one. `<` works on numbers and `str`. Any value can be printed
and put in a string. A key of a map can be any value without `f64`, maps or functions in it.

## Functions, methods, `mut`

```squid
fn add(a: i64, b: i64 ) -> i64 { a + b }

fn Point.length(self: Point) -> f64 { (self.x * self.x + self.y * self.y).sqrt() }
fn Point.origin() -> Point { Point { x: 0.0 } }        // called as Point.origin()

fn grow(mut xs: Vec(i64)) !alloc { xs.push(1) }        // changes the caller's variable
grow(mut list)                                         // and the call says so
fn Point.move(mut self: Point, by: f64) { self.x += by }
p.move(2.0)                                            // for a method's receiver it goes without saying
```

Parameters without `mut` are read-only, and so are the names in a `for`, `match` or `if let`: copy one
with `let` to change it, or write to its owner (`xs[i].n = 1`).

Types follow from the arguments, and from the type that is wanted where the call stands. What happens on
later lines does not count. When neither tells, write them: `json.decode<Config>(text)`,
`let seen: HashSet(i64) = HashSet.new()`.

Closures are `|x| x + 1`, or `|x: i64| -> i64 { ... }`. They hold **copies** of what they use, so they
cannot change a variable outside; return the new value, or use a `Mutex`. `?` and `return` in a closure
leave the closure.

```squid
fn largest<T: Ord>(xs: Vec(T)) -> Option(T) { ... }    // bounds: Eq Hash Ord Show, and your traits
trait Area { fn area(self) -> f64 }
impl Area for Shape { fn area(self) -> f64 { ... } }
fn total<T: Area>(xs: Vec(T)) -> f64 { ... }
fn Point.show(self: Point) !alloc -> str { "(${self.x}, ${self.y})" }   // how it is printed; there is a default
```

## Errors

`return .err(e)` and `.ok(x)`; `.ok` alone when there is no value. `f()?` gives the value or returns the
error from this function. If the error types differ, `?` wraps it in the one variant of your error enum
that holds it, or turns it into `Error`, which is just a message. Simple programs use `Result(T)` and
`error("what went wrong")`, and add detail with `.context("reading ${path}")?`.

`option?` returns `.none`. `a ?? b` gives `b` when `a` is `.none` or an error. `.ok_or(e)`, `.map_err(f)`,
`.unwrap()` (stops the program; needs `!panic`).

A trap (overflow, index out of range, division by zero, a missing map key, a broken contract) stops the
program with file and line. It cannot be caught.
Under it stand the callers: `in middle`, `from summary`, `from main`. An optimised program can leave some out.

`requires` and `ensures` are contracts:

```squid
fn take(xs: Vec(i64), n: i64) !alloc -> Vec(i64)
    requires n >= 0 && n <= xs.len()
    ensures result.len() == n
{ xs[0..n] }
```

In `ensures`, `old(x)` is the value of parameter `x` before `requires` ran. `old(x).len()` and `old(x).a.b` keep only that length or field, not all of `x`.
`squidc prove` shows which contracts and which other checks can never fail ([proofs](proofs.md)). `proved` on a
line of its own after the contracts makes that a promise: `squidc prove` fails while anything in the function is open.
It changes nothing while the program runs.

Between a loop head and its body, write one or more lines like `invariant 0 <= i && i <= xs.len()`.
Each is checked before every test, including the first and last and after `continue`, but not on `break`.
In `for i in a..b`, an invariant can use `i` and runs only at the start of each round’s body.
Contracts and invariants have no effects and cannot leave with `return`, `?`, `break` or `continue`.

## Effects

| | |
|---|---|
| `!alloc` | makes or grows text, lists, maps, closures, and values that contain their own type; also `xs[i] = x` (it may have to copy) |
| `!io` | the terminal: `print`, reading standard input |
| `!fs` `!net` `!db` | files, network, database |
| `!time` `!rand` | the clock, random numbers |
| `!env` | the program's arguments, environment variables, working folder |
| `!proc` | other programs, signals, `proc.exit`, `proc.pid` |
| `!thread` | threads, locks, channels |
| `!panic` | calls `panic`, `unwrap`, `expect` or `assert` |
| `!ffi` | calls C |

Declare exactly what the body does, itself or through what it calls; `squidc fix` does it for you. A
parameter written `f: fn(T) !any -> U` accepts any function; what it does counts where it is given.
Tests may do anything.

## Threads that end together

`task.group(|mut g| ...)` runs the closure and returns its value. On any return, including `?`, it asks
all threads started inside to stop and joins them. This includes `g.spawn`, plain `task.spawn` and work
started by those threads. Outside the group a thread can still outlive its caller.

`g.stop()` asks earlier. `task.group_within(seconds, ...)` also asks when time runs out. A stop goes down
into nested groups. Timed waits expire and sleep returns. Check `task.stopping()` in long loops.
`join` waits even then, and a returned task keeps its result. A group can wait past its deadline for
locks, SQLite, standard input, foreign calls or commands without a limit. See [threads](book/09-threads.md).

## Text, lists, maps

```squid
s.len() s.is_empty() s.trim() s.split(",") s.split_once("=") s.lines() s.words() s.chars()
s.contains(x) s.starts_with(x) s.ends_with(x) s.strip_prefix(x) s.find(x) s.replace(a, b)
s.upper() s.lower() s.repeat(3) s.pad_start(5, "0") s.to_i64() s.to_f64() s.bytes() x.to_fixed(2)
x.sqrt() x.pow(y) x.exp() x.ln() x.sin() x.atan2(y) x.tanh() x.cbrt() x.exp_m1() x.ln_1p() x.to_f32_bits()
xs.len() xs.push(x) xs.pop() xs[i] xs[a..b] xs.get(i) xs.first() xs.last() xs.insert(i, x) xs.remove(i)
xs.extend(ys) xs.contains(x) xs.index_of(x) xs.map(f) xs.filter(f) xs.fold(start, f) xs.any(f) xs.all(f)
xs.find(f) xs.sort() xs.sort_by_key(|x| x.n) xs.sort_by(|a, b| a.n > b.n) xs.reverse() xs.join(", ")
Vec.filled(n, 0)
let m: HashMap(str, i64) = HashMap.new()
m[k] = v    m.get(k) ?? 0    m[k] += 1 (k must be there)    m.contains(k)    m.remove(k)    m.keys()
m.entry(k, 0) += 1    m.entry(k, []).push(x)    m.entry(team, Team {}).members.push(who)
```

`map`, `filter` and `join` give new values; `sort`, `push` and the like change the variable.
`m.entry(k, start)` is `m[k]` for a key that may be missing: the key gets `start` first, and the key is looked for
once. It may grow the map, so it says `!alloc`. Read as a value it gives a copy and still makes the entry;
`m.get(k) ?? start` does not.

## Files and packages

`import "./flights"` reads `flights.sq` next to this file; its public names are `flights.load`,
`flights.Flight`. `import "std/json"`, `import "./a/util" as util`. `squidc new app` makes a project, also in a folder that is there:
`squid.toml`, `src/main.sq`. `[dependencies]` in it take a `path` or a `git` address, and may be held to
certain effects: `csv = { path = "../csv", effects = ["alloc"] }`; `squidc add` writes that. One that calls C needs `trusted = true` there.
`extern fn abs(n: i32) !ffi -> i32 from "c"` calls C: numbers, `bool`, `ptr`, structs of these, and `str` and `Vec`s of numbers as pointer and length. `as "name"` after it when C calls it something else.
A finished program can do only what its `main` says, C code included: the kernel refuses the rest (`SQUID_CONFINED=1` shows it).
`[limits]` in its `squid.toml` leaves less of `!fs` and `!net`: `read = ["data"]`, `write = ["out"]`, `listen = [8080]`, `connect = ["example.com:443"]`. So do
`limits.files(read, write)` and `limits.network(listen, connect)` in `std/limits`, once they are called. On a Mac, `graphics = true` there lets C code use the graphics card, which is refused otherwise.

## The library

`squidc doc std/NAME` lists everything in a module.

| | |
|---|---|
| `fs` `path` `glob` `io` `env` `proc` | files, paths and patterns for them, the terminal, arguments and variables, running programs, stop signals |
| `cli` `term` `log` | switches and help, colours and tables, a log |
| `time` `cron` `rand` `uuid` | clock, dates and zones with `format("%Y-%m-%d %H:%M")`, `sleep`; schedules in five fields; chance; UUID v4 and v7 |
| `http` `url` `ws` `net` | HTTP(S) client and server, WebSockets both ways (`ws.accept` in an `http` handler, `ws.connect`), TCP and TLS. `http.stream` sends a reply a piece at a time |
| `html` `markdown` `mail` | escaping, Markdown to HTML, MIME messages and SMTP |
| `sqlite` `postgres` `redis` | a database in a file or a server, rows into structs, a pool, `LISTEN`/`NOTIFY`; Redis with RESP2 and RESP3 |
| `json` `toml` `yaml` `csv` `xml` | reading and writing text formats; `json.encode(x)` takes any value, `json.decode<T>(text)` makes one |
| `cbor` `msgpack` `proto` `bytes` | binary formats, Protocol Buffers, numbers and Base64 in bytes |
| `gzip` `zip` `tar` `png` | compression, archives with limits against bombs and `../`, pictures |
| `task` `metrics` `lru` | `group`, `group_within`, `spawn`, `join`, `Mutex`, `Channel`, `Event`, `map` over many threads; Prometheus metrics; a cache with a limit |
| `regex` `diff` `semver` | `regex.compile("(\\d+)-(\\d+)")?`, then `find`, `find_all`, `replace`, `split`, in time that grows with the text only; edits and patches; versions and ranges |
| `math` `decimal` `hash` `jwt` | functions and constants, amounts of money, SHA-256, HMAC and others (`hash.hidden` keeps the C compiler from making a jump of a mask over a secret), signed tokens |
| `explore` | goes through every order of events: broken rules, deadlocks, states with no way to a goal |
| `--target wasm`, `--target web` | WASI command, or ES module (`app.wasm`, `app.js`, `app.d.ts`) exporting the main file's `pub fn`s |

What `print` and `write` say is sent at once, into a pipe or a file as to a terminal, so the log of a service shows
each line as it comes. A program that prints more than a hundred lines a second gathers the rest: those go out with a
line a hundredth of a second later, before the program waits for anything (a sleep, standard input, the network, a
lock, a thread, another program, a pipe with a name), and when it ends, also by a trap or `proc.exit`. `io.flush()`
sends them now; it is for a long calculation or a call into C after many lines, and after `io.write_bytes`, which
gathers until then or until the program waits.

With `import "std/net"`, `net.connect_tls("example.org", 443, 5.0, net.Tls {})?` gives the same
`Conn` as `net.connect`. The five seconds include the handshake. Use `set_timeout` for reads and writes.
One thread can read while another writes. The client checks the certificate chain and the server name.
For a private authority set `ca` to its certificate, `fs.read_text("ca.pem")?`. When connecting by IP, set `server_name` to the DNS
name on the certificate. Plain TCP alone needs no libcurl.

Set `tls: .some(net.Tls {})` in `redis.Options` or `mail.Options` for TLS from the first byte.
For SMTP also set `port: 465`. Without TLS, `mail.send` refuses credentials. It does not support STARTTLS.

For the browser (or Node), `squidc build --target web -o site/app.wasm` needs no `main` and exports every
`pub fn` that takes and gives numbers (`i64` and `u64` as `BigInt`), `bool`, `str`, `Vec(u8)` (`Uint8Array`), or a
`Result` or `Option` of those. An `.err` is thrown, `.none` is `null`. After a trap the module is dead; load it again.

```js
import load from "./app.js"
const app = await load({ print: text => console.log(text) })
app.greet("Ann")
```

WebAssembly has no `http`, `ws`, `net`, `sqlite`, `postgres`, `gzip`, `proc`, task groups or `task.spawn`. With
`--target wasm`, files are those of the folder where the program starts, whose name is `/`, and `/tmp`. With
`--target web` there are none, waiting blocks the page, and calls go only as deep as the browser allows. The
last digit of `exp`, `tan` and the like may differ from one system to another, here as elsewhere.

The server speaks HTTP/1.1 and HTTP/2, as the client asks; the handler is the same. For HTTPS, give the server a certificate, as PEM text. `http3: true` adds HTTP/3, with OpenSSL 3.5 or newer.
[More in the book](book/11-web.md#https).

```squid
import "std/fs"
import "std/http"

fn main() !fs !net !alloc -> Result(unit) {
    let certificate = http.certificate(fs.read_text("fullchain.pem")?, fs.read_text("privkey.pem")?)?
    let server = http.Server { port: 443, certificate: .some(certificate), http3: true }
    .ok(http.serve(server, |req| http.text(200, "hello over HTTP/${req.version}\n"))?)
}
```

A service with most of it:

```squid
import "std/env"
import "std/http"
import "std/json"
import "std/sqlite"

struct Note { id: i64, text: str }
struct NewNote { text: str }

fn answer(db: sqlite.Db, req: http.Incoming) !db !alloc -> Result(http.Reply) {
    match req.segments() {
        ["notes"] if req.method == "POST" => {
            let new = json.decode<NewNote>(str.from_utf8_lossy(req.body))?
            let _ = db.exec("insert into notes(text) values (?)", [.text(new.text)])?
            .ok(http.empty(201))
        }
        ["notes"] => .ok(http.json_text(200, json.encode(db.query<Note>("select id, text from notes", [])?)))
        ["notes", id] => match db.query_one<Note>("select id, text from notes where id = ?", [.int(id.to_i64() ?? 0)])? {
            .some(note) => .ok(http.json_text(200, json.encode(note)))
            .none => .ok(http.empty(404))
        }
        _ => .ok(http.empty(404))
    }
}

fn main() !io !net !db !env !alloc -> Result(unit) {
    let db = sqlite.open(env.get("DATABASE") ?? "notes.db")?
    db.script("create table if not exists notes(id integer primary key, text text not null)")?
    let server = http.listen(http.Server { port: 8080 })?
    print("http://127.0.0.1:${server.port()}/notes")
    // Runs until SIGTERM, on several threads. A closure copies `db`, and copies share the connection.
    .ok(server.run(|req| match answer(db, req) {
        .ok(reply) => reply
        .err(e) => http.text(400, "${e}\n")
    })?)
}

test "notes" {
    let db = sqlite.memory()?
    db.script("create table notes(id integer primary key, text text not null)")?
    let _ = db.exec("insert into notes(text) values (?)", [.text("hello")])?
    assert_eq(db.query<Note>("select * from notes", [])?, [Note { id: 1, text: "hello" }])
}
```

With PostgreSQL (`std/postgres`), the shape is the same; connections are pooled across threads, placeholders
are `$1, $2, ...`, and calls carry `!db !net`:

```squid
import "std/postgres"

let db = postgres.open_with(postgres.Options { url: "postgres://app@localhost/shop", connections: 8 })?
let _ = db.exec("insert into notes(text) values ($1)", [.text("hello")])?
let notes = db.query<Note>("select id, text from notes where id > $1", [.int(0)])?
```

A WebSocket in an `http` handler, and its client. Each socket has a thread of its own, so the code just waits:

```squid
["echo"] => ws.accept(req, |socket| {
    while let .some(m) = socket.receive()? {
        if let .text(t) = m { socket.send(t)? }
    }
    .ok
})

let socket = ws.connect("wss://example.com/echo")?
socket.send("hello")?
let reply = socket.receive()?
```

## More about one thing

`squidc guide TOPIC` prints a chapter of the book, with programs that run: `start`, `values`, `types`, `functions`, `effects`, `errors`,
`contracts`, `tests`, `threads`, `programs`, `web`, `databases`, `browser`, `speed`, `packages`. `squidc doc` lists the library.
