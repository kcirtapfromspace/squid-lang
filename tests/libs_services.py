"""Independent service checks. Run after zig build."""
import json
import os
from pathlib import Path
import random
import subprocess
import tempfile
import time

rng = random.Random(712)
compiler = os.environ.get("SQUIDC", str(Path(__file__).resolve().parent.parent / "zig-out/bin/squidc"))
Path("tmp").mkdir(exist_ok=True)


def check(name, source, cases, expected):
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        exe = Path(folder) / name
        path = exe.with_suffix(".sq")
        path.write_text('import "std/io"\nimport "std/json"\n' + source)
        subprocess.run([compiler, "fix", path], check=True)
        subprocess.run([compiler, "build", path, "-o", exe], check=True)
        data = json.dumps(cases).encode()
        start = time.perf_counter()
        result = subprocess.check_output([exe], input=data, timeout=15)
        elapsed = time.perf_counter() - start
        assert json.loads(result) == expected
        print(f"{name}: {len(cases)} cases in {elapsed:.3f}s")


def retry():
    cases = [[rng.randrange(-1, 18), rng.randrange(-2, 500)] for _ in range(20000)]
    expected = []
    for tries, initial in cases:
        if tries < 1 or initial < 0:
            expected.append(0)
            continue
        n = 1
        while n < tries and min(5000, initial << (n - 1)) < 3000:
            n += 1
        expected.append(n)
    check("retry", """
import "std/retry"
fn fail(n:i64)->Result(i64,i64){.err(n)}
fn main()->Result(unit){
 let out:Vec(i64)=[]
 for x in json.decode<Vec(Vec(i64))>(io.read_all())? {
 let o=retry.Options {tries:x[0],initial:x[1],budget:3000}
 if let .err(e)=retry.with_clock(o,fail,|_|true,||0.0,|_|{},|n|n-1){out.push(e.attempts)}
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def ratelimit():
    cases, expected = [], []
    now = 0
    arrivals = [[] for _ in range(4)]
    next_free = [0] * 4
    for _ in range(30000):
        now += rng.randrange(300)
        k = rng.randrange(4)
        cases.append([k, now])
        arrivals[k] = [t for t in arrivals[k] if t > now - 5000]
        sliding = len(arrivals[k]) < 5
        if sliding:
            arrivals[k].append(now)
        bucket = next_free[k] <= now + 4000
        if bucket:
            next_free[k] = max(now, next_free[k]) + 1000
        expected.append([sliding, bucket])
    check("ratelimit", """
import "std/ratelimit"
fn main()->Result(unit){
 let a=ratelimit.new(ratelimit.Options {mode:.sliding,limit:5,seconds:5})?
 let b=ratelimit.new(ratelimit.Options {limit:5,seconds:5})?
 let out:Vec(Vec(bool))=[]
 for x in json.decode<Vec(Vec(i64))>(io.read_all())? {
 let k="${x[0]}"
 out.push([a.at(k,x[1])?.allowed,b.at(k,x[1])?.allowed])
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def pool():
    slots = [None] * 7
    cases = [rng.randrange(10) for _ in range(20000)]
    expected = []
    for i, action in enumerate(cases):
        old = slots.pop(0)
        item = i if old is None or action == 0 else old
        slots.append(item)
        expected.append(-1 if action == 1 else item)
    check("pool", """
import "std/pool"
fn main()->Result(unit){
 let p=pool.new<i64>(pool.Options {size:7})?
 let out:Vec(i64)=[]
 for i,x in json.decode<Vec(i64)>(io.read_all())? {
 let r=p.with(0.0,||.ok(i),|v|x!=0 || v==i,|v|->Result(i64){
 if x==1 {return .err(error("failed"))}
 .ok(v)
 })
 out.push(r ?? -1)
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def config():
    cases, expected = [], []
    for _ in range(12000):
        t, d, e = (rng.choice(["", "broken", str(rng.randint(-9999, 9999))]) for _ in range(3))
        cases.append([t, d, e])
        expected.append(None if "broken" in (t, d, e) else int(e or d or t or "0"))
    check("config", """
import "std/config"
fn main()->Result(unit){
 let fields=[config.Field {name:"A",kind:.integer,fallback:.some("0")}]
 let out:Vec(Option(i64))=[]
 for x in json.decode<Vec(Vec(str))>(io.read_all())? {
 let m:HashMap(str,str)=HashMap.new()
 if x[2]!="" {m["A"]=x[2]}
 let t=if x[0]=="" {""} else {"A="+x[0]}
 let d=if x[1]=="" {""} else {"A="+x[1]}
 match config.resolve(fields,t,d,m) {
 .ok(c)=>out.push(c.integer("A"))
 .err(_)=>out.push(.none)
 }
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def mime():
    from email.parser import BytesParser
    from email.policy import default
    cases, expected = [], []
    for i in range(500):
        data = rng.randbytes(rng.randrange(1024))
        body = (b'--XYZ\r\nContent-Disposition: form-data; name="a"; filename="img.png"\r\n'
                b'Content-Type: image/png\r\n\r\n' + data + b'\r\n--XYZ--\r\n')
        msg = BytesParser(policy=default).parsebytes(
            b'Content-Type: multipart/form-data; boundary=XYZ\r\n\r\n' + body)
        assert next(msg.iter_parts()).get_payload(decode=True) == data
        cases.extend([list(body), list(body[:rng.randrange(len(body)-4)]), list(rng.randbytes(25))])
        expected.extend([list(body), [], []])
    check("mime", """
import "std/mime"
fn main()->Result(unit){
 let out:Vec(Vec(u8))=[]
 for x in json.decode<Vec(Vec(u8))>(io.read_all())? {
 match mime.read(x,"XYZ",mime.Limits {}) {
 .ok(parts)=>out.push(mime.write(parts,"XYZ",mime.Limits {})?)
 .err(_)=>out.push([])
 }
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def sse():
    import socket
    import threading

    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        sock.listen()
        sock.settimeout(300)  # It listens before the program is built, which takes its time on a busy machine.
        requests = []

        def server():
            for i in range(2):
                with sock.accept()[0] as conn:
                    sock.settimeout(12)
                    conn.settimeout(3)
                    req = b""
                    while b"\r\n\r\n" not in req:
                        chunk = conn.recv(4096)
                        assert chunk
                        req += chunk
                    requests.append(req)
                    if i:
                        conn.sendall(b"HTTP/1.1 204 No Content\r\n\r\n")
                    else:
                        data = b"id: cursor\nretry: 1\ndata: first\n\n"
                        conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n"
                                     b"Transfer-Encoding: chunked\r\n\r\n%x\r\n" % len(data)
                                     + data + b"\r\n0\r\n\r\n")

        thread = threading.Thread(target=server, daemon=True)
        thread.start()
        cases = ["".join(rng.choices(" é\n:xabc", k=25)) for _ in range(10000)]
        expected = ["first"] + ["".join(f"data: {x}\n" for x in s.split("\n")) + "\n" for s in cases]
        check("sse", """
import "std/sse"
import "std/task"
fn main()->Result(unit){
 let events:task.Mutex(Vec(str))=task.Mutex.new([])
 sse.listen(sse.Options {host:"127.0.0.1",port:PORT,attempts:2},|e|{
 events.with(|mut xs|xs.push(e.data))
 true
 })?
 let out=events.get()
 for x in json.decode<Vec(str)>(io.read_all())? {
 let s=sse.encode(sse.Event {data:x})?
 let r=sse.Reader {}
 assert(!r.feed(s.bytes(),|e|e.data!=x)?)
 out.push(s)
 }
 print(json.encode(out))
 .ok
}
""".replace("PORT", str(sock.getsockname()[1])), cases, expected)
        thread.join()
        assert b"Last-Event-ID: cursor\r\n" in requests[1]


def jsonrpc():
    cases, expected = [], []
    for i in range(10000):
        request = {"jsonrpc": "2.0", "method": "echo", "params": [rng.randint(-100, 100)]}
        if i % 4:
            request["id"] = i
        batch = i % 3 == 0
        cases.append(json.dumps([request, False] if batch else request))
        result = dict(jsonrpc="2.0", result=request["params"], id=i) if i % 4 else None
        if batch:
            result = ([result] if result else []) + [
                dict(jsonrpc="2.0", id=None, error=dict(code=-32600, message="Invalid Request"))]
        expected.append(result)
    check("jsonrpc", """
import "std/jsonrpc"
fn main()->Result(unit){
 let out:Vec(json.Value)=[]
 for x in json.decode<Vec(str)>(io.read_all())? {
 out.push(json.parse(jsonrpc.dispatch(x,|c|.ok(c.params)) ?? "null")?)
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def schema():
    cases = [[rng.randrange(-5, 15) for _ in range(rng.randrange(10))] for _ in range(10000)]
    expected = [[f"/{i}" for i, v in enumerate(xs) if not 0 <= v < 10] for xs in cases]
    check("schema", r"""
import "std/schema"
fn main()->Result(unit){
 let s=json.parse("{\"items\":{\"type\":\"integer\",\"minimum\":0,\"exclusiveMaximum\":10}}")?
 let out:Vec(Vec(str))=[]
 for v in json.decode<Vec(json.Value)>(io.read_all())? {
 out.push(schema.validate(s,v)?.map(|issue|issue.path))
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def mcp():
    version = "2026-07-28"
    meta = {"io.modelcontextprotocol/protocolVersion": version,
            "io.modelcontextprotocol/clientInfo": {"name": "test", "version": "1"},
            "io.modelcontextprotocol/clientCapabilities": {}}
    cases = []
    expected = []
    for i in range(3000):
        x = rng.choice([i, False, "oops", None])
        params = {"_meta": meta, "name": "test", "arguments": {"x": x}}
        cases.append(json.dumps(dict(id=i, jsonrpc="2.0", method="tools/call", params=params)))
        expected.append(type(x) is not int)
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        exe = Path(folder) / "server"
        path = exe.with_suffix(".sq")
        path.write_text(r"""
import "std/mcp"
import "std/json"
fn main()->Result(unit){
 let t=json.parse("{\"name\":\"test\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\"}}}}")?
 mcp.serve(mcp.Server {tools:[t]},|_|.ok("ok"))?
 .ok
}
""")
        subprocess.run([compiler, "fix", path], check=True)
        subprocess.run([compiler, "build", path, "-o", exe], check=True)
        start = time.perf_counter()
        lines = subprocess.check_output([exe], input=("\n".join(cases)+"\n").encode(), timeout=10)
        answers = [json.loads(line) for line in lines.splitlines()]
        assert [x["id"] for x in answers] == list(range(len(cases)))
        assert [x["result"]["isError"] for x in answers] == expected
        print(f"mcp: {len(cases)} cases in {time.perf_counter()-start:.3f}s")
        for requested in ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25", "unknown"]:
            chosen = "2025-11-25" if requested == "unknown" else requested
            init = dict(jsonrpc="2.0", id="init", method="initialize", params=dict(
                protocolVersion=requested, capabilities={}, clientInfo={"name": "test", "version": "1"}))
            ready = dict(jsonrpc="2.0", method="notifications/initialized")
            invalid = dict(jsonrpc="2.0", method="tools/call", id=2,
                           params={"name": "test", "arguments": {"x": None}})
            lines = [init, dict(jsonrpc="2.0", id=1, method="tools/list"), ready, invalid]
            data = "".join(json.dumps(x) + "\n" for x in lines).encode()
            hello, early, bad = map(json.loads, subprocess.check_output([exe], input=data, timeout=3).splitlines())
            assert hello["result"]["protocolVersion"] == chosen
            assert early["error"]["code"] == -32600
            if chosen == "2025-11-25":
                assert bad["result"]["isError"]
            else:
                assert bad["error"]["code"] == -32602
        check("mcp clients", """
import "std/mcp"
import "std/task"
import "std/http"
fn main()->Result(unit){
 let c=mcp.request("server/discover",.null,7)?
 let local=mcp.stdio("EXE",[],c)?
 let service=http.listen(http.Server {host:"127.0.0.1",port:0,threads:1})?
 let server=mcp.Server {}.with_sessions()
 let job=task.spawn(||service.run(|r|mcp.reply(server,r,|_|.ok(""))))
 let list=mcp.request("tools/list",.null,0)?
 for v in ["2024-11-05","2025-03-26","2025-06-18","2025-11-25"] {
    let a=mcp.stdio_version("EXE",[],list,v)?
    assert(a.get("tools").is_some())
    let b=mcp.post_version("http://127.0.0.1:${service.port()}/mcp",list,v)?
    assert(b.get("tools").is_some())
 }
 let remote=mcp.post("http://127.0.0.1:${service.port()}/mcp",c)
 service.stop()
 job.join()?
 print(json.encode([local.get("supportedVersions"),remote?.get("supportedVersions")]))
 .ok
}
""".replace("EXE", str(exe)), [1, 2], [[version], [version]])


def sql():
    import sqlite3
    db = sqlite3.connect(":memory:")
    cases = ["".join(rng.choices('Ab" ;$-é', k=12)) for _ in range(10000)]
    expected = []
    for name in cases:
        quoted = '"' + name.replace('"', '""') + '"'
        assert db.execute("select 1 as " + quoted).description[0][0] == name
        expected.append(quoted)
    db.close()
    check("sql", """
import "std/sql"
import "std/sqlite"
fn main()->Result(unit){
 let db=sql.Db.sqlite(sqlite.memory()?)
 let out:Vec(str)=[]
 for name in json.decode<Vec(str)>(io.read_all())? {
 let alias=sql.quote(name)?
 assert_eq(db.query<i64>("select $1 as "+alias,[.int(42)])?,[42])
 out.push(alias)
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def crashes():
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        exe = Path(folder) / "writer"
        path = exe.with_suffix(".sq")
        path.write_text("""
import "std/kv"
import "std/fs"
import "std/env"
import "std/io"
fn main()->Result(unit){
 let mode=env.args()[0]
 if mode=="busy" {
    assert(fs.lock("DIR/LOCK",10).is_err())
    assert(kv.open("DIR").is_err())
    return .ok
 }
 let db=kv.open("DIR")?
 assert_eq(db.get("a")?,db.get("b")?)
 if mode=="verify" {return .ok}
 let i=0
 while true {
    let v="\u0024{mode}-\u0024{i}".bytes()
    db.batch([kv.Change{key:"a",value:.some(v)},kv.Change{key:"b",value:.some(v)}])?
    if i==0 {print("writing")
        assert(io.flush())}
    i+=1
 }
}
""".replace("DIR", folder))
        subprocess.run([compiler, "fix", path], check=True)
        subprocess.run([compiler, "build", path, "-o", exe], check=True)
        import select
        for i in range(200):
            with subprocess.Popen([exe, str(i)], stdout=subprocess.PIPE) as p:
                try:
                    assert select.select([p.stdout], [], [], 3)[0]
                    assert p.stdout.readline() == b"writing\n"
                    if not i:
                        subprocess.run([exe, "busy"], check=True, timeout=3)
                    time.sleep(rng.random() * .0005)
                    p.kill()
                    assert p.wait(3) == -9
                finally:
                    p.kill()
        subprocess.run([exe, "verify"], check=True, timeout=3)
        print("kv: 200 killed writers and reopens")


def kv():
    import struct
    import zlib

    def frame(changes):
        body = bytearray()
        for key, value in changes.items():
            body += struct.pack("<Ii", len(key), -1 if value is None else len(value))
            body += key.encode() + (value or b"")
        h = b"KV1\n" + struct.pack("<I", len(body))
        return h + struct.pack("<II", zlib.crc32(h), zlib.crc32(body)) + body

    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        path = Path(folder) / "data.kv"
        path.write_bytes(frame({"gone": b"a", "keep": b"b"}) + frame({"torn": b"x"})[:-1])
        cases = [list(rng.randbytes(100)) for _ in range(10000)]
        check("kv", """
import "std/kv"
fn main()->Result(unit){
 let db=kv.open("DIR")?
 if let .ok(_)=kv.open("DIR"){assert(false)}
 assert_eq(db.get("torn")?,.none)
 let changes=[kv.Change {key:"gone"}]
 let xs=json.decode<Vec(Vec(u8))>(io.read_all())?
 for i,x in xs {changes.push(kv.Change {key:"${i}",value:.some(x)})}
 db.batch(changes)?
 db.compact()?
 db.close()?
 let next=kv.open("DIR")?
 let out:Vec(Vec(u8))=[]
 for i in 0..xs.len(){out.push(next.get("${i}")? ?? [])}
 next.close()?
 print(json.encode(out))
 .ok
}
""".replace("DIR", folder), cases, cases)
        state = {"keep": b"b"}
        state.update({str(i): bytes(x) for i, x in enumerate(cases)})
        assert path.read_bytes() == frame(state)


def otel():
    import http.server
    import threading

    signals = {"logs": [], "traces": [], "metrics": []}

    class Collector(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            signal = self.path.split("/")[-1]
            suffix, key = {"logs": ("Logs", "logRecords"), "traces": ("Spans", "spans"),
                           "metrics": ("Metrics", "metrics")}[signal]
            payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            group = payload["resource" + suffix][0]
            records = group["scope" + suffix][0][key]
            assert 1 <= len(records) <= 300
            signals[signal].extend(records)
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b"{}")

        def log_message(self, *_):
            pass

    with http.server.HTTPServer(("127.0.0.1", 0), Collector) as server:
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        cases = [f"00-{rng.getrandbits(128):032x}-{rng.getrandbits(64):016x}-01" for _ in range(2000)]
        try:
            check("otel", """
import "std/otel"
fn main()->Result(unit){
 let e=otel.start(otel.Options {endpoint:"http://127.0.0.1:PORT",capacity:100,batch:300})?
 let out:Vec(str)=[]
 for i,s in json.decode<Vec(str)>(io.read_all())? {
 let c=otel.parse(s)?
 out.push(c.header()?)
 e.emit(.span(c,"op",i,i+1))?
 e.emit(.log(s,9,i,.some(c)))?
 e.emit(.gauge("test",i.to_f64(),i))?
 }
 e.close()?
 print(json.encode(out))
 .ok
}
""".replace("PORT", str(server.server_port)), cases, cases)
        finally:
            server.shutdown()
            worker.join()
    assert [x["body"]["stringValue"] for x in signals["logs"]] == cases
    assert [x["traceId"] for x in signals["traces"]] == [s[3:35] for s in cases]
    assert [x["gauge"]["dataPoints"][0]["asDouble"] for x in signals["metrics"]] == list(range(len(cases)))


def totp():
    import base64
    import hmac
    cases, expected = [], []
    for _ in range(5000):
        secret = rng.randbytes(rng.randint(16, 128))
        counter = rng.getrandbits(64)
        alg = rng.choice(["SHA1", "SHA256"])
        digits = rng.randint(6, 8)
        mac = hmac.digest(secret, counter.to_bytes(8, "big"), alg.lower())
        at = mac[-1] & 15
        n = int.from_bytes(mac[at:at+4], "big") & 0x7fffffff
        text = base64.b32encode(secret).decode().rstrip("=")
        uri = f"otpauth://hotp/a?secret={text}&algorithm={alg}&digits={digits}&counter={counter}"
        cases.append(uri)
        expected.append([uri, str(n).zfill(digits)[-digits:]])
    check("totp", """
import "std/totp"
fn main()->Result(unit){
 let out:Vec(Vec(str))=[]
 for s in json.decode<Vec(str)>(io.read_all())? {
 let k=totp.parse(s)?
 out.push([k.uri()?,k.hotp(k.counter ?? 0)?])
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


def schedule():
    cases = [rng.randint(0, 2000000000000) for _ in range(12000)]
    expected = [(t // 900000 + 1) * 900000 for t in cases]
    check("schedule", """
import "std/schedule"
import "std/time"
fn main()->Result(unit){
 let rule=schedule.calendar("*/15 * * * *",time.Zone.utc())?
 let out:Vec(i64)=[]
 for t in json.decode<Vec(i64)>(io.read_all())? {
 out.push(rule.next(t)?)
 }
 print(json.encode(out))
 .ok
}
""", cases, expected)


if __name__ == "__main__":
    retry()
    ratelimit()
    pool()
    config()
    mime()
    sse()
    jsonrpc()
    schema()
    mcp()
    sql()
    kv()
    crashes()
    otel()
    totp()
    schedule()
