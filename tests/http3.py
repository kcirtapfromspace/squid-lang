"""HTTP/3: what http2.py asks of HTTP/2, and what is different over QUIC. quic.py is the client that says exactly what it is told; it needs
OpenSSL 3.5, as the server does. Other people's programs (curl, aioquic, h2load) come at the end, as far as they are there.
--seconds=60 for a longer look at random frames, --quick without the second sanitizer."""
import asyncio
import concurrent.futures
import contextlib
import os
from pathlib import Path
import random
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import http2
import http_stress
import https
import quic

SAN, STRETCH, SECONDS = http2.SAN, http2.STRETCH, http2.SECONDS
until, after = http2.until, http2.after
SERVER = http2.SERVER.replace("max_body: 5000000,", "max_body: 5000000, http3: true,").replace('"/none" =>', '"/alt" => http.text(200, "x").with_header("alt-Svc", "clear")\n            "/none" =>')
assert "http3: true" in SERVER and "/alt" in SERVER

DATA, HEADERS, CANCEL_PUSH, SETTINGS, PUSH, GOAWAY, MAX_PUSH = 0, 1, 3, 4, 5, 7, 13
CONTROL, PUSHED, ENCODER, DECODER = 0, 1, 2, 3
NO_ERROR, GENERAL, INTERNAL, CREATION, CRITICAL, UNEXPECTED, FRAME, LOAD, ID, BAD_SETTINGS, MISSING, REFUSED, CANCELLED, INCOMPLETE, MESSAGE, CONNECT, FALLBACK = range(256, 273)
PACKING, TABLE_IN, TABLE_OUT = 512, 513, 514

# The same table as the server's: `table` compares that with somebody else's.
TEXT = (https.ROOT / "compiler/lib/std/_qpack.sq").read_text()
TEXT = "".join(re.findall(r'"([^"]*)"', TEXT[TEXT.index("let lines"):TEXT.index("lines.split")]))
STATIC = [tuple((x.split("=", 1) + [""])[:2]) for x in TEXT.split("|")]
assert len(STATIC) == 99


def varint(n, size=0):
    size = size or (1 if n < 64 else 2 if n < 16384 else 4 if n < 1 << 30 else 8)
    return (n | {1: 0, 2: 1, 4: 2, 8: 3}[size] << 8 * size - 2).to_bytes(size, "big")


def frame(kind, data=b""): return varint(kind) + varint(len(data)) + data


def packed(*fields):
    out = b"\0\0"
    for name, value in fields:
        name, value = (x.encode() if isinstance(x, str) else x for x in (name, value))
        out += http2.number(len(name), 3, 0x20) + name + http2.number(len(value), 7) + value
    return out


def ask(path="/", method="GET", *more, scheme="https", authority="local"):
    return frame(HEADERS, packed((":method", method), (":scheme", scheme), (":path", path), (":authority", authority), *more))


def unpack(data):
    at, out = 2, []
    assert data[:2] == b"\0\0"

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

    def text(bits=7):
        nonlocal at
        assert not data[at] >> bits & 1, "packed text"
        n = num(bits)
        at += n
        return data[at - n:at].decode("latin-1")

    while at < len(data):
        b = data[at]
        if b >= 192: out.append(STATIC[num(6)])
        elif b >> 6 == 1:
            assert b & 16
            name = STATIC[num(4)][0]
            out.append((name, text()))
        else:
            assert b >> 5 == 1
            name = text(3)
            out.append((name, text()))
    return out


def frames(data):
    """The whole ones, as (kind, data), and how many bytes those are."""
    at, out = 0, []

    def num():
        nonlocal at
        size = 1 << (data[at] >> 6)
        n = int.from_bytes(data[at:at + size], "big") & (1 << 8 * size - 2) - 1
        at += size
        return n

    good = 0
    with contextlib.suppress(IndexError):
        while at < len(data):
            kind, n = num(), num()
            if at + n > len(data): break
            out.append((kind, bytes(data[at:at + n])))
            good = at = at + n
    return out, good


class Reset(Exception):
    pass


Gone = quic.Gone


class Client(quic.Quic):
    ca = None

    def __init__(self, port, settings=b"", hello=True, **more):
        super().__init__(port, Client.ca, timeout=10 * STRETCH, **more)
        self.control = None
        if hello:
            self.control = self.open(True)
            self.send(self.control, varint(CONTROL) + frame(SETTINGS, settings))

    def begin(self, path="/", method="GET", *more, body=None, ends=True, **other):
        id = self.open()
        self.send(id, ask(path, method, *more, **other) + (frame(DATA, body) if body is not None else b""), ends)
        return id

    def answer(self, id):
        """What there is of it: heads and body."""
        heads, body = [], b""
        got, good = frames(self.data.get(id, b""))
        for kind, data in got:
            if kind == HEADERS:
                heads.append(unpack(data))
                assert heads[-1][0][0] == ":status" and all(a == a.lower() for a, _ in heads[-1])
            else:
                assert kind == DATA and heads, kind
                body += data
        return heads, body, good

    def end(self, id):
        while id not in self.ends: self.step()
        if self.ends[id] != "end": raise Reset(self.ends[id])
        heads, body, good = self.answer(id)
        assert good == len(self.data[id]) and len(heads) == 1 + (heads[0][0][1] == "100"), heads
        # Nobody asks for it again, and OpenSSL lets no more in than it has had.
        self.leave(id)
        del self.data[id]
        return int(heads[-1][0][1]), heads[-1][1:], body

    def get(self, *args, **more): return self.end(self.begin(*args, **more))

    def fails(self, what=None, end=False, one_way=False):
        """Sends this on a new stream, and gives the code with which the connection ends."""
        try:
            if what is not None: self.send(self.open(one_way), what, end)
            while True: self.step()
        except Gone as e:
            return e.args[0]

    def refused(self, *what, end=True):
        """Sends this on a new stream, and gives the code with which that ends, or the status. The others go on."""
        id = self.open()
        for x in what: self.send(id, x)
        if end: self.send(id, b"", True)
        try: code = self.end(id)[0]
        except Reset as e: code = e.args[0]
        assert self.get("/")[2] == b"hello"
        return code

    def counts(self): return tuple(int(x) for x in self.get("/count")[2].split())


def ordinary(port):
    with Client(port) as c:
        status, fields, body = c.get("/")
        assert status == 200 and body == b"hello" and dict(fields)["content-length"] == "5" and "date" in dict(fields) and "alt-svc" not in dict(fields), fields
        assert c.data[3] == b"\0" + frame(SETTINGS, varint(6) + varint(65536))
        body = c.get("/about?a=b%20c&a=d", "PUT", ("cookie", "a=1"), ("x-one", "1"), ("cookie", "b=2"), ("te", "Trailers"), ("x-one", "2"), ("x-none", ""))[2]
        assert body == b"PUT /about b c 3\nhost: local\nx-one: 1\nte: Trailers\nx-one: 2\nx-none: \ncookie: a=1; b=2", body
        id = c.open()
        c.send(id, frame(HEADERS, packed((":method", "GET"), (":scheme", "https"), (":path", "/about"), ("host", "there:80"))), True)
        assert c.end(id)[2] == b"GET /about - 3\nhost: there:80"
        # What is not a body needs no room of its own, however much it is.
        id = c.begin("/echo", "POST", ends=False)
        c.send(id, frame(33, b"z" * 16000) * 12 + frame(DATA, b"xy") + frame(33, b"z" * 16000) * 12, True)
        assert c.end(id)[2] == b"xy"
        head = c.get("/", "HEAD")
        assert head[2] == b"" and dict(head[1])["content-length"] == "5"
        none = c.get("/none")
        assert none[0] == 204 and none[2] == b"" and "content-length" not in dict(none[1])
        for path in "/again", "/again/pieces": assert c.get(path)[0::2] == (205, b"")
        status, fields, body = c.get("/fields")
        names = [a for a, _ in fields]
        assert dict(fields)["x-large"] == "y" * 40000 and "keep-alive" not in names and "upgrade" not in names and dict(fields)["x-empty"] == "" and dict(fields)["x-space"] == "a b" and body == b"x"
        assert [b for a, b in fields if a == "set-cookie"] == ["a=1", "b=2"]
        assert c.get("/bad")[0] == 500 and c.get("*", "OPTIONS")[0] == 200
        assert c.get("/ws", "GET", ("sec-websocket-version", "13"), ("sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ=="))[0::2] == (400, b"WebSocket requires HTTP/1.1")
        for n in 0, 1, 16384, 65535, 65536, 200000, 5000000:
            data = os.urandom(n)
            assert c.get("/echo", "POST", *([("content-length", str(n))] if n % 2 else []), body=data)[2] == data, n
        assert c.get("/big")[2] == b"0123456789abcdef" * 500000
        # A body in many frames, also empty ones, with some between them that nobody knows, and fields behind it. All of it in single bytes.
        id = c.open()
        for b in frame(33, b"what") + ask("/echo", "POST") + frame(DATA, b"ab") + frame(DATA) + frame(0x1f * 7 + 0x21, b"x" * 70) + frame(DATA, b"c") + frame(HEADERS, packed(("x-sum", "1"))) + frame(64, b""): c.send(id, bytes([b]))
        c.send(id, b"", True)
        assert c.end(id)[2] == b"abc"
        # Numbers may be longer than they have to be.
        id = c.open()
        block = packed(*GOOD)
        c.send(id, varint(HEADERS, 8) + varint(len(block), 8) + block, True)
        assert c.end(id)[2] == b"hello"
        id = c.begin("/echo", "POST", ("expect", "100-continue"), ends=False)
        while not c.answer(id)[0]: c.step()
        assert c.answer(id)[0] == [[(":status", "100")]]
        c.send(id, frame(DATA, b"now"), True)
        assert c.end(id)[::2] == (200, b"now")
        assert c.get("/", "GET", ("expect", "wonders"))[0] == 417
        c.close()
    # The answer is there before the body is: it need not come any more, and nothing is wrong.
    with Client(port) as c:
        id = c.begin("/echo", "POST", ("content-length", "5000001"), ends=False)
        while id not in c.ends: c.step()
        assert c.end(id)[0] == 413 and c.get("/")[2] == b"hello"
        # And if it comes all the same, long after the whole answer has arrived? With OpenSSL 3.5.5, that once was the end of the server.
        id = c.begin("/echo", "POST", ("content-length", "5000001"), ends=False)
        while id not in c.ends: c.step()
        for _ in range(20):
            c.send(id, frame(DATA, b"y" * 1000))
            c.step(0.01)
        assert c.end(id)[0] == 413 and c.get("/")[2] == b"hello"
    with Client(port) as c: assert c.get("/")[2] == b"hello"


GOOD = (":method", "GET"), (":scheme", "https"), (":path", "/"), (":authority", "local")


def rules(port):
    """What is wrong with one request ends that one, with the right code. What is wrong with more ends everything."""
    with Client(port) as c:
        bad = [GOOD + ((name, value),) for name, value in [
            ("connection", "close"), ("keep-alive", "1"), ("proxy-connection", "x"), ("transfer-encoding", "chunked"), ("upgrade", "x"), ("te", "gzip"),
            ("X-Capital", "1"), ("x capital", "1"), ("", "1"), ("x:y", "1"), ("x", "a\rb"), ("x", "a\nb"), ("x", "a\0b"), ("x", " a"), ("x", "a "),
            ("host", "other"), ("content-length", "5"), ("content-length", "x"), ("content-length", "-1"), (":path", "/"), (":status", "200"), (":protocol", "websocket")]]
        bad += [GOOD[:2] + (("x", "y"),) + GOOD[2:]] + [tuple(x for x in GOOD if x[0] != name) for name in (":method", ":scheme", ":path")]
        for fields in bad: assert c.refused(frame(HEADERS, packed(*fields))) == MESSAGE, fields
        assert c.refused(ask("/echo", "POST", ("content-length", "3")), frame(DATA, b"ab")) == MESSAGE
        assert c.refused(ask("/echo", "POST", ("content-length", "3")), frame(DATA, b"abcd")) == MESSAGE
        assert c.refused(ask("/echo", "POST"), frame(HEADERS, packed((":status", "200")))) == MESSAGE
        assert c.refused(b"") == INCOMPLETE and c.refused(frame(33, b"x")) == INCOMPLETE
        for path in "x", "/a b", "/%zz", "/#x": assert c.refused(ask(path)) == 400, path
        assert c.refused(frame(HEADERS, packed((":method", "CONNECT"), (":authority", "x:1")))) == 400
        assert c.refused(ask("/", "GET", ("x", "y" * 65400))) == c.refused(ask("/", "GET", *[("x", "y")] * 1930)) == c.refused(varint(HEADERS) + varint(70000)) == 431
        assert c.refused(ask("/echo", "POST"), *[frame(DATA, b"x" * 1000000)] * 6) == 413
        # A stream that nobody can know is no mistake, nor is one that is given up.
        c.send(c.open(True), varint(0x21) + b"what" * 50000)
        c.send(c.open(True), varint(0x40), True)
        id = c.begin("/echo", "POST", ends=False)
        c.reset(id, CANCELLED)
        assert c.get("/")[2] == b"hello" and c.ends[id] == CANCELLED
        c.send(c.open(True), varint(ENCODER) + b"\x20")
        c.send(c.open(True), varint(DECODER) + b"\x44")
        c.send(c.control, frame(MAX_PUSH, varint(3)) + frame(GOAWAY, varint(0)) + frame(0x21, b"x" * 5000) + frame(MAX_PUSH, varint(3)))
        assert c.get("/")[2] == b"hello"
    head = ask("/echo", "POST")
    for what, end, code in [
            (frame(DATA, b"x"), False, UNEXPECTED), (head + frame(HEADERS, packed(("a", "b"))) + frame(DATA, b"x"), False, UNEXPECTED),
            (head + frame(HEADERS, packed(("a", "b"))) * 2, False, UNEXPECTED), (frame(SETTINGS), False, UNEXPECTED), (head + frame(SETTINGS), False, UNEXPECTED), (frame(GOAWAY, b"\0"), False, UNEXPECTED),
            (frame(MAX_PUSH, b"\0"), False, UNEXPECTED), (frame(CANCEL_PUSH, b"\0"), False, UNEXPECTED), (frame(PUSH, b"\0"), False, UNEXPECTED), *[(frame(k), False, UNEXPECTED) for k in (2, 6, 8, 9)],
            (head[:5], True, FRAME), (b"\1", True, FRAME), (head + varint(DATA) + varint(5) + b"abc", True, FRAME), (frame(33, b"xy")[:-1], True, FRAME),
            (frame(HEADERS), False, PACKING), (frame(HEADERS, b"\1\0"), False, PACKING), (frame(HEADERS, b"\0\0\x80"), False, PACKING), (frame(HEADERS, b"\0\0\xff\x24"), False, PACKING), (frame(HEADERS, b"\0\0\x10"), False, PACKING)]:
        with Client(port) as c: assert (got := c.fails(what, end)) == code, (what[:60], got, code)
    start = varint(CONTROL)
    for what, end, code in [
            (start + frame(MAX_PUSH, b"\0"), False, MISSING), (start + frame(33), False, MISSING), (start + frame(SETTINGS) * 2, False, UNEXPECTED),
            *[(start + frame(SETTINGS) + frame(k), False, UNEXPECTED) for k in (0, 1, 2, 5, 6, 8, 9)], (start + frame(SETTINGS) + frame(CANCEL_PUSH, b"\0"), False, ID),
            (start + frame(SETTINGS) + frame(MAX_PUSH, b"\5") + frame(MAX_PUSH, b"\4"), False, ID), (start + frame(SETTINGS) + frame(MAX_PUSH, b"\5\5"), False, FRAME), (start + frame(SETTINGS) + frame(GOAWAY), False, FRAME),
            *[(start + frame(SETTINGS, bytes([k, 0])), False, BAD_SETTINGS) for k in (0, 2, 3, 4, 5)], (start + frame(SETTINGS, b"\6\1\6\1"), False, BAD_SETTINGS), (start + frame(SETTINGS, b"\6"), False, FRAME), (start + frame(SETTINGS, b"\6\x40"), False, FRAME),
            (start + frame(SETTINGS), True, CRITICAL), (varint(ENCODER), True, CRITICAL), (varint(DECODER), True, CRITICAL), (varint(PUSHED), False, CREATION),
            (varint(ENCODER) + b"\x3f\x01", False, TABLE_IN), (varint(ENCODER) + b"\x41a\1b", False, TABLE_IN), (varint(DECODER) + b"\x81", False, TABLE_OUT), (varint(DECODER) + b"\1", False, TABLE_OUT), (varint(DECODER) + b"\x7f" + b"\xff" * 9, False, TABLE_OUT)]:
        with Client(port, hello=False) as c: assert (got := c.fails(what, end, True)) == code, (what[:60], got, code)
    for kind in CONTROL, ENCODER, DECODER:
        with Client(port) as c:
            if kind != CONTROL: c.send(c.open(True), varint(kind))
            assert c.fails(varint(kind), one_way=True) == CREATION
    with Client(port) as c:
        c.get("/")  # So that it knows what this is.
        c.reset(c.control, 7)
        assert c.fails() == CRITICAL
    # Another protocol than this one is not spoken here.
    try: Client(port, alpn=b"hq-interop", tries=2).free()
    except Gone as e: assert e.args[0] is None
    except AssertionError as e: assert e.args == ("no handshake",)  # The server's OpenSSL 3.5 does not always say why.
    else: raise AssertionError("another protocol")


def broken_off(port):
    """Uploads that the client breaks off cost it a part of what it may send on this connection, as OpenSSL forgets them (seen with 3.5
    and a slow server). It is asked for a new connection before nothing goes any more, and nobody waits."""
    connections, done = 0, 0
    while done < 60:
        connections += 1
        with Client(port) as c:
            try:
                while done < 60:
                    before = time.monotonic()
                    id = c.begin("/echo", "POST", ends=False)
                    c.send(id, varint(DATA) + varint(4000000) + b"x" * 300000)
                    c.reset(id, CANCELLED)
                    c.leave(id)
                    assert c.get("/")[2] == b"hello"
                    done += 1
            except (Gone, Reset):
                assert GOAWAY in dict(frames(c.data[3][1:])[0]), "it did not say goodbye"
            assert time.monotonic() - before < 0.7 * STRETCH, (connections, done, time.monotonic() - before)
    assert 5 < connections < 12, connections


def together(port):
    """Many requests at once, over one connection and over many."""
    with Client(port) as c:
        ids = [c.begin("/about?a=%d" % i) for i in range(250)]
        for i, id in enumerate(ids): assert b" %d " % i in c.end(id)[2]
        # More than are served at once. OpenSSL lets them begin, and they wait for a place.
        ids = [c.begin("/sleep?s=0.02") for _ in range(300)]
        for id in ids: assert c.end(id)[2] == b"slept"
        ids = [c.begin("/big") for i in range(10)]
        while not any(i in c.ends for i in ids): c.step()
        assert all(len(c.data.get(i, b"")) > 1000000 for i in ids), [len(c.data.get(i, b"")) for i in ids]
        for id in ids: assert c.end(id)[2] == b"0123456789abcdef" * 500000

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
                    # Nothing large: what OpenSSL has not given to us when we leave, it never lets come again.
                    id = c.begin(r.choice(["/ticks", "/fields", "/sleep?s=0.01", "/"]), ends=r.random() < 0.5)
                    if r.random() < 0.5: c.step(0)
                    if r.random() < 0.5: c.reset(id, CANCELLED)
                    c.leave(id)
                    c.data.pop(id, None)
                else: todo[c.begin(what)] = what
                while len(todo) > r.randrange(30):
                    id = next(iter(todo))
                    (status, _, body), want = c.end(id), todo.pop(id)
                    if want == "/pieces": assert body == PIECES, (status, len(body))
                    # A server that has no time for us says 408 with nothing in it. That is another fault than wrong bytes.
                    elif isinstance(want, bytes): assert body == want, (status, len(body), len(want))
            for id in todo: c.end(id)

    with concurrent.futures.ThreadPoolExecutor(12) as pool: list(pool.map(one, range(40)))
    # Large answers that are given up, and uploads that nobody wants. A connection may end over that, but no sooner than it has to.
    for _ in range(10):
        with Client(port) as c:
            for id in [c.begin("/big"), c.begin("/pieces")]:
                c.step()
                c.leave(id)
            assert c.get("/")[2] == b"hello"
    for _ in range(4):
        with Client(port) as c:
            for _ in range(5):
                id = c.begin("/echo", "POST", ("content-length", "9000000"), ends=False)
                c.send(id, varint(DATA) + varint(9000000) + b"x" * 300000)
                assert c.end(id)[0] == 413 and c.get("/echo", "POST", body=b"y" * 300000)[2] == b"y" * 300000
                id = c.begin("/echo", "POST", ends=False)
                c.send(id, varint(DATA) + varint(4000000) + b"x" * 300000)
                c.reset(id, CANCELLED)
                c.leave(id)
    with Client(port) as c:
        id = c.begin("/echo", "POST", ("content-length", "9000000"), ends=False)
        c.send(id, varint(DATA) + varint(9000000) + b"x" * 2000000)
        while id not in c.stopped: c.step()
        assert c.stopped[id] == 0  # OpenSSL cannot say more.
        assert c.end(id)[0] == 413
        start = time.monotonic()
        assert c.fails() == NO_ERROR
        after(0.7, start)  # Not only because nothing happens any more.
    broken_off(port)
    # One whose answer is there, and which goes on sending, is not idle.
    with Client(port) as c:
        id = c.begin("/echo", "POST", ("content-length", "9000000"), ends=False)
        c.send(id, varint(DATA) + varint(9000000))
        while id not in c.ends: c.step()  # `c.end` would let go of the stream, which tells the server.
        for _ in range(16):
            c.send(id, b"x" * 1000)
            time.sleep(0.1)
        assert c.get("/")[2] == b"hello"


PIECES = b"".join(b"%d " % i * 1000 for i in range(200))


def slow_handlers(binary, root):
    """One slow answer holds up nobody else, on its own connection neither."""
    with https.running(binary, 3, root) as (_, port), Client(port) as c, Client(port) as d:
        for _ in range(3):
            slow = [c.begin("/sleep?s=1.2"), d.begin("/sleep?s=1.2")]
            start = time.monotonic()
            for i in range(20): assert c.get("/")[2] == b"hello" and d.get("/")[2] == b"hello"
            after(1, start)
            assert not c.ends.get(slow[0])
            assert c.end(slow[0])[2] == d.end(slow[1])[2] == b"slept"
            after(2, start)
        start = time.monotonic()
        for id in [c.begin("/sleep?s=0.2") for _ in range(9)]: c.end(id)
        assert 0.55 < time.monotonic() - start < 1.1 * STRETCH, time.monotonic() - start
    with https.running(binary, 1, root) as (_, port), Client(port) as c, Client(port) as d:
        for x in c, d: x.get("/")
        start = time.monotonic()
        big = d.begin("/big")
        slow = c.begin("/sleep?s=1.5")
        while len(d.data.get(big, b"")) < 8000000: d.step()
        after(1, start)
        quick = c.begin("/")
        assert c.end(slow)[2] == b"slept" and c.end(quick)[2] == b"hello"


def streams(binary, root):
    with https.running(binary, 4, root) as (p, port):
        with Client(port) as c:
            before = c.counts()[1]
            a, b = c.begin("/pieces"), c.begin("/pieces")
            assert "content-length" not in dict((x := c.end(a))[1]) and x[2] == c.end(b)[2] == PIECES
            until(lambda: c.counts()[1] == before + 2)
            assert c.get("/pieces", "HEAD")[2] == b""
            ids = [c.begin("/ticks") for _ in range(5)] + [c.begin("/quiet")]
            end = time.monotonic() + 1.5
            while time.monotonic() < end: assert c.get("/")[2] == b"hello"
            assert all(c.data[i].count(b"tick\n") > 10 for i in ids[:5]) and not any(i in c.ends for i in ids)
            for i in ids[0], ids[5]: c.leave(i)
            until(lambda: c.counts()[1] == before + 4)
            size = len(c.data[ids[1]])
            while len(c.data[ids[1]]) == size: c.step()
            assert c.counts()[1] == before + 4
            c.close()
        # The client has said goodbye, and so the writers hear of it.
        with Client(port) as c: until(lambda: c.counts()[1] == before + 8)
        # It has gone without a word. OpenSSL 3.5 needs half a minute to be sure of that, unless there is something to send.
        with Client(port) as c:
            c.begin("/ticks")
            c.begin("/quiet")
            c.get("/")
        def ended():
            with Client(port) as c: return c.counts()[1] - before
        until(lambda: ended() >= 9)
        until(lambda: ended() == 10, 40)
        # One takes everything else, and of this answer only what there was room for at first. It goes after `idle`, and nobody works
        # meanwhile. (Only one for each connection: two would leave no room for anything else on it.)
        for path in "/pieces", "/big":
            with Client(port) as c:
                before, id = c.counts()[1], c.begin(path)
                c.unread = {id}
                end = time.monotonic() + 0.3
                while time.monotonic() < end: c.step()
                work, end = http2.worked(p), time.monotonic() + 0.5
                while time.monotonic() < end: c.step()
                work = http2.worked(p) - work
                assert work < 0.2, work
                time.sleep(1)
                until(lambda: c.counts()[1] == before + (path == "/pieces"))
                c.unread.clear()
                try: raise AssertionError(len(c.end(id)[2]))
                except Reset as e: assert e.args == (CANCELLED,), e.args
                assert c.get("/")[2] == b"hello"
        # Stopping: what runs is finished, what comes is not begun, writers are told.
        with Client(port) as c, Client(port) as idle:
            idle.get("/")
            slow, tick, never = c.begin("/sleep?s=0.6"), c.begin("/ticks"), c.begin("/late")
            while tick not in c.data: c.step()
            time.sleep(0.1)
            p.terminate()
            assert idle.fails() == NO_ERROR
            while GOAWAY not in dict(frames(c.data[3][1:])[0]): c.step()
            assert dict(frames(c.data[3][1:])[0])[GOAWAY] == varint(12)
            late = c.begin("/")
            assert c.end(slow)[2] == b"slept"
            with contextlib.suppress(Reset): c.end(tick)
            with contextlib.suppress(Reset): raise AssertionError(c.end(never))
            with contextlib.suppress(Reset, Gone): raise AssertionError(c.end(late))
            assert c.fails() == NO_ERROR
        p.wait(5 * STRETCH)


class Relay:
    """Stands between a client and the server, and does to the packets what `spoil(data, down)` says: it gives those that go on."""
    def __init__(self, port, spoil=lambda data, down: [data]):
        self.to, self.spoil, self.client, self.down, self.up, self.open = ("127.0.0.1", port), spoil, None, 0, 0, True
        self.front, self.back = (self.socket() for _ in range(2))
        self.port = self.front.getsockname()[1]
        self.thread = threading.Thread(target=self.run)
        self.thread.start()

    def socket(self):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.bind(("127.0.0.1", 0))
        s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 2000000)
        s.settimeout(0.02)
        return s

    def move(self):
        """The server sees another port from now on, as when a router has forgotten the old one."""
        self.back = self.socket()

    def run(self):
        while self.open:
            for s in quic.select.select([self.front, self.back], [], [], 0.02)[0]:
                down = s is not self.front
                try: data, who = s.recvfrom(65536)
                except OSError: continue
                if down: self.down += len(data)
                else: self.client, self.up = who, self.up + len(data)
                for x in self.spoil(data, down): (self.front.sendto(x, self.client) if down else self.back.sendto(x, self.to))

    def __enter__(self): return self

    def __exit__(self, *_):
        self.open = False
        self.thread.join()
        for s in self.front, self.back: s.close()


def network(port):
    """What a network does to packets, and what somebody could do who sends his own. `idle` is long here."""
    r = random.Random(7)
    held = []

    def bad(data, down):
        """Lost, twice, late, or damaged."""
        x = r.random()
        if x < 0.03: return []
        if x < 0.06: return [data, data]
        if x < 0.09:
            held.append(data)
            return []
        if x < 0.12:
            data = bytearray(data)
            data[r.randrange(len(data))] ^= 1 << r.randrange(8)
            return [bytes(data)]
        return [data, held.pop()] if held and r.random() < 0.3 else [data]

    # What arrives is right. That it always does is up to OpenSSL, which gives up now and then, most of all in the handshake.
    body, ended = os.urandom(300000), 0
    for i in range(12):
        try:
            with Relay(port, bad) as relay, Client(relay.port, tries=5) as c:
                assert c.get("/echo", "POST", body=body)[2] == body
                assert c.get("/pieces")[2] == PIECES
                ids = [c.begin("/about?a=%d" % i) for i in range(50)]
                for i, id in enumerate(ids): assert b" %d " % i in c.end(id)[2]
        except (Gone, Reset): ended += 1
        except AssertionError as e:
            if e.args != ("no handshake",): raise
            ended += 1
    assert ended <= 3, ended
    print(f"   over a bad network: {12 - ended} of 12 connections came through", flush=True)
    # The client's address changes in the middle. OpenSSL 3.5 goes on answering to the old one, so the client has to connect again. It must
    # not become two, or anything worse, and nobody else notices.
    with Relay(port) as relay, Client(relay.port) as c:
        assert c.get("/")[2] == b"hello"
        old = relay.back
        relay.move()
        id, start = c.begin("/"), time.monotonic()
        moved = False
        with contextlib.suppress(Gone):
            while id not in c.ends and time.monotonic() - start < 1: c.step()
            moved = id in c.ends
        print("   an address that changes:", "goes on" if moved else "ends the connection", flush=True)
        with Client(port) as other: assert other.get("/")[2] == b"hello"
        old.close()
    # First packets that nobody follows up. The address may be another one's: so no more goes there than came from here.
    def one_way(data, down): return [] if down else [data]
    with Relay(port, one_way) as relay:
        for _ in range(20):
            with contextlib.suppress(AssertionError, Gone): Client(relay.port, tries=0.05)
        time.sleep(0.2)
        assert relay.up > 20000 and 0 < relay.down <= relay.up, (relay.up, relay.down)
        print(f"   no more is sent to an address that has not answered than came from it: {relay.down} for {relay.up} bytes", flush=True)
    # Nonsense, and what looks like a packet.
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s, Client(port) as c:
        s.settimeout(0.5)
        for i in range(3000):
            n = r.choice([0, 1, 20, 1200, 1500, 9000])
            s.sendto(bytes([r.choice([0x40, 0xc0, 0xc3, 0xe0, 0xff, 0]), 0, 0, 0, r.choice([0, 1, 9])])[:n] + os.urandom(max(0, n - 5)), ("127.0.0.1", port))
            if i % 300 == 0: assert c.get("/")[2] == b"hello"


def stopped(port):
    """A handshake that begins and does not go on, once the server has set a place aside for it. The client is told after five seconds,
    however short `idle` is, and that is all."""
    start, seen = time.monotonic(), []

    def begins(data, down):
        seen.append(down)
        return [data] if down or sum(not x for x in seen) < 4 else []
    with Relay(port, begins) as relay:
        try:
            Client(relay.port, tries=12)
            raise AssertionError("it went on")
        except Gone: assert time.monotonic() - start > 4.5
        after(7, start)
        count = len(seen)
        time.sleep(2)
        assert len(seen) == count, len(seen) - count


# Put into a server, this lets every so-many-th packet meet a system that has no room for it, or every so-many-th look at the clock on
# the wall show an earlier time, or the first ports of UDP be taken. It writes down how often it did, and whether anybody looked at the clock.
WORSE = r"""
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
static atomic_long calls, looks, done, taken;
static long every, back;
static void note(void) {
    FILE *f = fopen(getenv("WORSE_NOTE"), "w");
    if (f) fprintf(f, "%ld %d", (long)done, looks > 0), fclose(f);
}
__attribute__((constructor)) static void begin(void) {
    every = atol(getenv("WORSE_FULL"));
    back = atol(getenv("WORSE_BACK"));
    taken = atol(getenv("WORSE_TAKEN"));
}
static int packets(int fd) {
    int kind = 0;
    socklen_t n = sizeof kind;
    return !getsockopt(fd, SOL_SOCKET, SO_TYPE, &kind, &n) && kind == SOCK_DGRAM;
}
static int full(int fd) {
    if (!every || !packets(fd) || ++calls % every) return 0;
    done++;
    note();
    errno = ENOBUFS;
    return 1;
}
static int earlier(struct timeval *t, int r) {
    if (r || !back) return r;
    long n = ++looks;
    if (n % back == 0) done++;
    if (n == 1 || n % back == 0) note();
    if (n % back) return r;
    if ((t->tv_usec -= 30) < 0) t->tv_usec += 1000000, t->tv_sec--;
    return r;
}
static int used(int fd) {
    if (taken <= 0 || !packets(fd)) return 0;
    taken--;
    done++;
    note();
    errno = EADDRINUSE;
    return 1;
}
#ifdef __APPLE__
static int my_bind(int fd, const struct sockaddr *a, socklen_t l) { return used(fd) ? -1 : bind(fd, a, l); }
static ssize_t my_sendto(int fd, const void *b, size_t n, int f, const struct sockaddr *a, socklen_t l) { return full(fd) ? -1 : sendto(fd, b, n, f, a, l); }
static ssize_t my_sendmsg(int fd, const struct msghdr *m, int f) { return full(fd) ? -1 : sendmsg(fd, m, f); }
static int my_gettimeofday(struct timeval *t, void *z) { return earlier(t, gettimeofday(t, z)); }
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *new, *old; } swaps[] = {{my_bind, bind}, {my_sendto, sendto}, {my_sendmsg, sendmsg}, {my_gettimeofday, gettimeofday}};
#else
#define REAL(f) ((__typeof__(&f))dlsym(RTLD_NEXT, #f))
int bind(int fd, const struct sockaddr *a, socklen_t l) { return used(fd) ? -1 : REAL(bind)(fd, a, l); }
ssize_t sendto(int fd, const void *b, size_t n, int f, const struct sockaddr *a, socklen_t l) { return full(fd) ? -1 : REAL(sendto)(fd, b, n, f, a, l); }
ssize_t sendmsg(int fd, const struct msghdr *m, int f) { return full(fd) ? -1 : REAL(sendmsg)(fd, m, f); }
int sendmmsg(int fd, struct mmsghdr *m, unsigned n, int f) {
    // Those before the one without room go. The next call begins with that one.
    unsigned good = every && packets(fd) ? every - 1 - calls % every : n;
    if (!good) return full(fd), -1;
    int sent = REAL(sendmmsg)(fd, m, good < n ? good : n, f);
    if (every && sent > 0) calls += sent;
    return sent;
}
int gettimeofday(struct timeval *restrict t, void *restrict z) { return earlier(t, REAL(gettimeofday)(t, z)); }
#endif
"""


def worse(binary, root):
    """The system has no room for a packet now and then, or its clock goes back a little, or the port is taken. The packet is lost, as others
    are on their way, and nothing else is. The server chooses another port. OpenSSL ends a connection over the clock where it cannot be given another: then nearly every client is told, and may come again."""
    mac = sys.platform == "darwin"
    (root / "worse.c").write_text(WORSE)
    subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-dynamiclib" if mac else "-shared", "-fPIC", "-o", root / "worse.so", root / "worse.c", *([] if mac else ["-ldl"])], check=True)
    body, note = os.urandom(300000), root / "worse.txt"

    def under(use, full=0, back=0, taken=0):
        """What `use` gives, how often the server met it, and whether it looked at the clock on the wall."""
        note.write_text("0 0")
        old = dict(os.environ)
        os.environ.update({"DYLD_INSERT_LIBRARIES" if mac else "LD_PRELOAD": str(root / "worse.so"), "WORSE_FULL": str(full), "WORSE_BACK": str(back), "WORSE_TAKEN": str(taken), "WORSE_NOTE": str(note)})
        try:
            # It is patient: when a packet of the handshake is lost, the next one comes after a second.
            with https.running(binary, 4, root, "-") as (_, port):
                os.environ.clear()
                os.environ.update(old)
                result = use(port)
        finally:
            os.environ.clear()
            os.environ.update(old)
        return result, *map(int, note.read_text().split())

    def whole(port, path="/big", what=b"0123456789abcdef" * 500000):
        with Client(port) as c:
            assert c.get(path)[2] == what
            assert c.get("/echo", "POST", body=body)[2] == body
            c.close()  # Otherwise the server waits for it when it stops.

    for every in 1000, 97, 11:
        assert under(lambda port: [whole(port, *(() if every > 11 else ("/pieces", PIECES))) for _ in range(3)], full=every)[1] > 0
    assert under(lambda port: whole(port, "/", b"hello"), taken=3)[1] == 3

    def earlier(port):
        told = silent = 0
        for _ in range(20):
            start = time.monotonic()
            try: whole(port)
            except Gone as e:
                assert not quic.lib.clock, e.args
                # The clock may stand back while OpenSSL writes the goodbye, too. Then it gives that up until something else comes, and a client
                # that only waits hears nothing: it ends by its own limit (local, no code), after the four seconds that the server allows.
                if e.args[1][:2] == (3, 2**64 - 1): silent += 1
                else:
                    assert e.args[1][:2] == (2, 1), e.args  # It came from the server: an internal error.
                    assert time.monotonic() - start < 3 * STRETCH, "it was not told"
                    told += 1
        assert silent <= 5, (told, silent)
        if silent: print(f"   {silent} of {told + silent} ended connections were not told", flush=True)
        assert told or quic.lib.clock, "nobody was told"
        return told + silent
    ended, steps, looked = under(earlier, back=5000)
    # With a clock of its own, OpenSSL hardly looks at the other one.
    assert looked and (not steps and not ended if quic.lib.clock else steps and ended), (ended, steps, looked)
    print(f"ok a system without room, a port that is taken, and a clock that goes back: {ended} of 20 connections were ended", flush=True)


def attacks(binary, root):
    """What costs the client little and could cost a server much. Somebody else is served meanwhile."""
    def memory(p): return int(subprocess.run(["ps", "-o", "rss=", "-p", str(p.pid)], capture_output=True, text=True).stdout) * 1024

    def flood(port, one, most):
        """Calls `one(c, i)` again and again. The server has to say that it is enough before `most` of them."""
        with Client(port) as c:
            c.get("/")
            i, end = 0, time.monotonic() + 30 * STRETCH
            try:
                while i < most and time.monotonic() < end:
                    one(c, i)
                    i += 1
                    if i % 50 == 0:
                        while c.step(0): pass
                while time.monotonic() < end: c.step()
            except Gone as e:
                return i, e.args[0]
            except AssertionError:
                pass  # No more streams: it waits for the end of those that there are.
            return i, "goes on"

    def given_up(c, i):
        id = c.begin("/sleep?s=0.001")
        c.reset(id, CANCELLED)
        c.leave(id)

    def wrong(what):
        def one(c, i):
            id = c.open()
            c.send(id, what, True)
            if i % 20 == 19:
                while id not in c.ends: c.step()
            for x in [x for x in c.streams if x in c.ends and x & 3 == 0]: c.leave(x)
        return one

    def on(which, what):
        """More and more on one stream."""
        kept = {}

        def one(c, i):
            if c not in kept:
                kept[c] = c.control if which == CONTROL else c.begin("/echo", "POST", ends=False) if which is None else c.open(True)
                if which: c.send(kept[c], varint(which))
            if kept[c] in c.stopped or kept[c] in c.ends: c.step(0.01)
            c.send(kept[c], what)
        return one

    def side(c, i):
        id = c.open(True)
        c.send(id, varint(0x21), True)
        c.leave(id)

    with https.running(binary, 2, root) as (p, port):
        def another(what):
            """Somebody who has just come."""
            with Client(port) as c: return what(c)

        another(lambda c: c.get("/"))
        start, runs = memory(p), another(Client.counts)[0]
        for name, one, most in [
                ("requests given up", given_up, 5000), ("wrong requests", wrong(frame(HEADERS, packed(("x", "y")))), 5000), ("requests without a head", wrong(b""), 5000),
                ("a body too much", wrong(ask("/echo", "POST", ("content-length", "1")) + frame(DATA, b"xy")), 5000),
                ("a small head for a large one", wrong(frame(HEADERS, b"\0\0" + b"\xff\x16" * 8000)), 5000),
                ("empty DATA", on(None, frame(DATA) * 100), 5000), ("unknown frames", on(None, frame(33) * 100), 5000), ("unknown frames, on the side", on(CONTROL, frame(33) * 100), 5000),
                ("MAX_PUSH_ID", on(CONTROL, frame(MAX_PUSH, b"\1") * 100), 5000), ("a table without room", on(ENCODER, b"\x20" * 100), 5000), ("streams that nobody has", on(DECODER, b"\x44" * 100), 5000),
                ("streams with one direction", side, 5000)]:
            begin = time.monotonic()
            n, code = flood(port, one, most)
            assert n < most and code == LOAD, (name, n, code)
            begin_other = time.monotonic()
            assert another(lambda c: c.get("/")[2]) == b"hello"
            after(0.5, begin_other)
            print(f"   {name}: over after {n}, {time.monotonic() - begin:.2f} s", flush=True)
        assert another(Client.counts)[0] - runs < 4000, another(Client.counts)
        # A handler that runs for a request that was given up still counts.
        with Client(port) as c:
            before = another(Client.counts)[0]
            for _ in range(60):
                id = c.begin("/sleep?s=0.3")
                c.reset(id, CANCELLED)
                c.leave(id)
            assert another(lambda c: c.get("/")[2]) == b"hello" and another(Client.counts)[0] - before <= 6, another(Client.counts)[0] - before
        # Large answers that nobody takes.
        many = [Client(port) for _ in range(20)]
        for c in many:
            for i in range(80): c.begin("/big" if i % 2 else "/pieces")
        time.sleep(0.5)
        grown = memory(p) - start
        for c in many:
            assert another(lambda c: c.get("/")[2]) == b"hello"
            c.free()
        assert grown < 200e6, grown
        # Streams that begin and never end.
        with Client(port) as c:
            ids, begin = [c.begin("/echo", "POST", body=b"x" * 100, ends=False) for _ in range(90)], time.monotonic()
            for id in ids: assert c.end(id)[0] == 408
            assert 0.9 < time.monotonic() - begin < 3 * STRETCH
            assert c.get("/")[2] == b"hello"
            # A head of which a part has come, and no more.
            id = c.open()
            c.send(id, ask()[:9])
            assert c.end(id)[0] == 408
        # Says nothing.
        with Client(port) as c:
            begin = time.monotonic()
            assert c.fails() == NO_ERROR and 0.9 < time.monotonic() - begin < 3 * STRETCH
        # Very many connections, and none of them says what it wants.
        crowd = [Client(port, hello=False) for _ in range(300)]
        assert another(lambda c: c.get("/")[2]) == b"hello"
        for c in crowd: c.free()
        until(lambda: memory(p) - start < 250e6, 10)
    print(f"ok attacks; {grown / 1e6:.0f} MB more at the most", flush=True)


def noise(port, seconds, p):
    """Frames that are nearly right. Nothing may fall over, and nobody else may wait."""
    seed = int.from_bytes(os.urandom(4), "big")
    end = time.monotonic() + seconds
    counts = [0, 0]
    paths = ["/", "/echo", "/pieces", "/fields", "/big", "/none", "/ticks", "/sleep?s=0.002"]

    def some(r, wild):
        kind = r.randrange(9 if wild else 7)
        if kind < 3:
            fields = [(r.choice(["a", "cookie", "te", "x-long", "content-length"][:4 + wild]), r.choice(["1", "0", "trailers", "x" * r.randrange(5000)])) for _ in range(r.randrange(3))]
            return ask(r.choice(paths), r.choice(["GET", "POST", "HEAD"]), *fields)
        if kind < 5: return frame(DATA, os.urandom(r.choice([0, 1, 100, 16384])))
        if kind == 5: return frame(r.choice([33, 64, 99999]), os.urandom(r.randrange(100)))
        if kind == 6: return frame(HEADERS, packed(("x-sum", "1")))
        if kind == 7: return frame(HEADERS, b"\0\0" + os.urandom(r.randrange(60)))
        return frame(r.randrange(16), os.urandom(r.randrange(40)))

    def one(k):
        r = random.Random(seed + k)
        while time.monotonic() < end:
            wild = r.randrange(3)
            with contextlib.suppress(Gone, AssertionError), Client(port, hello=r.random() < 0.9) as c:
                counts[0] += 1
                open = [c.open(True) for _ in range(r.randrange(4))]
                for id in open: c.send(id, varint(r.choice([2, 3, 33, r.randrange(70)])))
                for _ in range(r.randrange(1, 200)):
                    if not open or r.random() < 0.4:
                        id = c.open()
                        open.append(id)
                        data = ask(r.choice(paths), r.choice(["GET", "POST"])) if r.random() < 0.8 else some(r, wild > 1)
                    else:
                        id = r.choice(open)
                        data = some(r, wild > 1) if id & 2 == 0 else r.choice([b"\x20", b"\x44", os.urandom(r.randrange(10)), frame(SETTINGS, varint(6) + varint(9))])
                    if wild and r.random() < 0.05 and data:
                        data = bytearray(data)
                        for _ in range(r.randrange(1, 4)): data[r.randrange(min(len(data), 60))] = r.randrange(256)
                    if r.random() < 0.05: data = data[:r.randrange(len(data) + 1)]
                    last = r.random() < 0.4
                    c.send(id, bytes(data), last)
                    counts[1] += 1
                    if not last and r.random() < 0.1:
                        c.reset(id, r.randrange(256, 273))
                        last = True
                    if last:
                        open.remove(id)
                        if r.random() < 0.3: c.leave(id)
                    if r.random() < 0.3: c.step(0.002)
                if r.random() < 0.5: c.close(r.randrange(300))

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
    print(f"ok noise: {counts[0]} connections, {counts[1]} pieces, seed {seed}, slowest answer beside it {slowest * 1000:.0f} ms", flush=True)


def beside(root, port):
    """The other versions at the same port say that there is this one, unless the answer has its own word on it."""
    want = f'h3=":{port}"; ma=86400'
    with https.client(root, alpn=["http/1.1"]).wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=5), server_hostname="server.test") as c, c.makefile("rb") as f:
        for path, value in ("/", want), ("/alt", "clear"), ("/pieces", want):
            c.sendall(f"GET {path} HTTP/1.1\r\nHost: x\r\n\r\n".encode())
            fields = []
            while (line := f.readline()) != b"\r\n":
                assert line, ("the connection ended", path, fields)
                fields.append(line.decode().strip())
            assert [x for x in fields if x.lower().startswith("alt-svc")] == [("alt-Svc: " if path == "/alt" else "Alt-Svc: ") + value], fields
            if path != "/pieces": f.read(int(next(x for x in fields if x.startswith("Content-Length")).split()[1]))
    with http2.Client(port, tls=https.client(root, alpn=["h2"])) as c:
        for path, value in ("/", want), ("/alt", "clear"), ("/pieces", want), ("/bad", want):
            assert [b for a, b in c.get(path)[1] if a == "alt-svc"] == [value], path
    with Client(port) as c: assert [b for a, b in c.get("/alt")[1] if a == "alt-svc"] == ["clear"]


def replaced(root):
    """A new certificate while it runs. What had begun goes on."""
    source = https.SERVER.replace("certificate: .some(c)", "certificate: .some(c), http3: true")
    assert source != https.SERVER
    with https.running(https.build(root, source, "replaced", *SAN), root) as (_, port), Client(port) as c:
        assert c.shown() == "/CN=server.test"
        assert c.get("/replace?name=second")[2] == b"replaced"
        with Client(port) as d: assert d.shown() == "/CN=second.test" and d.get("/")[2] == b"hello"
        assert c.get("/")[2] == b"hello"


def twice(root):
    """Without a limit for bodies, and once more at the same port when the first has stopped."""
    binary = https.build(root, """
import "std/fs"
import "std/http"

fn main() !io !fs !net !alloc -> Result(unit) {
    let c = http.certificate(fs.read_text("chain.pem")?, fs.read_text("server.key")?)?
    let one = http.Server { host: "127.0.0.1", port: 0, certificate: .some(c), http3: true, max_body: 9223372036854775807 }
    let first = http.listen(one)?
    eprint(first.port())
    first.run(|req| if req.path == "/stop" { stops(first) } else { http.Reply { status: 200, body: req.body } })?
    one.port = first.port()
    let second = http.listen(one)?
    eprint(second.port())
    second.run(|req| http.Reply { status: 200, body: req.body })?
    .ok
}

fn stops(s: http.Service) !net -> http.Reply {
    s.stop()
    http.empty(204)
}
""", "twice", *SAN)
    with subprocess.Popen([binary], stderr=subprocess.PIPE, cwd=root) as p:
        try:
            port = int(p.stderr.readline())
            with Client(port) as c:
                for n in 10, 300000: assert c.get("/", "POST", body=b"x" * n)[2] == b"x" * n
                assert c.get("/stop")[0] == 204
            assert int(p.stderr.readline()) == port
            with Client(port) as c: assert c.get("/", "POST", body=b"again")[2] == b"again"
        finally:
            p.kill()
            p.stderr.close()


def held(root):
    """The kernel holds a program to `main`, and it can still do this without any file."""
    source = https.HELD.replace("certificate: .some(c)", "certificate: .some(c), http3: true")
    assert source != https.HELD
    with subprocess.Popen([https.build(root, source, "held")], stdin=subprocess.PIPE, stderr=subprocess.PIPE, env={**os.environ, "SQUID_CONFINED": "1"}) as p:
        try:
            p.stdin.write(b"---next---\n".join((root / x).read_bytes() for x in ("chain.pem", "server.key")))
            p.stdin.close()
            said = p.stderr.readline()
            assert said.startswith(b"confined: ") and b"no files" in said, said
            with Client(int(p.stderr.readline())) as c:
                for _ in range(3): assert c.get("/")[2] == b"hello"
        finally:
            p.kill()


def refused(root):
    """What is missing is said at the start."""
    source = https.HELD.replace(", certificate: .some(c)", ", http3: true").replace("let pems =", "let _ =").replace("    let c = http.certificate(pems[0], pems[1])?\n", "")
    r = subprocess.run([https.build(root, source, "bare")], input=b"", capture_output=True)
    assert r.returncode == 1 and b"HTTP/3 needs a certificate" in r.stderr, r
    # One socket sends to everybody, so it is not for a program that may reach only some.
    source = https.LIMITED.replace("certificate: .some(c)", "certificate: .some(c), http3: true")
    assert source != https.LIMITED
    r = subprocess.run([https.project(root, source, "limited3")[0]], cwd=root, input=b"", capture_output=True)
    assert r.returncode == 1 and b"HTTP/3 is not there in a program with a limited network" in r.stderr, r
    # Somebody else has that port of UDP. For one that the system chooses, `worse` looks at that.
    for _ in range(5):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.bind(("127.0.0.1", 0))
            source = https.HELD.replace("certificate: .some(c)", "certificate: .some(c), http3: true").replace("port: 0", f"port: {s.getsockname()[1]}")
            r = subprocess.run([https.build(root, source, "taken")], input=b"---next---\n".join((root / x).read_bytes() for x in ("chain.pem", "server.key")), capture_output=True)
        # The same port of TCP is not ours, and the suites next to this one open many.
        if b"listen: Address already in use" not in r.stderr: break
    assert r.returncode == 1 and b"HTTP/3: Address already in use" in r.stderr, r


def own_client(root, port):
    """`http3: true` in a request. As in http2.py, this needs a system that is thrown away afterwards."""
    bundle = Path("/etc/ssl/certs/ca-certificates.crt")
    if not Path("/run/.containerenv").exists() or not bundle.exists(): return print("left out: our own client, which needs a system that trusts the test's authority", flush=True)
    text = bundle.read_text()
    bundle.write_text(text + (root / "root-only.pem").read_text())
    (root / "client.sq").write_text(f"""
import "std/http"

fn main() !io !net !alloc !panic {{
    let r = http.send(http.Request {{ url: "https://127.0.0.1:{port}/echo", method: "POST", body: "x".repeat(300000).bytes(), http3: true }}).unwrap()
    print("${{r.version}} ${{r.body.len()}}")
}}
""")
    try:
        out = subprocess.run([https.SQUIDC, "run", root / "client.sq"], capture_output=True, text=True, timeout=60)
        can = "3" if "HTTP3" in subprocess.run(["curl", "-V"], capture_output=True, text=True).stdout else "2"
        assert out.stdout == f"{can} 300000\n", out
    finally: bundle.write_text(text)
    print("ok our own client", flush=True)


async def with_aioquic(root, port):
    """Another implementation of all of it, from QUIC up."""
    from aioquic.asyncio.client import connect
    from aioquic.asyncio.protocol import QuicConnectionProtocol
    from aioquic.h3.connection import H3_ALPN, H3Connection
    from aioquic.h3.events import DataReceived, HeadersReceived
    from aioquic.quic.configuration import QuicConfiguration

    class Protocol(QuicConnectionProtocol):
        def __init__(self, *args, **more):
            super().__init__(*args, **more)
            self.h3, self.got = H3Connection(self._quic), {}

        def quic_event_received(self, event):
            for e in self.h3.handle_event(event):
                heads, body, done = self.got.setdefault(e.stream_id, ([], bytearray(), asyncio.get_running_loop().create_future()))
                if isinstance(e, HeadersReceived): heads += e.headers
                elif isinstance(e, DataReceived): body.extend(e.data)
                if e.stream_ended and not done.done(): done.set_result(None)

        async def ask(self, path, body=None):
            id = self._quic.get_next_available_stream_id()
            done = self.got.setdefault(id, ([], bytearray(), asyncio.get_running_loop().create_future()))
            self.h3.send_headers(id, [(b":method", b"POST" if body is not None else b"GET"), (b":scheme", b"https"), (b":authority", b"server.test"), (b":path", path.encode())], end_stream=body is None)
            if body is not None: self.h3.send_data(id, body, end_stream=True)
            self.transmit()
            await asyncio.wait_for(done[2], 20)
            return dict(done[0])[b":status"], bytes(done[1])

    config = QuicConfiguration(is_client=True, alpn_protocols=H3_ALPN, server_name="server.test")
    config.load_verify_locations(str(root / "root-only.pem"))
    async with connect("127.0.0.1", port, configuration=config, create_protocol=Protocol) as c:
        assert (await c.ask("/about"))[1].startswith(b"GET /about - 3\nhost: server.test")
        body = os.urandom(700000)
        assert await c.ask("/echo", body) == (b"200", body)
        assert (await c.ask("/big"))[1] == b"0123456789abcdef" * 500000
        for i, (_, got) in enumerate(await asyncio.gather(*[c.ask(f"/about?a={i}") for i in range(300)])): assert b" %d " % i in got
        # Other keys and another number for the connection, in the middle.
        c._quic.request_key_update()
        assert (await c.ask("/pieces"))[1] == PIECES
        c.change_connection_id()
        assert (await c.ask("/"))[1] == b"hello"


def tools(root, port):
    """Other people's programs, as far as they are here."""
    missing = []
    ca, base = root / "root-only.pem", f"https://server.test:{port}"
    if "HTTP3" in subprocess.run(["curl", "-V"], capture_output=True, text=True).stdout:
        more = ["--cacert", ca, "--resolve", f"server.test:{port}:127.0.0.1"]
        out = subprocess.run(["curl", "-sS", "--http3-only", *more, "-w", "|%{http_version}|", f"{base}/big", f"{base}/about", f"{base}/pieces"], capture_output=True, timeout=30)
        big, about, pieces, rest = out.stdout.split(b"|3|")
        assert big == b"0123456789abcdef" * 500000 and about.startswith(b"GET /about - 3") and pieces == PIECES and not rest, out.stderr
        data = os.urandom(3000000)
        out = subprocess.run(["curl", "-sS", "--http3-only", *more, "--data-binary", "@-", f"{base}/echo"], input=data, capture_output=True, timeout=30)
        assert out.stdout == data, out.stderr
        # It goes by what the server says about itself.
        out = subprocess.run(["curl", "-sS", *more, "--alt-svc", root / "alt", "-w", "|%{http_version}|", f"{base}/none", "--next", "-sS", *more, "--alt-svc", root / "alt", "-w", "|%{http_version}|", f"{base}/none"], capture_output=True, timeout=30)
        assert out.stdout == b"|2||3|", out
    else: missing.append("curl with HTTP/3")
    try:
        import aioquic, pylsqpack  # noqa: E401
    except ImportError: missing.append("aioquic")
    else:
        decoder = pylsqpack.Decoder(0, 0)
        for i, entry in enumerate(STATIC): assert tuple(x.decode() for x in decoder.feed_header(4 * i, b"\0\0" + http2.number(i, 6, 0xc0))[1][0]) == entry
        asyncio.run(with_aioquic(root, port))
    load = next((x for x in ("/opt/h3/bin/h2load", shutil.which("h2load")) if x and Path(x).exists() and b"ngtcp2_conn" in Path(x).read_bytes()), None)
    if load:
        for m in 1, 100:
            out = subprocess.run([load, "--alpn-list=h3", "-n", str(200 * m), "-c", "10", "-m", str(m), f"https://127.0.0.1:{port}/", f"https://127.0.0.1:{port}/about", f"https://127.0.0.1:{port}/fields"], capture_output=True, text=True, timeout=120).stdout
            assert f"{200 * m} succeeded, 0 failed, 0 errored, 0 timeout" in out and f"{200 * m} 2xx" in out, out
    else: missing.append("h2load with HTTP/3")
    print("ok other programs" + (f"; not here: {', '.join(missing)}" if missing else ""), flush=True)


def rest(root):
    refused(root)
    held(root)
    replaced(root)
    twice(root)
    release = root / "release"
    worse(release, root)
    attacks(release, root)
    with https.running(release, 4, root) as (_, port):
        tools(root, port)
        own_client(root, port)


def waits(root, binary):
    """What mostly waits for time to pass."""
    with https.running(binary, 4, root, "-") as (_, port): network(port)
    with https.running(binary, 4, root) as (_, port): stopped(port)
    slow_handlers(binary, root)


def works(root, binary):
    with https.running(binary, 4, root) as (p, port):
        ordinary(port)
        rules(port)
        beside(root, port)
        noise(port, SECONDS, p)
    # With a long `idle`: twelve clients in one Python can leave an answer lying for a second when the machine is busy, and lose it, rightly.
    with https.running(binary, 4, root, "-") as (_, port): together(port)
    streams(binary, root)


def part(name, root):
    """One of the parts, in the folder that `main` has made for all."""
    what, _, build = name.partition(":")
    if what == "rest": rest(root)
    else: {"waits": waits, "works": works}[what](root, root / build)


def main():
    if not quic.lib: return print("left out: HTTP/3, as this machine has no OpenSSL 3.5 or newer", flush=True)
    soft, hard = http_stress.resource.getrlimit(http_stress.resource.RLIMIT_NOFILE)
    if soft < 4096: http_stress.resource.setrlimit(http_stress.resource.RLIMIT_NOFILE, (min(4096, hard), hard))
    mine = [a.split("=", 1)[1] for a in sys.argv if a.startswith("--part=")]
    if mine:
        root = Path(mine[0])
        Client.ca = root / "root-only.pem"
        return part(mine[1], root)
    builds = {"release": ["--release"], "address": SAN, "thread": ["--sanitize=thread"]}
    if http_stress.THREAD or "--quick" in sys.argv: del builds["thread"]
    # Beside each other on four cores, a client can stand still for the second after which the server lets it go.
    at_once = max(1, getattr(os, "process_cpu_count", os.cpu_count)() // 3)
    names = ["rest", *(f"{what}:{build}" for build in builds if build != "release" for what in ("waits", "works"))]
    with tempfile.TemporaryDirectory(dir="tmp") as folder, concurrent.futures.ThreadPoolExecutor(at_once) as pool:
        root = Path(folder).resolve()
        https.certificates(root)
        list(pool.map(lambda build: https.build(root, SERVER, build, *builds[build]), builds))

        # Each has servers of its own, and time passes for all of them at once, where there are cores enough.
        def run(name):
            start = time.monotonic()
            # Into a file: a server that a killed part leaves behind would hold a pipe open.
            with (root / f"{name}.txt").open("w+") as out:
                p = subprocess.run([sys.executable, __file__, *sys.argv[1:], f"--part={root}", f"--part={name}"], stdout=out, stderr=subprocess.STDOUT)
                out.seek(0)
                said = out.read()
            print(said + f"{'FAIL' if p.returncode else 'ok'} {name}, {time.monotonic() - start:.0f} s", flush=True)
            return p.returncode == 0

        if not all(list(pool.map(run, names))): sys.exit(1)


if __name__ == "__main__":
    main()
