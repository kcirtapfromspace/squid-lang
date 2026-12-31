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
On this Mac and on Debian 13 (OpenSSL 3.5). Each protection was taken out once to see a test fail. That did not show for five:

- the lowest version, and no renegotiation: OpenSSL 3 refuses both by itself as well (old signatures, and `SSL_OP_ALLOW_CLIENT_RENEGOTIATION`);
- waiting to write in order to read (`want_write`): it takes a KeyUpdate while the socket is full.
- repeating a write that did not go out with the same length (`owed`), which OpenSSL's manual asks for;
- a megabyte for one connection before it is another one's turn, instead of one record: only speed.

`h2load --h1`, 32 connections, a 5-byte reply, the machine busy with other work: 94,000 / 53,000 / 65,000 requests a second before,
104,000 / 62,000 / 80,000 after, in turns; over TLS 58,000. So plain HTTP/1 has not become slower as far as this can show. Again at the end, on a quieter machine.

OpenSSL 1.1.1 has all that `ssl.c` uses, but is not tested.

## Step 2, HTTP/2

What is in it: `std/_hpack.sq` (packs and unpacks heads), `std/_h2.sq` (frames, streams, windows, limits), `runtime/_h2.c` (socket, threads, time). A
Squid program pays for it only if it calls `http.listen` or `http.serve`: 146 KB became 347 KB (368 KB since HTTP/3); the time to build and to start did not change measurably.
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
a minute of random frames (389,000 and 365,000 frames), without a finding.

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

`tests/http3.py` has a client written for it, on OpenSSL's own QUIC (`tests/quic.py`), so it can say what no honest client says. Then curl with HTTP/3, aioquic and h2load,
under Linux, where they exist. Relays between client and server lose, double, delay and damage packets, change the client's address, and count what goes to an address that has not answered: 3,640
bytes for 48,000 that came. A minute of random pieces with each sanitizer: 743,000 and 523,000, on 30,000 and 13,000 connections, without a finding.

On Ubuntu 24.04 (OpenSSL 3.0.13), TLS and HTTP/2 work with curl, and `http3: true` gives "HTTP/3 needs OpenSSL 3.5 or newer; this is OpenSSL 3.0.13".

Not solved, and where it lies:

- **A connection that gets stuck**, about one in 200 to 300 that lose 6 % of their packets, with OpenSSL 4.1.1 on both ends; `idle` ends it. aioquic against this server received everything in 150 connections, and
  OpenSSL 3.5 on both ends in 200. So it is in OpenSSL, on which side we do not know.
- **One request after the other over ngtcp2** (h2load `-m 1`) takes 25 ms each: OpenSSL waits that long with its acknowledgement, and ngtcp2 with the next request. curl is not affected (0.3 ms).
- **One thread for all of HTTP/3**, as OpenSSL has one socket for all connections and locks for each call. See the figures.
- When the client's address changes, the connection ends.

## The reviews of the code

**Codex** gave five findings. Four were taken, each with a test that failed before:

- a certificate of more than 2 GB was reported as loaded;
- space around the value of a field that a handler sets went out as it was, which HTTP/2 and HTTP/3 forbid (strict clients refuse the answer);
- a 205 could have a body, in HTTP/1 as well;
- `te: Trailers` with a capital letter was refused.

Refused: "QPACK integers of more than 35 bits are an error". No index and no length can be that large. Only the number of a stream could, after eight thousand million requests on one connection.

It declined to judge lifetimes, locks and shutdown ("not a verification that the six invariants hold"). So **a second reader, another instance of Claude that had not seen the reasoning,** traced
those: no use after a free, no double free, no inverted lock. It found seven other things. All are repaired:

- **An answer with `http.stream` whose handler came back during a stop was empty and looked whole** (200 and a proper end). This was so in 0.2.0 for HTTP/1 too. Now HTTP/2 and HTTP/3 reset it, and HTTP/1 closes without the last chunk. A client
  of HTTP/1.0 cannot see the difference, since there only the end of the connection ends a body.
- **`max_body` near the largest number stopped the process** with the first connection of HTTP/2 (overflow). It is cut to 2^53 there.
- Where the thread of HTTP/3 cannot be started, glibc may leave a handle behind, and `run` would have joined it. Not reproduced, only repaired.
- The end of a TLS connection, read by the accepting thread for a busy worker, was forgotten until `idle`. The new test took 5 seconds before (its own limit).
- The UDP port stayed taken after `run` until the `Service` was gone.
- When the ten seconds of a stop are over, clients of HTTP/3 are told. Not tested: no case in the suite lasts that long.
- A head of more than 16 MB in an answer would have broken the frames between `quic.c` and `_h3.sq`. More than 8 MB is refused now.

## Taken out on purpose

About ninety protections and rules were taken out one by one, to see a test fail: windows, floods, limits, times, refusals, the order of fields, shares of memory. What nobody noticed
at first, and what became of it:

- the price and the limit of CONTINUATION, a stream's window below zero, `:path` after ordinary fields, the 4 MB of a client that never reads, a client that goes on sending what nobody wants, the time of a
  handshake that stops, the room for frames that are not bodies: a test was missing or could not fail, and now fails;
- a connection's window below zero: the change made no difference, as the check before it catches it;
- the ten seconds of a stop shortened to one for a connection of HTTP/3 with nothing under way, and `Alt-Svc` left out in answers over HTTP/3: it only costs time or bytes. No test;
- two lines of `_h2.c` that hand a request to a second thread earlier: only speed. No test.

## Figures

Requests a second for a reply of 5 bytes, 4 threads, release. HTTP/2 on this Mac with h2load:

| | this server | nghttpd |
| --- | --- | --- |
| HTTP/2, 1 at a time for each connection | 157,000 to 183,000 | 143,000 to 161,000 |
| HTTP/2, 100 at a time | 2,160,000 | 1,280,000 to 1,430,000 |

HTTP/3 in a container with Debian 13 (OpenSSL 3.5) on the same Mac, against nghttpx, which passes the requests on to a server behind it:

| connections × requests at a time | this server | nghttpx |
| --- | --- | --- |
| 1 × 1 | 45 | 6,800 |
| 10 × 1 | 386 | 58,000 |
| 1 × 100 | 240,600 | 154,000 |
| 10 × 100 | 275,000 | 641,000 |
| 100 × 10 | 37,400 | 501,000 |
| large files, 1 connection | 249 to 282 MB/s | 310 MB/s |
| large files, 4 connections | 225 to 260 MB/s | 2,000 MB/s |

So **HTTP/3 is right and robust here, but not fast with many connections**: up to thirteen times slower than nghttpx, which has a thread for each core and ngtcp2. The first two lines are the 25 ms from above. HTTP/2 over
TLS gives 1,475 MB/s for the same file. Who has much traffic lets a proxy speak HTTP/3 in front, and the book says so.

A program with a small server: 147 KB before, 368 KB now, 539 KB with a certificate. HTTP/3 comes in with `http.certificate`, not with `http.listen`: at first it was in every server and
cost 57 KB for nothing.

Plain HTTP/1 before and after, in turns on a quiet machine (`h2load --h1`, six rounds each, thousands a second):

| connections | before | after |
| --- | --- | --- |
| 32 | 180, 190, 193, 193, 193, 194 | 192, 192, 192, 193, 193, 194 |
| 200 | 162, 164, 164, 164, 165, 165 | 164, 165, 166, 167, 170, 179 |

## Sentences for others

- CHANGELOG: "`http.Server` speaks TLS (`certificate: .some(http.certificate(chain, key)?)`), HTTP/2 (by itself, `http2: false` turns it off) and HTTP/3 (`http3: true`, with OpenSSL 3.5 or newer). The handler stays as it is."
- CHANGELOG, and for a repair of 0.2: "An answer with `http.stream` that had not begun when the server was stopped looked like a whole, empty one. A 205 could have a body."
- ROADMAP: HTTP/3 with several threads, once OpenSSL can hand connections to them; addresses that change; WebSockets over HTTP/2 (RFC 8441).
- Site: nothing is wrong there because of this. It could name HTTP/2 and HTTP/3 in the library's list.
