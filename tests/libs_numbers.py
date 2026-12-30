"""Differential checks against Python. Run after zig build."""
import json
import sys
import base64
from fractions import Fraction
import statistics
import struct
import ipaddress
import math
from pathlib import Path
import random
import subprocess
import tempfile
import time

from libs import build


def check(folder, name, body, cases, imports=""):
    source = f"""import "std/io"
import "std/{name}"
{imports}
fn main() !io !alloc -> Result(unit) {{
    while let .some(line) = io.read_line() {{
        {body}
    }}
    .ok
}}
"""
    exe = build(folder, name, source)
    for batch in (cases[:-1], cases[-1:]):
        data = "".join(line + "\n" for line, _ in batch)
        start = time.perf_counter()
        output = subprocess.check_output([exe], input=data, text=True).splitlines()
        elapsed = time.perf_counter() - start
        assert len(output) == len(batch), (name, len(output), len(batch))
        for actual, (line, expected) in zip(output, batch):
            if name == "graph":
                distance, vertices = actual.split(" ", 1)
                path = json.loads(vertices)
                n, *edges = map(int, line.split())
                weights = {}
                for u, v, w in zip(edges[::3], edges[1::3], edges[2::3]):
                    weights[u, v] = min(w, weights.get((u, v), w))
                assert path[0] == 0 and path[-1] == n - 1
                assert sum(weights[e] for e in zip(path, path[1:])) == int(distance) == expected
                continue
            if isinstance(expected, tuple):
                got = list(map(float, actual.split()))
                if name == "sketch":
                    assert expected[0] <= got[0] <= expected[0] + 140
                    assert abs(got[1] - expected[1]) < 10 and abs(got[2] - expected[2]) < 5
                    continue
                assert len(got) == len(expected) and all(
                    math.isclose(x, y, abs_tol=1e-8) for x, y in zip(got, expected)
                ), (line[:80], got, expected)
                continue
            assert actual == str(expected), (name, line[:100], actual[:100], str(expected)[:100])
    print(f"{name}: {len(cases)} passed, last ({len(data)} bytes) {elapsed:.3f}s")


def float_bits(n):
    try:
        value = float(n)
    except OverflowError:
        value = -math.inf if n < 0 else math.inf
    return int.from_bytes(struct.pack(">d", value), "big")


def main(folder):
    rng = random.Random(42)
    lists = [[rng.randrange(-100, 101) for _ in range(rng.randrange(100))] for _ in range(300)]
    lists.append(list(range(100000, 0, -1)))
    parse = "let xs = line.words().map(|s| s.to_i64() ?? 0)\n"
    cases = []
    for xs in lists:
        n = rng.randrange(-5, 110)
        cases.append((" ".join(map(str, [n] + xs)), sorted(xs)[: max(n, 0)]))
    check(folder, "heap", parse + "print(heap.smallest(xs[1..], xs[0]))", cases)

    check(folder, "heap", parse + """
        let h = heap.Heap.from(xs)
        let out: Vec(i64) = []
        while !h.is_empty() { out.push(h.pop() ?? -1) }
        print(out)""", [(" ".join(map(str, xs)), sorted(xs)) for xs in lists])

    cases = []
    for xs in lists:
        keys = set()
        for x in xs:
            if x >= 0:
                keys.add(x)
            else:
                keys.discard(-x)
        before = max((x for x in keys if x < 50), default=-1)
        cases.append((" ".join(map(str, xs)), f"{len(keys)} {before} {sorted(keys)}"))
    check(
        folder,
        "ordered",
        parse
        + """
        let s = ordered.set<i64>()
        let m = ordered.map<i64,i64>()
        for x in xs {
            if x >= 0 {
                s.insert(x)
                m.insert(x,x)
            } else {
                s.remove(-x)
                let had = m.contains(-x)
                assert_eq(m.remove(-x) ?? -1, if had { -x } else { -1 })
            }
        }
        assert_eq(m.len(),s.len())
        assert_eq(m.is_empty(),s.is_empty())
        assert_eq(m.before(50),s.before(50))
        assert_eq(m.values(),s.items())
        assert_eq(m.entries().map(|e| e.key),s.items())
        print("${s.len()} ${s.before(50) ?? -1} ${m.values()}")""",
        cases,
    )
    cases = []
    for xs in lists:
        nums = [x % 2**32 for x in xs]
        a, b = set(nums[::2]), set(nums[1::2])
        cases.append((" ".join(map(str, nums)), [sorted(s) for s in (a & b, a | b, a ^ b, a - b)]))
    check(
        folder,
        "bits",
        parse
        + """
        let a = bits.new()
        let b = bits.new()
        for i, x in xs {
            if i%2 == 0 { a.insert(x.to_u32()) } else { b.insert(x.to_u32()) }
        }
        print([a.intersection(b).items(), a.union(b).items(), a.xor(b).items(), a.minus(b).items()])""",
        cases,
    )
    if hasattr(sys, "set_int_max_str_digits"):
        sys.set_int_max_str_digits(0)
    integers = [0, -(2**63), 2**63-1, 2**63, -(2**63)-1, 2**1024-2**970-1, 2**1024-2**970]
    borders = [2**k + delta for word in (32, 64, 96, 128, 256, 512, 1024, 2048, 4096)
               for k in range(word - 1, word + 2) for delta in (-1, 0, 1)]
    integers += borders + [-a for a in borders]
    integers += [rng.getrandbits(k) for k in range(10, 1200, 7)]
    check(folder, "bigint", """
        let a = bigint.parse(line)?
        let n = a.to_i64() ?? 0
        print("${bigint.from(n)} ${a.to_f64().to_bits()} ${a.is_even()} ${a.abs().sqrt()}")""",
        [(str(a), f"{a if -2**63 <= a < 2**63 else 0} {float_bits(a)} {str(a%2 == 0).lower()} {math.isqrt(abs(a))}")
         for a in integers])
    cases = [(s + " 1", "bad") for s in ("+", "-", "1.0", "x", "2_1", "９")]
    cases.extend((rng.randbytes(20).hex() + "! 1", "bad") for _ in range(50))
    v = 2**95 + 1
    pairs = [((v << 32) + v - 1, v)]  # Algorithm D add-back
    for a in borders:
        pairs.extend([(a, 2**32 - 1), (-a, a + 1), (a*a - 1, -a), (a, 2**33 + 1)])
    for digits in [rng.randint(1, 150) for _ in range(300)] + [600, 1200, 4000, 10000]:
        a = rng.randrange(10 ** (digits - 1), 10**digits) * rng.choice([-1, 1])
        b = rng.randrange(1, 10 ** rng.randint(1, digits)) * rng.choice([-1, 1])
        if digits >= 600 and digits != 4000:
            b = -rng.randrange(10 ** (digits - 1), 10**digits)
        pairs.append((a, b))
    for a, b in pairs:
        q = abs(a) // abs(b) * (-1 if a * b < 0 else 1)
        values = [a + b, a - b, a * b, q, a - q * b, format(a, "x"), a << 17]
        if len(str(a)) <= 151:
            values.extend([math.gcd(a, b), pow(a, 37, abs(b)), a**3])
        cases.append((f"{a} {b:x}", " ".join(map(str, values))))
    check(
        folder,
        "bigint",
        """
        let p = line.words()
        let .ok(a) = bigint.parse(p[0]) else {
            print("bad")
            continue
        }
        let b = bigint.from_hex(p[1])?
        let d = a.divmod(b)?
        let out = "${a.add(b)} ${a.sub(b)} ${a.mul(b)} ${d.q} ${d.r} ${a.hex()?} ${a.shift(17)?}"
        if p[0].len() <= 151 {
            let e = bigint.parse("37")?
            out += " ${a.gcd(b)} ${a.pow_mod(e,b.abs())?} ${a.pow(3)?}"
        }
        print(out)""",
        cases,
    )
    ratios = [Fraction(n, 2**1075) for n in (-3, -1, 0, 1, 3, 5)]
    ratios += [Fraction(2**53+n, 2**53) for n in (1, 3)]
    ratios += [Fraction(a) for a in integers]
    ratios += [Fraction(rng.getrandbits(k), 2**1200+1) for k in range(50, 2300, 13)]
    check(folder, "rational", """
        let a = rational.parse(line)?
        print(a.mul(rational.from(-1)).to_f64().to_bits())""",
        [(str(a), float_bits(-a)) for a in ratios])
    cases = [("1/0 1", "bad"), ("1/1/1 1", "bad")]
    for n in [10] * 200 + [500]:
        a, b = (Fraction(rng.randrange(-(10**n), 10**n), rng.randrange(1, 10**n)) for _ in range(2))
        b = b or Fraction(1)
        cases.append((f"{a} {b}", f"{a+b} {a-b} {a*b} {a/b}"))
    check(
        folder,
        "rational",
        """
        let p = line.words()
        let .ok(a) = rational.parse(p[0]) else {
            print("bad")
            continue
        }
        let b = rational.parse(p[1])?
        print("${a.add(b)} ${a.sub(b)} ${a.mul(b)} ${a.div(b)?}")""",
        cases,
    )
    cases = []
    for _ in range(200):
        a, b, c, d = [rng.randrange(1, 100) for _ in range(4)]
        x, y, z = a * a + 1, a * b, b * b + 1
        det = x * z - y * y
        u, v = Fraction(z * c - y * d, det), Fraction(x * d - y * c, det)
        cases.append((f"{x} {y} {z} {c} {d}", (det, u, v, u, v, y, Fraction(z, det), 3*y, x/math.hypot(x,y), math.cos(c))))
    cases.append(("bench", (1,)))
    check(
        folder,
        "linear",
        """
        if line == "bench" {
            let tall = linear.matrix([[1.0,0.0],[1.0,1.0],[1.0,2.0]])?
            let fit = tall.least_squares(linear.matrix([[1.0],[3.0],[6.0]])?)?.rows()
            assert((fit[1][0]-2.5).abs()<1e-10)
            if let .ok(_) = linear.matrix([[1.0],[1.0,2.0]]) { assert(false) }
            let m = linear.identity(200)?
            print(m.mul(m)?.det()?)
            continue
        }
        let x = line.words().map(|s| s.to_f64() ?? 0.0)
        let m = linear.matrix([[x[0],x[1]],[x[1],x[2]]])?
        let b = linear.matrix([[x[3]],[x[4]]])?
        let a = m.solve(b)?.rows()
        let q = m.least_squares(b)?.rows()
        let l = m.cholesky()?
        let r = l.mul(l.transpose())?.rows()
        let sum = m.scale(3.0)?.add(m)?.sub(m)?
        let v = linear.V2{x:x[0],y:x[1]}
        let unit = v.sub(v.scale(0.0)).normalize() ?? v
        let axis = linear.V3{x:0.0,y:0.0,z:2.0}
        let point = linear.V3{x:1.0,y:0.0,z:0.0}
        let turn = linear.Quat.about(axis,x[3])?.rotate(point)?
        print("${m.det()?} ${a[0][0]} ${a[1][0]} ${q[0][0]} ${q[1][0]} ${r[1][0]} ${m.inverse()?.rows()[0][0]} ${sum.get(0,1) ?? -1.0} ${unit.x} ${turn.x}")""",
        cases,
    )
    cases = []
    for xs in lists:
        if len(set(xs)) < 2:
            continue
        ys = [3 * x + 1 for x in xs]
        cases.append(
            (
                " ".join(map(str, xs)),
                (
                    statistics.mean(xs),
                    statistics.variance(xs),
                    statistics.median(xs), statistics.stdev(xs), min(xs), max(xs),
                    statistics.correlation(xs, ys),
                    3,
                    1,
                ),
            )
        )
    check(
        folder,
        "stats",
        """
        let a = line.words().map(|s| s.to_f64() ?? 0.0)
        if let .ok(_) = stats.quantile(a,-1.0) { assert(false) }
        let r = stats.paired(a,a.map(|x| 3.0*x+1.0))?
        let fit = r.regression()?
        print("${stats.mean(a)?} ${stats.variance(a)?} ${stats.median(a)?} ${stats.stddev(a)?} ${stats.min_max(a)?.min} ${stats.min_max(a)?.max} ${r.correlation()?} ${fit.slope} ${fit.intercept}")""",
        cases,
    )
    cases = []
    for n in [6] * 150 + [30000]:
        edges = [(i, i + 1, 1) for i in range(n - 1)]
        distance = n - 1
        if n == 6:
            edges.extend((rng.randrange(n), rng.randrange(n), rng.randrange(20)) for _ in range(20))
            costs = [[0 if i == j else 999 for j in range(n)] for i in range(n)]
            for i, j, w in edges:
                costs[i][j] = min(costs[i][j], w)
            for k in range(n):
                for row in costs:
                    for j in range(n):
                        row[j] = min(row[j], row[k] + costs[k][j])
            distance = costs[0][-1]
        cases.append((str(n) + " " + " ".join(str(x) for e in edges for x in e), distance))
    check(
        folder,
        "graph",
        parse
        + """
        let n = xs[0]
        let g = graph.new(n,true)?
        let i = 1
        while i < xs.len() {
            g.add(xs[i],xs[i+1],xs[i+2])?
            i += 3
        }
        if let .ok(_) = g.add(-1,n,0) { assert(false) }
        let paths = g.dijkstra(0)?
        let d = paths.distance
        assert_eq(d,g.bellman_ford(0)?.distance)
        let .some(route) = g.astar(0,n-1,Vec.filled(n,0))? else { return .err(error("no route")) }
        assert_eq(paths.to(n-1),.some(route.path))
        assert_eq(d[n-1],.some(route.distance))
        assert_eq(route.path.first(),.some(0))
        assert_eq(route.path.last(),.some(n-1))
        print("${route.distance} ${route.path}")""",
        cases,
    )
    words = ["z", "a", "apple", "α", "á", "ant", "🍏"]
    cases = []
    for _ in range(50):
        names = rng.choices(words, k=20)
        left = sorted(set(names) - {names[0]})
        cases.append((" ".join(names), f"{len(left)} {' '.join(left)}"))
    check(folder, "trie", """
        let t = trie.new<str>()
        let names = line.words()
        for word in names { t.insert(word,word) }
        assert_eq(t.remove(names[0]),.some(names[0]))
        assert_eq(t.get(names[0]),.none)
        let left = t.with_prefix("").map(|e| e.key).join(" ")
        print("${t.len()} ${left}")""", cases)
    cases = [(s, "bad") for s in [":::", "1::2::", "01.0.0.0", "256.0.0.0", "::/129", "x"]]
    for width in [32, 128] * 100 + [128]:
        ip = (ipaddress.IPv4Address if width == 32 else ipaddress.IPv6Address)(rng.getrandbits(width))
        networks = [ipaddress.ip_network(f"{ip}/{rng.randrange(width+1)}", strict=False) for _ in range(8)]
        if len(cases) == 206:
            networks.extend(
                ipaddress.ip_network((rng.getrandbits(128), 64), strict=False) for _ in range(5000)
            )
        rng.shuffle(networks)
        best = max((net.prefixlen, i) for i, net in enumerate(networks) if ip in net)
        cases.append((" ".join(map(str, [ip] + networks)), best[1]))
    check(
        folder,
        "trie",
        """
        let p = line.words()
        let routes = trie.routes<i64>()
        for i,s in p[1..] { routes.insert(s,i)? }
        match routes.lookup(p[0]) {
            .ok(x) => print(x ?? -1)
            .err(_) => print("bad")
        }""",
        cases,
    )
    cases = []
    for n in [rng.randrange(1, 70) for _ in range(60)] + [100000]:
        xs = [rng.randrange(100) for _ in range(n)]
        cases.append((" ".join(map(str, xs)), (xs.count(0), len(set(xs)), sorted(xs)[(n - 1) // 2])))
    check(
        folder,
        "sketch",
        parse
        + """
        let bloom = sketch.Bloom.new(100,0.01)?
        let counts = sketch.Counts.new(0)
        let distinct = sketch.Distinct.new(0)
        let sample = sketch.Sample.new(123)
        for x in xs {
            bloom.add(sketch.key("${x}"))
            counts.add(x)?
            distinct.add(x)
            sample.add(x)?
        }
        let seen = sketch.Bloom.load(bloom.save())?
        for x in xs { assert(seen.contains(sketch.key("${x}"))) }
        let a = sketch.Sample.load(sample.save())?
        let c = sketch.Counts.load(counts.save())?
        let d = sketch.Distinct.load(distinct.save())?
        assert_eq(a.items().len(),min(xs.len(),2048))
        print("${c.frequency(0)} ${d.estimate()} ${a.quantile(0.5) ?? -1}")""",
        cases,
    )

    def fnv(text):
        h = 14695981039346656037
        for byte in text.encode():
            h = ((h ^ byte) * 1099511628211) % 2**64
        return h if h < 2**63 else h - 2**64

    check(folder, "sketch", "print(sketch.key(line))", [(s, fnv(s)) for s in words + [""]])

    def edits(a, b, swaps):
        seen = {a}
        queue = [(a, 0)]
        for s, d in queue:
            if s == b:
                return d
            for i in range(len(s) + 1):
                options = [s[:i] + s[i + 1 :]]
                for c in "ab":
                    options.extend([s[:i] + c + s[i:], s[:i] + c + s[i + 1 :]])
                if swaps:
                    options.append(s[:i] + s[i : i + 2][::-1] + s[i + 2 :])
                for t in options:
                    if t not in seen and len(t) <= 6:
                        seen.add(t)
                        queue.append((t, d + 1))

    cases = []
    for _ in range(150):
        a, b = ("".join(rng.choices("ab", k=rng.randrange(6))) for _ in range(2))
        cases.append((a + "/" + b, f"{edits(a,b,False)} {edits(a,b,True)}"))
    cases.append(("ab" * 500 + "/" + "ba" * 500, "2 2"))
    check(
        folder,
        "fuzzy",
        """
        let p = line.split("/")
        print("${fuzzy.levenshtein(p[0],p[1])} ${fuzzy.damerau(p[0],p[1])?}")""",
        cases,
    )
    alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

    def b58(data):
        out = ""
        n = int.from_bytes(data, "big")
        while n:
            n, r = divmod(n, 58)
            out = alphabet[r] + out
        return "1" * (len(data) - len(data.lstrip(b"\0"))) + out

    cases = []
    for _ in range(100):
        garbage = rng.randbytes(12).hex() + ":"
        cases.append(("invalid," + garbage, "bad"))
    for size in list(range(201)) + [4096]:
        data = rng.randbytes(size)
        enc = [base64.b32encode(data).decode(), b58(data), base64.b85encode(data).decode()]
        cases.append((",".join([data.hex()] + enc), ",".join(enc)))
    check(
        folder,
        "base",
        """
        let p = line.split(",")
        if p[0] == "invalid" {
            if let .ok(_) = base.from_base32(p[1]) { assert(false) }
            if let .ok(_) = base.from_base58(p[1]) { assert(false) }
            if let .ok(_) = base.from_base85(p[1]) { assert(false) }
            if let .ok(_) = base.from_crockford(p[1]) { assert(false) }
            print("bad")
            continue
        }
        let data = bytes.from_hex(p[0])?
        assert_eq(base.from_base32(p[1])?,data)
        assert_eq(base.from_base58(p[2])?,data)
        assert_eq(base.from_base85(p[3])?,data)
        print("${base.base32(data)},${base.base58(data)?},${base.base85(data)}")""",
        cases,
        'import "std/bytes"',
    )


if __name__ == "__main__":
    Path("tmp").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        main(folder)
