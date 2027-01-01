"""Where each harness starts: requests and frames as the other tests send them (http_stress.py, http2.py, ws.py, postgres.py).

An input begins with two bytes for driver.c (how it is cut into pieces, see there) and the rest is what the code under test gets."""
import struct


def cut(data, piece=0, whole=0): return bytes([piece, whole]) + data


def pieces(datas):
    """Each as a whole, and a few of them in pieces too."""
    out = [cut(d) for d in datas]
    for k, d in enumerate(datas):
        if k % 3 == 0: out.append(cut(d, 1))
        if k % 3 == 1: out.append(cut(d, 7, 1))
        if k % 4 == 2: out.append(cut(d, 64))
    return out


# ---- HTTP/1.1

# With the empty line that ends a head; `get` puts one of its own, and takes these lines without it (`UPGRADE[:-2]`).
UPGRADE = b"Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"


def frame(op, payload, mask=b"\x11\x22\x33\x44", fin=True, length=None, rsv=0):
    """A WebSocket frame. A client masks, a server does not (mask=None)."""
    n = len(payload) if length is None else length
    out = bytes([(0x80 if fin else 0) | rsv << 4 | op])
    bit = 0x80 if mask else 0
    if n < 126: out += bytes([bit | n])
    elif n < 65536: out += bytes([bit | 126]) + struct.pack(">H", n)
    else: out += bytes([bit | 127]) + struct.pack(">Q", n)
    if not mask: return out + payload
    return out + mask + bytes(c ^ mask[i % 4] for i, c in enumerate(payload))


def http():
    get = lambda path, more=b"": b"GET " + path + b" HTTP/1.1\r\nHost: a\r\n" + more + b"\r\n"
    return pieces([
        get(b"/"),
        get(b"/x/y%2Fz?q=1&q=2&a=%20b+c&empty", b"X-A: 1\r\nX-A: 2\r\nAccept: */*\r\n"),
        b"POST /body HTTP/1.1\r\nHost: a\r\nContent-Length: 11\r\nX-A: v\r\n\r\nhello world",
        b"POST /body HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6;x=y;z=\"q\\\"\"\r\n world\r\n0\r\nT: 1\r\n\r\n",
        b"POST /p HTTP/1.1\r\nHost: a\r\nExpect: 100-continue\r\nContent-Length: 3\r\n\r\nabc",
        get(b"/a") + get(b"/b") + b"GET /c HTTP/1.0\r\n\r\n",
        b"HEAD /big HTTP/1.1\r\nHost: a\r\nConnection: close\r\n\r\n",
        b"GET /big HTTP/1.0\r\nConnection: keep-alive\r\n\r\n" + get(b"/none"),
        get(b"/stream") + get(b"/"),
        b"HEAD /stream HTTP/1.1\r\nHost: a\r\n\r\n" + b"GET /stream HTTP/1.0\r\n\r\n",
        get(b"/moved") + get(b"/wrong") + get(b"/status/304") + get(b"/status/999") + get(b"/close") + get(b"/never"),
        b"OPTIONS * HTTP/1.1\r\nHost: a\r\n\r\n",
        b"GET http://a:80/abs?x=1 HTTP/1.1\r\nHost: a:80\r\n\r\n" + b"GET https://[::1]:8443 HTTP/1.1\r\nHost: [::1]:8443\r\n\r\n",
        b"\r\n\r\n" + get(b"/after-empty-lines", b"Connection: keep-alive, x\r\n"),
        b"POST /body HTTP/1.1\r\nHost: a\r\nContent-Length: 99999999\r\n\r\n",
        b"POST /body HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: gzip, chunked\r\n\r\n0\r\n\r\n",
        b"POST /body HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\nfffffffffffffffff\r\n",
        get(b"/echo", UPGRADE[:-2]) + frame(1, b"hello") + frame(9, b"pp") + frame(1, b"par", fin=False) + frame(0, b"t") + frame(8, b"\x03\xe8bye"),
        get(b"/small", b"Origin: https://good.example\r\nSec-WebSocket-Protocol: json, chat\r\n" + UPGRADE[:-2]) + frame(1, b"x" * 70),
        get(b"/talk", UPGRADE[:-2]) + frame(10, b"p") + frame(1, b"go") + frame(8, b"\x03\xe8"),
        get(b"/echo", b"Sec-WebSocket-Version: 12\r\n" + UPGRADE[:-2].replace(b"Sec-WebSocket-Version: 13\r\n", b"")),
        b"GET /echo HTTP/1.0\r\n" + UPGRADE,
        b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" + h2_frame(4, 0, 0) + h2_frame(1, 5, 1, ask()),
        get(b"/", b"Connection: Upgrade, HTTP2-Settings\r\nUpgrade: h2c\r\nHTTP2-Settings: AAMAAABkAAQAAP__\r\n"),
        get(b"/" + b"a" * 300 + b"?" + b"k=v&" * 40, b"Cookie: " + b"c" * 500 + b"\r\n"),
        # The limits of the server in server.sq: 64 KiB of head, 4 KiB of body.
        get(b"/", b"X-Big: " + b"b" * 66000 + b"\r\n"),
        get(b"/", b"".join(b"X-%d: " % i + b"v" * 90 + b"\r\n" for i in range(700))),
        b"GET /" + b"p" * 66000 + b" HTTP/1.1\r\nHost: a\r\n\r\n",
        b"POST /body HTTP/1.1\r\nHost: a\r\nContent-Length: 4096\r\n\r\n" + b"d" * 4096 + get(b"/after"),
        b"POST /body HTTP/1.1\r\nHost: a\r\nContent-Length: 4097\r\n\r\n" + b"d" * 4097,
        b"POST /body HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n" + (b"800\r\n" + b"c" * 0x800 + b"\r\n") * 2 + b"1\r\nx\r\n0\r\n\r\n",
        get(b"/") * 300,
    ])


HTTP_WORDS = [b"\r\n", b"\r\n\r\n", b"HTTP/1.1", b"HTTP/1.0", b"Host: a\r\n", b"Content-Length: ", b"Transfer-Encoding: chunked\r\n", b"Connection: close\r\n",
              b"Connection: keep-alive\r\n", b"Expect: 100-continue\r\n", b"Upgrade: websocket\r\n", b"Connection: Upgrade\r\n", b"Sec-WebSocket-Key: ",
              b"Sec-WebSocket-Version: 13\r\n", b"Sec-WebSocket-Protocol: ", b"Origin: ", b"0\r\n\r\n", b"GET ", b"POST ", b"HEAD ", b"OPTIONS * ", b"/echo", b"/body",
              b"/big", b"/stream", b"/status/", b"%2F", b"%00", b"?", b"&", b"=", b";", b"http://", b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n", b"18446744073709551616",
              b"ffffffffffffffff", b"\t", b"\x00", b"\x7f", b"\xff"]


# ---- HTTP/2 (what follows the client's first words, which driver.c sends)

def number(n, bits, first=0):
    most = (1 << bits) - 1
    if n < most: return bytes([first | n])
    out, n = [first | most], n - most
    while n >= 128:
        out.append(n & 127 | 128)
        n >>= 7
    return bytes([*out, n])


def packed(*fields):
    """A head without a table: what stands here is what is sent."""
    out = b""
    for name, value in fields:
        name, value = (x.encode() if isinstance(x, str) else x for x in (name, value))
        out += b"\0" + number(len(name), 7) + name + number(len(value), 7) + value
    return out


def ask(path="/", method="GET", *more, scheme="http", authority="local"):
    return packed((":method", method), (":scheme", scheme), (":path", path), (":authority", authority), *more)


def h2_frame(kind, flags, id, data=b""): return len(data).to_bytes(3, "big") + bytes([kind, flags]) + id.to_bytes(4, "big") + data


def setting(name, value): return name.to_bytes(2, "big") + value.to_bytes(4, "big")


DATA, HEADERS, PRIORITY, RESET, SETTINGS, PUSH, PING, GOAWAY, WINDOW, CONTINUATION = range(10)


def h2():
    hello = h2_frame(SETTINGS, 0, 0)
    # From the static table and the one that grows: GET, http, /, and a name that is kept and then named by its number.
    table = bytes([0x82, 0x86, 0x84, 0x41, 5]) + b"local" + bytes([0x40, 3]) + b"x-a" + bytes([1]) + b"1"
    again = bytes([0x82, 0x86, 0x84, 0xbf, 0xbe])
    # "www.example.com" and "no-cache" in Huffman code, from RFC 7541 C.4.
    huffman = bytes([0x82, 0x86, 0x84, 0x41, 0x8c, 0xf1, 0xe3, 0xc2, 0xe5, 0xf2, 0x3a, 0x6b, 0xa0, 0xab, 0x90, 0xf4, 0xff, 0x58, 0x86, 0xa8, 0xeb, 0x10, 0x64, 0x9c, 0xbf])
    head = ask("/body", "POST", ("content-length", "5"), ("x-a", "v"))
    return pieces([
        hello + h2_frame(HEADERS, 5, 1, ask()) + h2_frame(HEADERS, 5, 3, ask("/x?q=1")) + h2_frame(PING, 0, 0, b"12345678") + h2_frame(GOAWAY, 0, 0, bytes(8)),
        h2_frame(SETTINGS, 0, 0, setting(4, 65535) + setting(1, 0) + setting(3, 100) + setting(5, 16384) + setting(2, 0) + setting(99, 7)) + h2_frame(SETTINGS, 1, 0)
        + h2_frame(HEADERS, 4, 1, head) + h2_frame(DATA, 1, 1, b"body!") + h2_frame(WINDOW, 0, 0, (1000).to_bytes(4, "big")) + h2_frame(RESET, 0, 1, (8).to_bytes(4, "big")),
        hello + h2_frame(HEADERS, 0, 1, ask()[:9]) + h2_frame(CONTINUATION, 0, 1, ask()[9:20]) + h2_frame(CONTINUATION, 4, 1, ask()[20:]) + h2_frame(PRIORITY, 0, 1, b"\0\0\0\0\x10"),
        hello + h2_frame(HEADERS, 5, 1, table) + h2_frame(HEADERS, 5, 3, again) + h2_frame(HEADERS, 5, 5, huffman),
        hello + h2_frame(HEADERS, 0x2d, 1, b"\x03" + b"\x80\0\0\0\xff" + ask("/big") + b"\0\0\0") + h2_frame(WINDOW, 0, 1, (1 << 20).to_bytes(4, "big")) + h2_frame(WINDOW, 0, 0, (1 << 20).to_bytes(4, "big")),
        hello + h2_frame(HEADERS, 5, 1, ask("/stream")) + h2_frame(HEADERS, 5, 3, ask("/stream", "HEAD")) + h2_frame(HEADERS, 5, 5, ask("/none")) + h2_frame(HEADERS, 5, 7, ask("/wrong")),
        hello + h2_frame(HEADERS, 4, 1, ask("/body", "POST")) + h2_frame(DATA, 8, 1, b"\x02abc\0\0") + h2_frame(DATA, 0, 1, b"") + h2_frame(HEADERS, 5, 1, packed(("x-trailer", "t"))),
        hello + h2_frame(HEADERS, 5, 1, ask("/echo", "GET", ("upgrade", "websocket"))) + h2_frame(HEADERS, 5, 3, ask("/", "CONNECT")) + h2_frame(HEADERS, 5, 5, packed((":method", "GET"))),
        hello + h2_frame(HEADERS, 5, 1, ask("/", "GET", ("te", "trailers"), ("cookie", "a=1"), ("cookie", "b=2"), ("connection", "close"))),
        hello + h2_frame(PUSH, 4, 1, bytes(4) + ask()) + h2_frame(11, 0, 0, b"unknown") + h2_frame(SETTINGS, 0, 0, setting(4, 1 << 31)),
        hello + h2_frame(HEADERS, 5, 1, bytes([0x3f, 0xe1, 0x1f]) + ask()) + h2_frame(HEADERS, 5, 2, ask()) + h2_frame(DATA, 1, 9, b"x"),
        hello + h2_frame(HEADERS, 5, 1, ask("/status/304")) + h2_frame(HEADERS, 5, 3, ask("/close")) + h2_frame(HEADERS, 5, 5, ask("/moved")) + h2_frame(WINDOW, 0, 3, bytes(4)),
        hello + h2_frame(HEADERS, 4, 1, ask("/body", "POST", ("content-length", "70000"))) + h2_frame(DATA, 0, 1, b"d" * 16384) + h2_frame(DATA, 0, 1, b"d" * 16385),
    ])


H2_WORDS = [h2_frame(SETTINGS, 0, 0), h2_frame(SETTINGS, 1, 0), h2_frame(PING, 0, 0, b"12345678"), h2_frame(WINDOW, 0, 0, b"\0\0\x10\0"), h2_frame(RESET, 0, 1, bytes(4)),
            h2_frame(HEADERS, 5, 1, ask()), h2_frame(DATA, 1, 1, b"x"), h2_frame(CONTINUATION, 4, 1), h2_frame(GOAWAY, 0, 0, bytes(8)), ask(), ask("/stream"), ask("/big"),
            ask("/body", "POST"), b"\x82", b"\x86", b"\x84", b"\x87", b"\x83", b"\xbe", b"\x20", b"\x3f\xe1\x1f", b":path", b":method", b":scheme", b":authority",
            b"content-length", b"\x7f\xff\xff\xff", b"\x80\x00\x00\x00", b"\x00\x00\x00"]


# ---- WebSocket: frames of a client for our server, and of a server for our client

def ws():
    whole = [
        frame(1, b"hello") + frame(2, bytes(range(256))) + frame(9, b"ping") + frame(10, b"pong") + frame(8, b"\x03\xe8bye"),
        frame(1, b"par", fin=False) + frame(9, b"") + frame(0, b"ti", fin=False) + frame(0, b"al") + frame(8, b""),
        frame(1, b"x" * 300) + frame(2, b"y" * 66000) + frame(8, b"\x03\xe9"),
        frame(1, b"\xff\xfe") + frame(1, b"after"),
        frame(1, b"\xe2\x82", fin=False) + frame(0, b"\xac") + frame(1, b"\xf0\x9f\x98", fin=False) + frame(8, b"\x03\xe8"),
        frame(1, b"unmasked", mask=None),
        frame(1, b"rsv", rsv=4) + frame(3, b"reserved") + frame(11, b"reserved"),
        frame(9, b"p" * 126) + frame(8, b"\x03"),
        frame(8, b"\x03\xed") + frame(1, b"after the end"),
        frame(8, b"\x03\xe8" + b"r" * 123) + frame(8, b"\x0f\xa0ok"),
        frame(0, b"no beginning") + frame(1, b"a", fin=False) + frame(1, b"b"),
        frame(2, b"", length=1 << 40), frame(2, b"", length=(1 << 63) + 5), frame(1, b"abc", length=125), frame(9, b"x", fin=False),
        frame(1, b"") + frame(2, b"") + frame(9, b"") * 20 + frame(1, b"x" * 64) + frame(1, b"x" * 65),
    ]
    out = []
    for k, data in enumerate(whole):
        # Each for the handler that echoes, and some for the others (the high bits of the second byte).
        out.append(cut(data))
        out.append(cut(data, [1, 2, 5, 13][k % 4], (k % 4) << 6))
        if k % 2: out.append(cut(data, 0, (1 + k % 3) << 6))
    return out


def ws_client():
    plain = lambda op, payload, **more: frame(op, payload, mask=None, **more)
    whole = [
        b"\r\n" + plain(1, b"hello") + plain(2, bytes(range(256))) + plain(9, b"ping") + plain(10, b"pong") + plain(8, b"\x03\xe8bye"),
        b"Sec-WebSocket-Protocol: chat\r\n\r\n" + plain(1, b"par", fin=False) + plain(9, b"") + plain(0, b"ti", fin=False) + plain(0, b"al") + plain(8, b""),
        b"Sec-WebSocket-Protocol: other\r\n\r\n" + plain(1, b"x"),
        b"Sec-WebSocket-Extensions: permessage-deflate\r\n\r\n" + plain(1, b"x"),
        b"X-Long: " + b"v" * 300 + b"\r\nX-Other:\r\n\r\n" + plain(1, b"x" * 300) + plain(2, b"y" * 66000) + plain(8, b"\x03\xe9"),
        b"\r\n" + plain(1, b"\xff\xfe") + plain(1, b"after"),
        b"\r\n" + frame(1, b"masked") + plain(1, b"after"),
        b"\r\n" + plain(1, b"rsv", rsv=4) + plain(3, b"reserved"),
        b"\r\n" + plain(9, b"p" * 126) + plain(8, b"\x03"),
        b"\r\n" + plain(8, b"\x03\xed") + plain(1, b"after the end"),
        b"\r\n" + plain(0, b"no beginning") + plain(1, b"a", fin=False) + plain(1, b"b"),
        b"\r\n" + plain(2, b"", length=1 << 40), b"\r\n" + plain(1, b"abc", length=125), b"\r\n" + plain(9, b"x", fin=False),
        b"\r\n" + (plain(1, b"m") + plain(9, b"")) * 70,
        b"\r\n", b"X: 1\r\n", b"",
    ]
    return pieces(whole)


WS_WORDS = [frame(1, b"a"), frame(2, b"b"), frame(9, b""), frame(10, b""), frame(8, b"\x03\xe8"), frame(0, b"c"), frame(1, b"d", fin=False), frame(1, b"e", mask=None),
            frame(8, b"", mask=None), frame(9, b"", mask=None), b"\x81\xfe", b"\x82\xff", b"\x88\x80", b"\x89\x80", b"\x01\x81", b"\x80\x81", b"\x7e", b"\x7f", b"\xfe\xff\xff",
            b"\x03\xe8", b"\x03\xed", b"\r\n\r\n", b"Sec-WebSocket-Protocol: chat\r\n", b"Sec-WebSocket-Extensions: x\r\n"]


# ---- JSON

def json():
    texts = [
        '{"n": 1, "small": -7, "big": 18446744073709551615, "x": 2.5e3, "ok": true, "text": "a\\u00e9\\ud83d\\ude00\\n", "maybe": null, "list": [{"id": 255, "name": "x", "tags": ["a", "b"]}, {"id": 0}],'
        ' "pair": [1, -2], "by_name": {"a": 1.0, "b": -0.0}, "by_number": {"-3": [true, false], "4": []}, "shape": {"box": [1.5, 2]}, "tree": [1, "two", {"three": [null]}], "type": "t", "unknown": [1, {"x": 2}]}',
        '{"n": 9223372036854775807, "maybe": 2147483647, "shape": "dot", "x": 0.1234567890123456789}',
        '{"n": -9223372036854775808, "maybe": -2147483648, "shape": {"circle": 1e308}, "x": 123456789012345678901234567890}',
        '{"n": 1, "shape": {"tagged": ["a", {"tagged": ["b", null]}]}, "n": 2, "shape": {"circle": 1}}',
        '["dot", {"circle": 0.5}, {"box": [1, 2]}, {"tagged": ["t", "dot"]}]',
        '{"1": [1.5, null, -0, 1E-2], "255": [], "01": [3]}',
        '{"256": []}', '{"n": 1.0}', '{"n": "1"}', '{"n": 1, "pair": [1]}', '{"n": 1, "list": [{"id": 256}]}', '{"n": 1, "shape": {"box": [1]}}', '{"n": 1, "shape": {"box": [1, 2, 3]}}',
        '{"n": 1, "shape": {"circle": 1, "box": [1, 2]}}', '{"n": 1, "shape": {}}', '{"n":1,"by_number":{"x":[]}}', '{"maybe": 1}',
        ' [ 1 , 2.0 , -3e+2 , true , false , null , "s" , [ ] , { } ] ', '"\\"\\\\\\/\\b\\f\\n\\r\\t\\u0041\\ud800\\udc00"', '"\\ud800"', '"\\udc00"', '"\\u12"', '"\x01"', '"open', '[1,]', '{"a" 1}', '{"a":}',
        '01', '-', '1.', '1e', '.5', 'nul', 'truex', '[' * 201 + ']' * 201, '[' * 100 + '1' + ']' * 100, '{"a":' * 50 + '1' + '}' * 50, '1' * 400, '0.' + '9' * 600, '1e400', '-1e-400',
        '{"n": 1, "text": "' + 'x' * 300 + '\\n' + 'y' * 20 + '"}', '[' + ','.join(['"k%d"' % i for i in range(60)]) + ']', '', ' ', '\ufeff1',
    ]
    return [t.encode() for t in texts] + [b'"\xff\xfe"', b'{"n": 1, "text": "\xc3\x28"}', b'[1, 2]\x00']


JSON_WORDS = [b'{"n": 1', b'"shape": ', b'{"box": [1, 2]}', b'{"circle": 1}', b'{"tagged": ["a", null]}', b'"dot"', b'"maybe": ', b'"list": [{"id": 1}]', b'"pair": [1, 2]', b'"by_name": {',
              b'"by_number": {"1": [true]}', b'"tree": ', b'"type": ', b'"small": ', b'"big": ', b'"text": ', b'"ok": ', b'"x": ', b"null", b"true", b"false", b"\\u00e9", b"\\ud83d\\ude00", b"\\ud800",
              b"\\n", b'\\"', b"1e308", b"-0", b"0.1", b"18446744073709551616", b"9223372036854775808", b"-9223372036854775809", b"1e-400", b"[", b"]", b"{", b"}", b":", b",", b'"']


# ---- PostgreSQL: what a server says, as postgres.py's false server does, with the rows that tests/cfuzz/postgres.sq asks for

def pg(kind, body=b""): return kind + struct.pack(">I", 4 + len(body)) + body


def pg_row(values): return pg(b"D", struct.pack(">H", len(values)) + b"".join(struct.pack(">i", -1) if v is None else struct.pack(">I", len(v)) + v for v in values))


def pg_head(columns):
    """Name and type of each column; all values come as text."""
    return pg(b"T", struct.pack(">H", len(columns)) + b"".join(name + b"\0" + struct.pack(">IHIhiH", 0, 0, oid, -1, -1, 0) for name, oid in columns))


READY = pg(b"Z", b"I")
HELLO = pg(b"R", struct.pack(">I", 0)) + pg(b"S", b"server_version\x0016.4\0") + pg(b"S", b"client_encoding\0UTF8\0") + pg(b"S", b"standard_conforming_strings\0on\0") + pg(b"K", struct.pack(">II", 7, 9)) + READY
def done(tag): return pg(b"C", tag + b"\0") + READY
def wrong(code, text): return pg(b"E", b"SERROR\0VERROR\0C" + code + b"\0M" + text + b"\0\0") + READY
COLUMNS = [(b"id", 20), (b"small", 21), (b"count", 23), (b"ratio", 701), (b"yes", 16), (b"name", 25), (b"note", 25), (b"data", 17), (b"numbers", 1016), (b"words", 1009), (b"flags", 1000), (b"parts", 1022),
           (b"tiny", 21), (b"mid", 23), (b"byte", 21), (b"port", 23), (b"huge", 20)]
ROWS = [
    [b"2", b"-5", b"7", b"0.25", b"t", b"first", None, b"\\x00ff10", b"{1,2,3}", b'{a,NULL,"b c","q\\"x"}', b"{t,f}", b"{1.5,NaN,-Infinity}", b"-128", b"-2147483648", b"255", b"65535", b"9223372036854775807"],
    [b"3", b"32767", b"4294967295", b"1e300", b"f", b"caf\xc3\xa9", b"n", b"\\\\000abc", b"[0:1]={9223372036854775807,-1}", b"{}", b"{}", b"{Infinity}", b"127", b"7", b"0", b"0", b"0"],
]
# Values longer than the room that is made for them at first, and lists of many.
LONG = [b"4", b"0", b"0", b"0", b"t", b"n" * 300, b"o" * 70, b"\\x" + b"ab" * 200, b"{" + b",".join(b"%d" % i for i in range(300)) + b"}",
        b'{"' + b'\\"q\\\\' * 40 + b'",' + b"w" * 100 + b',"' + b"z" * 62 + b'","' + b"y" * 63 + b'","' + b"x" * 64 + b'",NULL,""}', b"{" + b",".join([b"t", b"f"] * 50) + b"}", b"{" + b",".join([b"1e-3"] * 80) + b"}",
        b"1", b"2", b"3", b"4", b"5"]


def postgres():
    import ast, pathlib
    two = pg(b"2")
    rows = two + pg_head(COLUMNS) + b"".join(pg_row(r) for r in ROWS) + done(b"SELECT 2")
    names = two + pg_head([(b"name", 25)]) + pg_row([b"first"]) + pg_row([b"second"]) + done(b"SELECT 2")
    lists = two + pg_head([(b"numbers", 1016)]) + pg_row([b"{1,NULL,3}"]) + done(b"SELECT 1")
    total = two + pg_head([(b"sum", 701)]) + pg_row([b"3.5"]) + done(b"SELECT 1")
    changed = two + pg(b"n") + done(b"UPDATE 1")
    blobs = two + pg_head([(b"data", 17)]) + pg_row([b"\\x"]) + pg_row([b"\\xdeadbeef"]) + pg(b"C", b"SELECT 2\0") + pg(b"Z", b"T")
    note = pg(b"A", struct.pack(">I", 7) + b"news\0hello\0")
    kept, inside = pg(b"1") + READY, pg(b"1") + pg(b"Z", b"T")
    # As tests/cfuzz/postgres.sq asks: a client arrives and sets its time limit, six questions, two of them between BEGIN and COMMIT, a script, and a second client that
    # listens. Written by hand, as the false server of tests/postgres.py speaks.
    made = [HELLO, done(b"SET"), kept, rows, kept, names, kept, lists, kept, total, kept, changed, pg(b"C", b"BEGIN\0") + pg(b"Z", b"T"), inside,
            two + pg(b"n") + pg(b"C", b"DELETE 3\0") + pg(b"Z", b"T"), inside, blobs, done(b"COMMIT"), pg(b"C", b"CREATE TABLE\0") + done(b"DROP TABLE"), HELLO, pg(b"C", b"LISTEN\0") + note + READY]
    # The same from a real server (postgres.txt), which also asks about the type that it made itself. Its notification arrives with the answer to LISTEN.
    said = [ast.literal_eval(line) for line in (pathlib.Path(__file__).parent / "postgres.txt").read_text().splitlines() if line.startswith("b")]
    real = said[:21] + [said[21][:-6] + said[22] + said[21][-6:]]
    ROWS_AT, LEARN_AT, NAMES_AT, LISTS_AT, SUM_AT, BEGIN_AT, COMMIT_AT = 3, 4, 6, 8, 10, 13, 18
    def but(at, part, more=None):
        # After the rows the recording has the answer to a question about a type of that database's own. Rows without such a type
        # are not followed by the question, so its answer goes, or what comes after would be one answer behind.
        return b"".join(real[:at] + [part] + ([more] if more else []) + real[at + (2 if more or at == ROWS_AT else 1):])
    own = two + pg_head([(b"id", 20), (b"words", 16385), (b"numbers", 16390)]) + pg_row([b"1", b"{a;b}", b"{1}"]) + done(b"SELECT 1")
    return [cut(x) for x in [
        b"".join(real),
        b"".join(made),
        but(ROWS_AT, wrong(b"42P01", b'relation "t" does not exist')),
        but(ROWS_AT, two + pg_head(COLUMNS[:1]) + pg_row([b"x"]) + done(b"SELECT 1")),
        but(ROWS_AT, two + pg_head(COLUMNS[1:]) + done(b"SELECT 0")),
        but(ROWS_AT, two + pg_head(COLUMNS) + pg_row([b"1"] + [None] * (len(COLUMNS) - 1)) + done(b"SELECT 1")),
        but(ROWS_AT, two + pg_head(COLUMNS) + pg_row(LONG) + pg_row(ROWS[0]) + done(b"SELECT 2")),
        # Only what has no other value has to be there.
        but(ROWS_AT, two + pg_head(COLUMNS[:1] + COLUMNS[6:7]) + pg_row([b"5", b"note"]) + pg_row([b"6", None]) + done(b"SELECT 2")),
        # The one that must be there is missing, after those that have another value; and it is there, but no row.
        but(ROWS_AT, two + pg_head(COLUMNS[1:2] + COLUMNS[5:6]) + pg_row([b"5", b"name"]) + done(b"SELECT 1")),
        but(ROWS_AT, two + pg_head(COLUMNS[:1] + COLUMNS[6:7]) + done(b"SELECT 0")),
        # A list that begins with nothing between quotes, and a value of the wrong kind after lists that were read.
        but(ROWS_AT, two + pg_head(COLUMNS) + pg_row(ROWS[0][:9] + [b'{"",a,""}', b"{t,f}", b"{x}"] + ROWS[0][12:]) + done(b"SELECT 1")),
        # Numbers that do not fit the fields they are for.
        but(ROWS_AT, two + pg_head(COLUMNS) + pg_row(ROWS[1][:12] + [b"128", b"0", b"0", b"0", b"0"]) + done(b"SELECT 1")),
        but(ROWS_AT, two + pg_head(COLUMNS) + pg_row(ROWS[1][:12] + [b"0", b"0", b"-1", b"0", b"0"]) + done(b"SELECT 1")),
        but(ROWS_AT, two + pg_head(COLUMNS) + pg_row(ROWS[1][:12] + [b"0", b"0", b"0", b"65536", b"0"]) + done(b"SELECT 1")),
        but(ROWS_AT, two + pg_head(COLUMNS) + pg_row(ROWS[1][:12] + [b"0", b"0", b"0", b"0", b"-1"]) + done(b"SELECT 1")),
        # Two types of its own in one answer, and the second is not a list at all.
        but(ROWS_AT, own, pg_head([(b"typdelim", 18)]) + pg_row([b";"]) + done(b"SELECT 1") + pg_head([(b"typdelim", 18)]) + done(b"SELECT 0")),
        but(LEARN_AT, wrong(b"42501", b"permission denied for table pg_type")),
        but(LISTS_AT, two + pg_head([(b"numbers", 1016)]) + pg_row([b'{"1",2,{3}}']) + done(b"SELECT 1")),
        but(LISTS_AT, two + pg_head([(b"numbers", 1016)]) + pg_row([b"[1:2][1:1]={{1},{2}}"]) + done(b"SELECT 1")),
        but(LISTS_AT, two + pg_head([(b"numbers", 1016)]) + pg_row([b"[0:1]={9223372036854775808,-1}"]) + done(b"SELECT 1")),
        but(LISTS_AT, two + pg_head([(b"numbers", 1016)]) + pg_row([b"{1}}"]) + done(b"SELECT 1")),
        but(NAMES_AT, two + pg_head([(b"name", 25), (b"note", 25)]) + pg_row([b"a", b"b"]) + done(b"SELECT 1")),
        but(SUM_AT, two + pg_head([(b"sum", 701)]) + pg_row([b" 1.5"]) + done(b"SELECT 1")),
        but(BEGIN_AT, wrong(b"53300", b"too many connections")),
        but(COMMIT_AT, pg(b"C", b"ROLLBACK\0") + READY),
        b"".join(real[:3]) + pg(b"E", b"SFATAL\0C57P01\0Mterminating connection\0\0"),
        pg(b"R", struct.pack(">I", 3)) + b"".join(real),
        pg(b"E", b"SFATAL\0C28000\0Mno pg_hba.conf entry\0\0"),
        HELLO[:20], b"",
    ]]


PG_WORDS = [READY, pg(b"Z", b"T"), pg(b"Z", b"E"), pg(b"1") + READY + pg(b"2"), pg(b"n"), pg(b"1"), pg(b"2"), pg(b"3"), pg(b"I"), pg(b"s"), done(b"SELECT 1"), done(b"DISCARD ALL"), done(b"RESET"), done(b"DEALLOCATE ALL"),
            pg_row([b"1"]), pg_row([None]), pg_head([(b"id", 20)]), pg_head([(b"numbers", 1016)]), pg(b"N", b"SNOTICE\0Mhi\0\0"), pg(b"A", struct.pack(">I", 7) + b"news\0x\0"), pg(b"G", b"\0\0\0"), pg(b"H", b"\0\0\0"),
            pg(b"d", b"row\n"), pg(b"c"), pg(b"W", b"\0\0\0"), b"NULL", b"{", b"}", b'"', b"\\", b",", b"[1:1]=", b"NaN", b"Infinity", b"\\x", b"\x00\x00\x03\xf8", b"\x00\x00\x03\xf1", b"\x00\x00\x00\x11",
            b"\xff\xff\xff\xff", b"\x00\x00\x40\x01"]


# ---- the text of a statement, which is looked through for `$1` before it is sent

def sql():
    return [cut(x) for x in [
        b"select $1", b"select $1, $2, $3", b"select 1", b"select $2", b"select $10, $1", b"select $0, $01, $1x, a$1, $99999999999999999999",
        b"select '$1', \"$1\", $1 -- $2\n, $3 /* $2 /* $1 */ $2 */", b"select 'it''s $1' || $1 || \"a\"\"$2\"", b"select e'a\\'$1' , E'b''c'\n  'd $2' , $1, e'x' -- c\n 'y $2', $3",
        b"select $$ $1 $$, $tag$ $2 $tag$, $t$ $$ $1 $t$, $1, $_x1$ $3 $_x1$", b"select $tag$ never ends $1", b"select $tag $1", b"select $\xc3\xa9$ $1 $\xc3\xa9$ $1",
        b"select 'never ends $1", b"select \"never ends $1", b"select e'never ends \\", b"select e'ends'\n--\n", b"/* never ends $1", b"/* /* */ $1", b"-- only a comment $1",
        b"select 1 -", b"select 1 /", b"select e", b"select $", b"$", b"'", b"e'", b"e'\\", b"/*", b"--", b"", b"\x00select $1", b"select \xff\xfe $1 \xc3",
        b"SET a = $1", b"select " + b"$1, " * 300 + b"$2", b"select " + b"/*" * 200 + b" $1 " + b"*/" * 200 + b" $1", b"select e'" + b"\\'" * 300 + b"' $1",
    ]]


SQL_WORDS = [b"$1", b"$2", b"$3", b"'", b'"', b"e'", b"E'", b"--", b"/*", b"*/", b"$$", b"$tag$", b"\\", b"\n", b"\r", b"''", b"\\'", b"select ", b"SET ", b";"]


# ---- lines and packed files


def net():
    return pieces([b"\x03\x0fone\ntwo\r\nthree\n\nrest without an end", b"\x27\xff" + b"a" * 300 + b"\n" + b"\xff\xfe\r\n" * 40, b"\x02\x00" + b"x" * 66000 + b"\nshort\n",
                   b"\x00\x07" + bytes(range(256)) * 4, b"\x28\x3f\n\n\r\n\r\r\n" + b"caf\xc3\xa9\n" + b"\xc3", b"\x01\x01" + b"y" * 65536 + b"\n" + b"z" * 65537 + b"\n", b""])


def gzip():
    import gzip as real, zlib
    plain = [b"", b"a", b"a rare flight " * 50, bytes(range(256)) * 3, b"\0" * 5000]
    packed = [real.compress(x, mtime=0) for x in plain]
    named = real.compress(b"with a name", mtime=0)
    # With a name, a comment and extra bytes in its head (RFC 1952).
    head = b"\x1f\x8b\x08\x1c\0\0\0\0\0\x03" + b"\x04\x00abcd" + b"name\0" + b"comment\0"
    whole = zlib.compressobj(wbits=-15)
    body = whole.compress(b"head fields") + whole.flush()
    more = head + body + struct.pack("<II", zlib.crc32(b"head fields"), 11)
    return packed + [packed[2] + packed[3], packed[2][:-3], packed[2][:20] + b"\xff" + packed[2][21:], named, more, b"\x04" + packed[4][1:], b"\x1f\x8b", b"not a file"]


def by_get(answer):
    """http_client.sq takes its method from the length of the answer: GET where three divides it. An answer with a body has to be
    read by GET once, or its body is never looked at; spaces after the first line's last word make it so long."""
    first, rest = answer.split(b"\r\n", 1)
    return first + b" " * (-len(answer) % 3) + b"\r\n" + rest


def http_client():
    import gzip as real
    answer = lambda status, more=b"", body=b"": b"HTTP/1.1 " + status + b"\r\n" + more + b"\r\n" + body
    return pieces(list(dict.fromkeys(x for a in http_client_answers(answer, real) for x in ([a, by_get(a)] if a.startswith(b"HTTP/1.") else [a]))))


def http_client_answers(answer, real):
    return [
        answer(b"200 OK", b"Content-Type: text/plain\r\nContent-Length: 5\r\n", b"hello"),
        answer(b"200 OK", b"Transfer-Encoding: chunked\r\nX-A: 1\r\nX-A:2\r\nEmpty:\r\n", b"5\r\nhello\r\n6;x=y\r\n world\r\n0\r\nT: 1\r\n\r\n"),
        answer(b"200 OK", b"Content-Encoding: gzip\r\nContent-Length: %d\r\n" % len(real.compress(b"packed " * 40, mtime=0)), real.compress(b"packed " * 40, mtime=0)),
        # It unpacks to more than the request allows.
        answer(b"200 OK", b"Content-Encoding: gzip\r\nConnection: close\r\n", real.compress(b"\0" * 300000, mtime=0)),
        answer(b"303 See Other", b"Location: /elsewhere\r\nContent-Length: 0\r\n"),
        answer(b"302 Found", b"Location: http://127.0.0.1:1/\r\nContent-Length: 2\r\n", b"no"),
        answer(b"100 Continue") + answer(b"200 OK", b"Content-Length: 2\r\n", b"ok"),
        b"HTTP/1.0 200 OK\r\nServer: old\r\n\r\nuntil the end",
        answer(b"204 No Content", b"X: y\r\n") + answer(b"200 OK", b"Content-Length: 1\r\n", b"z"),
        answer(b"304 Not Modified", b"ETag: \"a\"\r\n"),
        answer(b"200 OK", b"Folded: a\r\n  b\r\n no colon here\r\n: no name\r\nBad Name: x\r\nT\xc3\xa9: \xff\r\nContent-Length: 0\r\n"),
        answer(b"200 OK", b"X-Big: " + b"b" * 66000 + b"\r\nContent-Length: 0\r\n"),
        answer(b"200 OK", b"".join(b"X-%d: v\r\n" % i for i in range(3000)) + b"Content-Length: 0\r\n"),
        answer(b"200 OK", b"Content-Length: 5\r\n", b"he"),
        answer(b"999 ", b"Content-Length: 0\r\n"),
        b"HTTP/2 200\r\n\r\n",
        b"not an answer at all\r\n\r\n",
        b"",
    ]


HTTP_CLIENT_WORDS = [b"HTTP/1.1 200 OK\r\n", b"HTTP/1.0 ", b"HTTP/1.1 100 Continue\r\n\r\n", b"HTTP/1.1 303 ", b"HTTP/1.1 204 ", b"Content-Length: ", b"Transfer-Encoding: chunked\r\n",
                     b"Content-Encoding: gzip\r\n", b"Content-Encoding: deflate\r\n", b"Connection: close\r\n", b"Location: ", b"\r\n", b"\r\n\r\n", b"0\r\n\r\n", b":", b" ", b"\t", b"\0",
                     b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03"]
NET_WORDS = [b"\n", b"\r\n", b"\r", b"\xff", b"\xc3\xa9", b"\xe2\x82", b"\0"]
GZIP_WORDS = [b"\x1f\x8b\x08", b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03", b"\x03\x00", b"\x00\x00\xff\xff", b"\x01\x00\x00\xff\xff"]

# ---- a stranger who stops in the middle and does not hang up: replayed only, each costs the second that the server waits

def quiet_http():
    return [cut(b""), cut(b"GET / HT"), cut(b"GET / HTTP/1.1\r\nHost: a\r\n"), cut(b"POST /body HTTP/1.1\r\nHost: a\r\nContent-Length: 10\r\n\r\nabc"),
            cut(b"POST /body HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nab"), cut(b"POST /body HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n0\r\nX-T: "),
            cut(b"GET / HTTP/1.1\r\nHost: a\r\n\r\nGET /big HTTP/1.1\r\nHost: a\r\n\r\nGET /none HT", 7),
            cut(b"POST /body HTTP/1.1\r\nHost: a\r\nExpect: 100-continue\r\nContent-Length: 3\r\n\r\n")]


def quiet_h2():
    hello = h2_frame(SETTINGS, 0, 0)
    return [cut(b""), cut(hello), cut(hello[:5]), cut(hello + h2_frame(HEADERS, 4, 1, ask("/body", "POST", ("content-length", "5"))) + h2_frame(DATA, 0, 1, b"bo")),
            cut(hello + h2_frame(HEADERS, 0, 1, ask()[:9])), cut(hello + h2_frame(HEADERS, 5, 1, ask("/stream")) + h2_frame(PING, 0, 0, b"12345678")[:12], 9)]


def quiet_ws():
    # `talk` has said hello and waits: it asks whether anybody is there, and nobody says so.
    return [cut(b"", 0, 0x80), cut(frame(1, b"half")[:4], 0, 0x80), cut(frame(1, b"abc") + frame(9, b"")[:1], 0, 0x80)]


# ---- and one who asks for much and reads none of it

def deaf_http():
    # More than a megabyte, which is more than two sockets on one machine keep for somebody who may yet read.
    big, flood = b"GET /big HTTP/1.1\r\nHost: a\r\n\r\n", b"GET /flood HTTP/1.1\r\nHost: a\r\n\r\n"
    return [cut(big * 30), cut(flood), cut(big + flood + big[:9]), cut(b"POST /body HTTP/1.1\r\nHost: a\r\nContent-Length: 4000\r\n\r\n" + b"b" * 4000 + big * 30 + b"GET / HT")]


def deaf_h2():
    hello, much = h2_frame(SETTINGS, 0, 0, setting(4, 1 << 21)), h2_frame(WINDOW, 0, 0, (1 << 21).to_bytes(4, "big"))
    return [cut(hello + much + b"".join(h2_frame(HEADERS, 5, 1 + 2 * k, ask("/big")) for k in range(30))),
            cut(hello + much + h2_frame(HEADERS, 5, 1, ask("/flood")) + h2_frame(HEADERS, 5, 3, ask("/big")) + h2_frame(PING, 0, 0, b"12345678") * 40)]


def deaf_ws(): return [cut(b"", 0, 0x80), cut(frame(1, b"t" * 3000) * 6, 0, 0x80)]


QUIET = {"http": quiet_http, "h2": quiet_h2, "ws": quiet_ws}
DEAF = {"http": deaf_http, "h2": deaf_h2, "ws": deaf_ws}
SEEDS = {"sql": sql, "http": http, "h2": h2, "ws": ws, "ws_client": ws_client, "postgres": postgres, "json": json, "net": net, "gzip": gzip, "http_client": http_client}
WORDS = {"sql": SQL_WORDS, "http": HTTP_WORDS, "h2": H2_WORDS, "ws": WS_WORDS, "ws_client": WS_WORDS, "postgres": PG_WORDS, "json": JSON_WORDS, "net": NET_WORDS, "gzip": GZIP_WORDS, "http_client": HTTP_CLIENT_WORDS}
