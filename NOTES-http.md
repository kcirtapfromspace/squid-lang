# TLS, HTTP/2 and HTTP/3 for the server

Written for whoever goes on with it: what was decided and why, what the reviews said, what was measured. How it works is in
`docs/internals.md`, how to use it in `docs/book/11-web.md`.

## Design

### What whoever writes a server sees

```squid
let certificate = http.certificate(fs.read_text("chain.pem")?, fs.read_text("key.pem")?)?
http.serve(http.Server { port: 443, certificate: .some(certificate) }, |req| ...)?
```

- `http.certificate(chain, key)` takes PEM text, as `net.Tls.ca` does: whoever reads a file says `!fs`. The result is a
  handle; `certificate.replace(chain, key)?` puts another one in its place for every connection that begins after it. If the new pair is
  bad, the old one stays.
- `Server` gets `certificate: Option(Certificate) = .none`, `http2: bool = true`, `http3: bool = false`. The handler stays.
- `Incoming.version` and `Response.version`, `"1.0"`, `"1.1"`, `"2"`, `"3"`.

New fields with a default do not break anybody who makes a `Server` or a `Response`. `tests/kept.py` compared the text of a struct and
would have refused them; now it lets fields through that come after the old ones and have a default.

### Who links OpenSSL

`extern fn _certificate(...) from "squid:ssl"`. As with `squid:tls`, the compiler puts the library (and `runtime/ssl.c`) in only where that
function is reached, so a server without a certificate is linked with what it had. `http.c` knows no OpenSSL: it calls through a table of functions that
the certificate brings. `ssl.c` declares what it uses itself, like `postgres.c`; QUIC's functions are looked up with `dlsym` when a server
with `http3: true` starts, and if one is missing `listen` gives an error that says so.

### Where the parts lie

| | |
|---|---|
| `std/_hpack.sq`, `std/_h2.sq` | HPACK, frames, streams, windows, limits. One value `Conn` for each connection; bytes in, bytes and requests out. No sockets, no clock, no threads: `now` is an argument |
| `runtime/http.c` | sockets, threads, waiting for HTTP/1, as before |
| `runtime/_h2.c` | the same for connections with many requests at once; keeps the `Conn` as memory that it cannot read, and calls Squid with it (`fn(mut S, ...)`) under the lock of that connection |
| `runtime/ssl.c` | TLS and, for step 3, QUIC |

## The review of the design, and what became of it

Codex read the first version (edge-triggered waiting, output that stops the reading, a common account for bodies). Taken:

- **Output must not stop the reading.** The first version stopped to read at 256 KB of output, but what would drain it is a WINDOW_UPDATE that waits in the
  input. Now only the making of DATA stops at 64 KB; input is always read. What a client can cause besides that is bounded by the budget below.
- **No edges.** It named four ways to lose one. Waiting is level-triggered as in HTTP/1, and whether a connection also waits to write is
  changed under its lock, by whoever finds the socket full. So there is no wake-up that can be lost.
- **Bodies: reserve all or nothing.** Handing out parts of an account to several uploads can end with none of them able to finish. An upload
  reserves everything that it can still need, or waits and has nothing.
- **Budget that fills up again** instead of a number for the whole life: a PING every ten seconds must not end a connection after some hours. Bytes of a
  reply count as useful too, because Go sends a WINDOW_UPDATE for every 4 KB.
- **`threads: 1` and a slow handler**: somebody has to drive the connection meanwhile. The accepting thread does.
- `replace` instead of `renew`; `Result(Certificate, net.NetError)`; both `version` fields with a default; wanting and doing kept apart in TLS.
- Window updates early and large, so that an upload does not wait for a round trip every 64 KB.

Not taken:

- **A budget of memory for the whole server.** HTTP/1 has none: connections times `max_body` is what a client can fill today, and one HTTP/2 connection
  counts as about ten of those. A limit for all belongs into both and is another piece of work.
- **Inspecting `SSL_has_pending`.** A whole record is asked for each time, so nothing stays behind (with `read_ahead` off, OpenSSL reads one record).

## Step 1, TLS

`tests/https.py` runs the cases of `http_stress.py` (parsing, 500 idle connections, streams, stopping) and of `ws.py` over TLS, with the address, leak and thread
sanitizers, and adds: versions, ciphers, ALPN, chains, broken handshakes, pieces of records, KeyUpdate, renegotiation, slow readers, replacing.
On this Mac and on Debian 13 (OpenSSL 3.5). Each protection was taken out once to see a test fail. That did not show for three:

- the lowest version, and no renegotiation: OpenSSL 3 refuses both by itself as well (old signatures, and `SSL_OP_ALLOW_CLIENT_RENEGOTIATION`);
- waiting to write in order to read (`want_write`): it takes a KeyUpdate while the socket is full.

`h2load --h1`, 32 connections, a 5-byte reply, the machine busy with other work: 94,000 / 53,000 / 65,000 requests a second before,
104,000 / 62,000 / 80,000 after, in turns; over TLS 58,000. So plain HTTP/1 has not become slower as far as this can show. Again at the end, on a quieter machine.

OpenSSL 1.1.1 has all that `ssl.c` uses, but is not tested.

## Step 2, HTTP/2

What is in it: `std/_hpack.sq` (packs and unpacks heads), `std/_h2.sq` (frames, streams, windows, limits), `runtime/_h2.c` (socket, threads, time). A
Squid program pays for it only if it calls `http.listen` or `http.serve`: 146 KB became 347 KB; the time to build and to start did not change measurably.
A program that only uses the client stays at 107 KB.

Decided on the way:

- **All of HTTP/2 is Squid.** Measured before deciding for C: see the figures below. The profile of the server with 100 streams for each
  connection has most of its time in `writev` and `recvfrom`.
- **Inner modules' C comes last** (`_h2.c` knows the structs of `http.c`). Both compilers do it, for every module whose name begins with `_`.
- **No Huffman in answers.** It would save about a quarter of a head and cost more than it brings on both sides; most heads are one byte for each line
  after the first answer, thanks to the table.
- **Several turns for one connection** (32) before the next one: with one each, every answer went out by itself, and 100 streams brought 370,000 answers a
  second instead of 2,100,000.
- **One DATA frame earns 3.** Clients exist that open both windows again after each frame (the test's own was one). With 1 they were thrown out
  after some megabytes in small pieces.
- **A client that asks and never reads** is let go when 4 MB wait for it, as nothing else ends that before `idle`.
- **`threads: 1`**: connections that speak HTTP/2 already live on beside a slow handler, but a new one waits for the thread, as with HTTP/1.
- **WebSockets over HTTP/2** (RFC 8441) are not offered; `ws.accept` answers 400 and says what it wants. Browsers open a connection of their own.

`tests/http2.py`: what the rules say, 23 floods, clients that take nothing or never finish, random frames, slow handlers, streams, stopping. Its client is written for it and says
exactly what it is told. Then curl, nghttp, h2load, nghttpx as a proxy in front, and h2spec: 146 of 146 over TLS, 145 without. The one is "sends
invalid connection preface", where h2spec wants a goodbye of HTTP/2; without TLS that line is a bad request of HTTP/1 and gets a 400. Each sanitizer had
a minute of random frames (370,000 frames), without a finding.

The suite found on the way, and these are fixed: the race of a time stamp in the list of requests; a large download beside `threads: 1` that
got 64 KB every 10 ms.

`tests/https.py` failed once in five runs, and it was the test: Python lets two threads into one OpenSSL connection and then crashes. Its client now goes in turns.

## Step 3, HTTP/3

What is in it: `std/_qpack.sq` (heads, without a table), `std/_h3.sq` (frames of HTTP/3, the client's one-way streams), `runtime/quic.c` (OpenSSL's QUIC, one thread). `_h2.sq` was cut so
that both share requests, answers, limits and times. It is off unless `http3: true`, which needs a certificate. OpenSSL's functions for it are looked up while the program
runs: with an OpenSSL older than 3.5 `http.listen` gives "HTTP/3 needs OpenSSL 3.5 or newer; this is …".

What we learned about OpenSSL's server API, each of which costs a day if one does not know it:

- Its limit for streams counts those that nobody has accepted yet, not those that are open. So `quic.c` accepts no more than a hundred at a time; before, one request in ten thousand
  of an honest client was refused, when it sent more than a hundred at once.
- To say that nobody wants to read a stream is only possible by freeing it, with code 0. What the client still sends on it then stays missing from the room of the whole connection. So up to
  1 MB is read and forgotten first.
- The settings of a connection are not those of the listener's `SSL_CTX`: modes and values are set on each accepted one. The idle time cannot be: in 3.5 it stays at 30 seconds.
- `SSL_write_ex2` with no bytes and "that was all" does nothing; `SSL_stream_conclude` does it.
- A failed handshake must be kept until its time is over. If it is freed at once, each packet that still comes begins a new connection that cannot succeed, thousands a second. OpenSSL 3.5
  also does not always tell the client why.
- It answers to the old address when a client's changes (no migration). The client has to connect again.
- It checks addresses with a Retry before anything else, and does no 0-RTT, by default. Both stay so.

Decided:

- **No 0-RTT.** The first packets can be sent again by anybody who has seen them, and the server cannot know whether a handler minds.
- **No table for heads.** Answers name what is in the static table and send the rest as it is. So no stream waits for another, which is the point of HTTP/3, and an attack less exists ("blocked streams").
- **1 MB under way for a connection**, shared by those that have much to send, 448 KB for one alone. Without it, OpenSSL keeps all that it is given: 20 clients that took nothing made 950 MB; now about 110 to 160 MB.
- **A program with a limited network has no HTTP/3** and says so at its start. The gate could open the UDP socket and hand it over, but that one socket can send to every address, so a program that may only
  listen could send anything anywhere. No rule of the kernel was changed for it. The same holds for a program that calls `limits.network` later.
- **The client**: `http.Request.http3`, for a libcurl that can. The one of macOS cannot, that of Debian 13 can. Off by default: UDP is blocked in many networks, and libcurl then waits a little before it goes on with HTTP/2.
