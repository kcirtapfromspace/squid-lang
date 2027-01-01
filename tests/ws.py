#!/usr/bin/env python3
"""End-to-end WebSocket tests against raw Python client and server implementations (stdlib only)."""
from __future__ import annotations

import base64
import concurrent.futures
import contextlib
import hashlib
import os
from pathlib import Path
import resource
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

# A small or busy machine: waits and limits grow together, so that the tests still show the same.
STRETCH = float(os.environ.get("SQUID_SLOW", "1"))

try:
    import ssl
except ImportError:
    ssl = None  # Some builds of Python have none. Then `wss://` is not tested.

THREAD = "--sanitize=thread" in sys.argv
EXTRA = ["--sanitize=thread"] if THREAD else []
SAN = EXTRA or ["--sanitize"]

ROOT = Path(__file__).resolve().parents[1]
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

SERVER_SQ = """
import "std/env"
import "std/http"
import "std/task"
import "std/time"
import "std/ws"

fn main() !io !net !thread !env !time !alloc -> Result(unit) {
    let ping_every = (env.get("WS_PING_EVERY") ?? "30.0").to_f64() ?? 30.0
    let ping_timeout = (env.get("WS_PING_TIMEOUT") ?? "30.0").to_f64() ?? 30.0
    let max_msg = (env.get("WS_MAX_MSG") ?? "1048576").to_i64() ?? 1048576
    let threads = (env.get("WS_THREADS") ?? "4").to_i64() ?? 4
    let server = http.listen(http.Server { host: "127.0.0.1", port: 0, threads })?
    let nothing: Option(http.Reply) = .none
    let kept = task.Mutex.new(nothing)
    eprint(server.port())
    let ended = task.Mutex.new("")
    let limits = ws.Accept { max_message: max_msg, ping_every, ping_timeout }
    server.run(|req| match req.segments() {
        ["http"] => http.text(200, "ok")
        ["busy"] => {
            time.sleep(12.0)
            http.text(200, "late")
        }
        ["note"] => {
            print("noted")
            http.text(200, "noted")
        }
        // Gives everybody the reply that was made for the first.
        ["same"] => {
            let old = kept.get()
            if let .some(r) = old { return r }
            let r = ws.accept(req, |socket| {
                print("handler")
                let _ = socket.receive()?
                .ok
            })
            kept.set(.some(r))
            r
        }
        ["stop"] => {
            server.stop()
            http.text(200, "stopping")
        }
        ["echo"] => ws.accept_with(req, ws.Accept {
            max_message: max_msg
            ping_every: ping_every
            ping_timeout: ping_timeout
        }, |socket| {
            while let .some(msg) = socket.receive()? {
                match msg {
                    .text(t) => socket.send(t)?
                    .binary(b) => socket.send_bytes(b)?
                }
            }
            .ok
        })
        ["origin"] => ws.accept_with(req, ws.Accept {
            origins: ["https://good.example"]
            subprotocols: ["chat", "json"]
        }, |socket| {
            socket.send(socket.subprotocol() ?? "none")?
            while let .some(msg) = socket.receive()? {
                match msg {
                    .text(t) => socket.send(t)?
                    .binary(b) => socket.send_bytes(b)?
                }
            }
            .ok
        })
        ["multi"] => ws.accept(req, |socket| {
            let writers = ["A", "B", "C", "D"].map(|ch| task.spawn(|| {
                for _ in 0..25 {
                    let _ = socket.send(ch.repeat(4096))
                }
            }))
            for w in writers { w.join() }
            socket.close(1000, "done")?
            while let .some(_) = socket.receive()? {}
            .ok
        })
        ["flood"] => ws.accept_with(req, ws.Accept { ping_timeout: 0.3 }, |socket| {
            let result = socket.send("x")
            while result.is_ok() { result = socket.send("x".repeat(65536)) }
            ended.set("${result}")
            .ok
        })
        ["ended"] => {
            let text = ended.get()
            ended.set("")
            http.text(200, text)
        }
        // The handler works longer than a client may be silent.
        ["work"] => ws.accept_with(req, limits, |socket| {
            while let .some(_) = socket.receive()? {
                time.sleep(0.5)
                socket.send("done")?
            }
            .ok
        })
        // So much that the reply is not out when the server stops.
        ["wide"] => ws.accept(req, |_s| {
            print("handler")
            .ok
        }).with_header("X", "x".repeat(1100000))
        // One thread closes while another is in the middle of a message, and a third waits for the answer.
        ["closing"] => ws.accept_with(req, ws.Accept { ping_timeout: 0.35 }, |socket| {
            socket.set_timeout(4.0)?
            let sender = task.spawn(|| socket.send("x".repeat(32000000)))
            let _ = socket.receive()? // The message has begun.
            let closer = task.spawn(|| socket.close(1000, "done"))
            time.sleep(0.1)
            let end = socket.receive()
            ended.set("${end} ${sender.join()} ${closer.join()}")
            .ok
        })
        ["impatient"] => ws.accept(req, |socket| {
            socket.set_timeout(0.35)?
            ended.set("${socket.receive()}")
            .ok
        })
        // Again and again, with little patience each time.
        ["bye", "again"] => ws.accept_with(req, ws.Accept { ping_timeout: 0.35 }, |socket| {
            socket.close(1000, "done")?
            socket.set_timeout(0.02)?
            let end = socket.receive()
            while let .err(e) = end {
                if !e.timed_out { break }
                end = socket.receive()
            }
            ended.set("${end}")
            .ok
        })
        ["bye"] | ["bye", _] => ws.accept_with(req, ws.Accept { ping_timeout: 0.35 }, |socket| {
            socket.close(1000, "done")?
            if req.path == "/bye/late" { time.sleep(0.6) }
            ended.set("${socket.receive()}")
            .ok
        })
        // It is done although the client still sends.
        ["last"] => ws.accept_with(req, limits, |socket| {
            let _ = socket.receive()?
            time.sleep(0.1)
            socket.send("x".repeat(200000) + "END")?
            .ok
        })
        ["limit"] => ws.accept_with(req, limits, |socket| {
            socket.set_timeout(0.5)?
            let start = time.monotonic()
            let r = socket.receive()
            let took = time.monotonic() - start
            ended.set("${r} ${took > 0.4 && took < 1.0}")
            .ok
        })
        ["again"] => ws.accept_with(req, limits, |socket| {
            ended.set("${socket.receive().is_err()} ${socket.receive()}")
            .ok
        })
        ["closer"] => ws.accept_with(req, limits, |socket| {
            socket.close(1000, "bye")?
            ended.set("${socket.receive()}")
            .ok
        })
        // One thread sends 30 MB while the other receives as much.
        ["both"] => ws.accept_with(req, limits, |socket| {
            let sender = task.spawn(|| {
                for _ in 0..300 { if let .err(e) = socket.send("x".repeat(100000)) { return "${e}" } }
                "sent"
            })
            let n = 0
            while n < 30 && socket.receive()?.is_some() { n += 1 }
            ended.set("${n} ${sender.join()}")
            .ok
        })
        // What it sends takes the client longer than a client may be silent.
        ["slow"] => ws.accept_with(req, limits, |socket| {
            let sender = task.spawn(|| socket.send("x".repeat(4000000)).is_ok())
            let got = socket.receive()?
            ended.set("${got} ${sender.join()}")
            .ok
        })
        // Sends as much as it is told to, and may close while the client reads nothing of it.
        ["order"] => ws.accept_with(req, limits, |socket| {
            while let .some(.text(t)) = socket.receive()? {
                if t == "close" { socket.close(1000, "bye")? } else { socket.send("x".repeat(t.to_i64() ?? 0))? }
            }
            .ok
        })
        ["late"] => {
            time.sleep(0.4)
            ws.accept(req, |socket| {
                let _ = socket.receive()?
                .ok
            })
        }
        ["patient"] => ws.accept(req, |socket| {
            socket.set_timeout(0.1)?
            let waited = false
            while true {
                match socket.receive() {
                    .ok(.some(_)) => socket.send("waited: ${waited}")?
                    .ok(.none) => return .ok
                    .err(e) => if e.timed_out { waited = true } else { return .err(error("${e}")) }
                }
            }
        })
        ["timeout"] => ws.accept(req, |socket| {
            socket.set_timeout(0.15)?
            match socket.receive() {
                .ok(_) => socket.send("unexpected")?
                .err(_) => {
                    socket.set_timeout(2.0)?
                    socket.send("timed_out")?
                }
            }
            .ok
        })
        _ => http.text(404, "not found")
    })?
    .ok
}
"""

CLIENT_SQ = """
import "std/env"
import "std/http"
import "std/task"
import "std/time"
import "std/fs"
import "std/ws"

fn main() !io !net !fs !thread !env !time !alloc !panic -> Result(unit) {
    let args = env.args()
    let mode = args[0]
    let url = args[1]
    let ca = if args.len() > 2 && args[2] != "" { fs.read_text(args[2])? } else { "" }

    if mode == "echo" {
        let s = ws.connect_with(url, ws.Connect {
            headers: [http.Header { name: "X-Custom", value: "squid-test" }]
            subprotocols: ["alpha", "beta"]
            timeout: 5.0
            max_message: 65536
            ca: ca
        })?
        print("proto:" + (s.subprotocol() ?? "none"))
        s.send("hello")?
        match s.receive()? {
            .some(.text(t)) => print("text:" + t)
            _ => return .err(error("expected text"))
        }
        s.send_bytes([0, 1, 2, 255])?
        match s.receive()? {
            .some(.binary(b)) => print("bin:${b.len()}:${b[3]}")
            _ => return .err(error("expected binary"))
        }
        s.ping("pingdata".bytes())?
        s.send("after-ping")?
        match s.receive()? {
            .some(.text(t)) => print("text2:" + t)
            _ => return .err(error("expected text2"))
        }
        s.close(1000, "bye")?
        s.close(1000, "bye")?
        match s.receive()? {
            .none => print("closed:ok")
            _ => return .err(error("expected none"))
        }
        return .ok
    }

    if mode == "connect_fail" {
        match ws.connect_with(url, ws.Connect { subprotocols: ["alpha"], timeout: 0.4, ca: ca }) {
            .ok(_) => return .err(error("expected connect failure"))
            .err(e) => {
                print("err:${e}")
                return .ok
            }
        }
    }

    if mode == "recv_one" {
        let s = ws.connect_with(url, ws.Connect { timeout: 5.0, max_message: 1024, ca: ca })?
        match s.receive() {
            .ok(.some(.text(t))) => print("text:" + t)
            .ok(.some(.binary(b))) => print("bin:${b.len()}")
            .ok(.none) => print("none")
            .err(e) => print("err:${e.code}:${e.message}")
        }
        return .ok
    }

    if mode == "concurrent" {
        let s = ws.connect(url)?
        let senders = ["X", "Y", "Z"].map(|ch| task.spawn(|| {
            for _ in 0..20 { s.send(ch.repeat(2048)).unwrap() }
        }))
        for _ in 0..60 {
            match s.receive()?.unwrap() {
                .text(t) => {
                    assert_eq(t.len(), 2048)
                    assert_eq(t, t[0..1].repeat(2048))
                }
                .binary(_) => panic("expected text")
            }
        }
        for t in senders { t.join() }
        s.close(1000, "")?
        assert_eq(s.receive()?, .none)
        print("concurrent:ok")
        return .ok
    }

    // The time for connecting is no time for what follows.
    if mode == "late_send" {
        let s = ws.connect_with(url, ws.Connect { timeout: 0.6, ca: ca })?
        time.sleep(0.8)
        s.send("late")?
        print("${s.receive()?}")
        return .ok
    }

    if mode == "no_limit" {
        let s = ws.connect(url)?
        s.set_timeout(0.5)?
        let other = task.spawn(|| {
            time.sleep(0.1)
            s.set_timeout(0.0).unwrap()
        })
        print("${s.receive()}")
        other.join()
        return .ok
    }

    if mode == "closed_middle" {
        let s = ws.connect(url)?
        s.close(1000, "")?
        print("${s.receive()} ${s.receive()}")
        return .ok
    }

    if mode == "group" {
        // A stop is a timeout: a socket opened in a group goes on after it, but not from the middle of a message.
        let s = task.group(|mut _| ws.connect_with(url, ws.Connect { ca: ca }))?
        s.set_timeout(5.0)?
        let r = task.group_within(0.05, |mut _| s.receive())
        print("${r}")
        print("${s.receive()}")
        return .ok
    }

    // Short waits until something else comes than a time that is over.
    if mode == "impatient" {
        let s = ws.connect(url)?
        s.set_timeout(0.2)?
        let start = time.monotonic()
        let r = s.receive()
        let took = time.monotonic() - start
        while let .err(e) = r {
            if !e.timed_out { break }
            r = s.receive()
        }
        print("${took < 0.5} ${r}")
        return .ok
    }

    if mode == "blocked" {
        let s = ws.connect(url)?
        let sender = task.spawn(|| s.send("x".repeat(16000000)).is_ok())
        let start = time.monotonic()
        let r = s.receive()
        print("${r} ${sender.join()} ${time.monotonic() - start}")
        return .ok
    }

    if mode == "slow_send" {
        let s = ws.connect_with(url, ws.Connect { timeout: 5.0, ca: ca })?
        s.set_timeout(args[3].to_f64().unwrap())?
        let start = time.monotonic()
        let ok = s.send("x".repeat(3000000)).is_ok()
        print("${ok} ${time.monotonic() - start}")
        return .ok
    }

    if mode == "bad_args" {
        let s = ws.connect(url)?
        assert(s.ping(Vec.filled(126, 1)).is_err())
        assert(s.close(1005, "").is_err())
        assert(s.close(1000, "x".repeat(124)).is_err())
        assert(s.set_timeout(-1.0).is_err())
        assert(s == s && HashSet.from([s, s, ws.connect(url)?]).len() == 2)
        s.close(1000, "")?
        assert(s.send("after-close").is_err())
        assert_eq(s.receive()?, .none)
        print("bad_args:ok")
        return .ok
    }

    .err(error("unknown mode: ${mode}"))
}
"""


# ---- raw RFC 6455 helpers in Python stdlib only

def ws_accept_value(key: str) -> str:
    return base64.b64encode(hashlib.sha1((key + GUID).encode()).digest()).decode()


def build_frame(opcode: int, payload: bytes, fin: bool = True, rsv: int = 0,
                mask_key: bytes | None = None, force_len7: int | None = None) -> bytes:
    b0 = (0x80 if fin else 0) | ((rsv & 7) << 4) | (opcode & 0x0F)
    n = len(payload)
    mask_bit = 0x80 if mask_key is not None else 0
    if force_len7 == 126:
        hdr = bytes([b0, mask_bit | 126]) + struct.pack("!H", n)
    elif force_len7 == 127:
        hdr = bytes([b0, mask_bit | 127]) + struct.pack("!Q", n)
    elif n <= 125:
        hdr = bytes([b0, mask_bit | n])
    elif n <= 65535:
        hdr = bytes([b0, mask_bit | 126]) + struct.pack("!H", n)
    else:
        hdr = bytes([b0, mask_bit | 127]) + struct.pack("!Q", n)
    if mask_key is not None:
        masked = bytes(b ^ mask_key[i & 3] for i, b in enumerate(payload))
        return hdr + mask_key + masked
    return hdr + payload


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError(f"got {len(buf)} of {n} bytes")
        buf.extend(chunk)
    return bytes(buf)


def read_frame(sock: socket.socket):
    """Returns (fin, rsv, opcode, masked, mask_key, payload)."""
    b0, b1 = recv_exact(sock, 2)
    fin = bool(b0 & 0x80)
    rsv = (b0 >> 4) & 7
    op = b0 & 0x0F
    masked = bool(b1 & 0x80)
    n = b1 & 0x7F
    if n == 126:
        n = struct.unpack("!H", recv_exact(sock, 2))[0]
    elif n == 127:
        n = struct.unpack("!Q", recv_exact(sock, 8))[0]
    mkey = recv_exact(sock, 4) if masked else None
    payload = recv_exact(sock, n)
    if mkey is not None:
        payload = bytes(b ^ mkey[i & 3] for i, b in enumerate(payload))
    return fin, rsv, op, masked, mkey, payload


def read_http_head(sock: socket.socket) -> tuple[bytes, bytes]:
    """Reads no further than the head, as the first frame can come together with it."""
    buf = bytearray()
    while not buf.endswith(b"\r\n\r\n"):
        chunk = sock.recv(1)
        if not chunk:
            break
        buf.extend(chunk)
    return bytes(buf), b""


def ws_handshake(port: int, path: str = "/echo", extra_headers: list[str] | None = None,
                 pipelined: bytes = b"", timeout: float = 5.0):
    sock = socket.create_connection(("127.0.0.1", port), timeout=timeout)
    key = base64.b64encode(os.urandom(16)).decode()
    lines = [
        f"GET {path} HTTP/1.1",
        f"Host: 127.0.0.1:{port}",
        "Upgrade: websocket",
        "Connection: Upgrade",
        f"Sec-WebSocket-Key: {key}",
        "Sec-WebSocket-Version: 13",
    ]
    if extra_headers:
        lines.extend(extra_headers)
    req = ("\r\n".join(lines) + "\r\n\r\n").encode() + pipelined
    sock.sendall(req)
    head, rest = read_http_head(sock)
    status_line = head.split(b"\r\n", 1)[0].decode()
    hdrs = {}
    for line in head.split(b"\r\n")[1:]:
        if not line:
            break
        k, v = line.decode().split(":", 1)
        hdrs[k.strip().lower()] = v.strip()
    return sock, status_line, hdrs, key, rest


def expect_close_code(sock: socket.socket, want_code: int):
    fin, rsv, op, masked, _, payload = read_frame(sock)
    assert fin and rsv == 0 and op == 8 and not masked, (fin, rsv, op, masked)
    assert len(payload) >= 2, payload
    code = struct.unpack("!H", payload[:2])[0]
    assert code == want_code, f"got close code {code}, wanted {want_code}"


def build_sq(src: str, name: str, tmp: Path, sanitize: bool = True) -> str:
    sq = tmp / f"{name}.sq"
    out = tmp / name
    sq.write_text(src)
    cmd = [SQUIDC, "build", *(SAN if sanitize else EXTRA), str(sq), "-o", str(out)]
    subprocess.run(cmd, cwd=ROOT, check=True)
    return str(out)


@contextlib.contextmanager
def run_server(binary: str, env_extra: dict | None = None):
    env = dict(os.environ)
    if env_extra:
        env.update(env_extra)
    p = subprocess.Popen([binary], stderr=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
    try:
        port = int(p.stderr.readline())
        yield p, port
    finally:
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(timeout=15)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()


def test_server_handshakes(port: int):
    # Valid handshake, checking no permessage-deflate even when client offers it
    sock, status, hdrs, key, _ = ws_handshake(port, "/echo", ["Sec-WebSocket-Extensions: permessage-deflate"])
    with sock:
        assert status == "HTTP/1.1 101 Switching Protocols", status
        assert hdrs["upgrade"].lower() == "websocket"
        assert hdrs["connection"].lower() == "upgrade"
        assert hdrs["sec-websocket-accept"] == ws_accept_value(key)
        assert "sec-websocket-extensions" not in hdrs
        assert "content-length" not in hdrs
        sock.sendall(build_frame(8, struct.pack("!H", 1000), mask_key=b"\x11\x22\x33\x44"))
        expect_close_code(sock, 1000)

    # Pipelined bytes right after handshake are not lost!
    first_frame = build_frame(1, b"pipelined-hello", mask_key=b"\x01\x02\x03\x04")
    sock, status, _, _, rest = ws_handshake(port, "/echo", pipelined=first_frame)
    with sock:
        assert "101" in status
        if rest:
            # Server may have already replied in the same read
            assert rest.endswith(b"pipelined-hello")
        else:
            fin, _, op, masked, _, payload = read_frame(sock)
            assert fin and op == 1 and not masked and payload == b"pipelined-hello"
        sock.sendall(build_frame(8, struct.pack("!H", 1000), mask_key=b"\x05\x06\x07\x08"))
        expect_close_code(sock, 1000)

    # Rejected handshakes: method, Upgrade, Connection, version (426), bad key, HTTP/1.0 (426)
    def raw_req(raw: bytes, want_status: str, want_hdr: tuple[str, str] | None = None):
        with socket.create_connection(("127.0.0.1", port), timeout=5) as c:
            c.sendall(raw)
            head, _ = read_http_head(c)
            line = head.split(b"\r\n", 1)[0].decode()
            assert f" {want_status} " in line, (line, want_status)
            if want_hdr:
                assert f"{want_hdr[0]}: {want_hdr[1]}".lower().encode() in head.lower(), head

    key = base64.b64encode(b"0123456789abcdef").decode()
    raw_req(f"POST /echo HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode(), "400")
    raw_req(f"GET /echo HTTP/1.1\r\nHost: x\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode(), "400")
    raw_req(f"GET /echo HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode(), "400")
    raw_req(f"GET /echo HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 8\r\n\r\n".encode(), "426", ("Sec-WebSocket-Version", "13"))
    raw_req(b"GET /echo HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: short\r\nSec-WebSocket-Version: 13\r\n\r\n", "400")
    raw_req(f"GET /echo HTTP/1.0\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode(), "426")

    # Origins & subprotocols
    sock, status, _, _, _ = ws_handshake(port, "/origin", ["Origin: https://evil.example"])
    sock.close()
    assert " 403 " in status, status
    sock, status, _, _, _ = ws_handshake(port, "/origin")
    sock.close()
    assert " 403 " in status, status
    sock, status, hdrs, _, _ = ws_handshake(port, "/origin", ["Origin: https://good.example", "Sec-WebSocket-Protocol: other, json, chat"])
    with sock:
        assert " 101 " in status
        assert hdrs["sec-websocket-protocol"] == "chat"  # server preference order
        _, _, op, _, _, payload = read_frame(sock)
        assert op == 1 and payload == b"chat"
        sock.sendall(build_frame(8, struct.pack("!H", 1000), mask_key=b"\x01\x02\x03\x04"))
        expect_close_code(sock, 1000)


def test_server_frames(port: int):
    mk = b"\x37\xfa\x21\x3d"

    # Fragmentation + multi-byte UTF-8 split across fragments + interleaved Ping!
    sock, _, _, _, _ = ws_handshake(port, "/echo")
    with sock:
        # "héllo 😀" split mid-UTF-8 sequences: é = c3 a9, 😀 = f0 9f 98 80
        sock.sendall(build_frame(1, b"h\xc3", fin=False, mask_key=mk))
        sock.sendall(build_frame(9, b"mid-ping", fin=True, mask_key=mk))
        fin, _, op, masked, _, payload = read_frame(sock)
        assert fin and op == 10 and not masked and payload == b"mid-ping"
        sock.sendall(build_frame(0, b"\xa9llo \xf0\x9f", fin=False, mask_key=mk))
        sock.sendall(build_frame(0, b"\x98\x80", fin=True, mask_key=mk))
        fin, _, op, masked, _, payload = read_frame(sock)
        assert fin and op == 1 and not masked and payload == "héllo 😀".encode()
        sock.sendall(build_frame(8, struct.pack("!H", 1000), mask_key=mk))
        expect_close_code(sock, 1000)

    # Slow sender: 1 byte at a time across header, mask, payload
    sock, _, _, _, _ = ws_handshake(port, "/echo")
    with sock:
        frame = build_frame(1, b"slow-bytes", mask_key=mk)
        for b in frame:
            sock.sendall(bytes([b]))
            time.sleep(0.002)
        _, _, op, _, _, payload = read_frame(sock)
        assert op == 1 and payload == b"slow-bytes"
        sock.sendall(build_frame(8, struct.pack("!H", 1000), mask_key=mk))
        expect_close_code(sock, 1000)

    # Broken frames -> exact close codes (1002, 1007, 1009)
    bad_cases = [
        ("unmasked client frame", [build_frame(1, b"hi", mask_key=None)], 1002),
        ("RSV1 set", [build_frame(1, b"hi", rsv=4, mask_key=mk)], 1002),
        ("RSV2 set", [build_frame(1, b"hi", rsv=2, mask_key=mk)], 1002),
        ("RSV3 set", [build_frame(1, b"hi", rsv=1, mask_key=mk)], 1002),
        ("reserved opcode 3", [build_frame(3, b"", mask_key=mk)], 1002),
        ("reserved control opcode 11", [build_frame(11, b"", mask_key=mk)], 1002),
        ("fragmented ping", [build_frame(9, b"x", fin=False, mask_key=mk)], 1002),
        ("control frame > 125", [build_frame(9, b"x" * 126, mask_key=mk)], 1002),
        ("non-minimal 16-bit length", [build_frame(2, b"x" * 10, mask_key=mk, force_len7=126)], 1002),
        ("non-minimal 64-bit length", [build_frame(2, b"x" * 10, mask_key=mk, force_len7=127)], 1002),
        ("64-bit length MSB set", [bytes([0x82, 0xFF]) + struct.pack("!Q", 1 << 63) + mk], 1002),
        ("unexpected continuation", [build_frame(0, b"hi", mask_key=mk)], 1002),
        ("data during fragmentation", [build_frame(1, b"a", fin=False, mask_key=mk), build_frame(1, b"b", fin=True, mask_key=mk)], 1002),
        ("1-byte close payload", [build_frame(8, b"\x03", mask_key=mk)], 1002),
        ("invalid close code 1005", [build_frame(8, struct.pack("!H", 1005), mask_key=mk)], 1002),
        ("invalid close code 1006", [build_frame(8, struct.pack("!H", 1006), mask_key=mk)], 1002),
        ("invalid close code 1015", [build_frame(8, struct.pack("!H", 1015), mask_key=mk)], 1002),
        ("invalid close code 2999", [build_frame(8, struct.pack("!H", 2999), mask_key=mk)], 1002),
        ("invalid close code 5000", [build_frame(8, struct.pack("!H", 5000), mask_key=mk)], 1002),
        ("invalid UTF-8 single text", [build_frame(1, b"\xff\xfe", mask_key=mk)], 1007),
        ("UTF-16 surrogate in text", [build_frame(1, b"\xed\xa0\x80", mask_key=mk)], 1007),
        ("invalid UTF-8 fail-fast mid-fragment", [build_frame(1, b"\xc3\x28", fin=False, mask_key=mk)], 1007),
        ("incomplete UTF-8 at FIN", [build_frame(1, b"\xc3", fin=False, mask_key=mk), build_frame(0, b"", fin=True, mask_key=mk)], 1007),
        ("invalid UTF-8 in close reason", [build_frame(8, struct.pack("!H", 1000) + b"\xff", mask_key=mk)], 1007),
        ("single frame > max_message", [build_frame(2, b"x" * 5000, mask_key=mk)], 1009),
        ("fragmented > max_message", [build_frame(2, b"x" * 3000, fin=False, mask_key=mk), build_frame(0, b"x" * 2000, fin=True, mask_key=mk)], 1009),
    ]
    for name, frames, want_code in bad_cases:
        sock, _, _, _, _ = ws_handshake(port, "/echo")
        with sock:
            for f in frames:
                sock.sendall(f)
            try:
                expect_close_code(sock, want_code)
            except Exception as e:
                raise AssertionError(f"case {name!r} failed: {e}") from e

    # Half/truncated frames: server closes cleanly without crashing or hanging
    for cut in (1, 3, 7):
        sock, _, _, _, _ = ws_handshake(port, "/echo")
        with sock:
            full = build_frame(1, b"hello world", mask_key=mk)
            sock.sendall(full[:cut])
            sock.shutdown(socket.SHUT_WR)
            # Server should close quickly
            sock.settimeout(2)
            assert sock.recv(64) == b""

    # Concurrent server senders on one Socket never mix messages
    sock, _, _, _, _ = ws_handshake(port, "/multi")
    with sock:
        counts = {"A": 0, "B": 0, "C": 0, "D": 0}
        while True:
            fin, _, op, masked, _, payload = read_frame(sock)
            if op == 8:
                sock.sendall(build_frame(8, struct.pack("!H", 1000), mask_key=mk))
                break
            assert fin and op == 1 and not masked and len(payload) == 4096
            ch = chr(payload[0])
            assert payload == ch.encode() * 4096
            counts[ch] += 1
        assert counts == {"A": 25, "B": 25, "C": 25, "D": 25}, counts

    # Server set_timeout
    sock, _, _, _, _ = ws_handshake(port, "/timeout")
    with sock:
        _, _, op, _, _, payload = read_frame(sock)
        assert op == 1 and payload == b"timed_out", (op, payload)


    # A time limit between messages is harmless. In the middle of one it is the end.
    sock, _, _, _, _ = ws_handshake(port, "/patient")
    with sock:
        time.sleep(0.35)
        sock.sendall(build_frame(1, b"now", mask_key=b"abcd"))
        assert read_frame(sock)[-1] == b"waited: true"
        sock.sendall(build_frame(1, b"half of it", mask_key=b"abcd")[:9])
        sock.settimeout(3)
        assert not sock.recv(100) or not sock.recv(100)

    # A client that does not read holds nobody up for long.
    sock, _, _, _, _ = ws_handshake(port, "/flood")
    with sock:
        for _ in range(50):
            time.sleep(0.1)
            with socket.create_connection(("127.0.0.1", port), timeout=2) as c:
                c.sendall(b"GET /ended HTTP/1.1\r\nHost: local\r\nConnection: close\r\n\r\n")
                if b"timed out" in c.makefile("rb").read():
                    break
        else:
            raise AssertionError("the server still sends to a client that does not read")


def test_keepalive_ping(server_bin: str):
    mk = b"\xaa\xbb\xcc\xdd"
    with run_server(server_bin, {"WS_PING_EVERY": "0.2", "WS_PING_TIMEOUT": "0.2"}) as (p, port):
        # 1. Idle client that answers server Ping stays alive
        s_alive, _, _, _, _ = ws_handshake(port, "/echo")
        with s_alive:
            s_alive.settimeout(2.0)
            _, _, op, _, _, ping_data = read_frame(s_alive)
            assert op == 9, f"expected ping, got {op}"
            s_alive.sendall(build_frame(10, ping_data, mask_key=mk))
            # Wait for a second ping to prove the connection survived the first
            _, _, op2, _, _, ping_data2 = read_frame(s_alive)
            assert op2 == 9
            s_alive.sendall(build_frame(10, ping_data2, mask_key=mk))
            s_alive.sendall(build_frame(1, b"still-here", mask_key=mk))
            _, _, op3, _, _, echo = read_frame(s_alive)
            assert op3 == 1 and echo == b"still-here"
            s_alive.sendall(build_frame(8, struct.pack("!H", 1000), mask_key=mk))
            expect_close_code(s_alive, 1000)

        # 2. Idle client that ignores server Ping is dropped after ping_every + ping_timeout
        s_dead, _, _, _, _ = ws_handshake(port, "/echo")
        with s_dead:
            s_dead.settimeout(2.0)
            t0 = time.monotonic()
            _, _, op, _, _, _ = read_frame(s_dead)
            assert op == 9
            # Ignore the ping; server must close the TCP connection after ~0.2s
            data = s_dead.recv(64)
            elapsed = time.monotonic() - t0
            assert data == b"", data
            assert 0.3 <= elapsed < 1.5, elapsed

        p.terminate()
        assert p.wait(timeout=5) == 0


def test_1000_open_sockets(server_bin_release: str):
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    if soft < 4096:
        resource.setrlimit(resource.RLIMIT_NOFILE, (min(4096, hard), hard))
    mk = b"\x12\x34\x56\x78"
    with run_server(server_bin_release) as (p, port):
        sockets = []
        try:
            def open_one(_):
                s, status, _, _, _ = ws_handshake(port, "/echo", timeout=10.0)
                assert " 101 " in status
                return s

            with concurrent.futures.ThreadPoolExecutor(32) as pool:
                sockets = list(pool.map(open_one, range(1000)))

            # Measure RSS of the server holding 1,000 open WebSocket threads
            try:
                rss_kb = int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(p.pid)]).strip())
                print(f"  1,000 open WebSockets RSS: {rss_kb / 1024:.1f} MiB", flush=True)
            except PermissionError:
                print("  server RSS unavailable (ps denied)", flush=True)

            # While 1,000 sockets are open, HTTP requests are still answered promptly!
            t0 = time.monotonic()
            for _ in range(50):
                with socket.create_connection(("127.0.0.1", port), timeout=2) as c:
                    c.sendall(b"GET /http HTTP/1.1\r\nHost: local\r\n\r\n")
                    head, body = read_http_head(c)
                    assert b"200 OK" in head
            assert time.monotonic() - t0 < 2.0

            # Spot-check echo on a few of the 1,000 sockets
            for idx in (0, 499, 999):
                sockets[idx].sendall(build_frame(1, f"msg-{idx}".encode(), mask_key=mk))
                _, _, op, _, _, payload = read_frame(sockets[idx])
                assert op == 1 and payload == f"msg-{idx}".encode()

            # Now stop the server via SIGTERM: every open socket gets Close(1001)!
            p.terminate()

            def finish_one(s):
                s.settimeout(5.0)
                expect_close_code(s, 1001)
                s.sendall(build_frame(8, struct.pack("!H", 1001), mask_key=mk))
                s.close()

            with concurrent.futures.ThreadPoolExecutor(32) as pool:
                list(pool.map(finish_one, sockets))
            sockets.clear()
            assert p.wait(timeout=5) == 0
        finally:
            for s in sockets:
                s.close()


def test_stop_and_10s_cut(server_bin: str):
    mk = b"\x55\x66\x77\x88"
    # 1. Server stopped via server.stop() with cooperative client -> 1001 and quick exit, 0 leaks
    with run_server(server_bin) as (p, port):
        s, _, _, _, _ = ws_handshake(port, "/echo")
        with s:
            with socket.create_connection(("127.0.0.1", port), timeout=2) as c:
                c.sendall(b"GET /stop HTTP/1.1\r\nHost: local\r\n\r\n")
                head, _ = read_http_head(c)
                assert b"200 OK" in head
            s.settimeout(3.0)
            expect_close_code(s, 1001)
            s.sendall(build_frame(8, struct.pack("!H", 1001), mask_key=mk))
        assert p.wait(timeout=5) == 0

    # 2. Server stopped with an uncooperative client that ignores 1001 -> cut after ~10s, 0 leaks!
    with run_server(server_bin) as (p, port):
        s, _, _, _, _ = ws_handshake(port, "/echo")
        with s:
            t0 = time.monotonic()
            p.terminate()
            s.settimeout(3.0)
            expect_close_code(s, 1001)
            # Do NOT reply to 1001 and do NOT close `s`. Server must cut after ~10 seconds.
            rc = p.wait(timeout=15)
            elapsed = time.monotonic() - t0
            assert rc == 0, f"server exited {rc}: {p.stderr.read().decode()}"
            assert 9.5 <= elapsed <= 12.5, f"expected ~10s drain cut, got {elapsed:.2f}s"


def test_life_and_limits(server_bin: str):
    mk = b"\x01\x02\x03\x04"

    def ended(port: int) -> str:
        # The handler may need a moment to say how it went.
        for _ in range(100):
            with socket.create_connection(("127.0.0.1", port), timeout=2) as c:
                c.sendall(b"GET /ended HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
                text = c.makefile("rb").read().split(b"\r\n\r\n", 1)[1].decode()
            if text:
                return text
            time.sleep(0.05)
        raise AssertionError("the handler has not ended")

    with run_server(server_bin, {"WS_PING_EVERY": f"{0.2 * STRETCH}", "WS_PING_TIMEOUT": f"{0.4 * STRETCH}"}) as (_, port):
        # A client is alive when its messages wait for a handler that is busy,
        s = ws_handshake(port, "/work")[0]
        with s:
            for _ in range(3):
                s.sendall(build_frame(1, b"job", mask_key=mk))
            done = 0
            while done < 3:
                _, _, op, _, _, payload = read_frame(s)
                if op == 9:
                    s.sendall(build_frame(10, payload, mask_key=mk))
                done += op == 1
        # and in the middle of a long message.
        s = ws_handshake(port, "/echo")[0]
        with s:
            message = build_frame(2, b"x" * 50000, mask_key=mk)
            for i in range(0, len(message), 5000):
                s.sendall(message[i:i + 5000])
                time.sleep(0.1)
            while (frame := read_frame(s))[2] == 9:
                pass
            assert frame[2] == 2 and frame[5] == b"x" * 50000
        # or while it still loads one.
        with socket.socket() as s:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 100000)
            s.settimeout(5)
            s.connect(("127.0.0.1", port))
            s.sendall(b"GET /slow HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                      b"Sec-WebSocket-Key: MDEyMzQ1Njc4OWFiY2RlZg==\r\nSec-WebSocket-Version: 13\r\n\r\n")
            size = 0
            while size < 4000000:
                piece = s.recv(60000)
                assert piece, size
                size += len(piece)
                time.sleep(0.02)
            s.sendall(build_frame(1, b"thanks", mask_key=mk))
            how = ended(port)
            assert how == '.some(.text("thanks")) true', how
        # A client that never answers a Close does not keep the handler.
        s = ws_handshake(port, "/closer")[0]
        with s:
            expect_close_code(s, 1000)
            how = ended(port)
            assert how == ".ok(.none)", how

    # The time of `receive` goes on while pings are answered.
    with run_server(server_bin, {"WS_PING_EVERY": "0.1", "WS_PING_TIMEOUT": "3000000"}) as (_, port):
        s = ws_handshake(port, "/limit")[0]
        with s:
            pings = 0
            while (frame := read_frame(s))[2] == 9:
                s.sendall(build_frame(10, frame[5], mask_key=mk))
                pings += 1
            how = ended(port)
            assert pings >= 2 and "timed out" in how and how.endswith(" true"), (pings, how)

    with run_server(server_bin) as (_, port):
        # What follows a violation of the protocol is not read, whatever it looks like.
        s = ws_handshake(port, "/again")[0]
        with s:
            s.sendall(b"\x81\x0a" + build_frame(1, b"evil", mask_key=mk))
            expect_close_code(s, 1002)
            s.shutdown(socket.SHUT_WR)
            how = ended(port)
            assert how.startswith("true .err("), how
        # The last message arrives, and the Close, although the client still sends.
        s = ws_handshake(port, "/last")[0]
        with s:
            stop = threading.Event()

            def chatter():
                with contextlib.suppress(OSError):
                    while not stop.wait(0.001):
                        s.sendall(build_frame(1, b"more" * 100, mask_key=mk))

            t = threading.Thread(target=chatter)
            t.start()
            try:
                time.sleep(0.3)
                assert read_frame(s)[5].endswith(b"END")
                expect_close_code(s, 1000)
            finally:
                stop.set()
                t.join()

    # `receive` waits for nobody who sends. The client reads only when it has sent everything, a ping as well. If the server stood still,
    # the client would, too, and gives up after its ten seconds. The server is more patient, so that it is not the one that ends this.
    with run_server(server_bin, {"WS_PING_TIMEOUT": "60"}) as (_, port):
        s = ws_handshake(port, "/both", timeout=10.0)[0]
        with s:
            start = time.monotonic()
            for i in range(30):
                try:
                    if i == 5:
                        s.sendall(build_frame(9, b"hi", mask_key=mk))
                    s.sendall(build_frame(2, b"x" * 900000, mask_key=mk))
                except OSError as e:
                    raise AssertionError(f"message {i} was not sent, {time.monotonic() - start:.1f} s after the first") from e
            texts = pongs = 0
            while (frame := read_frame(s))[2] != 8:
                texts += frame[2] == 1
                pongs += frame[2] == 10 and frame[5] == b"hi"
            how = ended(port)
            assert (texts, pongs, how) == (300, 1, "30 sent"), (texts, pongs, how)

    # A Close is the last thing that is sent, and it arrives, whatever waits before it.
    for size in 300000, 480000, 700000, 1000000:
        with run_server(server_bin) as (p, port):
            for how in "close", "stop":
                s = ws_handshake(port, "/order", timeout=10.0)[0]
                with s:
                    s.sendall(build_frame(1, b"%d" % size, mask_key=mk))
                    # The server has begun the message once its first byte is here. Stopped before it has read what was asked
                    # for, it owes no message, and says goodbye at once.
                    assert s.recv(1, socket.MSG_PEEK) == b"\x81", (size, how)
                    time.sleep(0.1)
                    if how == "close":
                        s.sendall(build_frame(9, b"first", mask_key=mk) + build_frame(1, b"close", mask_key=mk))
                        time.sleep(0.05)
                        s.sendall(build_frame(9, b"second", mask_key=mk))
                    else:
                        p.terminate()
                    time.sleep(0.05)
                    frame = read_frame(s)
                    assert (frame[2], len(frame[5])) == (1, size), (size, how, frame[2], frame[5][:20])
                    while (frame := read_frame(s))[2] == 10:
                        pass
                    want = b"\x03\xe8bye" if how == "close" else b"\x03\xe9"
                    assert (frame[2], frame[5]) == (8, want), (size, how, frame)
                    s.sendall(build_frame(8, want, mask_key=mk))
                    # A Ping that came before this Close may still be answered, but no message follows.
                    rest = b""
                    while piece := s.recv(100):
                        rest += piece
                    assert rest in (b"", b"\x8a\x06second"), (size, how, rest)
            assert p.wait(timeout=5) == 0

    # The largest limit there is. The sum of two lengths must not go beyond it.
    with run_server(server_bin, {"WS_MAX_MSG": str(2**63 - 1)}) as (p, port):
        s = ws_handshake(port, "/echo")[0]
        with s:
            s.sendall(build_frame(2, b"a", fin=False, mask_key=mk) + b"\x80\xff" + struct.pack("!Q", 2**63 - 1) + mk)
            expect_close_code(s, 1009)
            assert p.poll() is None

    # An upgrade that is decided while the server stops is told so.
    with run_server(server_bin) as (p, port):
        threading.Timer(0.2, p.terminate).start()
        s, status, _, _, rest = ws_handshake(port, "/late")
        with s:
            assert " 101 " in status
            while len(rest) < 4:
                rest += s.recv(4 - len(rest)) or b"end!"
            assert rest == b"\x88\x02\x03\xe9", rest
        assert p.wait(timeout=5) == 0


def test_long_handler_at_the_stop(server_bin: str):
    """After ten seconds WebSockets are cut although a handler still runs, and no further handler begins."""
    def ask(port, path):
        c = socket.create_connection(("127.0.0.1", port), timeout=15)
        c.sendall(f"GET {path} HTTP/1.1\r\nHost: local\r\n\r\n".encode())
        return c

    with run_server(server_bin, {"WS_THREADS": "1"}) as (p, port):
        s = ws_handshake(port, "/echo")[0]
        wide = socket.socket()
        wide.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8192)
        wide.settimeout(20)
        wide.connect(("127.0.0.1", port))
        wide.sendall(b"GET /wide HTTP/1.1\r\nHost: local\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"
                     b"Sec-WebSocket-Key: MTIzNDU2Nzg5MDEyMzQ1Ng==\r\nSec-WebSocket-Version: 13\r\n\r\n")
        assert wide.recv(12) == b"HTTP/1.1 101"
        with s, wide, ask(port, "/busy"):
            time.sleep(0.2)
            with ask(port, "/note") as waits:
                time.sleep(0.1)
                start = time.monotonic()
                p.terminate()
                expect_close_code(s, 1001)
                s.settimeout(15)
                assert not s.recv(1)
                took = time.monotonic() - start
                assert 9.5 < took < 11, took
                with contextlib.suppress(ConnectionResetError):
                    while wide.recv(65536): pass
                assert p.wait(timeout=5) == 0
                assert not p.stdout.read()
                with contextlib.suppress(ConnectionResetError):
                    assert not waits.recv(100)


def closing(port):
    """The server sends 32,000,000 bytes and closes when the first ones have come."""
    s, *_, first = ws_handshake(port, "/closing")  # The first bytes can come with the reply.
    s.settimeout(10)
    first = first or s.recv(1000)
    s.sendall(build_frame(1, b"go", mask_key=b"abcd"))
    return s, first


def ended(port):
    """What the last handler left behind, as soon as there is something."""
    start = time.monotonic()
    while True:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/ended", timeout=5) as r: end = r.read()
        if end: return end
        assert time.monotonic() - start < 10, "it still runs"  # A busy machine takes a while for that.
        time.sleep(0.02)


def test_close_behind_a_long_message(server_bin: str):
    """The time for the answer to a Close begins when it has gone out, not while a message is still on its way."""
    with run_server(server_bin) as (p, port):
        for pause in 0, 1.2:
            s, got = closing(port)
            with s:
                time.sleep(pause)  # Longer than an answer may take, but not than the message may.
                got = bytearray(got)
                while len(got) < 32000014:
                    more = s.recv(65536)
                    assert more, len(got)
                    got += more
                    time.sleep(0.002)
                assert got[-8:] == b"\x88\x06\x03\xe8done", got[-20:]
                time.sleep(0.1)
                s.sendall(build_frame(8, b"\x03\xe8", mask_key=b"abcd"))
                assert not s.recv(1)
            assert ended(port) == b".ok(.none) .ok .ok"
        # Somebody who does not answer it is not waited for.
        s, got = closing(port)
        with s:
            n = len(got)
            while n < 32000014:
                more = s.recv(65536)
                assert more, n
                n += len(more)
            start = time.monotonic()
            assert not s.recv(1) and 0.2 < time.monotonic() - start < 8, time.monotonic() - start
        assert ended(port) == b".ok(.none) .ok .ok"
        # Nor is somebody who only sends Pings, whether he takes the answers slowly or at once.
        for path, pause in ("/closing", 0.003), ("/bye", 0):
            s, got = closing(port) if path == "/closing" else ws_handshake(port, path)[::4]
            pings = build_frame(9, b"y" * 125, mask_key=b"abcd") * (100 if pause else 10000)
            size, tail = len(got), got[-8:]
            with s:
                s.settimeout(10)
                while b"\x88\x06\x03\xe8done" not in tail:
                    more = s.recv(65536)
                    assert more, size
                    size += len(more)
                    tail = tail[-8:] + more
                closed = time.monotonic()
                assert path == "/bye" or size >= 32000014, size
                def flood():
                    with contextlib.suppress(OSError):
                        while True: s.sendall(pings)
                def drain():
                    with contextlib.suppress(OSError):
                        while s.recv(8192 if pause else 1 << 20): time.sleep(pause)
                threads = [threading.Thread(target=f, daemon=True) for f in (flood, drain)]
                for t in threads: t.start()
                # Asked there, as what the server had sent before it gave up can still take a while to read.
                end = ended(port)
                assert time.monotonic() - closed > 0.2, path
                assert end == (b".ok(.none) .ok .ok" if pause else b".ok(.none)"), end
                with contextlib.suppress(OSError): s.shutdown(socket.SHUT_RDWR)
                for t in threads: t.join(5)


def test_only_messages_are_progress(server_bin: str):
    """What makes a time limit start again: bytes of a message, however they arrive, and nothing else."""
    f = lambda op, data=b"", fin=True: build_frame(op, data, fin=fin, mask_key=b"abcd")
    with run_server(server_bin) as (p, port):
        def ask(path, parts, pause=0.0):
            s, *_, got = ws_handshake(port, path)
            with s, contextlib.suppress(OSError):
                if path != "/impatient" and len(got) < 8: got += recv_exact(s, 8 - len(got))
                for x in parts:
                    s.sendall(x)
                    time.sleep(pause)
                while s.recv(65536): pass
            return ended(port)
        # After a Close as before it, a message that goes on is read to its end. Here it takes longer than the limit.
        for path in "/bye", "/impatient":
            assert ask(path, [f(1, b"a", False)] + [f(0, b"b", False)] * 4 + [f(0, b"c")], 0.12) == b'.ok(.some(.text("abbbbc")))', path
            whole = f(2, b"x" * 40)
            end = ask(path, [whole[:6]] + [whole[i:i + 8] for i in range(6, len(whole), 8)], 0.12)
            assert end.startswith(b".ok(.some(.binary([120, "), (path, end)
        # What had come before the call counts, even if it is more than one read.
        end = ask("/bye/late", [f(2, b"x" * 64000)])
        assert end.startswith(b".ok(.some(.binary([120, "), end[:60]
        for n in 2729, 2730, 8000:  # With 2730, the first read ends in the middle of the mask.
            end = ask("/bye/late", [f(10) * n + f(1, b"hello")])
            assert end == b'.ok(.some(.text("hello")))', (n, end[:60])
        # Parts with nothing in them, slowly and in halves, or without a gap, and Pings.
        empty = f(1, b"", False), f(0, b"", False), 0.06
        middle = b".err(read timed out in the middle of a message)"
        for path, end, floods in (("/bye", b".ok(.none)", [empty, (empty[0], empty[1] * 20000, 0)]),
                                  ("/impatient", middle, [empty, (empty[0], empty[1] * 20000, 0)]),
                                  ("/bye/again", b".ok(.none)", [(b"", f(9, b"y") * 20000, 0)])):
            for first, more, pause in floods:
                with ws_handshake(port, path)[0] as s:
                    def flood():
                        with contextlib.suppress(OSError):
                            s.sendall(first)
                            while True:
                                for x in (more[:2], more[2:]) if pause else (more,):
                                    s.sendall(x)
                                    time.sleep(pause)
                    flooding = threading.Thread(target=flood, daemon=True)
                    start = time.monotonic()
                    flooding.start()
                    assert ended(port) == end, (path, pause)
                    assert time.monotonic() - start > 0.2, (path, pause)
                    with contextlib.suppress(OSError): s.shutdown(socket.SHUT_RDWR)
                    flooding.join(5)


def test_one_reply_for_two(server_bin: str):
    with run_server(server_bin) as (p, port):
        with ws_handshake(port, "/same")[0] as first:
            second, status, _, _, _ = ws_handshake(port, "/same")
            second.close()
            assert " 500 " in status, status
            first.sendall(build_frame(8, b"\x03\xe8", mask_key=b"abcd"))
            expect_close_code(first, 1000)
        p.terminate()
        assert p.wait(timeout=5) == 0 and p.stdout.read() == b"handler\n"


def test_chat_page(tmp: Path):
    """What the browser gets is JavaScript."""
    chat = build_sq((ROOT / "examples/chat.sq").read_text(), "chat", tmp, sanitize=False)
    with socket.create_server(("127.0.0.1", 0)) as free:
        port = free.getsockname()[1]
    p = subprocess.Popen([chat], env=dict(os.environ, PORT=str(port)), stdout=subprocess.DEVNULL)
    try:
        for _ in range(100):
            with contextlib.suppress(ConnectionRefusedError):
                socket.create_connection(("127.0.0.1", port), timeout=1).close()
                break
            time.sleep(0.05)
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=5) as r:
            page = r.read().decode()
    finally:
        p.terminate()
        p.wait(timeout=5)
    script = page.split("<script>")[1].split("</script>")[0]
    assert all(line.count('"') % 2 == 0 for line in script.splitlines()), script
    if node := shutil.which("node"):
        (tmp / "page.js").write_text(script)
        subprocess.run([node, "--check", str(tmp / "page.js")], check=True)


def test_client_against_raw_python_server(client_bin: str, tmp: Path):
    # Generate self-signed cert for wss:// test
    cert = tmp / "cert.pem"
    key = tmp / "key.pem"
    subprocess.run([
        "openssl", "req", "-x509", "-newkey", "rsa:2048",
        "-keyout", str(key), "-out", str(cert),
        "-days", "1", "-nodes", "-subj", "/CN=127.0.0.1",
        "-addext", "subjectAltName=IP:127.0.0.1,DNS:localhost",
    ], check=True, capture_output=True)

    def start_raw_server(handler, use_tls: bool = False):
        srv = socket.socket()
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", 0))
        srv.listen(16)
        port = srv.getsockname()[1]
        ctx = None
        if use_tls:
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(str(cert), str(key))
            ctx.set_alpn_protocols(["http/1.1"])
        stop = threading.Event()

        def loop():
            srv.settimeout(0.2)
            while not stop.is_set():
                try:
                    c, _ = srv.accept()
                except socket.timeout:
                    continue
                except OSError:
                    break

                def run_conn(conn=c):
                    try:
                        conn.settimeout(5)
                        if ctx is not None:
                            conn = ctx.wrap_socket(conn, server_side=True)
                        with conn:
                            handler(conn)
                    except Exception:
                        pass

                threading.Thread(target=run_conn, daemon=True).start()

        t = threading.Thread(target=loop, daemon=True)
        t.start()

        def close():
            stop.set()
            srv.close()
            t.join(timeout=2)

        return port, close

    def do_server_handshake(conn, accept_override=None, extra_reply_headers=None, pipelined_frame=b""):
        head, _ = read_http_head(conn)
        lines = head.decode().split("\r\n")
        hdrs = {}
        for line in lines[1:]:
            if not line:
                break
            k, v = line.split(":", 1)
            hdrs[k.strip().lower()] = v.strip()
        assert "sec-websocket-extensions" not in hdrs, "client must not offer compression"
        accept = accept_override if accept_override is not None else ws_accept_value(hdrs["sec-websocket-key"])
        reply = [
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            f"Sec-WebSocket-Accept: {accept}",
        ]
        if extra_reply_headers:
            reply.extend(extra_reply_headers)
        conn.sendall(("\r\n".join(reply) + "\r\n\r\n").encode() + pipelined_frame)
        return hdrs

    # 1. Full client test over both ws:// and wss:// (also checks random masks, extra header, subprotocol, ping/pong, close)
    for use_tls in (False, True) if ssl else (False,):
        seen_masks = []
        seen_headers = {}

        def echo_handler(conn):
            hdrs = do_server_handshake(conn, extra_reply_headers=["Sec-WebSocket-Protocol: beta"])
            seen_headers.update(hdrs)
            if use_tls:
                assert conn.selected_alpn_protocol() in (None, "http/1.1")
            while True:
                fin, rsv, op, masked, mkey, payload = read_frame(conn)
                assert fin and rsv == 0 and masked and mkey is not None
                seen_masks.append(mkey)
                if op == 8:
                    conn.sendall(build_frame(8, payload[:2]))
                    break
                elif op == 9:
                    conn.sendall(build_frame(10, payload))
                elif op in (1, 2):
                    conn.sendall(build_frame(op, payload))

        port, close_srv = start_raw_server(echo_handler, use_tls=use_tls)
        try:
            scheme = "wss" if use_tls else "ws"
            if use_tls:
                # Without `ca`, self-signed cert MUST be rejected!
                r_bad = subprocess.run([client_bin, "connect_fail", f"wss://127.0.0.1:{port}/chat"],
                                       capture_output=True, text=True, check=True)
                assert r_bad.stdout.startswith("err:"), r_bad.stdout

            r = subprocess.run([client_bin, "echo", f"{scheme}://127.0.0.1:{port}/chat", str(cert) if use_tls else ""],
                               capture_output=True, text=True, check=True)
            assert r.stdout.splitlines() == [
                "proto:beta",
                "text:hello",
                "bin:4:255",
                "text2:after-ping",
                "closed:ok",
            ], r.stdout
            assert seen_headers.get("x-custom") == "squid-test"
            assert len(set(seen_masks)) >= 3, f"masks should be random: {seen_masks}"
        finally:
            close_srv()

    # 2. Client rejects bad Sec-WebSocket-Accept, unsolicited extensions, unsolicited subprotocol
    for label, kwargs in [
        ("bad accept", dict(accept_override="AAAAAAAAAAAAAAAAAAAAAAAAAAA=")),
        ("unsolicited extension", dict(extra_reply_headers=["Sec-WebSocket-Extensions: permessage-deflate"])),
        ("unsolicited subprotocol", dict(extra_reply_headers=["Sec-WebSocket-Protocol: evil"])),
    ]:
        port, close_srv = start_raw_server(lambda c, kw=kwargs: do_server_handshake(c, **kw))
        try:
            r = subprocess.run([client_bin, "connect_fail", f"ws://127.0.0.1:{port}/"],
                               capture_output=True, text=True, check=True)
            assert r.stdout.startswith("err:"), (label, r.stdout)
        finally:
            close_srv()

    # 3. Client connect timeout on hanging server (never replies to handshake)
    def hang_handler(conn):
        time.sleep(2.0)

    port, close_srv = start_raw_server(hang_handler)
    try:
        t0 = time.monotonic()
        r = subprocess.run([client_bin, "connect_fail", f"ws://127.0.0.1:{port}/"],
                           capture_output=True, text=True, check=True)
        elapsed = time.monotonic() - t0
        assert r.stdout.startswith("err:") and elapsed < 2.0, (r.stdout, elapsed)
    finally:
        close_srv()

    # The time is for all of it, not for each piece.
    def drip_handler(conn):
        read_http_head(conn)
        for b in b"HTTP/1.1 101 Switching Protocols\r\n" + b"X: y\r\n" * 20:
            conn.sendall(bytes([b]))
            time.sleep(0.05)

    port, close_srv = start_raw_server(drip_handler)
    try:
        t0 = time.monotonic()
        r = subprocess.run([client_bin, "connect_fail", f"ws://127.0.0.1:{port}/"],
                           capture_output=True, text=True, check=True)
        elapsed = time.monotonic() - t0
        assert r.stdout.startswith("err:") and elapsed < 2.0, (r.stdout, elapsed)
    finally:
        close_srv()

    # The path ends where the query begins.
    for url, want in [("?topic=a/b", "/?topic=a/b"), ("", "/"), ("/a?b=/c", "/a?b=/c")]:
        asked = []
        port, close_srv = start_raw_server(lambda c: asked.append(read_http_head(c)[0].split(b" ")[1].decode()))
        try:
            subprocess.run([client_bin, "connect_fail", f"ws://127.0.0.1:{port}{url}"], capture_output=True, check=True)
            assert asked == [want], (url, asked)
        finally:
            close_srv()

    # 4. Client receives frame pipelined right after 101 response (no lost bytes!)
    port, close_srv = start_raw_server(
        lambda c: do_server_handshake(c, pipelined_frame=build_frame(1, b"right-after-101"))
    )
    try:
        r = subprocess.run([client_bin, "recv_one", f"ws://127.0.0.1:{port}/"],
                           capture_output=True, text=True, check=True)
        assert r.stdout.strip() == "text:right-after-101", r.stdout
    finally:
        close_srv()

    # 5. Client rejects masked server frame (1002), bad UTF-8 (1007), oversized message (1009), truncated frame (1006)
    for label, frame, want_code in [
        ("masked server frame", build_frame(1, b"hi", mask_key=b"\x01\x02\x03\x04"), 1002),
        ("server RSV1", build_frame(1, b"hi", rsv=4), 1002),
        ("server invalid UTF-8", build_frame(1, b"\xff\xfe"), 1007),
        ("server > max_message", build_frame(2, b"x" * 2048), 1009),
        ("truncated server frame", build_frame(1, b"hello world")[:5], 1006),
    ]:
        def bad_srv(conn, raw=frame):
            do_server_handshake(conn, pipelined_frame=raw)
            time.sleep(0.05)

        port, close_srv = start_raw_server(bad_srv)
        try:
            r = subprocess.run([client_bin, "recv_one", f"ws://127.0.0.1:{port}/"],
                               capture_output=True, text=True, check=True)
            assert r.stdout.startswith(f"err:{want_code}:"), (label, r.stdout)
        finally:
            close_srv()


    # 6. Time limits.
    def run_client(handler, *args, use_tls=False):
        port, close_srv = start_raw_server(handler, use_tls)
        try:
            url = f"{'wss' if use_tls else 'ws'}://127.0.0.1:{port}/"
            return subprocess.run([client_bin, args[0], url, str(cert) if use_tls else "", *args[1:]],
                                  capture_output=True, text=True, check=True).stdout.strip()
        finally:
            close_srv()

    def echo_once(conn):
        do_server_handshake(conn)
        conn.sendall(build_frame(1, read_frame(conn)[5]))
        time.sleep(0.1)

    def slow_message(conn):
        frame = build_frame(1, b"slow")
        do_server_handshake(conn, pipelined_frame=frame[:3])
        time.sleep(0.25)
        conn.sendall(frame[3:4]) # The limit is lifted by now.
        time.sleep(0.5)
        conn.sendall(frame[4:])
        time.sleep(0.1)

    def late_message(conn):
        do_server_handshake(conn)
        time.sleep(0.25)
        conn.sendall(build_frame(1, b"slow"))
        time.sleep(0.1)

    def reads(rate):
        def handler(conn):
            # A large auto-tuned loopback window can buffer the entire message
            # even when the application never reads it.
            if not rate:
                conn.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 32768)
            do_server_handshake(conn)
            size, start = 0, time.monotonic()
            while rate and size < 3000000 and (piece := conn.recv(16384)):
                size += len(piece)
                time.sleep(max(0, start + size / rate - time.monotonic()))
            time.sleep(1.0)
        return handler

    for use_tls in (False, True) if ssl else (False,):
        late = '.err(read timed out)\n.ok(.some(.text("slow")))'
        assert run_client(late_message, "group", use_tls=use_tls) == late
        cut = run_client(slow_message, "group", use_tls=use_tls).split("\n")
        assert cut[0] == ".err(read timed out in the middle of a message)" and cut[1].startswith((".err(", ".ok(.none)")), cut
        assert run_client(echo_once, "late_send", use_tls=use_tls) == '.some(.text("late"))'
        # A slow reader is not cut off, one that has stopped is, and in time.
        ok, took = run_client(reads(1500000), "slow_send", "1.2", use_tls=use_tls).split()
        assert ok == "true", (use_tls, took)
        ok, took = run_client(reads(0), "slow_send", "0.4", use_tls=use_tls).split()
        assert ok == "false" and 0.4 <= float(took) < 0.75, (use_tls, ok, took)
    assert run_client(slow_message, "no_limit") == '.ok(.some(.text("slow")))'

    # What is left of a frame is not read as another one.
    def ends_in_the_middle(conn):
        do_server_handshake(conn, pipelined_frame=b"\x82\x40" + build_frame(1, b"evil") * 3)

    assert run_client(ends_in_the_middle, "closed_middle") == ".ok(.none) .ok(.none)"

    # Pongs without a pause do not make a wait longer.
    def pongs(conn):
        do_server_handshake(conn)
        start = time.monotonic()
        while time.monotonic() - start < 1.0:
            conn.sendall(b"\x8a\x00" * 20000)
        conn.sendall(build_frame(1, b"text"))
        time.sleep(1.0)

    assert run_client(pongs, "impatient") == 'true .ok(.some(.text("text")))'

    # What is wrong with the head of a frame is wrong before the rest comes.
    for head in (b"\x80\x20", b"\x01\x01a\x81\x20", b"\x88\x01"):
        def waits(conn, head=head):
            do_server_handshake(conn, pipelined_frame=head)
            assert struct.unpack("!H", read_frame(conn)[5]) == (1002,)
            conn.recv(1)

        start = time.monotonic()
        assert run_client(waits, "recv_one").startswith("err:1002:"), head
        assert time.monotonic() - start < 3, head

    # A Ping is answered until the other side's Close has come, says the RFC.
    after_close = []

    def pings_after_close(conn):
        do_server_handshake(conn)
        after_close.append(read_frame(conn)[2])
        conn.sendall(build_frame(9, b"there?"))
        after_close.append(read_frame(conn)[2::3])
        conn.sendall(build_frame(8, b"\x03\xe8"))

    assert run_client(pings_after_close, "closed_middle") == ".ok(.none) .ok(.none)"
    assert after_close == [8, (10, b"there?")], after_close

    # The limit for the head of the answer holds when the end is there too, and what follows does not count.
    def heads(size, version="1.1"):
        def handler(conn):
            key = [line.split(b": ")[1] for line in read_http_head(conn)[0].split(b"\r\n") if b"-Key:" in line][0]
            head = (f"HTTP/{version} 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    f"Sec-WebSocket-Accept: {ws_accept_value(key.decode())}\r\nX: ").encode()
            conn.sendall(head + b"x" * (size - len(head) - 4) + b"\r\n\r\n" + build_frame(1, b"y" * 1000))
            time.sleep(0.1)
        return handler

    assert run_client(heads(65536), "recv_one") == "text:" + "y" * 1000
    assert "too large" in run_client(heads(65537), "connect_fail")
    for version in ("1.0", "1.x", "1.0extra", "1.10", "2"):
        assert "invalid HTTP status line" in run_client(heads(300, version), "connect_fail"), version


def test_close_behind_a_blocked_message(client_bin: str):
    """The other side closes and reads nothing any more, while a thread sends to it without a time limit."""
    with socket.socket() as srv:
        # A buffer that does not grow. Even so, a Mac takes one more packet after five seconds, and the ten count from there.
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 65536)
        srv.bind(("127.0.0.1", 0))
        srv.listen()
        p = subprocess.Popen([client_bin, "blocked", f"ws://127.0.0.1:{srv.getsockname()[1]}/"], stdout=subprocess.PIPE)
        conn = srv.accept()[0]
        with conn:
            head = read_http_head(conn)[0].decode()
            key = head.split("Sec-WebSocket-Key: ")[1].split("\r\n")[0]
            conn.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                          f"Sec-WebSocket-Accept: {ws_accept_value(key)}\r\n\r\n").encode())
            # On a busy machine it takes a while until the message is made. One that has not begun would not be sent at all.
            conn.recv(1, socket.MSG_PEEK)
            time.sleep(0.5)
            conn.sendall(build_frame(8, b"\x03\xe8"))
            r, sent, took = p.communicate(timeout=30)[0].split()
            assert (r, sent) == (b".ok(.none)", b"false") and 10 < float(took) < 17, (r, sent, took)


def main():
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        server_san = build_sq(SERVER_SQ, "ws_server_san", tmp, sanitize=True)
        server_rel = build_sq(SERVER_SQ, "ws_server_rel", tmp, sanitize=False)
        client_san = build_sq(CLIENT_SQ, "ws_client_san", tmp, sanitize=True)

        with run_server(server_san, {"WS_MAX_MSG": "4096"}) as (p, port):
            test_server_handshakes(port)
            test_server_frames(port)
            # Client concurrent send + receive and bad argument validation against Squid server
            r = subprocess.run([client_san, "concurrent", f"ws://127.0.0.1:{port}/echo"],
                               capture_output=True, text=True, check=True)
            assert r.stdout.strip() == "concurrent:ok", r.stdout
            r = subprocess.run([client_san, "bad_args", f"ws://127.0.0.1:{port}/echo"],
                               capture_output=True, text=True, check=True)
            assert r.stdout.strip() == "bad_args:ok", r.stdout
            p.terminate()
            assert p.wait(timeout=5) == 0

        test_chat_page(tmp)
        test_one_reply_for_two(server_san)
        test_only_messages_are_progress(server_rel)
        # These mostly wait.
        with concurrent.futures.ThreadPoolExecutor() as pool:
            waiting = [pool.submit(test_stop_and_10s_cut, server_san),
                       pool.submit(test_long_handler_at_the_stop, server_san),
                       pool.submit(test_close_behind_a_long_message, server_san),
                       pool.submit(test_close_behind_a_blocked_message, client_san)]
            test_keepalive_ping(server_san)
            test_life_and_limits(server_san)
            test_client_against_raw_python_server(client_san, tmp)
            test_1000_open_sockets(server_rel)
            for w in waiting:
                w.result()
    print("all WebSocket checks passed")


if __name__ == "__main__":
    main()
