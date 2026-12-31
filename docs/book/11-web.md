# Web

`std/http` provides an HTTP and HTTPS server and client, `std/json` turns structs into JSON and back,
`std/html` escapes text for pages, and `std/ws` handles WebSockets. Every call that touches a socket carries `!net`.

## Routes as list patterns

`http.listen` binds a port right away and returns a `Service`; setting `port: 0` asks the operating system for a free
port, which `server.port()` reports. `server.run` passes each `http.Incoming` request to your handler until shutdown.
`req.segments()` splits the path on `/` and decodes percent escapes, so routes read as list patterns in `match`.

```squid
import "std/http"
import "std/task"

fn route(req: http.Incoming) !alloc -> http.Reply {
    match req.segments() {
        [] => http.text(200, "home")
        ["items", id] => http.text(200, "item ${id}")
        _ => http.text(404, "not found")
    }
}

fn main() !io !net !thread !alloc -> Result(unit) {
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    let base = "http://127.0.0.1:${server.port()}"
    let job = task.spawn(|| { let _ = server.run(|req| route(req)) })
    let found = http.get("${base}/items/42")?
    let gone = http.get("${base}/other")?
    server.stop()
    job.join()
    print("${found.status} ${found.text()}")
    print("${gone.status} ${gone.text()}")
    .ok
}
```

```output
200 item 42
404 not found
```

`http.serve` combines `listen` and `run` when you do not need the bound port or a handle to stop the server.

## HTTPS

With a certificate the server speaks TLS 1.2 and 1.3, and nothing else on that port. The handler stays the same, and so do
streams and WebSockets. `http.certificate` takes the chain and the key as PEM text, wherever they come from: files, the
environment, a database. A chain has the server's own certificate first and then those that lead to the authority; that is
`fullchain.pem` from most of them.

```squid
import "std/fs"
import "std/http"
import "std/task"
import "std/time"

fn pem(name: str) !fs !alloc -> str { fs.read_text("/etc/ssl/example.org/${name}.pem") ?? "" }

fn main() !io !fs !net !thread !time !alloc -> Result(unit) {
    let certificate = http.certificate(pem("fullchain"), pem("privkey"))?
    let _ = task.spawn(|| {
        while true {
            time.sleep(3600.0)
            if let .err(e) = certificate.replace(pem("fullchain"), pem("privkey")) { eprint(e) }
        }
    })
    let server = http.Server { port: 443, certificate: .some(certificate) }
    .ok(http.serve(server, |_req| http.text(200, "hello over TLS"))?)
}
```

Certificates end after some months or weeks. `replace` puts another one in place while the server runs: whoever connects from then on gets
it, and connections that were open stay as they are. If the new one is of no use, the error says why and the old one stays.
No message contains anything of the key, and a key with a password is refused rather than asked for.

TLS comes from OpenSSL 3, which only a program that calls `http.certificate` is linked with (`brew install openssl@3`, `apt install libssl-dev`).

## HTTP/2

There is nothing to do for it: a server speaks HTTP/1.1 and HTTP/2 on the same port, whichever the client asks for. Browsers ask
over TLS. Without a certificate, a client that knows what it talks to can start with it, such as a proxy in front of the server
or `curl --http2-prior-knowledge`. `http2: false` in `http.Server` turns it off.

The handler is the same, and a request looks the same to it: `host` is there, `cookie` is one field, and names are in small letters.
`req.version` says which it was, `"1.0"`, `"1.1"` or `"2"`. What is different is that one connection carries many
requests at once, up to a hundred here. A slow one does not hold up the others as long as one of the server's `threads` is free,
and a stream does not need a connection for itself. WebSockets stay with HTTP/1.1; browsers open a connection of their own for them.

A client can make a server work by asking for much and taking nothing: requests that it gives up at once, windows that never open,
heads without an end. Each of these has a limit, and a client that goes on ends up without a connection. `idle` is
how long a body may stand still in either direction, and `max_body` how large one may be, as in HTTP/1.1.

`http.get` and `http.send` use HTTP/2 over HTTPS when the server can, and `res.version` says so.

## HTTP/3

HTTP/3 runs over UDP. A phone that goes from one mast to the next and loses a few packets waits only for the answer that they belonged to,
and not for all of them; on a good line it is no faster. It is off until you ask for it, next to a certificate:

```squid
import "std/fs"
import "std/http"

fn main() !fs !net !alloc -> Result(unit) {
    let certificate = http.certificate(fs.read_text("fullchain.pem")?, fs.read_text("privkey.pem")?)?
    let server = http.Server { port: 443, certificate: .some(certificate), http3: true }
    .ok(http.serve(server, |req| http.text(200, "hello over HTTP/${req.version}\n"))?)
}
```

The server then also listens at the same port of UDP, which a firewall has to let through. Browsers come over HTTP/2 first: every answer has a field
`Alt-Svc` that tells them of HTTP/3, for a day, unless your handler sets that field itself. The handler, streams and limits are the same as in HTTP/2, and
`req.version` is `"3"`. WebSockets stay with HTTP/1.1.

- QUIC, which is below HTTP/3, comes from OpenSSL 3.5 or newer where the program runs (Debian 13, Homebrew; not Ubuntu 24.04). With an older one the server does not
  start and says why. So it does in a program whose [`[limits]`](../confinement.md) or `limits.network` name ports, as one UDP socket can send to every address.
- A new client is asked first whether it can be reached where it says it is, so nobody can direct our answers at somebody else. That costs one more turn at the start.
- Nothing is taken from the first packet of a client that was here before ("0-RTT"), as somebody could send a copy of it.
- A client whose address changes in the middle has to connect again: OpenSSL 3.5 does not follow it.
- One thread sees to all connections of HTTP/3. Many small answers and large downloads take several times as much processor time as with HTTP/2, which leaves
  most of that work to the kernel. A busy site lets a proxy speak HTTP/3 in front of the server.

`http.Request { url, http3: true }` tries it from the other side, if the libcurl of the system can do that; the one that comes with macOS cannot, and goes on with HTTP/2.

## JSON structs and shared state

`json.decode<T>` reads JSON into a struct, applying field defaults for omitted keys, `.none` for omitted `Option`
fields and ignoring extra keys; `json.encode` writes any value back out. `http.Server` defaults to sixteen worker
threads, so your handler runs concurrently. Because a closure captures plain values by copy, state that requests share
goes into a `task.Mutex`, a `task.Channel` or a database handle whose copies share the pool.

```squid
import "std/http"
import "std/json"
import "std/task"

struct Order { id: i64, item: str }
struct NewOrder { item: str }

fn answer(orders: task.Mutex(Vec(Order)), req: http.Incoming) !thread !alloc -> Result(http.Reply) {
    match req.segments() {
        ["orders"] if req.method == "POST" => {
            let new = json.decode<NewOrder>(str.from_utf8_lossy(req.body))?
            orders.with(|mut xs| xs.push(Order { id: xs.len() + 1, item: new.item }))
            .ok(http.empty(201))
        }
        ["orders"] => .ok(http.json_text(200, json.encode(orders.get())))
        _ => .ok(http.empty(404))
    }
}

fn main() !io !net !thread !alloc -> Result(unit) {
    let orders: task.Mutex(Vec(Order)) = task.Mutex.new([])
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    let url = "http://127.0.0.1:${server.port()}/orders"
    let job = task.spawn(|| { let _ = server.run(|req| answer(orders, req) ?? http.text(400, "bad")) })
    let post = http.send(http.Request { method: "POST", url, body: "{\"item\":\"bolts\"}".bytes() })?
    print("${post.status} ${http.get(url)?.text()}")
    server.stop()
    job.join()
    .ok
}
```

```output
201 [{"id":1,"item":"bolts"}]
```

`req.body` is `Vec(u8)`, bounded by `Server.max_body` (1 MiB by default). A guard such as `if req.method == "POST"`
splits methods on the same path pattern.

## Escaping HTML

Pass any untrusted text through `html.escape` before putting it into HTML elements or quoted attributes. It replaces
`&`, `<`, `>`, `"` and `'` with entities. `req.param("q")` returns the first decoded query value for `q`.

```squid
import "std/html"
import "std/http"
import "std/task"

fn page(req: http.Incoming) !alloc -> http.Reply {
    let query = html.escape(req.param("q") ?? "")
    http.html(200, "<p>Results for ${query}</p>")
}

fn main() !io !net !thread !alloc -> Result(unit) {
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    let url = "http://127.0.0.1:${server.port()}/?q=%3Cb%3Esale%3C/b%3E"
    let job = task.spawn(|| { let _ = server.run(|req| page(req)) })
    let res = http.get(url)?
    server.stop()
    job.join()
    print(res.text())
    .ok
}
```

```output
<p>Results for &lt;b&gt;sale&lt;/b&gt;</p>
```

## Static files

A list pattern ending in `..` matches any remaining segments under a prefix. Because `req.segments()` decodes `%2e%2e`
to `..` and `%2f` to `/` inside a segment, check every segment before joining it onto the root folder so a request
cannot escape outside that folder.

```squid
import "std/fs"
import "std/http"
import "std/path"
import "std/task"

fn serve_file(root: str, parts: Vec(str)) !fs !alloc -> http.Reply {
    if parts.is_empty() || parts.any(|p| p == "." || p == ".." || p.contains("/")) { return http.empty(403) }
    let file = path.join(root, parts.join("/"))
    let .ok(data) = fs.read(file) else { return http.empty(404) }
    let kind = match path.extension(file) { .some("css") => "text/css", _ => "application/octet-stream" }
    http.Reply { status: 200, body: data }.with_header("Content-Type", kind)
}

fn main() !io !fs !net !thread !alloc -> Result(unit) {
    let dir = fs.temp_dir()?
    defer { let _ = fs.remove_all(dir) }
    fs.write_text(path.join(dir, "app.css"), "body { color: #222; }")?
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    let base = "http://127.0.0.1:${server.port()}"
    let job = task.spawn(|| { let _ = server.run(|req| match req.segments() {
        ["static", ..] => serve_file(dir, req.segments()[1..])
        _ => http.empty(404)
    }) })
    let ok = http.get("${base}/static/app.css")?
    let bad = http.get("${base}/static/..%2fsecret")?
    server.stop()
    job.join()
    print("${ok.status} ${ok.header("content-type") ?? ""} ${ok.text()} / ${bad.status}")
    .ok
}
```

```output
200 text/css body { color: #222; } / 403
```

## Client requests and timeouts

`http.get` uses default settings: a 30-second total timeout, redirect following and a 64 MiB response limit. For custom
headers, methods, bodies or a tighter `timeout`, pass an `http.Request` to `http.send`. `timeout` covers connecting,
redirects and reading the whole body. `res.ok_status()?` turns 4xx and 5xx replies into `HttpError`, since `http.send`
treats a completed HTTP response as `.ok`.

```squid
import "std/http"
import "std/task"

fn main() !io !net !thread !alloc -> Result(unit) {
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    let url = "http://127.0.0.1:${server.port()}/ping"
    let job = task.spawn(|| {
        let _ = server.run(|req| {
            let token = req.header("X-Token") ?? ""
            if token == "secret" { http.text(200, "pong") } else { http.text(401, "denied") }
        })
    })
    let res = http.send(http.Request {
        url
        headers: [http.Header { name: "X-Token", value: "secret" }]
        timeout: 2.0
    })?.ok_status()?
    server.stop()
    job.join()
    print("${res.status} ${res.text()}")
    .ok
}
```

```output
200 pong
```

On cross-host redirects, `http.send` drops `Authorization` and `Cookie` headers but keeps others; set `follow: false`
when sending custom secret headers.

## Streaming replies

When a reply is produced over time or is too large to hold in memory, return `http.stream`. The server runs the writer
closure on its own thread and sends each nonempty `write` or `write_text` call immediately. With HTTP/1.1 it closes the
connection when the writer returns; with HTTP/2 only the stream ends.

```squid
import "std/http"
import "std/task"

fn events(req: http.Incoming) !net !alloc -> http.Reply {
    match req.segments() {
        ["events"] => http.stream(200, [http.Header { name: "Content-Type", value: "text/plain" }], |out| {
            for step in ["start", "half", "done"] {
                if out.write_text("step: ${step}\n").is_err() { return }
            }
        })
        _ => http.empty(404)
    }
}

fn main() !io !net !thread !alloc -> Result(unit) {
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    let url = "http://127.0.0.1:${server.port()}/events"
    let job = task.spawn(|| { let _ = server.run(|req| events(req)) })
    let res = http.get(url)?
    server.stop()
    job.join()
    write(res.text())
    .ok
}
```

```output
step: start
step: half
step: done
```

Inside a long-lived stream such as Server-Sent Events, call `out.wait(seconds)` between chunks. It returns `false` right
away when the client disconnects or the server begins shutting down, so the writer thread can exit promptly.

## WebSockets

`ws.accept` validates an HTTP upgrade request and hands the connection to a closure on its own thread. Each `ws.Socket`
is safe to copy across threads: one thread can wait in `receive` while others call `send` or `send_bytes`. `receive`
answers pings and close frames on its own and returns `.none` after a clean close.

```squid
import "std/http"
import "std/task"
import "std/ws"

fn echo(req: http.Incoming) !net !alloc -> http.Reply {
    match req.segments() {
        ["echo"] => ws.accept(req, |socket| {
            while let .some(msg) = socket.receive()? {
                if let .text(text) = msg { socket.send("echo: ${text}")? }
            }
            .ok
        })
        _ => http.empty(404)
    }
}

fn main() !io !net !thread !alloc -> Result(unit) {
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    let url = "ws://127.0.0.1:${server.port()}/echo"
    let job = task.spawn(|| { let _ = server.run(|req| echo(req)) })
    let client = ws.connect(url)?
    client.send("ready")?
    if let .some(.text(reply)) = client.receive()? { print(reply) }
    client.close(1000, "")?
    let _ = client.receive()?
    server.stop()
    job.join()
    .ok
}
```

```output
echo: ready
```

For browser clients that authenticate with cookies, use `ws.accept_with` and set `origins` to the allowed origins, since
browsers do not enforce CORS on WebSocket handshakes.

## Stopping and testing

`server.run` stops on `SIGINT`, `SIGTERM`, or a call to `server.stop()`, which is safe from inside a handler or another
thread. On shutdown the server finishes requests already received, sends `Connection: close`, and gives active streams
and WebSockets ten seconds to finish before closing their sockets. Handlers must return so their threads can join.

Starting the server on `port: 0` lets a `test` block exercise the real HTTP stack without conflicting with another
process.

```squid
import "std/http"
import "std/task"

fn route(req: http.Incoming) !alloc -> http.Reply {
    match req.segments() {
        ["health"] => http.text(200, "ok")
        _ => http.empty(404)
    }
}

fn main() {}

test "health endpoint replies on a free port" {
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    let url = "http://127.0.0.1:${server.port()}/health"
    let job = task.spawn(|| { let _ = server.run(|req| route(req)) })
    let res = http.get(url)?
    server.stop()
    job.join()
    assert_eq(res.status, 200)
    assert_eq(res.text(), "ok")
}
```

```output
```

Run it with `squidc test`:

```sh
squidc test server.sq
```

Next: [databases](12-databases.md).
