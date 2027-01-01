#!/usr/bin/env python3
"""Memory-safety regression suite for compiler/lib/runtime/*.c (ASan + UBSan + SQ_LEAKS)."""
import concurrent.futures as cf
import os
import pathlib
import resource
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
# For machines that are busy or slow, as in the other suites. To compile a server takes one of GitHub's Macs more than 30 seconds.
PATIENCE = 30 * float(os.environ.get("SQUID_SLOW", "1"))


def run_squid(tmp: pathlib.Path, name: str, source: str, env=None, timeout=PATIENCE):
    sq = tmp / f"{name}.sq"
    sq.write_text(source, encoding="utf-8")
    p = subprocess.run(
        [SQUIDC, "run", "--sanitize", str(sq)],
        capture_output=True,
        text=True,
        env=env,
        timeout=timeout,
    )
    if p.returncode != 0:
        raise AssertionError(
            f"{name} exited {p.returncode}\nstdout:\n{p.stdout}\nstderr:\n{p.stderr}"
        )
    return p.stdout


def build_and_run_squid(tmp: pathlib.Path, name: str, source: str, preexec_fn=None, timeout=PATIENCE):
    sq = tmp / f"{name}.sq"
    exe = tmp / name
    sq.write_text(source, encoding="utf-8")
    b = subprocess.run(
        [SQUIDC, "build", "--sanitize", str(sq), "-o", str(exe)],
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if b.returncode != 0:
        raise AssertionError(f"build {name} failed ({b.returncode}):\n{b.stdout}\n{b.stderr}")
    p = subprocess.run(
        [str(exe)],
        capture_output=True,
        text=True,
        preexec_fn=preexec_fn,
        timeout=timeout,
    )
    if p.returncode != 0:
        raise AssertionError(
            f"{name} exited {p.returncode}\nstdout:\n{p.stdout}\nstderr:\n{p.stderr}"
        )
    return p.stdout


# ---- 1. postgres.c: pg_learn NULL deref on 1-row/0-col pg_type response + hostile PG wire peer


def _pg_msg(tag: bytes, body: bytes) -> bytes:
    return tag + struct.pack("!I", 4 + len(body)) + body


def _pg_row_desc(cols) -> bytes:
    out = bytearray(struct.pack("!H", len(cols)))
    for name, oid in cols:
        out += name + b"\x00" + struct.pack("!IhIhih", 0, 0, oid, -1, -1, 0)
    return _pg_msg(b"T", bytes(out))


def _pg_data_row(vals) -> bytes:
    out = bytearray(struct.pack("!H", len(vals)))
    for v in vals:
        if v is None:
            out += struct.pack("!i", -1)
        else:
            out += struct.pack("!i", len(v)) + v
    return _pg_msg(b"D", bytes(out))


def _pg_recv_exact(conn: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = conn.recv(n - len(buf))
        if not chunk:
            return b""
        buf += chunk
    return bytes(buf)


def _start_hostile_pg():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(16)
    port = srv.getsockname()[1]
    stop = threading.Event()

    def handle(conn: socket.socket):
        conn.settimeout(5.0)
        last_q = ""
        try:
            # Startup packet (handle optional SSLRequest)
            while True:
                hdr = _pg_recv_exact(conn, 8)
                if len(hdr) < 8:
                    return
                length, code = struct.unpack("!II", hdr)
                if code == 80877103:
                    conn.sendall(b"N")
                    continue
                if length > 8:
                    _pg_recv_exact(conn, length - 8)
                break
            conn.sendall(
                _pg_msg(b"R", struct.pack("!I", 0))
                + _pg_msg(b"S", b"server_version\x0015.0\x00")
                + _pg_msg(b"S", b"client_encoding\x00UTF8\x00")
                + _pg_msg(b"Z", b"I")
            )
            while True:
                t = _pg_recv_exact(conn, 1)
                if not t or t == b"X":
                    return
                lraw = _pg_recv_exact(conn, 4)
                if len(lraw) < 4:
                    return
                mlen = struct.unpack("!I", lraw)[0]
                body = _pg_recv_exact(conn, mlen - 4) if mlen > 4 else b""
                if t == b"Q":
                    q = body.rstrip(b"\x00").decode("latin1")
                    if "pg_catalog.pg_type" in q:
                        if "oid = 20001" in q:
                            # 1 row, 0 columns -> previously crashed *PQgetvalue(r, 0, 0) in postgres.c:907
                            conn.sendall(
                                _pg_row_desc([])
                                + _pg_data_row([])
                                + _pg_msg(b"C", b"SELECT 1\x00")
                                + _pg_msg(b"Z", b"I")
                            )
                        elif "oid = 20002" in q:
                            # 1 row, 1 column with NULL typdelim
                            conn.sendall(
                                _pg_row_desc([(b"typdelim", 18)])
                                + _pg_data_row([None])
                                + _pg_msg(b"C", b"SELECT 1\x00")
                                + _pg_msg(b"Z", b"I")
                            )
                        else:
                            conn.sendall(
                                _pg_row_desc([(b"typdelim", 18)])
                                + _pg_data_row([b","])
                                + _pg_msg(b"C", b"SELECT 1\x00")
                                + _pg_msg(b"Z", b"I")
                            )
                    elif q == "COPY_IN":
                        conn.sendall(_pg_msg(b"G", struct.pack("!BH", 0, 0)))
                        return
                    elif q == "BAD_ERR":
                        conn.sendall(
                            _pg_msg(b"E", b"SERROR\x00C42000\x00Mbad \xff utf8\x00\x00")
                            + _pg_msg(b"Z", b"I")
                        )
                    elif q.startswith("LISTEN "):
                        conn.sendall(
                            _pg_msg(b"C", b"LISTEN\x00")
                            + _pg_msg(b"Z", b"I")
                            + _pg_msg(b"A", struct.pack("!I", 42) + b"ch\x00bad\xff\xfe\x00")
                        )
                    else:
                        conn.sendall(_pg_msg(b"I", b"") + _pg_msg(b"Z", b"I"))
                elif t == b"P":
                    parts = body.split(b"\x00")
                    last_q = parts[1].decode("latin1") if len(parts) > 1 else ""
                elif t == b"S":
                    q = last_q
                    ext_head = _pg_msg(b"1", b"") + _pg_msg(b"2", b"")
                    if q == "ZERO_COLS_LEARN":
                        conn.sendall(
                            ext_head
                            + _pg_row_desc([(b"a", 20001)])
                            + _pg_data_row([b"{x,y}"])
                            + _pg_msg(b"C", b"SELECT 1\x00")
                            + _pg_msg(b"Z", b"I")
                        )
                    elif q == "NULL_DELIM_LEARN":
                        conn.sendall(
                            ext_head
                            + _pg_row_desc([(b"a", 20002)])
                            + _pg_data_row([b"{x,y}"])
                            + _pg_msg(b"C", b"SELECT 1\x00")
                            + _pg_msg(b"Z", b"I")
                        )
                    elif q == "BAD_UTF8_AND_ARRAY":
                        conn.sendall(
                            ext_head
                            + _pg_row_desc([(b"a", 1009)])
                            + _pg_data_row([b'{"a\xff\xfe\\""}'])
                            + _pg_msg(b"C", b"SELECT 1\x00")
                            + _pg_msg(b"Z", b"I")
                        )
                    elif q == "MALFORMED_ARRAY":
                        conn.sendall(
                            ext_head
                            + _pg_row_desc([(b"a", 1009)])
                            + _pg_data_row([b"[1:2][1:2]={{a,b},{c,d}}"])
                            + _pg_msg(b"C", b"SELECT 1\x00")
                            + _pg_msg(b"Z", b"I")
                        )
                    else:
                        conn.sendall(ext_head + _pg_msg(b"I", b"") + _pg_msg(b"Z", b"I"))
        except OSError:
            pass
        finally:
            conn.close()

    def accept_loop():
        srv.settimeout(0.2)
        while not stop.is_set():
            try:
                c, _ = srv.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            threading.Thread(target=handle, args=(c,), daemon=True).start()

    th = threading.Thread(target=accept_loop, daemon=True)
    th.start()
    return srv, port, stop, th


def test_postgres_hostile(tmp: pathlib.Path):
    srv, port, stop, th = _start_hostile_pg()
    try:
        src = f"""
import "std/postgres"

fn main() !alloc !db !net !panic {{
    let db = postgres.open_with(postgres.Options {{
        url: "postgres://u@127.0.0.1:{port}/d?sslmode=disable"
        connections: 2
        wait: 5.0
        timeout: 5.0
        prepared: false
    }}).unwrap()

    let r1: Result(Vec(Vec(str)), postgres.DbError) = db.query("ZERO_COLS_LEARN", [])
    assert(r1.error().unwrap().message.contains("wrong type or range"))

    let r2: Result(Vec(Vec(str)), postgres.DbError) = db.query("NULL_DELIM_LEARN", [])
    assert(r2.error().unwrap().message.contains("wrong type or range"))

    let r3: Vec(Vec(str)) = db.query<Vec(str)>("BAD_UTF8_AND_ARRAY", []).unwrap()
    assert_eq(r3.len(), 1)
    assert_eq(r3[0].len(), 1)
    assert(r3[0][0].starts_with("a"))

    let r4: Result(Vec(Vec(str)), postgres.DbError) = db.query("MALFORMED_ARRAY", [])
    assert(r4.error().unwrap().message.contains("wrong type or range"))

    let r5 = db.script("BAD_ERR")
    assert(r5.error().unwrap().message.contains("bad"))

    let r6 = db.script("COPY_IN")
    assert(r6.error().unwrap().message.contains("COPY"))

    let l = db.listen("ch").unwrap()
    let note = l.next(2.0).unwrap().unwrap()
    assert(note.starts_with("bad"))
}}
"""
        run_squid(tmp, "pg_hostile", src)
    finally:
        stop.set()
        srv.close()
        th.join(timeout=2)


# ---- 2. ws.c: stop_fd use-after-close on Socket surviving handler + hostile WS frames


def test_ws_stop_fd_and_hostile(tmp: pathlib.Path):
    # Also spin up a hostile raw TCP peer that speaks WS handshake then sends malformed frames
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", 0))
    srv.listen(16)
    bad_port = srv.getsockname()[1]
    stop = threading.Event()

    import base64, hashlib

    def handle(conn: socket.socket):
        conn.settimeout(3.0)
        try:
            req = b""
            while b"\r\n\r\n" not in req and len(req) < 8192:
                chunk = conn.recv(4096)
                if not chunk:
                    return
                req += chunk
            first = req.split(b"\r\n", 1)[0].decode("latin1")
            path = first.split(" ")[1] if len(first.split(" ")) > 1 else "/"
            key = ""
            for line in req.split(b"\r\n")[1:]:
                if line.lower().startswith(b"sec-websocket-key:"):
                    key = line.split(b":", 1)[1].strip().decode("ascii")
            acc = base64.b64encode(
                hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
            ).decode("ascii")
            conn.sendall(
                f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {acc}\r\n\r\n".encode()
            )
            if path == "/badutf8":
                conn.sendall(b"\x81\x03\xff\xfe\xfd")
            elif path == "/badlen64":
                conn.sendall(b"\x82\x7f" + struct.pack("!Q", (1 << 63) | 10))
            elif path == "/huge":
                conn.sendall(b"\x82\x7f" + struct.pack("!Q", 1 << 40))
            elif path == "/shortclose":
                conn.sendall(b"\x88\x01\x03")
            elif path == "/trunc":
                conn.sendall(b"\x82\x10abc")
            conn.close()
        except OSError:
            conn.close()

    def accept_loop():
        srv.settimeout(0.2)
        while not stop.is_set():
            try:
                c, _ = srv.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            threading.Thread(target=handle, args=(c,), daemon=True).start()

    th = threading.Thread(target=accept_loop, daemon=True)
    th.start()
    try:
        src = f"""
import "std/http"
import "std/net"
import "std/task"
import "std/ws"

fn main() !alloc !net !panic !thread {{
    // 1. Background task still inside sock.receive() when WS handler returns & server closes stop_pipe[0]
    let tasks: task.Mutex(Vec(task.Task(unit))) = task.Mutex.new([])
    for _ in 0..30 {{
        let server = http.listen(http.Server {{ host: "127.0.0.1", port: 0, threads: 2 }}).unwrap()
        let port = server.port()
        let ready: task.Mutex(bool) = task.Mutex.new(false)
        let srv = task.spawn(| | {{
            let _ = server.run(|req| {{
                if req.path == "/ws" {{
                    return ws.accept(req, |sock| {{
                        let t = task.spawn(| | {{
                            while true {{
                                match sock.receive() {{
                                    .ok(.some(_)) => ready.with(|mut r| r = true)
                                    _ => break
                                }}
                            }}
                        }})
                        tasks.with(|mut list| list.push(t))
                        while !ready.with(|mut r| r) {{}}
                        server.stop()
                        .ok
                    }})
                }}
                http.empty(404)
            }})
        }})
        let client = ws.connect("ws://127.0.0.1:${{port}}/ws").unwrap()
        let _ = client.send("wake")
        srv.join()
        // Immediately allocate a fresh FD after stop_pipe[0] was closed
        let recycled = net.listen("127.0.0.1", 0).unwrap()
        let _ = recycled.port()
        let _ = client.close(1000, "")
    }}
    let list = tasks.with(|mut v| {{
        let out = v
        v = []
        out
    }})
    for t in list {{ t.join() }}

    // 2. Hostile server frames rejected cleanly with zero leaks/UB
    for path in ["/badutf8", "/badlen64", "/huge", "/shortclose", "/trunc"] {{
        let c = ws.connect("ws://127.0.0.1:{bad_port}${{path}}").unwrap()
        assert(c.receive().is_err())
    }}
}}
"""
        run_squid(tmp, "ws_audit", src)
    finally:
        stop.set()
        srv.close()
        th.join(timeout=2)


# ---- 3. http.c: EMFILE during http_queue() + early stop during worker startup + hostile HTTP


def test_http_emfile_and_hostile(tmp: pathlib.Path):
    # 3a. Low RLIMIT_NOFILE triggers http_queue() failure after pthread_attr_init(&attr)
    emfile_src = """
import "std/http"

fn main() !alloc !net !panic {
    let s = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 64 }).unwrap()
    let r = s.run(|_req| http.empty(204))
    assert(r.is_err())
}
"""

    def lower_nofile():
        soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
        lim = min(24, hard)
        resource.setrlimit(resource.RLIMIT_NOFILE, (lim, hard))

    build_and_run_squid(tmp, "http_emfile", emfile_src, preexec_fn=lower_nofile)

    # 3b. Early stop racing worker startup + hostile HTTP requests + escaped Stream handle
    hostile_http_src = """
import "std/http"
import "std/net"
import "std/task"

fn main() !alloc !net !panic !thread {
    // Race server.stop() against multi-worker startup while clients connect
    for _ in 0..15 {
        let s = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 16 }).unwrap()
        let port = s.port()
        let c = net.connect("127.0.0.1", port, 10.0).unwrap()
        let _ = c.write_text("GET / HTTP/1.1\\r\\nHost: x\\r\\n\\r\\n")
        let stopper = task.spawn(| | s.stop())
        let _ = s.run(|_req| http.text(200, "ok"))
        stopper.join()
        let _ = c.close()
    }

    // Hostile HTTP framing, non-UTF-8 headers, Expect: 100-continue, and Stream surviving callback
    let s = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2, max_body: 64 }).unwrap()
    let port = s.port()
    let saved: task.Mutex(Option(http.Stream)) = task.Mutex.new(.none)
    let srv = task.spawn(| | {
        let _ = s.run(|req| {
            if req.path == "/stream" {
                return http.stream(200, [], |st| {
                    saved.with(|mut slot| slot = .some(st))
                    let _ = st.write_text("chunk1")
                })
            }
            if req.path == "/echo" {
                return http.Reply { status: 200, body: req.body }
            }
            http.text(200, req.header("x-bad") ?? "none")
        })
    })

    // Oversized Content-Length (uint64 overflow attempt) -> 413
    let c1 = net.connect("127.0.0.1", port, 10.0).unwrap()
    c1.write_text("POST /echo HTTP/1.1\\r\\nHost: x\\r\\nContent-Length: 999999999999999999999999999\\r\\n\\r\\n").unwrap()
    assert(c1.read_line().unwrap().unwrap().contains("413"))
    let _ = c1.close()

    // Overflowing chunk size -> 413
    let c2 = net.connect("127.0.0.1", port, 10.0).unwrap()
    c2.write_text("POST /echo HTTP/1.1\\r\\nHost: x\\r\\nTransfer-Encoding: chunked\\r\\n\\r\\nfffffffffffffffff\\r\\n").unwrap()
    assert(c2.read_line().unwrap().unwrap().contains("413"))
    let _ = c2.close()

    // Non-UTF-8 bytes in request header -> lossy UTF-8, no invalid str
    let c3 = net.connect("127.0.0.1", port, 10.0).unwrap()
    let raw = "GET /hdr HTTP/1.1\\r\\nHost: x\\r\\nX-Bad: a".bytes()
    raw.push(255)
    raw.push(254)
    raw.extend("\\r\\nConnection: close\\r\\n\\r\\n".bytes())
    c3.write(raw).unwrap()
    assert(c3.read_line().unwrap().unwrap().contains("200"))
    let _ = c3.close()

    // Expect: 100-continue with body in same packet
    let c4 = net.connect("127.0.0.1", port, 10.0).unwrap()
    c4.write_text("POST /echo HTTP/1.1\\r\\nHost: x\\r\\nContent-Length: 4\\r\\nExpect: 100-continue\\r\\nConnection: close\\r\\n\\r\\ntest").unwrap()
    assert(c4.read_line().unwrap().unwrap().contains("100"))
    let _ = c4.close()

    // Trigger stream, let callback finish & server stop, then use escaped Stream handle
    let res = http.get("http://127.0.0.1:${port}/stream").unwrap()
    assert_eq(res.text(), "chunk1")
    s.stop()
    srv.join()
    if let .some(st) = saved.with(|mut x| x) {
        assert(st.write_text("after-end").is_err())
        assert(!st.wait(0.05))
    }
}
"""
    run_squid(tmp, "http_hostile", hostile_http_src)


# ---- 4. net.c / ws.c / postgres.c: concurrent strerror_r + net use-after-close


def test_net_concurrent_errors_and_close(tmp: pathlib.Path):
    src = """
import "std/net"
import "std/task"

fn main() !alloc !net !panic !thread {
    // Multi-threaded error formatting (strerror_r thread safety)
    let ts: Vec(task.Task(unit)) = []
    for _ in 0..8 {
        ts.push(task.spawn(| | {
            for _ in 0..80 {
                assert(net.connect("127.0.0.1", -1, 0.01).is_err())
                assert(net.connect("127.0.0.1", 1, 0.01).is_err())
            }
        }))
    }
    for t in ts { t.join() }

    // Concurrent read/write/close on shared Conn handle + empty write + post-close ops
    let ln = net.listen("127.0.0.1", 0).unwrap()
    let port = ln.port()
    let srv = task.spawn(| | {
        let s = ln.accept().unwrap()
        let _ = s.write([])
        let _ = s.write_text("hello\\n")
        let _ = s.close()
    })
    let c = net.connect("127.0.0.1", port, 10.0).unwrap()
    assert_eq(c.read_line().unwrap(), .some("hello"))
    let _ = c.close()
    let _ = c.close()
    assert(c.write([1, 2, 3]).is_err())
    assert(c.read(16).is_err())
    srv.join()
}
"""
    run_squid(tmp, "net_mt", src)


# ---- 5. json.c, gzip.c, sqlite.c, fs.c, proc.c, env.c edge cases under sanitizers


def test_local_runtimes(tmp: pathlib.Path):
    src = """
import "std/env"
import "std/fs"
import "std/gzip"
import "std/json"
import "std/proc"
import "std/sqlite"
import "std/task"

enum Tree { leaf(i64), node(Tree, Tree) }
struct Req { a: i64, b: str, c: Vec(i64) = [1] }

fn main() !alloc !db !env !fs !panic !proc !thread {
    // json.c: deep nesting (>200), lone surrogates, duplicate keys, missing required field, huge float
    let deep = "[".repeat(205) + "]".repeat(205)
    let j1: Result(json.Value, json.JsonError) = json.decode(deep)
    assert(j1.is_err())
    let j2: Result(str, json.JsonError) = json.decode("\\"\\\\ud800\\"")
    assert(j2.is_err())
    let j3: Result(Req, json.JsonError) = json.decode("{\\"a\\": 1}")
    assert(j3.is_err())
    let j4: Result(Tree, json.JsonError) = json.decode("{\\"node\\": [{\\"leaf\\": 1}, {\\"leaf\\": \\"bad\\"}]}")
    assert(j4.is_err())
    let bigf = "1." + "0".repeat(600)
    let j5: f64 = json.decode<f64>(bigf).unwrap()
    assert_eq(j5, 1.0)

    // gzip.c: empty Vec, limit=0, bomb over limit, truncated, corrupt, concatenated
    let empty_gz = gzip.compress([])
    assert_eq(gzip.decompress(empty_gz, 0).unwrap(), [])
    let bomb = gzip.compress("A".repeat(10000).bytes())
    assert(gzip.decompress(bomb, 100).is_err())
    assert(gzip.decompress(bomb, -5).is_err())
    assert(gzip.decompress(bomb[0..bomb.len() - 1], 10000).is_err())
    assert(gzip.decompress([0, 1, 2, 3], 100).is_err())
    let both = bomb
    both.extend(bomb)
    assert_eq(gzip.decompress(both, 20000).unwrap().len(), 20000)

    // sqlite.c: NUL + invalid UTF-8 text, empty blob, concurrent threads sharing Db, int overflow
    let db = sqlite.memory().unwrap()
    db.script("create table t(id integer primary key, x text, b blob);").unwrap()
    let _ = db.exec("insert into t(x, b) values(?, ?)", [.text("ok"), .blob([])]).unwrap()
    let bad_s: Option(str) = db.query_one<str>("select cast(x'6100fffe62' as text)", []).unwrap()
    assert(bad_s.unwrap().starts_with("a") && bad_s.unwrap().ends_with("b") && bad_s.unwrap().len() > 2)
    let bad_u8: Result(Vec(u8), sqlite.DbError) = db.query("select 300", [])
    assert(bad_u8.is_err())
    let db_tasks: Vec(task.Task(unit)) = []
    for i in 0..4 {
        db_tasks.push(task.spawn(| | {
            for j in 0..20 {
                let _ = db.exec("insert into t(x, b) values(?, ?)", [.text("${i}-${j}"), .blob([1, 2])]).unwrap()
            }
        }))
    }
    for t in db_tasks { t.join() }

    // fs.c: concurrent File reads/seeks, empty write, atomic write
    let d = fs.temp_dir().unwrap()
    defer { let _ = fs.remove_all(d) }
    let p = "${d}/f"
    fs.write(p, []).unwrap()
    fs.write_atomic(p, "line1\\nline2\\n".bytes()).unwrap()
    let fh = fs.open(p).unwrap()
    let fs_tasks: Vec(task.Task(unit)) = []
    for _ in 0..4 {
        fs_tasks.push(task.spawn(| | {
            for _ in 0..20 {
                let _ = fh.seek(0)
                let _ = fh.read(5)
            }
        }))
    }
    for t in fs_tasks { t.join() }

    // proc.c: empty input, NUL arg rejected, timeout kills child
    assert(proc.run(["echo", str.from_code(0)]).is_err())
    let out = proc.Command { program: "sh", args: ["-c", "sleep 5"], timeout: .some(0.05) }.run()
    assert(out.error().unwrap().timed_out)

    // env.c: concurrent read-only access
    let env_tasks: Vec(task.Task(unit)) = []
    for _ in 0..4 {
        env_tasks.push(task.spawn(| | {
            for _ in 0..20 {
                let _ = env.all()
                let _ = env.get("PATH")
                let _ = env.cwd()
            }
        }))
    }
    for t in env_tasks { t.join() }
}
"""
    run_squid(tmp, "local_runtimes", src)


TESTS = [
    ("postgres_hostile", test_postgres_hostile),
    ("ws_stop_fd_and_hostile", test_ws_stop_fd_and_hostile),
    ("http_emfile_and_hostile", test_http_emfile_and_hostile),
    ("net_concurrent_errors_and_close", test_net_concurrent_errors_and_close),
    ("local_runtimes", test_local_runtimes),
]


def main() -> int:
    start = time.monotonic()
    failed = 0
    with tempfile.TemporaryDirectory(prefix="squid-audit-") as td:
        tmp = pathlib.Path(td)

        def run_one(item):
            name, fn = item
            t0 = time.monotonic()
            try:
                fn(tmp)
                return name, None, time.monotonic() - t0
            except Exception as exc:
                return name, str(exc), time.monotonic() - t0

        with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as ex:
            for name, err, dt in ex.map(run_one, TESTS):
                if err is None:
                    print(f"ok   {name} ({dt:.2f}s)")
                else:
                    failed += 1
                    print(f"FAIL {name} ({dt:.2f}s)\n{err}", file=sys.stderr)

    elapsed = time.monotonic() - start
    print(f"audit: {len(TESTS) - failed}/{len(TESTS)} passed in {elapsed:.2f}s")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
