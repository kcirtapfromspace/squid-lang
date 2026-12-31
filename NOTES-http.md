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
