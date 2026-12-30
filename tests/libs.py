"""Independent standard library checks. Run after zig build."""
from pathlib import Path
import random
import os
import shutil
import socket
import subprocess
import tempfile
import time


SQUIDC = os.environ.get("SQUIDC", str(Path(__file__).resolve().parent.parent / "zig-out/bin/squidc"))


def build(folder, name, source):
    binary = Path(folder) / name
    path = binary.with_suffix(".sq")
    path.write_text(source)
    subprocess.run([SQUIDC, "fix", path], check=True)
    subprocess.run([SQUIDC, "build", path, "-o", binary], check=True)
    return binary


def bulk(value):
    return b"$%d\r\n" % len(value) + value + b"\r\n"


def request(stream, *args):
    assert stream.readline() == b"*%d\r\n" % len(args)
    for arg in args:
        expected = bulk(arg.encode())
        assert stream.read(len(expected)) == expected


def redis(folder):
    rng = random.Random(14)
    values = [
        "".join(rng.choices("ab\r\né$* ", k=rng.randrange(100))) for _ in range(300)
    ]
    broken = [
        b"+no\n",
        b"$3\r\nab",
        b"$1\r\nx!!",
        b"*-2\r\n",
        b"#x\r\n",
        b"$9223372036854775807\r\n",
        b"*1\r\n" * 40,
        b":999999999999999999999\r\n",
    ]
    broken.extend(b"?" + rng.randbytes(i) + b"\r\n" for i in range(100))
    with socket.create_server(("127.0.0.1", 0)) as listener:
        listener.settimeout(6)
        binary = build(
            folder,
            "client",
            r"""
import "std/redis"
fn main() -> Result(unit) {
    let o = redis.Options { port: PORT, timeout: 2.0 }
    let auth = o
    auth.password = "pw"
    auth.database = 2
    auth.resp3 = true
    let db = redis.connect(auth)?
    let commands: Vec(Vec(str)) = []
    for _ in 0..300 {
        let .bulk(b) = db.receive()? else { return .err(error("bulk")) }
        commands.push(["ECHO", str.from_utf8(b).unwrap()])
    }
    let answers = db.pipeline(commands)?
    for i, r in answers { assert_eq(r, redis.Reply.int(i)) }
    assert(db.get("bad").is_err())
    let .array(mixed) = db.command(["TEST"])? else { return .err(error("array")) }
    assert_eq(mixed[0],redis.Reply.bool(true))
    assert_eq(mixed[1],redis.Reply.null)
    assert_eq(mixed[2],redis.Reply.double(1.25))
    assert_eq(mixed[3],redis.Reply.set([.int(1)]))
    assert_eq(mixed[4],redis.Reply.failure("bad"))
    assert_eq(mixed[5],redis.Reply.big("123456789012345678901234567890"))
    assert_eq(mixed[6],redis.Reply.verbatim("txt:yes".bytes()))
    assert_eq(mixed[7],redis.Reply.bulk([0,255]))
    assert_eq(db.transaction([["INCR","x"]])?, redis.Reply.array([.int(9)]))
    let .bulk(big) = db.get("big")? else { return .err(error("missing")) }
    assert_eq(big.len(), 4000000)
    let .push(_) = db.subscribe("ch")? else { return .err(error("subscribe")) }
    let .push(event) = db.receive()? else { return .err(error("message")) }
    assert_eq(event[2], redis.Reply.bulk("hi".bytes()))
    for _ in 0..COUNT {
        let c = redis.connect(o)?
        assert(c.receive().is_err())
    }
    o.timeout = 0.05
    let slow = redis.connect(o)?
    assert(slow.receive().is_err())
    .ok
}
""".replace(
                "PORT", str(listener.getsockname()[1])
            ).replace(
                "COUNT", str(len(broken))
            ),
        )
        with subprocess.Popen([binary]) as proc:
            try:
                with listener.accept()[0] as conn, conn.makefile("rb") as stream:
                    conn.settimeout(5)
                    request(stream, "AUTH", "pw")
                    conn.sendall(b"+OK\r\n")
                    request(stream, "HELLO", "3")
                    conn.sendall(b"%1\r\n+proto\r\n:3\r\n")
                    request(stream, "SELECT", "2")
                    for byte in b"+OK\r\n" + b"".join(
                        bulk(x.encode()) for x in values[:3]
                    ):
                        conn.sendall(bytes([byte]))
                    conn.sendall(b"".join(bulk(x.encode()) for x in values[3:]))
                    for value in values:
                        request(stream, "ECHO", value)
                    conn.sendall(b"".join(b":%d\r\n" % i for i in range(300)))
                    request(stream, "GET", "bad")
                    conn.sendall(b"-ERR bad\r\n")
                    request(stream, "TEST")
                    conn.sendall(
                        b"|1\r\n+meta\r\n:0\r\n*8\r\n#t\r\n_\r\n,1.25\r\n~1\r\n:1\r\n!3\r\nbad\r\n"
                        b"(123456789012345678901234567890\r\n=7\r\ntxt:yes\r\n$2\r\n\x00\xff\r\n"
                    )
                    request(stream, "MULTI")
                    conn.sendall(b"+OK\r\n")
                    request(stream, "INCR", "x")
                    request(stream, "EXEC")
                    conn.sendall(b"+QUEUED\r\n*1\r\n:9\r\n")
                    request(stream, "GET", "big")
                    large = bulk(b"a" * 4000000)
                    start = time.monotonic()
                    conn.sendall(large)
                    request(stream, "SUBSCRIBE", "ch")
                    print(f"Redis 4 MB {(time.monotonic()-start)*1000:.1f} ms")
                    conn.sendall(
                        b">3\r\n+subscribe\r\n+ch\r\n:1\r\n>3\r\n+message\r\n+ch\r\n$2\r\nhi\r\n"
                    )
                for case in broken:
                    with listener.accept()[0] as conn:
                        conn.sendall(case)
                with listener.accept()[0]:
                    assert proc.wait(timeout=3) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
    print(f"Redis {len(values)} random echoes, {len(broken)} malformed, 1 timeout")


def markdown(folder):
    import json
    import sys

    try:
        from markdown_it import MarkdownIt
    except ImportError:
        # Programs from Homebrew bring it along. It has to be for this version of Python.
        for package in Path("/opt/homebrew/Cellar").glob(
            f"*/*/libexec/lib/python{sys.version_info.major}.{sys.version_info.minor}/site-packages/markdown_it"
        ):
            sys.path.append(str(package.parent))
        try:
            from markdown_it import MarkdownIt
        except ImportError:
            print("SKIP markdown_it unavailable")
            return
    reference = MarkdownIt("commonmark", {"html": False}).enable("table")
    binary = build(
        folder,
        "render",
        """
import "std/io"
import "std/json"
import "std/markdown"
fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        let text = json.decode<str>(line)?
        print(json.encode(markdown.render(text)?))
    }
    .ok
}
""",
    )

    def run(values):
        data = "".join(json.dumps(x, ensure_ascii=False) + "\n" for x in values)
        result = subprocess.check_output([binary], input=data.encode(), timeout=10)
        lines = result.splitlines()
        assert len(lines) == len(values)
        return [json.loads(line) for line in lines]

    rng = random.Random(49)
    forms = [
        "[{}][a]\n\n[a]: /x",
        "![{}](foo.png)",
        "    {}",
        "## {} ##",
        "{}  \nx",
        "3. {}",
        "# {}",
        "## {}",
        "**{}**",
        "a *{}*",
        "- {}\n- b",
        "> {}",
        "~~~py\n{}\n~~~",
        "[{}](https://example.com)",
        "<{}@example.com>",
        "a|b\n---|---:\n{}|x",
        "{}\n===",
    ]
    values = [
        rng.choice(forms).format("item" + str(rng.randrange(100000)))
        for _ in range(330)
    ]
    values += [
        "***",
        "Foo\n---",
        "a <b>test</b>",
        "`a & b`",
        '[x](url "title")',
        "<foo@example.com>",
    ]
    for text, answer in zip(values, run(values)):
        assert answer == reference.render(text), (text, answer, reference.render(text))
    fuzz = [
        "".join(rng.choices("é🐟_<>*#-\\\n[](): |&~`", k=rng.randrange(200)))
        for _ in range(1000)
    ]
    run(fuzz)
    large = "# abcdefghijklmnopq\n" * 25000
    start = time.monotonic()
    run([large])
    print(
        f"Markdown {len(values)} equal, 1000 fuzzed, {len(large)} bytes {(time.monotonic()-start)*1000:.1f} ms"
    )


def lines(binary, values):
    result = subprocess.check_output(
        [binary], input=("\n".join(values) + "\n").encode(), timeout=15
    )
    return result.decode().splitlines()


def jwt(folder):
    import base64
    import hmac
    import json

    binary = build(
        folder,
        "tokens",
        """
import "std/io"
import "std/json"
import "std/jwt"
fn main() -> Result(unit) {
    let key = "k".repeat(32).bytes()
    while let .some(line) = io.read_line() {
        if line.starts_with("{") { print(jwt.sign(json.parse(line)?,key)?) }
        else {
            match jwt.verify(line,key,jwt.Options { now:10, audience:.some("app") }) {
                .ok(v) => print(json.encode(v))
                .err(_) => print("-")
            }
        }
    }
    .ok
}
""",
    )

    def enc(data):
        return base64.urlsafe_b64encode(data).rstrip(b"=")

    def sign(s, alg="HS256"):
        header = '{"alg":"%s","typ":"JWT"}' % alg
        data = enc(header.encode()) + b"." + enc(s.encode())
        return (data + b"." + enc(hmac.digest(b"k" * 32, data, "sha256"))).decode()

    rng = random.Random(12)
    values = [
        json.dumps(
            dict(aud="app", exp=11, nbf=10, x=rng.randrange(10**15)),
            separators=(",", ":"),
        )
        for _ in range(250)
    ]
    tokens = [sign(x) for x in values]
    assert lines(binary, values) == tokens
    assert lines(binary, tokens) == values
    bad = [sign(values[0], a) for a in ("none", "HS512", "RS256")] + [
        sign('{"aud":"other"}')
    ]
    bad += [t[:-4] + "!!!!" for t in tokens] + [
        "!" + rng.randbytes(i).hex() for i in range(250)
    ]
    assert lines(binary, bad) == ["-"] * len(bad)
    large = sign(json.dumps(dict(aud="app", x="z" * 500000)))
    start = time.monotonic()
    assert len(lines(binary, [large])[0]) > 500000
    print(
        f"JWT 250 each way, {len(bad)} rejected, {len(large)} bytes {(time.monotonic()-start)*1000:.1f} ms"
    )


def uuid(folder):
    import uuid as ref

    binary = build(
        folder,
        "ids",
        """
import "std/io"
import "std/uuid"
fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        if line=="4" { print(uuid.v4()?) }
        else if line=="7" { print(uuid.v7()?) }
        else {
            match uuid.parse(line) {
                .ok(id) => print(id)
                .err(_) => print("-")
            }
        }
    }
    .ok
}
""",
    )
    values = [str(ref.uuid4()) for _ in range(10000)]
    start = time.monotonic()
    assert lines(binary, [x.upper() for x in values]) == values
    print(f"UUID 10000 parsed {(time.monotonic()-start)*1000:.1f} ms")
    before = time.time_ns() // 1000000
    versions = ["4", "7"] * 500
    result = lines(binary, versions)
    assert len(set(result)) == len(versions)
    for v, s in zip(versions, result):
        u = ref.UUID(s)
        assert u.version == int(v) and str(u) == s
        if v == "7":
            assert before <= u.int >> 80 <= time.time_ns() // 1000000
    assert lines(binary, [x[:-1] + "é" for x in values[:500]]) == ["-"] * 500


def semver(folder):
    import json

    binary = build(
        folder,
        "versions",
        """
import "std/io"
import "std/semver"
fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        let [a,b] = line.split(";") else { return .err(error("input")) }
        if let .ok(v) = semver.parse(a) { print(v.matches(b)?) }
        else { print("-") }
    }
    .ok
}
""",
    )
    rng = random.Random(55)

    def version():
        return ".".join(str(rng.randrange(3)) for _ in range(3)) + rng.choice(
            ["", "", "-a", "+b"]
        )

    values = [
        version()
        + ";"
        + rng.choice(["^", "~", ">=", "<", "="])
        + version()
        + " || "
        + version()
        for _ in range(1000)
    ]
    if not shutil.which("node"):
        print("SKIP Node semver unavailable")
        return
    node = next(
        Path("/opt/homebrew/lib/node_modules").glob(
            "*/node_modules/semver/package.json"
        ),
        None,
    )
    package = str(node.parent) if node else "semver"
    if (
        not node
        and subprocess.run(
            ["node", "-e", 'require("semver")'], stderr=subprocess.DEVNULL
        ).returncode
    ):
        print("SKIP Node semver unavailable")
        return
    code = 'const s=require(process.argv[1]);for(let x of JSON.parse(require("fs").readFileSync(0)))console.log(s.satisfies(...x.split(";")))'
    expected = (
        subprocess.check_output(
            ["node", "-e", code, package], input=json.dumps(values).encode()
        )
        .decode()
        .splitlines()
    )
    assert lines(binary, values) == expected
    assert lines(binary, ["0" + x for x in values]) == ["-"] * 1000
    start = time.monotonic()
    assert lines(binary, ["1.1.1;" + ">=1.0.0 " * 7500]) == ["true"]
    print(
        f"SemVer 1000 equal, 1000 invalid, 60 KB {(time.monotonic()-start)*1000:.1f} ms"
    )


def decimal(folder):
    from decimal import Decimal, ROUND_HALF_EVEN

    binary = build(
        folder,
        "money",
        """
import "std/io"
import "std/decimal"
fn main() -> Result(unit) {
    while let .some(line)=io.read_line() {
        let [x,y]=line.split(" ") else { return .err(error("input")) }
        let .ok(a)=decimal.parse(x) else { print("-")
            continue }
        let b=decimal.parse(y)?
        let sum=a.add(b)?
        let delta=a.sub(b)?
        let product=a.mul(b)?
        let q=a.div(b,3,.half_even)?
        print("${sum} ${delta} ${product} ${q} ${a.compare(b)}")
    }
    .ok
}
""",
    )
    rng = random.Random(47)

    def value():
        return Decimal(rng.randint(1, 999999) * rng.choice([-1, 1])).scaleb(
            -rng.randrange(8)
        )

    cases = [(value(), value()) for _ in range(5000)]
    data = [f"{x:f} {y:f}" for x, y in cases]
    start = time.monotonic()
    result = lines(binary, data)
    print(f"Decimal 5000 pairs {(time.monotonic()-start)*1000:.1f} ms")
    for (x, y), answer in zip(cases, result, strict=True):
        q = (x / y).quantize(Decimal(".001"), rounding=ROUND_HALF_EVEN)
        assert list(map(Decimal, answer.split())) == [
            x + y,
            x - y,
            x * y,
            q,
            x.compare(y),
        ]
    assert lines(binary, ["x" + x for x in data[:500]]) == ["-"] * 500


def diff(folder):
    import json

    binary = build(
        folder,
        "scripts",
        """
import "std/io"
import "std/json"
import "std/diff"
fn main() -> Result(unit) {
    while let .some(line)=io.read_line() {
        let [a,b]=json.decode<Vec(str)>(line)? else { return .err(error("input")) }
        assert_eq(diff.apply(a,diff.unified(a,b)?)?,b)
        assert(diff.apply(a,"!"+b).is_err())
        let edits=diff.chars(a,b)?
        let out=""
        let cost=0
        for edit in edits {
            match edit {
                .keep(s)=>out+=s
                .insert(s)=>{ out+=s
                    cost+=1 }
                .remove(_)=>cost+=1
            }
        }
        assert_eq(out,b)
        print(cost)
    }
    .ok
}
""",
    )

    def distance(a, b):
        row = list(range(len(b) + 1))
        for i, x in enumerate(a):
            prev, row = row, [i + 1]
            for j, y in enumerate(b):
                row.append(prev[j] if x == y else min(prev[j + 1], row[-1]) + 1)
        return str(row[-1])

    rng = random.Random(44)

    def value():
        return "".join(rng.choices("abé🐟\n", k=rng.randrange(32)))

    cases = [(value(), value()) for _ in range(500)]
    assert lines(binary, [json.dumps(x) for x in cases]) == [
        distance(*x) for x in cases
    ]
    big = "abc\n" * 50000
    start = time.monotonic()
    assert lines(binary, [json.dumps([big, big + "x"])]) == ["1"]
    print(
        f"Diff 500 minimal round trips, 200 KB {(time.monotonic()-start)*1000:.1f} ms"
    )


def png(folder):
    import struct
    import zlib

    binary = build(
        folder,
        "images",
        """
import "std/io"
import "std/bytes"
import "std/png"
fn main() -> Result(unit) {
    while let .some(line)=io.read_line() {
        match png.read(bytes.from_hex(line)?) {
            .ok(im)=>print(bytes.hex(png.read(png.write(im)?)?.pixels))
            .err(_)=>print("-")
        }
    }
    .ok
}
""",
    )

    def chunk(name, data):
        return (
            struct.pack(">I", len(data))
            + name
            + data
            + struct.pack(">I", zlib.crc32(name + data))
        )

    def image(w, h, c, data):
        head = struct.pack(">IIBBBBB", w, h, 8, {1: 0, 3: 2, 4: 6}[c], 0, 0, 0)
        return (
            b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", head)
            + chunk(b"IDAT", data[:3])
            + chunk(b"IDAT", data[3:])
            + chunk(b"IEND", b"")
        ).hex()

    rng = random.Random(45)
    samples, expected = [], []
    for i in range(150):
        c, w, h = rng.choice([1, 3, 4]), rng.randrange(1, 80), rng.randrange(1, 40)
        prior = bytes(w * c)
        raw, plain = bytearray(), bytearray()
        for y in range(h):
            row = rng.randbytes(w * c) if i % 2 else bytes([y]) * (w * c)
            f = y % 5
            raw.append(f)
            plain.extend(row)
            for j, v in enumerate(row):
                a, b, d = (
                    row[j - c] if j >= c else 0,
                    prior[j],
                    prior[j - c] if j >= c else 0,
                )
                paeth = min((a, b, d), key=lambda x: abs(x - (a + b - d)))
                raw.append((v - [0, a, b, (a + b) // 2, paeth][f]) % 256)
            prior = row
        samples.append(image(w, h, c, zlib.compress(raw, i % 10)))
        expected.append(bytes(plain))
    for value, raw in zip(lines(binary, samples), expected, strict=True):
        encoded = bytes.fromhex(value)
        assert encoded == raw
    broken = [image(1, 1, 1, b"\x78\x9c" + rng.randbytes(i)) for i in range(500)]
    assert lines(binary, broken) == ["-"] * 500
    large = image(1024, 1024, 1, zlib.compress(bytes(1025 * 1024)))
    start = time.monotonic()
    assert lines(binary, [large])[0] != "-"
    print(
        f"PNG 150 round trips, 500 malformed, 1 MP {(time.monotonic()-start)*1000:.1f} ms"
    )


def term(folder):
    import unicodedata

    binary = build(
        folder,
        "columns",
        """
import "std/io"
import "std/term"
fn main() -> Result(unit) {
    while let .some(s)=io.read_line() {
        if io.is_terminal() {
            print(term.color(s,.red))
            continue
        }
        assert_eq(term.color(s,.red),s)
        assert_eq(term.progress(1,2)?,"")
        assert(term.table([[s+"\\t"]]).is_err())
        print(term.width(s))
    }
    .ok
}
""",
    )
    if hasattr(os, "openpty"):
        import select
        for disable in (True, False):
            master, slave = os.openpty()
            try:
                env = os.environ.copy()
                env.pop("NO_COLOR", None)
                if disable:
                    env["NO_COLOR"] = ""
                subprocess.run([binary], stdout=slave, input=b"test\n", env=env,
                               check=True, timeout=5)
                assert select.select([master], [], [], 1)[0]
                received = os.read(master, 100).strip()
                assert received == (b"test" if disable else b"\x1b[31mtest\x1b[0m")
            finally:
                os.close(slave)
                os.close(master)
    rng = random.Random(48)
    cases = ["".join(rng.choices("中あa🐟ö\u0301한", k=70)) for _ in range(1000)]
    expected = [
        str(
            sum(
                0
                if unicodedata.combining(c)
                else 2
                if unicodedata.east_asian_width(c) in "WF"
                else 1
                for c in s
            )
        )
        for s in cases
    ]
    assert lines(binary, cases) == expected
    start = time.monotonic()
    assert lines(binary, ["界" * 300000]) == ["600000"]
    print(f"Term 1000 widths, 900 KB {(time.monotonic()-start)*1000:.1f} ms")


def metrics(folder):
    binary = build(
        folder,
        "stats",
        """
import "std/io"
import "std/metrics"
fn main() -> Result(unit) {
    let h=metrics.histogram("x",[0.0,5.0,10.0])?
    let g=metrics.gauge("y")?
    let c=metrics.counter("z_total")?
    while let .some(line)=io.read_line() {
        let n=line.to_f64().unwrap()
        h.observe(n)?
        c.add(1.0)?
        g.set(n)?
        assert(metrics.counter(line).is_err())
    }
    print(h.text()+g.text()+c.text())
    .ok
}
""",
    )
    rng = random.Random(24)
    values = [rng.randrange(-5, 16) for _ in range(25000)]
    start = time.monotonic()
    answer = lines(binary, list(map(str, values)))
    samples = [float(s.split()[-1]) for s in answer if s and not s.startswith("#")]
    assert samples == [sum(x <= b for x in values) for b in [0, 5, 10]] + [
        len(values),
        sum(values),
        len(values),
        values[-1],
        len(values),
    ]
    print(f"Metrics 25000 observations {(time.monotonic()-start)*1000:.1f} ms")


def lru(folder):
    from collections import OrderedDict

    binary = build(
        folder,
        "cache",
        """
import "std/io"
import "std/lru"
fn main() -> Result(unit) {
    let cache=lru.new<i64>(lru.Options {entries:75,weight:200})?
    let now=0
    while let .some(line)=io.read_line() {
        let [key,w,t]=line.split(" ") else { return .err(error("input")) }
        let weight=w.to_i64().unwrap()
        if weight==0 { print(cache.get(key,now) ?? -1) }
        else {
            let ttl=t.to_i64().unwrap()
            if cache.put(key,now,weight,.some(now+ttl),now).is_err() { print(-2) }
            else { print(cache.len(now)) }
        }
        now+=1
    }
    .ok
}
""",
    )
    model = OrderedDict()
    rng = random.Random(93)
    data, expected = [], []
    for now in range(30000):
        key, w, ttl = (
            rng.randrange(120),
            rng.choice([0, 0, 1, 2, 3, 5, 7, 201]),
            rng.randrange(500),
        )
        data.append(f"{key} {w} {ttl}")
        if w > 200:
            expected.append("-2")
            continue
        for k in [k for k, v in model.items() if v[2] <= now]:
            del model[k]
        if w:
            model.pop(key, None)
            if ttl:
                model[key] = now, w, now + ttl
            while len(model) > 75 or sum(v[1] for v in model.values()) > 200:
                model.popitem(last=False)
            expected.append(str(len(model)))
        else:
            if key in model:
                model.move_to_end(key)
            expected.append(str(model.get(key, (-1,))[0]))
    start = time.monotonic()
    assert lines(binary, data) == expected
    print(f"LRU 30000 operations {(time.monotonic()-start)*1000:.1f} ms")


def libsc_archive(folder, name):
    import io
    import zipfile
    from unittest.mock import patch
    import tarfile

    rng = random.Random(910)
    binary = build(folder, name, '''
import "std/NAME" as archive
import "std/bytes"
import "std/io"
fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        match archive.read(bytes.from_hex(line)?) {
            .ok(files) => print(bytes.hex(archive.write(files)?))
            .err(_) => print("-")
        }
    }
    .ok
}
'''.replace("NAME", name))
    archives, expected = [], []
    for i in range(40):
        buf = io.BytesIO()
        files = {f"d/{j}é": rng.randbytes(rng.randrange(200)) * rng.randrange(1, 5)
                 for j in range(rng.randrange(1, 6))}
        if name == "zip":
            # Lower the threshold to exercise the ZIP64 directory and extra fields.
            limit = 20 if i % 4 == 3 else zipfile.ZIP64_LIMIT
            with patch.object(zipfile, "ZIP64_LIMIT", limit), zipfile.ZipFile(
                buf, "w", compression=i % 2 * 8
            ) as z:
                z.comment = b"end"
                for key, data in files.items():
                    with z.open(key, "w", force_zip64=i % 3 == 0 or i % 4 == 3) as f:
                        f.write(data)
        else:
            if i % 3 == 1:
                files["a" * 150] = b"long"
            with tarfile.open(fileobj=buf, mode="w:gz" if i % 2 else "w") as t:
                for key, data in files.items():
                    info = tarfile.TarInfo(key)
                    info.size = len(data)
                    info.mtime = 123.5
                    t.addfile(info, io.BytesIO(data))
        archives.append(buf.getvalue())
        expected.append(files)
    broken = [b[:10] for b in archives]
    noise = [rng.randbytes(i) for i in range(300)]
    for i in range(500):
        b = bytearray(rng.choice(archives))
        b[rng.randrange(len(b))] ^= rng.randrange(1, 256)
        noise.append(b)
    results = lines(binary, [b.hex() for b in archives + broken + noise])
    assert results[40:80] == ["-"] * 40 and len(results) == 880
    for i, files in enumerate(expected):
        buf = io.BytesIO(bytes.fromhex(results[i]))
        if name == "zip":
            with zipfile.ZipFile(buf) as z:
                assert {k: z.read(k) for k in z.namelist()} == files
        else:
            with tarfile.open(fileobj=buf) as t:
                assert {m.name: t.extractfile(m).read() for m in t if m.mtime == 123.5} == files
        if i == 0:
            path = Path(folder) / ("sample." + name)
            path.write_bytes(buf.getvalue())
            command = ["unzip", "-tqq", path] if name == "zip" else ["tar", "-tf", path]
            subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
    print(name, "40 round trips, 40 truncated, 800 random or mutated")


def libsc_codec(folder, name):
    import struct
    import json

    binary = build(folder, name, '''
import "std/NAME" as codec
import "std/io"
import "std/json"
import "std/bytes"
fn main() -> Result(unit) {
    while let .some(s)=io.read_line() {
        if let .some(text)=s.strip_prefix("+") {
            print(bytes.hex(codec.encode_value(codec.from_json(json.parse(text)?)?)?))
            continue
        }
        match codec.decode_value(bytes.from_hex(s)?) {
            .ok(v)=>match codec.to_json(v) {
                .ok(j)=>print(json.encode(j))
                .err(_)=>print("="+bytes.hex(codec.encode_value(v)?))
            }
            .err(_)=>print("-")
        }
    }
    .ok
}
'''.replace("NAME", name))
    rng = random.Random(511)
    cbor = name == "cbor"

    def integer(n):
        if cbor:
            x = n if n >= 0 else -1-n
            base = 0 if n >= 0 else 32
            if x < 24:
                return bytes([base+x])
            width = next(w for w in (1, 2, 4, 8) if x < 1 << (8*w))
            return bytes([base+23+width.bit_length()])+x.to_bytes(width, "big")
        if -32 <= n <= 127:
            return bytes([n & 255])
        width = next(w for w in (1, 2, 4, 8) if -(1 << (8*w-1)) <= n < 1 << (8*w))
        code = (0xcf if n < 0 else 0xcb)+width.bit_length()
        return bytes([code])+n.to_bytes(width, "big", signed=n < 0)

    def wire(x):
        if isinstance(x, int):
            return integer(x)
        if isinstance(x, str):
            data = x.encode()
            return bytes([(96 if cbor else 160)+len(data)])+data
        if isinstance(x, float):
            if cbor:
                for code, fmt in [(249, ">e"), (250, ">f")]:
                    try:
                        b = struct.pack(fmt, x)
                    except OverflowError:
                        continue
                    if struct.unpack(fmt, b)[0] == x:
                        return bytes([code])+b
            return bytes([251 if cbor else 203])+struct.pack(">d", x)
        if isinstance(x, list):
            return bytes([(128 if cbor else 144)+len(x)])+b"".join(map(wire, x))
        keys = sorted(x, key=wire)
        return bytes([(160 if cbor else 128)+len(x)])+b"".join(wire(k)+wire(x[k]) for k in keys)

    values = []
    for i in range(300):
        n = 1 << rng.randrange(1, 63)
        values.append({"xyz": [rng.randrange(-n, n), "é"*rng.randrange(10)],
                       "a": rng.choice([1.5, 65536.5, rng.random()])})
    data = [wire(x).hex() for x in values]
    assert lines(binary, ["+"+json.dumps(x, ensure_ascii=False) for x in values]) == data
    assert [json.loads(s) for s in lines(binary, data)] == values
    # Round-trip types that cannot pass through the JSON bridge.
    special = []
    for i in range(100):
        payload = rng.randbytes(3+i%12)
        if cbor:
            special.append(b"\xd8\x64"+bytes([64+len(payload)])+payload)
        else:
            seconds = rng.choice([rng.randrange(2**32), -1-i, 2**33+i])
            ns = rng.randrange(1, 10**9)
            if seconds < 0:
                special.append(b"\xc7\x0c\xff"+struct.pack(">Iq", ns, seconds))
            else:
                special.append(b"\xd7\xff"+struct.pack(">Q", ns << 34 | seconds))
            if len(payload) not in (4, 8):
                special.append(bytes([199, len(payload), i])+payload)
    hex_values = [x.hex() for x in special]
    assert lines(binary, hex_values) == ["="+s for s in hex_values]
    broken = [s[:-2] for s in data]
    noise = [rng.randbytes(i % 200).hex() for i in range(2000)]
    result = lines(binary, broken+noise)
    assert len(result) == 2300 and result[:300] == ["-"]*300
    print(name, "300 each direction,", len(special), "binary round trips, 300 truncated, 2000 random")


def libsa_inputs(rng, alphabet):
    return ["".join(rng.choices(alphabet, k=rng.randrange(100))) for _ in range(2000)]


def libsa_run(binary, values, broken, fuzz, large):
    import json

    data = values + broken + fuzz
    got = lines(binary, [json.dumps(x) for x in data])
    assert len(got) == len(data)
    assert got[len(values):len(values)+len(broken)] == ["!"] * len(broken)
    start = time.monotonic()
    assert lines(binary, [json.dumps(large)])[0] != "!"
    print(f"{binary.name} {len(values)} valid, {len(broken)} broken, {len(fuzz)} fuzz, "
          f"{len(large[-1] if isinstance(large, list) else large)} chars {(time.monotonic()-start)*1000:.1f} ms")
    return got[:len(values)]


def libsa_yaml(folder):
    import json
    import shutil

    if not shutil.which("ruby"):
        return print("SKIP Ruby's YAML unavailable")
    rng = random.Random(711)
    binary = build(folder, "yaml_check", """
import "std/io"
import "std/json"
import "std/yaml"
fn main() -> Result(unit) {
    while let .some(s) = io.read_line() {
        match yaml.parse(json.decode<str>(s)?) {
            .ok(v) => print(yaml.write(v)?)
            .err(_) => print("!")
        }
    }
    .ok
}
""")
    values = [{"name": "foo # " + str(i), "items": [rng.randrange(-100, 100), None,
               rng.choice([True, False]), {"price": rng.random()}]} for i in range(200)]
    def psych(expr, data):
        script = "puts JSON.generate(JSON.parse(STDIN.read).map { |x| " + expr + " })"
        return json.loads(subprocess.check_output(
            ["ruby", "-rjson", "-ryaml", "-e", script], input=json.dumps(data).encode()))
    docs = psych("YAML.dump(x)", values)
    got = libsa_run(binary, docs + list(map(json.dumps, values)),
                    ["[", "{a: b", "*bad", "!custom x", "a: b\na: c", "'bad"],
                    libsa_inputs(rng, "[]{}#-* &!:,>\n'\\\"éab01"), "- [1, 2, true]\n" * 20000)
    assert psych("YAML.safe_load(x)", got) == values * 2


def libsa_xml(folder):
    import xml.etree.ElementTree as et

    rng = random.Random(712)
    binary = build(folder, "xml_check", """
import "std/io"
import "std/json"
import "std/xml"
fn main() -> Result(unit) {
    while let .some(s) = io.read_line() {
        match xml.parse(json.decode<str>(s)?) {
            .ok(v) => print(xml.write(v)?)
            .err(_) => print("!")
        }
    }
    .ok
}
""")
    values = []
    for _ in range(300):
        root = et.Element("{urn:a}doc")
        for i in range(rng.randrange(10)):
            child = et.SubElement(root, "child", {"{urn:b}id": str(i)})
            child.text = "".join(rng.choices("abc&<>'é🌍", k=20))
            child.tail = str(rng.randrange(1000))
        values.append(et.tostring(root, encoding="unicode"))
    got = libsa_run(binary, values, ["<a>", "<a/>x", "<x>&#0;</x>", "<!DOCTYPE a><a/>",
                    "<x a='</'/>", "<a></b>", "<x><!-----></x>"],
                    libsa_inputs(rng, "<>&!?/[]-: abc=01'é🌍"), "<a>" + "<x n='2'/>"*30000 + "</a>")
    for x, y in zip(values, got):
        assert et.tostring(et.fromstring(x)) == et.tostring(et.fromstring(y))


def libsa_mail(folder):
    import email
    import email.policy
    import json

    binary = build(folder, "mail_check", """
import "std/env"
import "std/io"
import "std/json"
import "std/mail"
import "std/bytes"
fn main() -> Result(unit) {
    while let .some(line)=io.read_line() {
        let s=json.decode<str>(line)?
        let m=mail.Message {
            from:"a@example.org",to:["b@example.org"],subject:if s.len()>4097 {"large"}else{s},text:".dot"+s,
            html:.some("<p>"+s+"</p>"),
            attachments:[mail.Attachment {name:"café.txt",data:s.bytes()}]
        }
        if let .some(port)=env.args().first() {
            mail.send(mail.Options {host:"127.0.0.1",port:port.to_i64() ?? 0},m)?
        }else{
            match mail.compose(m) {
                .ok(data)=>print(bytes.base64(data.bytes()))
                .err(_)=>print("!")
            }
        }
    }
    .ok
}
""")
    import base64

    def check(data, s):
        msg = email.message_from_bytes(data, policy=email.policy.default)
        assert str(msg["Subject"]) == s
        assert msg.get_body(("plain",)).get_content() == ".dot" + s
        assert msg.get_body(("html",)).get_content() == "<p>" + s + "</p>"
        attachment, = msg.iter_attachments()
        assert attachment.get_filename() == "café.txt"
        assert attachment.get_payload(decode=True) == s.encode()

    rng = random.Random(713)
    values = libsa_inputs(rng, "abc=. é🌍<>")[:150]
    got = libsa_run(binary, values, ["x\nBcc: y", "a\rb", "\0", "x"*4097],
                    libsa_inputs(rng, "a\r\n.\x00xé"), "a"*250000)
    for line, s in zip(got, values):
        check(base64.b64decode(line), s)
    with socket.create_server(("127.0.0.1", 0)) as listener:
        listener.settimeout(5)
        with subprocess.Popen([binary, str(listener.getsockname()[1])], stdin=subprocess.PIPE) as proc:
            proc.stdin.write(b'"test"\n')
            proc.stdin.close()
            conn, _ = listener.accept()
            conn.settimeout(5)
            with conn, conn.makefile("rwb", buffering=0) as f:
                f.write(b"220 ready\r\n")
                for command, response in [
                    (b"EHLO localhost", b"250-hello\r\n250 OK"),
                    (b"MAIL FROM:<a@example.org>", b"250 OK"),
                    (b"RCPT TO:<b@example.org>", b"250 OK"),
                    (b"DATA", b"354 send"),
                ]:
                    assert f.readline() == command + b"\r\n"
                    f.write(response + b"\r\n")
                data = bytearray()
                while (line := f.readline()) != b".\r\n":
                    assert line
                    data.extend(line[1:] if line.startswith(b"..") else line)
                f.write(b"250 queued\r\n")
                assert f.readline() == b"QUIT\r\n"
                f.write(b"221 bye\r\n")
                check(data, "test")
            assert proc.wait(timeout=5) == 0


def libsa_cron(folder):
    from datetime import datetime
    from zoneinfo import ZoneInfo

    binary = build(folder, "cron_check", """
import "std/time"
import "std/cron"
import "std/io"
fn main() -> Result(unit) {
    let zone=time.Zone.load("America/Denver")?
    while let .some(s)=io.read_line() {
        let [a,b]=s.split("|") else {print("!")
        continue}
        match cron.parse(b) {
            .ok(c)=>print(c.next(a.to_i64() ?? 0,zone) ?? -1)
            .err(_)=>print("!")
        }
    }
    .ok
}
""")
    rng = random.Random(714)
    zone = ZoneInfo("America/Denver")
    data, expected = [], []
    for i in range(400):
        start = rng.choice([1710057600, 1730617200, 1700000000]) + rng.randrange(-86400, 86400)
        minute, hour, step = rng.randrange(60), rng.randrange(24), rng.randrange(1, 21)
        days = sorted(rng.sample(range(7), 4))
        spec = f"{minute}/" + str(step) + f" {hour} * * " + ",".join(map(str, days))
        data.append(f"{start}|{spec}")
        t = start - start % 60 + 60
        while True:
            d = datetime.fromtimestamp(t, zone)
            if d.minute in range(minute, 60, step) and d.hour == hour and d.isoweekday() % 7 in days:
                break
            t += 60
        expected.append(str(t))
    broken = ["0|" + x for x in ["@bad", "* *", "60 * * * *", "* * * * 9", "*/0 * * * *"]]
    fuzz = ["0|" + x for x in libsa_inputs(rng, "0123456789*/,-   aé")]
    assert lines(binary, data + broken + fuzz)[:len(data)+len(broken)] == expected + ["!"]*len(broken)
    start = time.monotonic()
    assert lines(binary, data*50) == expected*50
    print(f"cron 400 valid, 5 broken, 2000 fuzz, 20000 searches {(time.monotonic()-start)*1000:.1f} ms")


def libsa_glob(folder):
    import fnmatch
    import functools
    import json

    binary = build(folder, "glob_check", """
import "std/io"
import "std/env"
import "std/json"
import "std/glob"
fn main() -> Result(unit) {
    if let .some(root)=env.args().first() {
        print(json.encode(glob.walk(root,"**/*.{sq,zig}")?))
        return .ok
    }
    while let .some(s)=io.read_line() {
        let [pat,path]=json.decode<Vec(str)>(s)? else {return .err(error("bad test"))}
        match glob.compile(pat) {
            .ok(p)=>print(p.matches(path))
            .err(_)=>print("!")
        }
    }
    .ok
}
""")

    def reference(pattern, path):
        parts = path.split("/")
        tokens = pattern.split("/")

        @functools.cache
        def match(i, j):
            if i == len(tokens):
                return j == len(parts)
            if tokens[i] == "**":
                return match(i+1, j) or (j < len(parts) and match(i, j+1))
            if j == len(parts):
                return False
            options = tokens[i].strip("{}").split(",")
            return any(fnmatch.fnmatchcase(parts[j], x) for x in options) and match(i+1, j+1)
        return match(0, 0)

    rng = random.Random(715)
    tokens = ["**", "*", "a*", "b?", "[a-z]", "[!a]", "{a,b}", "?", "a", "b"]
    values = []
    for _ in range(3000):
        pat = "/".join(rng.choices(tokens, k=rng.randrange(1, 7)))
        if pat.endswith("/**"):
            pat += "/*"
        path = "/".join(rng.choices(["a", "b", "ab", ".c", "é"], k=rng.randrange(1, 6)))
        values.append([pat, path])
    broken = [[s, "a"] for s in ["[", "[b-a]", "{a", "{a}", "}", "x"*4097]]
    fuzz = [[s, "a/b"] for s in libsa_inputs(rng, "*?[]{},/-!abcé")]
    got = libsa_run(binary, values, broken, fuzz, ["**/a", "x/"*150000+"a"])
    for (pat, path), actual in zip(values, got):
        assert actual == str(reference(pat, path)).lower(), (pat, path, actual)
    with tempfile.TemporaryDirectory(dir=folder) as root:
        (Path(root)/"src").mkdir()
        for name in ["src/a.sq", "b.zig", "x", "src/a.txt"]:
            (Path(root)/name).touch()
        assert json.loads(subprocess.check_output([binary, root])) == ["b.zig", "src/a.sq"]


if __name__ == "__main__":
    Path("tmp").mkdir(exist_ok=True)
    os.environ["PATH"] = (
        str(Path("zig-out/bin").resolve()) + os.pathsep + os.environ["PATH"]
    )
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        redis(folder)
        markdown(folder)
        jwt(folder)
        uuid(folder)
        semver(folder)
        decimal(folder)
        diff(folder)
        png(folder)
        term(folder)
        metrics(folder)
        lru(folder)
        libsc_archive(folder, "zip")
        libsc_archive(folder, "tar")
        libsc_codec(folder, "cbor")
        libsc_codec(folder, "msgpack")
        libsa_yaml(folder)
        libsa_xml(folder)
        libsa_mail(folder)
        libsa_cron(folder)
        libsa_glob(folder)
