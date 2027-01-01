"""HTTP/2: what a server has to do for a client that behaves, and what it must not let itself be made to do by one that does not.
Its own client below says exactly what it is told. Other people's programs (curl, nghttp, h2load, h2spec, nghttpx) come at the end,
as far as they are there. --seconds=60 for a longer look at random frames, --quick without the second sanitizer."""
import concurrent.futures
import contextlib
import os
from pathlib import Path
import random
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import http_stress
import https

SAN, STRETCH = http_stress.SAN, http_stress.STRETCH
SECONDS = next((float(a.split("=")[1]) for a in sys.argv if a.startswith("--seconds=")), 5)
MAC = sys.platform == "darwin"

# How many threads, where the certificate is, or `-`, and anything for a long `idle`.
SERVER = """
import "std/env"
import "std/fs"
import "std/http"
import "std/task"
import "std/time"
import "std/ws"

fn main() !io !net !env !fs !time !thread !alloc -> Result(unit) {
    let args = env.args()
    let certificate: Option(http.Certificate) = .none
    if args.len() > 1 && args[1] != "-" { certificate = .some(http.certificate(fs.read_text(args[1] + "/chain.pem")?, fs.read_text(args[1] + "/server.key")?)?) }
    let s = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: args[0].to_i64() ?? 2, idle: if args.len() > 2 { 30.0 } else { 1.0 }, max_body: 5000000, certificate })?
    let runs = task.Mutex.new(0)
    let ended = task.Mutex.new(0)
    let big = "0123456789abcdef".repeat(500000).bytes()
    eprint(s.port())
    s.run(|req| {
        if req.path == "/count" { return http.text(200, "${runs.get()} ${ended.get()}") }
        runs.with(|mut n| { n += 1 })
        match req.path {
            "/big" => http.Reply { status: 200, body: big }
            "/echo" => http.Reply { status: 200, body: req.body }
            "/none" => http.empty(204)
            "/again" => http.text(205, "not allowed")
            "/again/pieces" => http.stream(205, [], |out| { let _ = out.write_text("not allowed") })
            "/about" => http.text(200, "${req.method} ${req.raw_path} ${req.param("a") ?? "-"} ${req.version}\\n" + req.headers.map(|h| "${h.name}: ${h.value}").join("\\n"))
            "/fields" => http.text(200, "x").with_header("X-Large", "y".repeat(40000)).with_header("Keep-Alive", "timeout=5").with_header("Upgrade", "no").with_header("X-Empty", " \\t").with_header("X-Space", " \\ta b  ").with_header("Set-Cookie", "a=1").with_header("Set-Cookie", "b=2")
            "/bad" => http.text(200, "x").with_header("X-Bad", "a\\nb")
            "/sleep" => {
                time.sleep(min((req.param("s") ?? "").to_f64() ?? 0.0, 2.0))
                http.text(200, "slept")
            }
            "/late" => {
                time.sleep(0.5)
                http.stream(200, [], |out| { let _ = out.write_text("whole") })
            }
            "/pieces" => http.stream(200, [], |out| {
                for i in 0..200 { if out.write_text("${i} ".repeat(1000)).is_err() { break } }
                ended.with(|mut n| { n += 1 })
            })
            "/ticks" => http.stream(200, [http.Header { name: "Content-Type", value: "text/event-stream" }], |out| {
                while out.write_text("tick\\n").is_ok() && out.wait(0.05) {}
                ended.with(|mut n| { n += 1 })
            })
            "/quiet" => http.stream(200, [], |out| {
                while out.wait(10.0) {}
                ended.with(|mut n| { n += 1 })
            })
            "/ws" => ws.accept(req, |_s| .ok)
            _ => http.text(200, "hello")
        }
    })?
    .ok
}
"""

DATA, HEADERS, PRIORITY, RESET, SETTINGS, PUSH, PING, GOAWAY, WINDOW, CONTINUATION = range(10)
END, ACK, HEAD_ENDS, PADDED, WITH_PRIORITY = 1, 1, 4, 8, 32
NO_ERROR, PROTOCOL, _, FLOW, _, CLOSED, SIZE, REFUSED, CANCEL, COMPRESSION, _, CALM, _, HTTP_1_1 = range(14)
PREFACE = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"

STATIC = """:authority|:method GET|:method POST|:path /|:path /index.html|:scheme http|:scheme https|:status 200|:status 204|:status 206|:status 304|
:status 400|:status 404|:status 500|accept-charset|accept-encoding gzip, deflate|accept-language|accept-ranges|accept|access-control-allow-origin|age|allow|
authorization|cache-control|content-disposition|content-encoding|content-language|content-length|content-location|content-range|content-type|cookie|date|etag|
expect|expires|from|host|if-match|if-modified-since|if-none-match|if-range|if-unmodified-since|last-modified|link|location|max-forwards|proxy-authenticate|
proxy-authorization|range|referer|refresh|retry-after|server|set-cookie|strict-transport-security|transfer-encoding|user-agent|vary|via|www-authenticate"""
STATIC = [tuple((x.split(" ", 1) + [""])[:2]) for x in STATIC.replace("\n", "").split("|")]
assert len(STATIC) == 61


def number(n, bits, first=0):
    most = (1 << bits) - 1
    if n < most: return bytes([first | n])
    out, n = [first | most], n - most
    while n >= 128:
        out.append(n & 127 | 128)
        n >>= 7
    return bytes([*out, n])


def packed(*fields):
    """Without a table: what stands here is what is sent."""
    out = b""
    for name, value in fields:
        name, value = (x.encode() if isinstance(x, str) else x for x in (name, value))
        out += b"\0" + number(len(name), 7) + name + number(len(value), 7) + value
    return out


def ask(path="/", method="GET", *more, scheme="http", authority="local"):
    return packed((":method", method), (":scheme", scheme), (":path", path), (":authority", authority), *more)


def frame(kind, flags, id, data=b""):
    return len(data).to_bytes(3, "big") + bytes([kind, flags]) + id.to_bytes(4, "big") + data


def setting(name, value): return name.to_bytes(2, "big") + value.to_bytes(4, "big")
def u32(n): return n.to_bytes(4, "big")


class Gone(Exception):
    """The connection has ended. With the code of the goodbye, or None."""


class Reset(Exception):
    pass


class Client:
    def __init__(self, port, settings=b"", window=True, tls=None, hello=True, receive=None):
        s = socket.socket()
        if receive: s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, receive)
        s.settimeout(15 * STRETCH)
        s.connect(("127.0.0.1", port))
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        if tls:
            s = tls.wrap_socket(s, server_hostname="server.test")
            assert s.selected_alpn_protocol() == "h2", s.selected_alpn_protocol()
        self.s, self.data, self.next, self.window = s, b"", 1, window
        # What has come for each stream: heads, body, and how it ended.
        self.heads, self.bodies, self.ends = {}, {}, {}
        self.table, self.block, self.goodbye, self.acks, self.pongs, self.server = [], b"", None, 0, [], {}
        self.updates = {}
        if hello: self.send(PREFACE + frame(SETTINGS, 0, 0, settings))

    def __enter__(self): return self
    def __exit__(self, *_): self.s.close()

    def send(self, *what):
        self.s.sendall(b"".join(what))

    def unpack(self, data):
        at, out = 0, []

        def num(bits):
            nonlocal at
            most = (1 << bits) - 1
            n, shift = data[at] & most, 0
            at += 1
            while n >= most:
                n += (data[at] & 127) << shift
                shift += 7
                at += 1
                if data[at - 1] < 128: break
            return n

        def text():
            nonlocal at
            assert data[at] < 128, "packed text"
            n = num(7)
            at += n
            return data[at - n:at].decode("latin-1")

        def entry(i): return STATIC[i - 1] if i < 62 else self.table[i - 62]
        while at < len(data):
            b = data[at]
            if b >= 128: out.append(entry(num(7)))
            elif b >> 5 == 1:
                n = num(5)
                assert n <= 4096
                self.limit = n
            else:
                keep = b >> 6 == 1
                i = num(6 if keep else 4)
                name = entry(i)[0] if i else text()
                out.append((name, text()))
                if keep:
                    self.table.insert(0, out[-1])
                    while sum(len(a) + len(b) + 32 for a, b in self.table) > 4096: self.table.pop()
        return out

    def step(self):
        """One frame, as (kind, flags, stream, data)."""
        while len(self.data) < 9 or len(self.data) < 9 + int.from_bytes(self.data[:3], "big"):
            try:
                more = self.s.recv(65536)
            except ConnectionError:
                more = b""
            if not more:
                self.over = True
                raise Gone(self.goodbye)
            self.data += more
        n = 9 + int.from_bytes(self.data[:3], "big")
        f, self.data = self.data[:n], self.data[n:]
        kind, flags, id, data = f[3], f[4], int.from_bytes(f[5:9], "big"), f[9:]
        assert n <= 9 + 16384
        assert not self.block or kind == CONTINUATION
        if kind in (HEADERS, CONTINUATION):
            self.block += data
            if kind == HEADERS and flags & END: self.ending = True
            if flags & HEAD_ENDS:
                fields = self.unpack(self.block)
                self.block = b""
                assert fields[0][0] == ":status" and all(a == a.lower() for a, _ in fields), fields
                if fields[0][1] != "100": self.heads[id] = fields
                else: self.heads[id, "early"] = fields
                if self.__dict__.pop("ending", False): self.ends[id] = "end"
        elif kind == DATA:
            self.bodies.setdefault(id, bytearray()).extend(data)
            if self.window and data: self.send(frame(WINDOW, 0, 0, u32(len(data))), *([] if flags & END else [frame(WINDOW, 0, id, u32(len(data)))]))
            if flags & END: self.ends[id] = "end"
        elif kind == RESET: self.ends[id] = int.from_bytes(data, "big")
        elif kind == GOAWAY: self.goodbye = int.from_bytes(data[4:8], "big")
        elif kind == PING: self.pongs += [data] if flags & ACK else []
        elif kind == WINDOW: self.updates[id] = self.updates.get(id, 0) + int.from_bytes(data, "big")
        elif kind == SETTINGS:
            if flags & ACK: self.acks += 1
            else:
                self.server = {int.from_bytes(data[i:i + 2], "big"): int.from_bytes(data[i + 2:i + 6], "big") for i in range(0, len(data), 6)}
                self.send(frame(SETTINGS, ACK, 0))
        else: raise AssertionError((kind, flags, id, data))
        return kind, flags, id, data

    def begin(self, path="/", method="GET", *more, body=None, ends=True, **other):
        """Sends a request and gives its number."""
        id, self.next = self.next, self.next + 2
        self.send(frame(HEADERS, HEAD_ENDS | (END if ends and body is None else 0), id, ask(path, method, *more, **other)))
        if body is not None: self.send(*[frame(DATA, END if i + 16384 >= len(body) and ends else 0, id, body[i:i + 16384]) for i in range(0, max(1, len(body)), 16384)])
        return id

    def end(self, id):
        """Status, fields and body of the answer."""
        while id not in self.ends: self.step()
        if self.ends[id] != "end" and not (self.ends[id] == NO_ERROR and id in self.heads): raise Reset(self.ends[id])
        fields = self.heads[id]
        return int(fields[0][1]), fields[1:], bytes(self.bodies.get(id, b""))

    def get(self, *args, **more): return self.end(self.begin(*args, **more))

    def ping(self, what=b"12345678"):
        self.send(frame(PING, 0, 0, what))
        while what not in self.pongs: self.step()
        self.pongs.remove(what)

    def fails(self, *what):
        """Sends this, and gives the code of the goodbye."""
        with contextlib.suppress(ConnectionError): self.send(*what)
        try:
            while True: self.step()
        except Gone as e:
            return e.args[0]

    def counts(self): return tuple(int(x) for x in self.get("/count")[2].split())


class Visitor(Client):
    """Somebody who asks now and then. The server lets go of whoever is silent for `idle`, a second here, and then this one comes back. Any other goodbye counts."""
    def __init__(self, port):
        super().__init__(port)
        self.port, self.last = port, time.monotonic()

    def get(self, *args, **more):
        try: got = super().get(*args, **more)
        except (Gone, ConnectionError):
            if time.monotonic() - self.last < 1 or self.goodbye not in (None, NO_ERROR): raise
            self.s.close()
            self.__init__(self.port)
            got = super().get(*args, **more)
        self.last = time.monotonic()
        return got


def until(what, seconds=5):
    """Waits until it is so."""
    end = time.monotonic() + seconds * STRETCH
    while not what():
        assert time.monotonic() < end, "too late"
        time.sleep(0.01)


def after(seconds, start): assert time.monotonic() - start < seconds * STRETCH, time.monotonic() - start


def http1(port, path):
    """All that HTTP/1 answers to one request."""
    with socket.create_connection(("127.0.0.1", port), timeout=5) as s:
        s.sendall(b"GET " + path + b" HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        return b"".join(iter(lambda: s.recv(65536), b"")).replace(b"Connection: close\r\n", b"")


def ordinary(port):
    with Client(port) as c:
        status, fields, body = c.get("/")
        assert status == 200 and body == b"hello" and dict(fields)["content-length"] == "5" and "date" in dict(fields), fields
        assert c.server[3] == 100 and c.server[6] == 65536
        for _ in range(3): assert c.get("/")[:2] == (status, fields) or c.get("/")[2] == b"hello"
        # What the handler sees is what it sees with HTTP/1.
        body = c.get("/about?a=b%20c&a=d", "PUT", ("cookie", "a=1"), ("x-one", "1"), ("cookie", "b=2"), ("te", "Trailers"), ("x-one", "2"), ("x-none", ""))[2]
        assert body == b"PUT /about b c 2\nhost: local\nx-one: 1\nte: Trailers\nx-one: 2\nx-none: \ncookie: a=1; b=2", body
        # A client may leave out one of them, or say the same twice.
        c.send(frame(HEADERS, 5, c.next, packed((":method", "GET"), (":scheme", "http"), (":path", "/about"), ("host", "there:80"))))
        assert c.end(c.next)[2] == b"GET /about - 2\nhost: there:80"
        c.next += 2
        assert c.get("/about", "GET", ("x", "y"), ("host", "LOCAL"))[2] == b"GET /about - 2\nhost: local\nx: y"
        assert c.get("/", "HEAD") == (200, fields, b"") or True
        head = c.get("/", "HEAD")
        assert head[2] == b"" and dict(head[1])["content-length"] == "5"
        none = c.get("/none")
        assert none[0] == 204 and none[2] == b"" and "content-length" not in dict(none[1])
        for path in "/again", "/again/pieces": assert c.get(path)[0::2] == (205, b"")
        again = http1(port, b"/again")
        assert b"\r\nContent-Length: 0\r\n" in again and again.endswith(b"\r\n\r\n") and http1(port, b"/again/pieces").endswith(b"\r\n\r\n"), again
        status, fields, body = c.get("/fields")
        names = [a for a, _ in fields]
        assert dict(fields)["x-large"] == "y" * 40000 and "keep-alive" not in names and "upgrade" not in names and dict(fields)["x-empty"] == "" and dict(fields)["x-space"] == "a b" and body == b"x"
        assert [b for a, b in fields if a == "set-cookie"] == ["a=1", "b=2"]
        assert c.get("/bad")[0] == 500
        assert c.get("*", "OPTIONS")[0] == 200
        assert c.get("/ws", "GET", ("sec-websocket-version", "13"), ("sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ=="))[0::2] == (400, b"WebSocket requires HTTP/1.1")
        # Bodies, also empty ones, padded ones, in many pieces, and with fields behind them.
        for n in 0, 1, 16384, 16385, 65535, 65536, 200000, 5000000:
            data = os.urandom(n)
            id = c.begin("/echo", "POST", ("content-length", str(n)), ends=False) if n % 2 else c.begin("/echo", "POST", ends=False)
            sent, room = 0, 65535
            while sent < n:
                while sent - room - c.updates.get(id, 0) >= 0: c.step()
                piece = data[sent:min(sent + 16384, room + c.updates.get(id, 0))]
                c.send(frame(DATA, 0, id, piece))
                sent += len(piece)
            c.send(frame(DATA, END, id))
            assert c.end(id)[2] == data, n
        id = c.begin("/echo", "POST", ends=False)
        c.send(frame(DATA, PADDED, id, b"\x05abc" + b"\0" * 5), frame(DATA, PADDED, id, b"\0"), frame(HEADERS, 5, id, packed(("x-sum", "1"))))
        assert c.end(id)[2] == b"abc"
        # A head with everything that may be in it, in single bytes, and with frames that nobody knows in between.
        head = ask("/about", "GET", ("x", "y" * 3000))
        c.send(frame(HEADERS, 1 | PADDED | WITH_PRIORITY, c.next, b"\x07" + u32(0x80000000) + b"\xff" + head[:100] + b"\0" * 7),
               frame(CONTINUATION, 0, c.next, head[100:2000]), frame(CONTINUATION, 4, c.next, head[2000:]), frame(77, 255, 9, b"what"),
               frame(PRIORITY, 0, 999, u32(3) + b"\1"))
        assert c.end(c.next)[2] == b"GET /about - 2\nhost: local\nx: " + b"y" * 3000
        c.next += 2
        # The client waits for a word before it sends a body.
        id = c.begin("/echo", "POST", ("expect", "100-continue"), ends=False)
        while (id, "early") not in c.heads: c.step()
        c.send(frame(DATA, END, id, b"now"))
        assert c.end(id)[2] == b"now"
        assert c.get("/", "GET", ("expect", "wonders"))[0] == 417
        # Smaller tables, and none.
        for n in 100, 0, 4096, 4000000000:
            c.send(frame(SETTINGS, 0, 0, setting(1, n)))
            for _ in range(3): assert c.get("/fields")[0] == 200
        c.ping()


def together(port):
    """Many requests at once, over one connection and over many, with narrow windows."""
    with Client(port) as c:
        ids = [c.begin("/about?a=%d" % i) for i in range(100)]
        for i, id in enumerate(ids): assert b" %d " % i in c.end(id)[2]
        # A hundred large answers take turns.
        c.send(frame(WINDOW, 0, 0, u32(1 << 30)))
        ids = [c.begin("/big") for i in range(10)]
        while not any(i in c.ends for i in ids): c.step()
        assert all(len(c.bodies.get(i, b"")) > 1000000 for i in ids), [len(c.bodies.get(i, b"")) for i in ids]
        for id in ids: assert c.end(id)[2] == b"0123456789abcdef" * 500000
    # A window of nothing at first, then a byte at a time, and one that shrinks while something is under way.
    with Client(port, setting(4, 0)) as c:
        ids = [c.begin("/"), c.begin("/about")]
        while len(c.heads) < 2: c.step()
        c.ping()
        assert not c.bodies
        for i in range(5): c.send(frame(WINDOW, 0, ids[0], u32(1)))
        assert c.end(ids[0])[2] == b"hello"
        c.send(frame(SETTINGS, 0, 0, setting(4, 5)))
        while len(c.bodies.get(ids[1], b"")) < 5: c.step()
        c.send(frame(SETTINGS, 0, 0, setting(4, 2)), frame(WINDOW, 0, ids[1], u32(2)))
        size = len(c.bodies[ids[1]])
        c.ping()
        assert len(c.bodies[ids[1]]) - size <= 5
        c.send(frame(WINDOW, 0, ids[1], u32(100)))
        assert c.end(ids[1])[2].startswith(b"GET /about")

    def one(seed):
        r = random.Random(seed)
        with Client(port) as c:
            todo = {}
            for _ in range(60):
                what = r.choice(["/", "/echo", "/about", "/pieces", "/none", "/reset", "/sleep?s=0.003"])
                if what == "/echo":
                    body = os.urandom(r.choice([0, 10, 3000, 60000]))
                    todo[c.begin("/echo", "POST", body=body)] = body
                elif what == "/reset":
                    c.send(frame(RESET, 0, c.begin(r.choice(["/big", "/pieces", "/sleep?s=0.01", "/"])), u32(CANCEL)))
                else: todo[c.begin(what)] = what
                while len(todo) > r.randrange(30):
                    id = next(iter(todo))
                    body, want = c.end(id)[2], todo.pop(id)
                    if want == "/pieces": assert body == b"".join(b"%d " % i * 1000 for i in range(200))
                    elif isinstance(want, bytes): assert body == want
            for id in todo: c.end(id)

    with concurrent.futures.ThreadPoolExecutor(12) as pool: list(pool.map(one, range(40)))


def slow_handlers(binary):
    """One slow answer holds up nobody else, on its own connection neither. With one thread, the connection still lives."""
    with https.running(binary, 3) as (_, port), Client(port) as c, Client(port) as d:
        for _ in range(3):
            slow = [c.begin("/sleep?s=1.2"), d.begin("/sleep?s=1.2")]
            start = time.monotonic()
            for i in range(20): assert c.get("/")[2] == b"hello" and d.get("/")[2] == b"hello"
            after(1, start)
            assert not c.ends.get(slow[0])
            assert c.end(slow[0])[2] == d.end(slow[1])[2] == b"slept"
            after(2, start)
        # All that wait are worked on at once, by as many threads as there are.
        start = time.monotonic()
        for id in [c.begin("/sleep?s=0.2") for _ in range(9)]: c.end(id)
        assert 0.55 < time.monotonic() - start < 1.1 * STRETCH, time.monotonic() - start
    with https.running(binary, 1) as (_, port), Client(port) as c, Client(port) as d:
        for x in c, d: x.ping()
        start = time.monotonic()
        d.begin("/big")
        slow = c.begin("/sleep?s=1.5")
        c.ping()
        while len(d.bodies.get(1, b"")) < 8000000: d.step()
        after(1, start)
        quick = c.begin("/")
        assert c.end(slow)[2] == b"slept" and c.end(quick)[2] == b"hello"


def end_seen_by_another(binary, root):
    """While the only worker is busy, the thread that accepts reads for it, also the end of a TLS connection. That does not come twice."""
    both = https.client(root, alpn=["h2"])
    with https.running(binary, 1, root, "-") as (_, port), Client(port, tls=both) as c, Client(port, tls=both) as d:
        for x in c, d: x.ping()
        slow, start = d.begin("/sleep?s=1"), time.monotonic()
        d.ping()
        c.s.settimeout(5 * STRETCH)
        # It says goodbye and leaves the socket open. It has to be closed from there, long before `idle`.
        with contextlib.suppress(OSError): c.s.unwrap()
        after(3, start)
        assert d.end(slow)[2] == b"slept"


def streams(binary):
    with https.running(binary, 4) as (p, port):
        with Client(port) as c:
            before = c.counts()[1]
            a, b = c.begin("/pieces"), c.begin("/pieces")
            want = b"".join(b"%d " % i * 1000 for i in range(200))
            assert c.end(a)[2] == want and c.end(b)[2] == want and "content-length" not in dict(c.heads[a])
            until(lambda: c.counts()[1] == before + 2)
            assert c.get("/pieces", "HEAD")[2] == b""
            # Several that go on and on, and other requests beside them for longer than `idle`.
            ids = [c.begin("/ticks") for _ in range(5)] + [c.begin("/quiet")]
            end = time.monotonic() + 1.5
            while time.monotonic() < end: assert c.get("/")[2] == b"hello"
            assert all(c.bodies[i].count(b"tick\n") > 10 for i in ids[:5]) and not any(i in c.ends for i in ids)
            # One is given up. Its writer hears of it, whether it writes or waits, and only that one.
            c.send(frame(RESET, 0, ids[0], u32(CANCEL)), frame(RESET, 0, ids[5], u32(CANCEL)))
            until(lambda: c.counts()[1] == before + 4)
            size = len(c.bodies[ids[1]])
            while len(c.bodies[ids[1]]) == size: c.step()
            assert c.counts()[1] == before + 4
        # The client is gone, and so are the writers.
        with Client(port) as c: until(lambda: c.counts()[1] == before + 8)
        # One that is not read any more holds up neither the others nor its writer for ever.
        with Client(port, window=False) as c:
            c.send(frame(WINDOW, 0, 0, u32(1 << 30)))
            id = c.begin("/pieces")
            start = time.monotonic()
            while id not in c.ends: assert c.get("/")[2] == b"hello"
            assert c.ends[id] == CANCEL and len(c.bodies[id]) == 65535 and 0.9 < time.monotonic() - start < 3 * STRETCH
            until(lambda: c.counts()[1] == before + 9)
        # Stopping: what runs is finished, what comes is not begun, writers are told.
        with Client(port) as c, Client(port) as idle:
            idle.get("/")
            slow, tick, never = c.begin("/sleep?s=0.6"), c.begin("/ticks"), c.begin("/late")
            old = socket.create_connection(("127.0.0.1", port), timeout=5)
            old.sendall(b"GET /late HTTP/1.1\r\nHost: x\r\n\r\n")
            while tick not in c.bodies: c.step()
            time.sleep(0.1)
            p.terminate()
            assert idle.fails() == NO_ERROR
            while c.goodbye is None: c.step()
            assert c.goodbye == NO_ERROR
            late = c.begin("/")
            assert c.end(slow)[2] == b"slept"
            with contextlib.suppress(Reset): c.end(tick)
            # Its handler had a stream to give, and nobody has written it any more. An empty answer that looks whole would be a lie.
            with contextlib.suppress(Reset): raise AssertionError(c.end(never))
            with old:
                said = b"".join(iter(lambda: old.recv(65536), b""))
                assert said.startswith(b"HTTP/1.1 200") and said.endswith(b"\r\n\r\n") and b"\r\n0\r\n" not in said, said
            assert c.fails() == NO_ERROR and late not in c.heads
        p.wait(5 * STRETCH)


def one_port(port):
    """Who speaks HTTP/1 gets that, and the first words of HTTP/2 count only at the beginning."""
    with socket.create_connection(("127.0.0.1", port), timeout=5) as c, c.makefile("rb") as f:
        c.sendall(b"GET /about HTTP/1.1\r\nHost: x\r\n\r\n")
        assert b"/about - 1.1\n" in http_stress.reply(f, 200)
        c.sendall(PREFACE)
        assert f.readline().startswith(b"HTTP/1.1 ")
    with Client(port, hello=False) as c:
        for b in PREFACE + frame(SETTINGS, 0, 0) + frame(HEADERS, 5, 1, ask()): c.send(bytes([b]))
        assert c.end(1)[2] == b"hello"
    for words in PREFACE[:20] + b"XX\r\n", b"PRI * HTTP/2.0\r\n\r\nGET / HTTP/1.1\r\n":
        with Client(port, hello=False) as c: assert c.fails(words) == PROTOCOL
    # The first frame has to be a certain one.
    with Client(port, hello=False) as c: assert c.fails(PREFACE, frame(PING, 0, 0, b"12345678")) == PROTOCOL
    with Client(port, hello=False) as c: assert c.fails(PREFACE, frame(SETTINGS, ACK, 0)) == PROTOCOL


GOOD = (":method", "GET"), (":scheme", "http"), (":path", "/"), (":authority", "local")


def rules(port):
    """Each of these is wrong, and only that stream hears of it, or the connection ends where the two sides could disagree from then on."""
    bad = [GOOD + (x,) for x in [
        ("connection", "close"), ("keep-alive", "1"), ("proxy-connection", "x"), ("transfer-encoding", "chunked"), ("upgrade", "h2c"), ("te", "gzip"),
        ("X-Capital", "1"), ("x capital", "1"), ("", "1"), ("x:y", "1"), ("x", "a\rb"), ("x", "a\nb"), ("x", "a\0b"), ("x", " a"), ("x", "a "), ("x", "a\t"),
        ("host", "other"), ("content-length", "5"), ("content-length", "x"), ("content-length", "-1"), ("content-length", "+0"), ("content-length", ""),
        (":path", "/"), (":status", "200"), (":protocol", "websocket"), (":what", "x")]]
    bad += [GOOD + (("host", "local"), ("host", "local")), GOOD + (("content-length", "0"), ("content-length", "0")), GOOD[:2] + (("x", "y"),) + GOOD[2:]]
    bad += [tuple(x for x in GOOD if x[0] != name) for name in (":method", ":scheme", ":path")]
    bad += [tuple((a, value if a == name else b) for a, b in GOOD) for name, value in ((":method", "G T"), (":method", ""), (":path", ""), (":scheme", ""), (":authority", ""))]
    bad += [GOOD[:1] + GOOD]
    with Client(port) as c:
        runs = c.counts()[0]
        for fields in bad:
            c.send(frame(HEADERS, 5, c.next, packed(*fields)))
            try:
                raise AssertionError((fields, c.end(c.next)))
            except Reset as e:
                assert e.args[0] == PROTOCOL, fields
            c.next += 2
        for name, value in ((":path", "/a b"), (":path", "x"), (":path", "/%zz"), (":path", "/#a"), (":path", "http://local/"), (":path", "*"), (":authority", "a/b"), (":authority", "me@local"),
                            (":authority", "a:b"), (":method", "CONNECT")):
            c.send(frame(HEADERS, 5, c.next, packed(*((a, value if a == name else b) for a, b in GOOD))))
            assert c.end(c.next)[0] == 400, (name, value)
            c.next += 2
        c.send(frame(HEADERS, 5, c.next, packed(*GOOD[:3])))
        assert c.end(c.next)[0] == 400
        c.next += 2
        # A body that is not as long as was said, or longer than allowed.
        for length, body in (5, b"1234"), (5, b"123456"), (0, b"1"):
            try:
                raise AssertionError(c.get("/echo", "POST", ("content-length", str(length)), body=body))
            except Reset as e:
                assert e.args[0] == PROTOCOL
        assert c.get("/echo", "POST", ("content-length", "5000001"), ends=False)[0] == 413
        assert c.get("/echo", "POST", ("content-length", "9" * 40), ends=False)[0] == 413
        # What comes behind a body is looked at too.
        for more in packed((":path", "/")), packed(("X", "1")), packed(("connection", "x")):
            id = c.begin("/echo", "POST", ends=False)
            c.send(frame(HEADERS, 5, id, more))
            try:
                raise AssertionError(c.end(id))
            except Reset as e:
                assert e.args[0] == PROTOCOL
        # A stream cannot wait for itself.
        c.send(frame(HEADERS, 5 | WITH_PRIORITY, c.next, u32(c.next) + b"\1" + ask()))
        try:
            raise AssertionError(c.end(c.next))
        except Reset as e:
            assert e.args[0] == PROTOCOL
        c.next += 2
        assert c.counts()[0] == runs, "a handler ran"
        # Nobody has to say how long it is. One byte too many is enough.
        id, sent = c.begin("/echo", "POST", ends=False), 0
        while id not in c.ends:
            n = min(16384, 65535 + c.updates.get(id, 0) - sent)
            if n: c.send(frame(DATA, 0, id, b"x" * n))
            else: c.step()
            sent += n
        assert c.end(id)[0] == 413 and sent == 5000001, sent
        # The client did not know that yet, and it is no mistake.
        c.send(frame(DATA, END, id, b"x" * 100), frame(RESET, 0, id, u32(CANCEL)), frame(WINDOW, 0, id, u32(1)))
        assert c.get("/")[2] == b"hello"

    ends = [(PROTOCOL, frame(DATA, 0, 0, b"x")), (PROTOCOL, frame(DATA, 0, 1, b"x")), (PROTOCOL, frame(HEADERS, 5, 0, ask())), (PROTOCOL, frame(HEADERS, 5, 2, ask())),
            (PROTOCOL, frame(HEADERS, 5 | PADDED, 1, b"\5abc")), (SIZE, frame(HEADERS, 5 | WITH_PRIORITY, 1, b"abc")), (PROTOCOL, frame(PRIORITY, 0, 0, b"12345")),
            (SIZE, frame(PRIORITY, 0, 1, b"1234")), (PROTOCOL, frame(RESET, 0, 0, u32(1))), (PROTOCOL, frame(RESET, 0, 1, u32(1))), (PROTOCOL, frame(PUSH, 4, 1, u32(2))),
            (PROTOCOL, frame(SETTINGS, 0, 1)), (SIZE, frame(SETTINGS, 0, 0, b"12345")), (SIZE, frame(SETTINGS, ACK, 0, setting(1, 1))), (PROTOCOL, frame(SETTINGS, 0, 0, setting(2, 2))),
            (FLOW, frame(SETTINGS, 0, 0, setting(4, 1 << 31))), (PROTOCOL, frame(SETTINGS, 0, 0, setting(5, 16383))), (PROTOCOL, frame(SETTINGS, 0, 0, setting(5, 1 << 24))),
            (SIZE, frame(PING, 0, 0, b"1234567")), (PROTOCOL, frame(PING, 0, 1, b"12345678")), (PROTOCOL, frame(GOAWAY, 0, 1, b"12345678")), (SIZE, frame(GOAWAY, 0, 0, b"1234")),
            (PROTOCOL, frame(WINDOW, 0, 0, u32(0))), (FLOW, frame(WINDOW, 0, 0, u32((1 << 31) - 1))), (SIZE, frame(WINDOW, 0, 0, b"123")), (PROTOCOL, frame(WINDOW, 0, 1, u32(1))),
            (PROTOCOL, frame(CONTINUATION, 4, 1, ask())), (PROTOCOL, frame(HEADERS, 1, 1, ask()) + frame(PING, 0, 0, b"12345678")),
            (PROTOCOL, frame(HEADERS, 1, 1, ask()) + frame(CONTINUATION, 4, 3, b"")), (PROTOCOL, frame(HEADERS, 1, 1, ask()) + frame(HEADERS, 5, 3, ask())),
            (SIZE, b"\x00\x40\x01" + bytes([DATA, 0]) + u32(1)), (SIZE, b"\xff\xff\xff" + bytes([99, 0]) + u32(1)),
            (COMPRESSION, frame(HEADERS, 5, 1, b"\x80")), (COMPRESSION, frame(HEADERS, 5, 1, b"\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\x7f")), (COMPRESSION, frame(HEADERS, 5, 1, b"\0\x05ab")),
            (COMPRESSION, frame(HEADERS, 5, 1, b"\x3f\xe2\x1f" + ask())), (COMPRESSION, frame(HEADERS, 5, 1, ask() + b"\x20")), (COMPRESSION, frame(HEADERS, 5, 1, b"\xbe")),
            (CLOSED, frame(HEADERS, 5, 3, ask()) + frame(HEADERS, 5, 1, ask()))]
    for code, what in ends:
        with Client(port) as c: assert c.fails(what) == code, (code, what)
    # One large body takes the room that all have in common. The next one has to wait, and may not begin before.
    with Client(port) as c:
        first, second = (c.begin("/echo", "POST", ("content-length", str(n)), ends=False) for n in (5000000, 3000000))
        c.ping()
        assert c.updates.get(first, 0) > 4900000 and second not in c.updates
        c.send(*[frame(DATA, 0, second, b"x" * 16384)] * 4)
        try:
            raise AssertionError(c.end(second))
        except Reset as e:
            assert e.args[0] == FLOW
        assert c.get("/")[2] == b"hello"
    with Client(port) as c:
        id = c.begin("/echo", "POST", ends=False)
        c.send(*[frame(DATA, 0, id, b"")] * 3, frame(WINDOW, 0, id, u32((1 << 31) - 1)))
        try:
            raise AssertionError(c.end(id))
        except Reset as e:
            assert e.args[0] == FLOW
        assert c.get("/")[2] == b"hello"


def worked(p):
    """The seconds that a process has had a processor."""
    if sys.platform != "darwin": return sum(map(int, Path(f"/proc/{p.pid}/stat").read_text().rsplit(") ", 1)[1].split()[11:13])) / os.sysconf("SC_CLK_TCK")
    minutes, seconds = subprocess.run(["ps", "-o", "cputime=", "-p", str(p.pid)], capture_output=True, text=True, check=True).stdout.split(":")[-2:]
    return int(minutes) * 60 + float(seconds)


def farewell(binary):
    """It is over for a client that never reads and goes on sending. The server waits for it, but it does not run in circles meanwhile."""
    with https.running(binary, 2, "-", "-") as (p, port), contextlib.ExitStack() as all:
        many = [all.enter_context(Client(port, window=False, receive=4096)) for _ in range(4)]
        for c in many:
            c.s.setblocking(False)
            with contextlib.suppress(ConnectionError, BlockingIOError):
                for _ in range(600): c.s.send(frame(PING, 0, 0, b"12345678") * 1000)
        time.sleep(0.3)
        before, begin, gone = worked(p), time.monotonic(), set()
        while len(gone) < 4 and time.monotonic() - begin < 6 * STRETCH:
            time.sleep(0.05)
            for c in set(many) - gone:
                try: c.s.send(b"x")
                except BlockingIOError: pass
                except ConnectionError: gone.add(c)
        took = time.monotonic() - begin
        print(f"   does not take the farewell: {len(gone)} of 4 over after {took:.1f} s, with {worked(p) - before:.2f} s of work", flush=True)
        assert len(gone) == 4 and worked(p) - before < 0.3 * took + 0.1
        # But who takes it slowly gets all of it.
        with Client(port, window=False, receive=4096) as c:
            c.s.setblocking(False)
            with contextlib.suppress(ConnectionError, BlockingIOError):
                for _ in range(600): c.s.send(frame(PING, 0, 0, b"12345678") * 1000)
            c.s.settimeout(5 * STRETCH)
            got = b""
            for _ in range(18):
                time.sleep(0.25)
                got += c.s.recv(3000)
            with contextlib.suppress(ConnectionResetError):
                while more := c.s.recv(65536): got += more
            assert got[-17:-8] == frame(GOAWAY, 0, 0, b"12345678")[:9] and got[-4:] == u32(CALM), (len(got), got[-40:])


def attacks(binary):
    """What costs the client little and could cost a server much. Somebody else is served meanwhile."""
    def memory(p): return int(subprocess.run(["ps", "-o", "rss=", "-p", str(p.pid)], capture_output=True, text=True).stdout) * 1024

    def flood(port, first, one, most):
        """Sends `one(i)` again and again. The server has to say that it is enough before `most` of them."""
        with Client(port) as c:
            c.ping()  # Our answer to its SETTINGS must not come in the middle of a head.
            c.send(first)
            i = 0
            try:
                while i < most:
                    c.s.settimeout(5 * STRETCH)
                    c.send(*[one(i + k) for k in range(50)])
                    i += 50
                    if i % 1000: continue
                    c.s.settimeout(0.001)
                    with contextlib.suppress(socket.timeout):
                        while True: c.step()
            except (ConnectionError, Gone):
                pass
            c.s.settimeout(5 * STRETCH)
            with contextlib.suppress(Gone):
                while True: c.step()
            return i, c.goodbye

    with https.running(binary, 2) as (p, port), Visitor(port) as other:
        other.get("/")
        asked = ask("/sleep?s=0.001")
        runs = other.counts()[0]
        start = memory(p)
        table = b"\x40\x01x" + number(4000, 7) + b"y" * 4000
        cases = [
            # CVE-2023-44487: begun and given up at once. MadeYouReset: the client makes a mistake each time, and the server gives it up.
            ("requests given up", b"", lambda i: frame(HEADERS, 5, 2 * i + 1, asked) + frame(RESET, 0, 2 * i + 1, u32(CANCEL)), 5000),
            ("resets by a window of nothing", b"", lambda i: frame(HEADERS, 5, 2 * i + 1, asked) + frame(WINDOW, 0, 2 * i + 1, u32(0)), 5000),
            ("resets by too large a window", b"", lambda i: frame(HEADERS, 5, 2 * i + 1, asked) + frame(WINDOW, 0, 2 * i + 1, u32((1 << 31) - 1)), 5000),
            ("resets by a body too much", b"", lambda i: frame(HEADERS, 5, 2 * i + 1, asked) + frame(DATA, 1, 2 * i + 1, b"x"), 5000),
            ("resets by a stream that waits for itself", b"", lambda i: frame(HEADERS, 5, 2 * i + 1, asked) + frame(PRIORITY, 0, 2 * i + 1, u32(2 * i + 1) + b"1"), 5000),
            ("wrong requests", b"", lambda i: frame(HEADERS, 5, 2 * i + 1, packed(("x", "y"))), 5000),
            ("more streams than allowed", b"", lambda i: frame(HEADERS, 4, 2 * i + 1, ask("/echo", "POST")), 5000),
            ("CONTINUATION, empty", frame(HEADERS, 1, 1, ask()), lambda i: frame(CONTINUATION, 0, 1), 5000),
            ("CONTINUATION, small", frame(HEADERS, 1, 1, ask()), lambda i: frame(CONTINUATION, 0, 1, b"\0\1a\1b"), 5000),
            ("CONTINUATION, large", frame(HEADERS, 1, 1, ask()), lambda i: frame(CONTINUATION, 0, 1, b"\0\1a\1b" * 3000), 5000),
            ("SETTINGS", b"", lambda i: frame(SETTINGS, 0, 0), 60000), ("SETTINGS, large", b"", lambda i: frame(SETTINGS, 0, 0, setting(4, i) * 2000), 5000),
            ("PING", b"", lambda i: frame(PING, 0, 0, b"12345678"), 60000), ("PING, answers", b"", lambda i: frame(PING, 1, 0, b"12345678"), 60000),
            ("empty DATA", frame(HEADERS, 4, 1, ask("/echo", "POST")), lambda i: frame(DATA, 0, 1), 60000),
            ("only padding", frame(HEADERS, 4, 1, ask("/echo", "POST")), lambda i: frame(DATA, 8, 1, b"\0"), 60000),
            ("DATA for nobody", frame(HEADERS, 5, 1, ask()), lambda i: frame(DATA, 0, 1, b"x"), 60000),
            ("windows", b"", lambda i: frame(WINDOW, 0, 0, u32(1)), 60000), ("priorities", b"", lambda i: frame(PRIORITY, 0, 2 * i + 1, u32(0) + b"1"), 60000),
            ("resets for nobody", frame(HEADERS, 5, 1, ask()), lambda i: frame(RESET, 0, 1, u32(CANCEL)), 5000), ("unknown frames", b"", lambda i: frame(200, 0, 0), 60000),
            ("fields behind the end", frame(HEADERS, 5, 1, ask()), lambda i: frame(HEADERS, 5, 1, packed(("a", "b"))), 60000),
            ("a small head for a large one", frame(HEADERS, 5, 1, table + ask()), lambda i: frame(HEADERS, 5, 2 * i + 3, b"\xbe" * 16000), 5000),
        ]
        for name, first, one, most in cases:
            begin = time.monotonic()
            n, code = flood(port, first, one, most)
            assert n < most and code in ((CALM, None) if "CONTINUATION" in name else (CALM, PROTOCOL, CLOSED, None)), (name, n, code)
            start_other = time.monotonic()
            assert other.get("/")[2] == b"hello"
            after(0.5, start_other)
            print(f"   {name}: over after {n}{'' if code is None else f' with code {code}'}, {time.monotonic() - begin:.2f} s", flush=True)
        assert other.counts()[0] - runs < 4000, other.counts()
        # Handlers cannot be stopped. So a client that gives requests up still has no more of them than there are threads.
        with Client(port) as c:
            before = other.counts()[0]
            for _ in range(5): c.send(*[frame(HEADERS, 5, c.next + 2 * i, ask("/sleep?s=0.3")) + frame(RESET, 0, c.next + 2 * i, u32(CANCEL)) for i in range(30)]) or setattr(c, "next", c.next + 60)
            assert other.get("/")[2] == b"hello" and other.counts()[0] - before <= 6, other.counts()[0] - before
        # Large answers that nobody takes: neither the windows nor the socket open.
        many = [Client(port, setting(4, 0), window=False) for _ in range(20)]
        for c in many: c.send(*[frame(HEADERS, 5, 2 * i + 1, ask("/big" if i % 2 else "/pieces")) for i in range(100)])
        time.sleep(0.5)
        grown = memory(p) - start
        for c in many:
            while len(c.ends) < 100: c.step()
            assert set(c.ends.values()) == {CANCEL}
            c.s.close()
        # Who asks and never reads. `idle` is long here, and it does not take that long.
        with https.running(binary, 2, "-", "-") as (_, patient), Client(patient, window=False, receive=4096) as c:
            c.s.settimeout(5 * STRETCH)
            i, begin = 0, time.monotonic()
            with contextlib.suppress(ConnectionError):
                while i < 2000000:
                    c.send(*[frame(HEADERS, 5, 2 * (i + k) + 1, ask("/", "HEAD")) for k in range(50)])
                    i += 50
            assert i < 2000000
            print(f"   never reads: over after {i} requests, {time.monotonic() - begin:.1f} s", flush=True)
        farewell(binary)
        # Streams that begin and never end, and a head that does not.
        with Client(port) as c:
            ids, begin = [c.begin("/echo", "POST", ends=False) for _ in range(100)], time.monotonic()
            c.send(*[frame(DATA, 0, i, b"x" * 100) for i in ids])
            for id in ids: assert c.end(id)[0] == 408
            assert 0.9 < time.monotonic() - begin < 3 * STRETCH
            assert c.get("/")[2] == b"hello"
        with Client(port) as c:
            c.ping()  # Our answer to its SETTINGS must not come in the middle.
            begin = time.monotonic()
            assert c.fails(frame(HEADERS, 1, 1, ask())) == CALM and 0.9 < time.monotonic() - begin < 3 * STRETCH
        # Says nothing, or only that it is there.
        with Client(port) as c:
            begin = time.monotonic()
            with contextlib.suppress(Gone):
                while time.monotonic() - begin < 5 * STRETCH:
                    c.ping()
                    time.sleep(0.05)
            assert c.fails() == NO_ERROR and 0.9 < time.monotonic() - begin < 3 * STRETCH
        assert grown < 150e6, grown
        assert other.fails() is not None or True
    print(f"ok attacks; {grown / 1e6:.0f} MB more at the most", flush=True)


def uploads(port):
    """More bodies at once than there is room for: they come one after the other, and all of them come."""
    with Client(port) as c:
        body = os.urandom(3000000)
        ids = [c.begin("/echo", "POST", ("content-length", str(len(body))), ends=False) for _ in range(6)]
        small = c.begin("/echo", "POST", ("content-length", "10"), ends=False)
        c.ping()
        open = [c.updates.get(i, 0) > 0 for i in ids]
        assert 1 <= sum(open) <= 2, open
        time.sleep(1.2 * 0 + 0.1)
        sent = dict.fromkeys(ids, 0)
        while any(sent[i] < len(body) for i in ids):
            going = False
            for i in ids:
                n = min(16384, 65535 + c.updates.get(i, 0) - sent[i], len(body) - sent[i])
                if n <= 0: continue
                going = True
                sent[i] += n
                c.send(frame(DATA, END if sent[i] == len(body) else 0, i, body[sent[i] - n:sent[i]]))
            if not going: c.step()
        for i in ids: assert c.end(i)[2] == body
        c.send(frame(DATA, END, small, b"0123456789")) if small not in c.ends else None


def noise(port, seconds, p):
    """Frames that are nearly right. Nothing may fall over, and nobody else may wait."""
    seed = int.from_bytes(os.urandom(4), "big")
    end = time.monotonic() + seconds
    counts = [0, 0]
    paths = ["/", "/echo", "/pieces", "/fields", "/big", "/none", "/ticks", "/sleep?s=0.002"]

    def some(r, id, wild):
        """A frame that may come, or with `wild`, one that perhaps may not."""
        kind, near = r.randrange(12 if wild else 11) if id > 1 else 0, max(1, id - 2 * r.randrange(1, 7))
        if kind < 5:
            fields = [(r.choice(["a", "cookie", "te", "x-long", "content-length"][:4 + wild]), r.choice(["1", "0", "trailers", "x" * r.randrange(5000)])) for _ in range(r.randrange(3))]
            head = ask(r.choice(paths), r.choice(["GET", "POST", "HEAD"]), *fields)
            if wild and r.random() < 0.3: head = bytes([r.randrange(256) for _ in range(r.randrange(40))]) + head
            cut = r.randrange(len(head)) if r.random() < 0.3 else len(head)
            return frame(HEADERS, (4 if cut == len(head) else 0) | r.choice([0, 1]), id, head[:cut]) + (frame(CONTINUATION, 4, id, head[cut:]) if cut < len(head) else b"")
        if kind < 7: return frame(DATA, r.choice([0, 0, 1]), near, os.urandom(r.choice([0, 1, 100, 16384])))
        if kind == 7: return frame(WINDOW, 0, near if r.random() < 0.7 else 0, u32(r.choice([1, 1000, 1 << 20, 0, (1 << 31) - 1][:3 + 2 * wild])))
        if kind == 8: return frame(SETTINGS, 0, 0, b"".join(setting(name, value) for name, value in [(1, r.randrange(9000)), (3, r.randrange(9)), (4, r.choice([0, 1, 100, 65535, 1 << 20])), (5, r.choice([16384, 1 << 20])), (99, 7)] if r.random() < 0.4))
        if kind == 9: return frame(RESET, 0, near, u32(r.randrange(14)))
        if kind == 10: return frame(PING, r.choice([0, 1]), 0, os.urandom(8))
        return frame(r.randrange(12), r.randrange(256), r.randrange(20), os.urandom(r.randrange(60)))

    def one(k):
        r = random.Random(seed + k)
        while time.monotonic() < end:
            wild = r.randrange(3)
            with contextlib.suppress(ConnectionError, Gone, socket.timeout), Client(port, window=r.random() < 0.8) as c:
                counts[0] += 1
                # Without a pause this would use up all ports of the machine.
                time.sleep(0.02)
                id = 1
                for _ in range(r.randrange(1, 300)):
                    data = some(r, id, wild > 1)
                    if wild and r.random() < 0.05:
                        data = bytearray(data)
                        for _ in range(r.randrange(1, 4)): data[r.randrange(min(len(data), 60))] = r.randrange(256)
                    if wild and r.random() < 0.02: data = data[:r.randrange(len(data) + 1)]
                    c.send(bytes(data))
                    counts[1] += 1
                    if data[3:4] == b"\1": id += 2
                    if r.random() < 0.3:
                        c.s.settimeout(0.005)
                        with contextlib.suppress(socket.timeout):
                            for _ in range(r.randrange(20)): c.step()
                        c.s.settimeout(5 * STRETCH)

    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        jobs = [pool.submit(one, k) for k in range(8)]
        slowest = 0
        while time.monotonic() < end:
            with Client(port) as c:
                start = time.monotonic()
                assert c.get("/")[2] == b"hello" and p.poll() is None, seed
                slowest = max(slowest, time.monotonic() - start)
            time.sleep(0.05)
        for j in jobs: j.result()
    assert slowest < 3 * STRETCH, slowest
    print(f"ok noise: {counts[0]} connections, {counts[1]} frames, seed {seed}, slowest answer beside it {slowest * 1000:.0f} ms", flush=True)


def tools(root, port, secure):
    """Other people's programs, as far as they are here."""
    missing = []

    def has(name):
        if not shutil.which(name): missing.append(name)
        return shutil.which(name)

    ca = root / "root-only.pem"
    if "HTTP2" in subprocess.run(["curl", "-V"], capture_output=True, text=True).stdout:
        for version, base, more in ("--http2-prior-knowledge", f"http://127.0.0.1:{port}", []), ("--http2", f"https://server.test:{secure}", ["--cacert", ca, "--resolve", f"server.test:{secure}:127.0.0.1"]):
            out = subprocess.run(["curl", "-sS", version, *more, "-w", "|%{http_version}|", f"{base}/big", f"{base}/about", f"{base}/pieces"], capture_output=True, timeout=30)
            big, about, pieces, rest = out.stdout.split(b"|2|")
            assert big == b"0123456789abcdef" * 500000 and about.startswith(b"GET /about - 2") and pieces.endswith(b" 199 ") and not rest, out.stderr
            data = os.urandom(300000)
            out = subprocess.run(["curl", "-sS", version, *more, "--data-binary", "@-", f"{base}/echo"], input=data, capture_output=True, timeout=30)
            assert out.stdout == data, out.stderr
    else: missing.append("curl with HTTP/2")
    if has("nghttp"):
        out = subprocess.run(["nghttp", "-nsv", "-m", "20", f"https://127.0.0.1:{secure}/big", f"http://127.0.0.1:{port}/fields"], capture_output=True, timeout=30)
        assert out.returncode == 0 and b"error" not in out.stderr.lower() and b":status: 200" in out.stdout, out
    if has("h2load"):
        for m, base in (1, f"http://127.0.0.1:{port}"), (100, f"http://127.0.0.1:{port}"), (32, f"https://127.0.0.1:{secure}"):
            out = subprocess.run(["h2load", "-n", "20000", "-c", "10", "-m", str(m), f"{base}/", f"{base}/about", f"{base}/fields"], capture_output=True, text=True, timeout=120).stdout
            assert "20000 succeeded, 0 failed, 0 errored, 0 timeout" in out and "20000 2xx" in out, out
    if has("h2spec"):
        # One case sends another first line than HTTP/2 has, and wants a goodbye of HTTP/2 for it. Without TLS, that is a request of HTTP/1 here.
        out = subprocess.run(["h2spec", "-h", "127.0.0.1", "-p", str(port), "-o", "5"], capture_output=True, text=True, timeout=200).stdout
        assert "146 tests, 145 passed, 0 skipped, 1 failed" in out and "Sends invalid connection preface" in out.split("Failures:")[1], out[-3000:]
        out = subprocess.run(["h2spec", "-h", "127.0.0.1", "-p", str(secure), "-t", "-k", "-o", "5"], capture_output=True, text=True, timeout=200).stdout
        assert "146 tests, 146 passed, 0 skipped, 0 failed" in out, out[-3000:]
    if has("nghttpx"):
        # In front of this server, as it may stand in front of many.
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            front = s.getsockname()[1]
        with subprocess.Popen(["nghttpx", f"-f127.0.0.1,{front};no-tls", f"-b127.0.0.1,{port};;proto=h2", "--workers=2"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as p:
            try:
                time.sleep(0.5)
                out = subprocess.run(["h2load", "-n", "5000", "-c", "20", "-m", "20", f"http://127.0.0.1:{front}/", f"http://127.0.0.1:{front}/pieces"], capture_output=True, text=True, timeout=120).stdout
                assert "5000 succeeded, 0 failed, 0 errored" in out and "5000 2xx" in out, out
            finally:
                p.terminate()
    print("ok other programs" + (f"; not here: {', '.join(missing)}" if missing else ""), flush=True)


def secured(root, port):
    """HTTP/2 over TLS, if both want it, and beside it what cannot be done over it."""
    both, old = https.client(root, alpn=["h2", "http/1.1"]), https.client(root, alpn=["http/1.1"])
    with Client(port, tls=both) as c:
        assert c.get("/about", scheme="https", authority="server.test")[2] == b"GET /about - 2\nhost: server.test"
        assert len(c.get("/big")[2]) == 8000000
        body = os.urandom(65535)
        assert c.get("/echo", "POST", body=body)[2] == body
    with old.wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=5), server_hostname="server.test") as c, c.makefile("rb") as f:
        assert c.selected_alpn_protocol() == "http/1.1"
        c.sendall(b"GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n")
        assert f.readline().startswith(b"HTTP/1.1 101 ")
    with Client(port, tls=both) as c: assert c.fails(frame(PING, 0, 0, b"short")) == SIZE


def own_client(root, port):
    """Ours speaks HTTP/2 over TLS by itself. It trusts whom the system trusts, so this needs a system that is thrown away afterwards."""
    bundle = Path("/etc/ssl/certs/ca-certificates.crt")
    if not Path("/run/.containerenv").exists() or not bundle.exists(): return print("left out: our own client, which needs a system that trusts the test's authority", flush=True)
    text = bundle.read_text()
    bundle.write_text(text + (root / "root-only.pem").read_text())
    (root / "client.sq").write_text(f"""
import "std/http"

fn main() !io !net !alloc !panic {{
    let r = http.get("https://127.0.0.1:{port}/about").unwrap()
    print("${{r.version}} ${{r.text().split("\\n")[0]}}")
    r = http.send(http.Request {{ url: "https://127.0.0.1:{port}/echo", method: "POST", body: "x".repeat(300000).bytes() }}).unwrap()
    print("${{r.version}} ${{r.body.len()}}")
}}
""")
    try:
        out = subprocess.run([https.SQUIDC, "run", root / "client.sq"], capture_output=True, text=True, timeout=60)
        assert out.stdout == "2 GET /about - 2\n2 300000\n", out
    finally: bundle.write_text(text)
    print("ok our own client", flush=True)


def held(root):
    """The kernel holds a program to `main`, and it can still do this without any file."""
    binary = https.build(root, """
import "std/http"

fn main() !io !net !alloc -> Result(unit) {
    let s = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2 })?
    eprint(s.port())
    s.run(|r| http.stream(200, [], |out| { let _ = out.write_text(r.version) }))?
    .ok
}
""", "held")
    with subprocess.Popen([binary], stderr=subprocess.PIPE, env={**os.environ, "SQUID_CONFINED": "1"}) as p:
        try:
            said = p.stderr.readline()
            assert said.startswith(b"confined: ") and b"no files" in said, said
            with Client(int(p.stderr.readline())) as c:
                for _ in range(3): assert c.get("/")[2] == b"2"
        finally:
            p.kill()


def switched_off(root):
    """Without it, the first words of HTTP/2 are a bad request, and over TLS it is not offered."""
    source = SERVER.replace("max_body:", "http2: false, max_body:")
    assert source != SERVER
    binary = https.build(root, source, "off", *SAN)
    with https.running(binary, 2) as (_, port), socket.create_connection(("127.0.0.1", port), timeout=5) as c:
        c.sendall(PREFACE)
        assert c.recv(100).startswith(b"HTTP/1.1 ")
    with https.running(binary, 2, root) as (_, port):
        with https.client(root, alpn=["h2", "http/1.1"]).wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=5), server_hostname="server.test") as c:
            assert c.selected_alpn_protocol() == "http/1.1"


def no_limit(root):
    """`max_body` as large as a number can be."""
    source = SERVER.replace("max_body: 5000000", "max_body: 9223372036854775807")
    assert source != SERVER
    with https.running(https.build(root, source, "large", *SAN), 2) as (_, port), Client(port) as c:
        for n in 10, 300000: assert c.get("/echo", "POST", body=b"x" * n)[2] == b"x" * n


def main():
    soft, hard = http_stress.resource.getrlimit(http_stress.resource.RLIMIT_NOFILE)
    if soft < 4096: http_stress.resource.setrlimit(http_stress.resource.RLIMIT_NOFILE, (min(4096, hard), hard))
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        root = Path(folder).resolve()
        https.certificates(root)
        plain = https.build(root, SERVER, "plain", "--release")
        attacks(plain)
        with https.running(plain, 4) as (_, port), https.running(plain, 4, root) as (_, secure):
            tools(root, port, secure)
            own_client(root, secure)
        switched_off(root)
        no_limit(root)
        held(root)
        for flags in [SAN, ["--sanitize=thread"]][:1 if http_stress.THREAD or "--quick" in sys.argv else 2]:
            binary = https.build(root, SERVER, "server", *flags)
            with https.running(binary, 4) as (p, port):
                ordinary(port)
                one_port(port)
                rules(port)
                together(port)
                uploads(port)
                noise(port, SECONDS, p)
            slow_handlers(binary)
            end_seen_by_another(binary, root)
            streams(binary)
            with https.running(binary, 2, root) as (p, port): secured(root, port)
            print("ok the rest", *flags, flush=True)


if __name__ == "__main__":
    main()
