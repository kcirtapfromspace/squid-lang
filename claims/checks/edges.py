"""The second half of `loud`: every number type with every operator at its limits, and every way to reach into something that is not there.

One program is written here. Each case is a function with one operation in it, which is called twice: just inside of the limit, where it has to give the
right answer, and just outside, where it has to stop, at its line and column and with its message. The program runs as tests, which is the way of
`squidc run` too, and optimised, as `squidc build` makes it, twice: with numbers that the C compiler sees, from which it must not draw the wrong conclusion, and with numbers picked
by the command line, which it cannot know. Each right twin has to work in every one of these ways, or to stop outside of the limit would say nothing."""
import concurrent.futures as cf, json, os, re, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

BITS = {f"{k}{n}": n for k in "iu" for n in (8, 16, 32, 64)}
BIG, ZERO, FAR = "trap: integer overflow", "trap: division by zero", "trap: shift out of range"


def edges():
    """name, parameters, the line, its answer, arguments inside, what comes out, arguments outside, message. All arguments are texts of Squid."""
    for t, n in BITS.items():
        signed = t[0] == "i"
        low, high = (-(1 << n - 1), (1 << n - 1) - 1) if signed else (0, (1 << n) - 1)
        two, one = f"a: {t}, b: {t}", f"a: {t}"
        ops = [("+", high - 1, 1, high, high, 1, BIG), ("-", low + 1, 1, low, low, 1, BIG), ("*", high // 2, 2, high // 2 * 2, high // 2 + 1, 2, BIG),
               ("/", high, 1, high, high, 0, ZERO), ("%", high, 2, 1, high, 0, ZERO)]
        if signed: ops += [("+", low + 1, -1, low, low, -1, BIG), ("-", high - 1, -1, high, high, -1, BIG), ("*", low + 1, -1, high, low, -1, BIG), ("/", low + 1, -1, high, low, -1, BIG)]
        for op, a, b, r, x, y, why in ops:
            yield f"{t}: {x} {op} {y}", two, f"a {op} b", t, (a, b), r, (x, y), why
            yield f"{t}: {op}= from {x} with {y}", two, f"a {op}= b", t, (a, b), r, (x, y), why
        if signed: yield f"{t}: -({low})", one, "-a", t, (high,), -high, (low,), BIG
        for op, a, r in (("<<", 1, (low if signed else 1 << n - 1)), (">>", high, 0 if signed else 1)):
            # The last bit of a signed number is its sign, so 1 << n - 1 is too big already.
            inside, out = (n - 2, 1 << n - 2) if signed and op == "<<" else (n - 1, r)
            yield f"{t}: {a} {op} {n}", f"a: {t}, b: i64", f"a {op} b", t, (a, inside), out, (a, n), FAR
            yield f"{t}: {a} {op} -1", f"a: {t}, b: i64", f"a {op} b", t, (a, inside), out, (a, -1), FAR
        if signed: yield f"{t}: 1 << {n - 1}", f"a: {t}, b: i64", "a << b", t, (1, n - 2), 1 << n - 2, (1, n - 1), BIG
        # Into this type, from each that has more on either side.
        fits = f"trap: the number does not fit in `{t}`"
        for s, m in BITS.items():
            least, most = (-(1 << m - 1), (1 << m - 1) - 1) if s[0] == "i" else (0, (1 << m) - 1)
            if most > high: yield f"{s} {high + 1} to {t}", f"a: {s}", f"a.to_{t}()", t, (high,), high, (high + 1,), fits
            if least < low: yield f"{s} {low - 1} to {t}", f"a: {s}", f"a.to_{t}()", t, (low,), low, (low - 1,), fits
        # A f64 holds 53 bits. 2 to the power of 63 is the first that does not fit, and the one before it is 1024 less.
        inside = high if n < 64 else (1 << (n - 1 if signed else n)) - (1024 if signed else 2048)
        yield f"f64 {high + 1} to {t}", "a: f64", f"a.to_{t}()", t, (f"{inside}.0",), inside, (f"{high + 1}.0",), fits
        yield f"f64 {low - (1 if n < 64 else 2048)} to {t}", "a: f64", f"a.to_{t}()", t, (f"{low}.0",), low, (f"{low - (1 if n < 64 else 2048)}.0",), fits
        yield f"f64 not a number to {t}", "a: f64, b: f64", f"(a / b).to_{t}()", t, ("6.0", "2.0"), 3, ("0.0", "0.0"), fits
    gone = lambda i, n: f"trap: index {i} is out of range; the length is {n}"
    part = lambda a, b, n: f"trap: the slice {a}..{b} is out of range; the length is {n}"
    lists = (("Vec(i64)", "[7, 8, 9]"), ("[i64; 3]", "[7, 8, 9]"))
    for t, xs in lists:
        for i in (3, -1, 1 << 40):
            yield f"{t}: read at {i}", f"xs: {t}, i: i64", "xs[i]", "i64", (xs, 2), 9, (xs, i), gone(i, 3)
            yield f"{t}: write at {i}", f"mut xs: {t}, i: i64", "xs[i] = 1", "xs[2]", (xs, 2), 1, (xs, i), gone(i, 3)
            yield f"{t}: add at {i}", f"mut xs: {t}, i: i64", "xs[i] += 1", "xs[2]", (xs, 2), 10, (xs, i), gone(i, 3)
    yield "Vec: a list of none", "xs: Vec(i64), i: i64", "xs[i]", "i64", ("[7]", 0), 7, ("[]", 0), gone(0, 0)
    yield "Vec: too big in an element", "mut xs: Vec(u8), b: u8", "xs[0] += b", "xs[0]", ("[250]", 5), 255, ("[250]", 6), BIG
    yield "Vec of Vec: the outer", "xs: Vec(Vec(i64)), i: i64, j: i64", "xs[i][j]", "i64", ("[[1, 2], [3]]", 0, 1), 2, ("[[1, 2], [3]]", 2, 0), gone(2, 2)
    yield "Vec of Vec: the inner", "xs: Vec(Vec(i64)), i: i64, j: i64", "xs[i][j]", "i64", ("[[1, 2], [3]]", 0, 1), 2, ("[[1, 2], [3]]", 1, 1), gone(1, 1)
    yield "a field in a list", "mut xs: Vec(Point), i: i64", "xs[i].x = 5", "xs[1].x", ("[Point { x: 1 }, Point { x: 2 }]", 1), 5, ("[Point { x: 1 }, Point { x: 2 }]", 2), gone(2, 2)
    yield "a list in a struct", "b: Bag, i: i64", "b.xs[i]", "i64", ("Bag { xs: [4, 5] }", 1), 5, ("Bag { xs: [4, 5] }", 2), gone(2, 2)
    for a, b in ((0, 4), (-1, 2), (3, 2), (4, 4)):
        yield f"Vec: {a}..{b}", "xs: Vec(i64), a: i64, b: i64", "xs[a..b]", "Vec(i64)", ("[7, 8, 9]", 1, 3), "[8, 9]", ("[7, 8, 9]", a, b), part(a, b, 3)
        yield f"str: {a}..{b}", "s: str, a: i64, b: i64", "s[a..b]", "str", ('"abc"', 1, 3), '"bc"', ('"abc"', a, b), part(a, b, 3)
    for a, b in ((0, 1), (1, 2)): yield f"str: {a}..{b} in é", "s: str, a: i64, b: i64", "s[a..b]", "str", ('"é"', 0, 2), '"é"', ('"é"', a, b), "trap: the slice cuts a character in two"
    for i in (3, -1): yield f"str: byte {i}", "s: str, i: i64", "s.byte(i)", "u8", ('"abc"', 2), 99, ('"abc"', i), gone(i, 3)
    yield "HashMap: a key that is not there", "m: HashMap(str, i64), k: str", "m[k]", "i64", ("map_of_a()", '"a"'), 1, ("map_of_a()", '"b"'), 'trap: the key is not in the map: "b"'
    yield "HashMap: add to a key that is not there", "mut m: HashMap(str, i64), k: str", "m[k] += 1", 'm["a"]', ("map_of_a()", '"a"'), 2, ("map_of_a()", '"b"'), 'trap: the key is not in the map: "b"'
    yield "Option: unwrap", "o: Option(i64)", "o.unwrap()", "i64", (".some(1)",), 1, (".none",), "panic: `unwrap` on `.none`"
    yield "Result: unwrap", "o: Result(i64, str)", "o.unwrap()", "i64", (".ok(1)",), 1, ('.err("no")',), "panic: `unwrap` on an error: no"


# The same mistake somewhere else. `@` is where it has to stop, EXPR what is tried, KIND its type, NONE something of that type.
PLACES = {
    "in a loop": ["let last: KIND = NONE", "for _ in 0..2 { last = @EXPR }", "last"],
    "in a closure": ["let f = || @EXPR", "f()"],
    "in a closure for a list": ["let all = [1, 2].map(|_| @EXPR)", "all[1]"],
    "in a text": ['let text = "<${@EXPR}>"', "assert(text.len() > 1)", "EXPR"],
    "in a condition": ["if @EXPR == NONE { return NONE }", "EXPR"],
    "in a match": ["match @EXPR { x => x }"],
    "as an argument": ["same(@EXPR)"],
    "in a list": ["let all: Vec(KIND) = [NONE, @EXPR]", "all[1]"],
    "in an Option": ["let o: Option(KIND) = .some(@EXPR)", "o ?? NONE"],
    "after &&": ["let yes = NONE == NONE && @EXPR != NONE", "assert(yes)", "EXPR"],
}


def more():
    """name, parameters, type, body, arguments inside, answer, arguments outside, message"""
    gone = lambda i, n: f"trap: index {i} is out of range; the length is {n}"
    part = lambda a, b, n: f"trap: the slice {a}..{b} is out of range; the length is {n}"
    xs, rows, bag = "[7, 8, 9]", "[[1, 2], [3]]", "Bag { xs: [4, 5] }"
    ops = (("xs[i]", "xs: Vec(i64), i: i64", "i64", (xs, 2), 9, (xs, 3), gone(3, 3)), ("a + b", "a: i64, b: i64", "i64", (1, 2), 3, ((1 << 63) - 1, 1), BIG),
           ("a * b", "a: i16, b: i16", "i16", (150, 200), 30000, (200, 200), BIG), ("a / b", "a: i64, b: i64", "i64", (9, 2), 4, (9, 0), ZERO),
           ("a.to_u8()", "a: i64", "u8", (200,), 200, (300,), "trap: the number does not fit in `u8`"), ("o.unwrap()", "o: Option(i64)", "i64", (".some(4)",), 4, (".none",), "panic: `unwrap` on `.none`"),
           ("s[a..b]", "s: str, a: i64, b: i64", "str", ('"héy"', 0, 3), '"hé"', ('"héy"', 0, 2), "trap: the slice cuts a character in two"),
           ("xs[a..b]", "xs: Vec(i64), a: i64, b: i64", "Vec(i64)", (xs, 1, 3), "[8, 9]", (xs, 2, 1), part(2, 1, 3)),
           ("m[k]", "m: HashMap(str, i64), k: str", "i64", ("map_of_a()", '"a"'), 1, ("map_of_a()", '"b"'), 'trap: the key is not in the map: "b"'),
           ("rows[i][j]", "rows: Vec(Vec(i64)), i: i64, j: i64", "i64", (rows, 0, 1), 2, (rows, 1, 1), gone(1, 1)))
    for expr, params, kind, inside, out, outside, why in ops:
        none = {"str": '""', "Vec(i64)": "[]"}.get(kind, "0")
        for where, body in PLACES.items():
            yield f"{expr} {where}", params, kind, [x.replace("EXPR", expr).replace("KIND", kind).replace("NONE", none) for x in body], inside, out, outside, why
    # Fields and elements, which may be narrower than a register.
    for t, n in BITS.items():
        low, high = (-(1 << n - 1), (1 << n - 1) - 1) if t[0] == "i" else (0, (1 << n) - 1)
        for op, a, b, r, x in (("+", high - 1, 1, high, high), ("-", low + 1, 1, low, low), ("*", high // 2, 2, high // 2 * 2, high // 2 + 1)):
            yield f"{t}: a field {op}=", f"a: {t}, b: {t}", t, [f"let h = Of_{t} {{ n: a, both: [0, 0] }}", f"@h.n {op}= b", "h.n"], (a, b), r, (x, 2 if op == "*" else 1), BIG
            yield f"{t}: a field of `mut self` {op}=", f"a: {t}, b: {t}", t, [f"let h = Of_{t} {{ n: a, both: [0, 0] }}", f"h.by{'pmt'['+-*'.index(op)]}(b)", "h.n"], (a, b), r, (x, 2 if op == "*" else 1), BIG
            yield f"{t}: an element of an array in a field {op}=", f"a: {t}, b: {t}", t, [f"let h = Of_{t} {{ n: 0, both: [0, a] }}", f"@h.both[1] {op}= b", "h.both[1]"], (a, b), r, (x, 2 if op == "*" else 1), BIG
    # What is read without a copy has a way of its own, with checks of its own.
    V, S, R = "xs: Vec(i64), a: i64, b: i64", "s: str, a: i64, b: i64", "rows: Vec(Vec(i64)), i: i64"
    for a, b in ((0, 4), (-1, 2), (2, 1)):
        for name, body, out in (("its length", ["@xs[a..b].len()"], 2), ("a loop over it", ["let sum = 0", "for x in @xs[a..b] { sum += x }", "sum"], 17), ("extend with it", ["let ys = [1]", "ys.extend(@xs[a..b])", "ys.len()"], 3),
                                ("compared", ["if @xs[a..b] == [8, 9] { 1 } else { 0 }"], 1), ("its sum by fold", ["@xs[a..b].fold(0, |x, y| x + y)"], 17)):
            yield f"Vec {a}..{b}, {name}", V, "i64", body, (xs, 1, 3), out, (xs, a, b), part(a, b, 3)
        for name, body, out in (("its length", ["@s[a..b].len()"], 2), ("compared", ['if @s[a..b] == "bc" { 1 } else { 0 }'], 1), ("added to a text", ['let t = "x"', "t += @s[a..b]", "t.len()"], 3), ("searched", ['if @s[a..b].contains("c") { 1 } else { 0 }'], 1),
                                ("as a number", ['(@s[a..b] + "1").len()'], 3)):
            yield f"str {a}..{b}, {name}", S, "i64", body, ('"abc"', 1, 3), out, ('"abc"', a, b), part(a, b, 3)
    for name, body, out in (("its length", ["@rows[i].len()"], 1), ("a loop over its indexes", ["let sum = 0", "for j in 0..@rows[i].len() { sum += rows[i][j] }", "sum"], 3), ("a loop over it", ["let sum = 0", "for x in @rows[i] { sum += x }", "sum"], 3),
                            ("its length, in a loop", ["let sum = 0", "for _ in 0..3 { sum += @rows[i].len() }", "sum"], 3), ("its element, in a loop", ["let sum = 0", "for _ in 0..3 { sum += @rows[i][0] }", "sum"], 9), ("push to it", ["let all = rows", "@all[i].push(1)", "all[i].len()"], 2)):
        for i in (2, -1): yield f"row {i}, {name}", R, "i64", body, (rows, 1), out, (rows, i), gone(i, 2)
    yield "a loop that goes too far", "xs: Vec(i64), n: i64", "i64", ["let sum = 0", "for i in 0..n { sum += @xs[i] }", "sum"], (xs, 3), 24, (xs, 4), gone(3, 3)
    yield "a loop that begins too early", "xs: Vec(i64), n: i64", "i64", ["let sum = 0", "for i in n..3 { sum += @xs[i] }", "sum"], (xs, 0), 24, (xs, -1), gone(-1, 3)
    yield "the second unwrap of two", "a: Option(i64), b: Option(i64)", "i64", ["let x = a.unwrap()", "let y = @b.unwrap()", "x + y"], (".some(1)", ".some(2)"), 3, (".some(1)", ".none"), "panic: `unwrap` on `.none`"
    yield "unwrap of what an unwrap gave", "a: Option(Option(i64)), b: i64", "i64", ["@a", "    .unwrap()", "    .unwrap() + b"], (".some(.some(1))", 2), 3, (".some(.none)", 2), "panic: `unwrap` on `.none`"
    yield "assert after an unwrap", "a: Option(bool), b: i64", "i64", ["@assert(", "    a.unwrap(),", ")", "b"], (".some(true)", 2), 2, (".some(false)", 2), "panic: assertion failed"
    # Loops whose index fits one list, and then another list, another index, or a list that has changed meanwhile.
    short, LL = "[7, 8]", "xs: Vec(i64), ys: Vec(i64)"
    for name, head, line in (("of the length of another", "for i in 0..xs.len()", "ys[i]"), ("of a length kept before", "for i in 0..n", "ys[i]"), ("backwards", "for k in 0..xs.len()", "ys[xs.len() - 1 - k]"), ("over a list", "for i in [0, 1, 2]", "ys[i]"), ("with `while`", "while i < xs.len()", "ys[i]")):
        index = 2
        setup = ["let sum = 0"] + (["let n = xs.len()"] if "..n" in head else []) + (["let i = 0"] if "while" in head else [])
        for twist, inside in (("read", [f"sum += @{line}"]), ("read under a condition", [f"if xs[0] > 0 {{ sum += @{line} }}"]), ("write", ["let zs = ys", f"@{line.replace('ys', 'zs')} = 1", "sum += zs[0]"])):
            yield f"a loop {name}, {twist}", LL, "i64", [*setup, head + " {", *("    " + x for x in inside), *(["    i += 1"] if "while" in head else []), "}", "if sum > 0 { 1 } else { 0 }"], (xs, xs), 1, (xs, short), gone(index, 2)
    for name, line, at in (("one further", "xs[i + n]", 3), ("one before", "xs[i - n]", -1), ("twice as far", "xs[i * (n + 1)]", 4)):
        yield f"a loop over its own length, {name}", "xs: Vec(i64), n: i64", "i64", ["let sum = 0", "for i in 0..xs.len() { sum += @" + line + " }", "sum"], (xs, 0), 24, (xs, 1), gone(at, 3)
    for name, change in (("pop", "let _ = ys.pop()"), ("truncate", "ys.truncate(1)"), ("another list in its place", "ys = [7]"), ("clear", "ys.clear()"), ("remove", "let _ = ys.remove(0)")):
        left = {"clear": 0, "truncate": 1, "another list in its place": 1}.get(name, 2)
        yield f"a loop over a list that gets shorter by {name}", "xs: Vec(i64), at: i64", "i64", ["let ys = xs", "let sum = 0", "for i in 0..xs.len() {", "    if i == at { " + change + " }", "    if i == 2 { sum += @ys[i] }", "}", "sum"], (xs, 5), 9, (xs, 1), gone(2, left)
    yield "a loop over rows of different length", "rows: Vec(Vec(i64)), n: i64", "i64", ["let sum = 0", "for i in 0..rows.len() {", "    for j in 0..n { sum += @rows[i][j] }", "}", "sum"], (rows, 1), 4, (rows, 2), gone(1, 1)
    for t, good, out, bads in (("i64", "-12", -12, ("", "-", "+", "1 ", " 1", "1.5", "12a", "0x1", "1_0", "9223372036854775808", "-9223372036854775809", "٣")), ("u64", "12", 12, ("", "-1", "-", "1 ", "1.5", "12a", "18446744073709551616")),
                               ("f64", "-1.5e2", "-150.0", ("", "-", ".", "1 ", " 1", "1.5.2", "2026-12", "7-50", "1,5", "1e", "e5", "0x10", "12a"))):
        for bad in bads: yield f"{bad!r} as {t}", "s: str", t, [f"@s.to_{t}().unwrap()"], (f'"{good}"',), out, (f'"{bad}"',), "panic: `unwrap` on `.none`"
    for bad in ("", "g", "0x1", "-1", "1 ", "10000000000000000"): yield f"{bad!r} as a hexadecimal number", "s: str", "u64", ["@s.hex_to_u64().unwrap()"], ('"fF"',), 255, (f'"{bad}"',), "panic: `unwrap` on `.none`"
    for name, cut in (("of two bytes, cut", "195"), ("of three, cut after one", "226"), ("of three, cut after two", "226, 130"), ("of four, cut after three", "240, 159, 152"), ("that begins in the middle", "130"), ("longer than needed", "192, 128"), ("half of a pair", "237, 160, 128"), ("behind the last", "244, 144, 128, 128"), ("that there is not", "255")):
        yield f"text from bytes with a character {name}", "b: Vec(u8)", "i64", ["@str.from_utf8(b).unwrap().len()"], ("[97, 226, 130, 172]",), 4, (f"[97, {cut}]",), "panic: `unwrap` on `.none`"
    # Here the rest of the character still lies in memory, right behind the end of the list.
    for c in "é€😀":
        size = len(c.encode())
        for cut in range(1, size): yield f"{c} cut after {cut} of its {size} bytes", "s: str, n: i64", "i64", ["let b = s.bytes()", "b.truncate(n)", "@str.from_utf8(b).unwrap().len()"], (f'"a{c}"', size + 1), size + 1, (f'"a{c}"', cut + 1), "panic: `unwrap` on `.none`"
    # The functions of the language that can stop: those of std/core that are told where they were called.
    for i in (-1, 4): yield f"insert at {i}", "xs: Vec(i64), i: i64", "i64", ["let ys = xs", "@ys.insert(i, 1)", "ys[3]"], (xs, 3), 1, (xs, i), gone(i, 3)
    for i in (-1, 3): yield f"remove at {i}", "xs: Vec(i64), i: i64", "i64", ["let ys = xs", "@ys.remove(i)"], (xs, 2), 9, (xs, i), gone(i, 3)
    for i, j, k in ((3, 0, 3), (0, 3, 3), (-1, 0, -1), (0, -1, -1)): yield f"swap {i} and {j}", "xs: Vec(i64), i: i64, j: i64", "i64", ["let ys = xs", "@ys.swap(i, j)", "ys[0]"], (xs, 0, 2), 9, (xs, i, j), gone(k, 3)
    yield "a list of less than nothing", "n: i64", "i64", ["@Vec.filled(n, 7).len()"], (2,), 2, (-1,), "trap: a `Vec` cannot have a negative length"
    yield "code_at behind the end", "s: str, i: i64", "u32", ["@s.code_at(i)"], ('"abc"', 2), 99, ('"abc"', 3), gone(3, 3)
    yield "expect", "o: Option(i64)", "i64", ['@o.expect("a number")'], (".some(1)",), 1, (".none",), "panic: a number"
    yield "expect of a Result", "o: Result(i64, str)", "i64", ['@o.expect("a number")'], (".ok(1)",), 1, ('.err("no")',), "panic: a number: no"


# What has to be refused before it runs: name, code, the wrong line, the right one, and what stands around it, with LINE where it goes.
SHAPES = """enum Shape { circle(i64), square(i64, i64), dot }
struct Point { x: i64 }
struct Pair { a: Option(i64), b: i64 }
struct Nest { p: Pair }
const LEN: i64 = 3
const LAST: i64 = LEN - 1
fn risky(n: i64) -> Result(i64, str) { if n > 0 { .ok(n) } else { .err("no") } }
fn each(f: fn(i64) !any) { f(1) }
fn twice(f: fn() -> i64) -> i64 { f() + f() }
"""


def refused():
    small = {t: (f"-{1 << n - 1}", f"-{(1 << n - 1) + 1}", (1 << n - 1) - 1) if t[0] == "i" else ("0", "-1", (1 << n) - 1) for t, n in BITS.items()}
    for t, (low, under, high) in small.items():
        yield f"{high + 1} as {t}", "PRS_NUMBER_TOO_BIG" if t == "u64" else "TYP_LITERAL_RANGE", f"let x: {t} = {high + 1}", f"let x: {t} = {high}", "LINE\nassert(x == x)"
        yield f"{under} as {t}", "TYP_LITERAL_RANGE", f"let x: {t} = {under}", f"let x: {t} = {low}", "LINE\nassert(x == x)"
    for what, xs in (("a list", "xs: Vec(i64)"),):
        for name, bad in (("nothing for the empty one", "[a] => a\n[a, b, ..] => a + b"), ("nothing for one", "[] => 0\n[a, b, ..] => a + b"), ("nothing for a longer one", "[] => 0\n[a] => a\n[a, b] => a + b"), ("only with a condition", "[] => 0\n[a, ..] if a > 0 => a")):
            yield f"match on {what}, {name}", "PAT_NOT_EXHAUSTIVE", bad, "[] => 0\n[a, ..] => a", f"fn f({xs}) -> i64 {{\nmatch xs {{\nLINE\n}}\n}}", "match xs {"
    for name, head, arms, kind in (("an enum", "s: Shape", (".circle(r) => r", ".square(a, b) => a * b", ".dot => 0"), "s"), ("an Option", "o: Option(i64)", (".some(x) => x", ".none => 0"), "o"), ("a Result", "r: Result(i64, str)", (".ok(x) => x", ".err(_) => 0"), "r"),
                                   ("a bool", "b: bool", ("true => 1", "false => 0"), "b"), ("an Option in an Option", "o: Option(Option(i64))", (".some(.some(x)) => x", ".some(.none) => 1", ".none => 0"), "o"), ("an Option in a struct", "p: Pair", ("Pair { a: .some(x), b } => x + b", "Pair { a: .none, b } => b"), "p"),
                                   ("a number", "n: i64", ("0 => 1", "_ => 2"), "n"), ("text", "t: str", ('"a" => 1', "_ => 2"), "t")):
        for k in range(len(arms)):
            if name in ("a number", "text") and k == 0: continue
            yield f"match on {name}, no `{arms[k]}`", "PAT_NOT_EXHAUSTIVE", "\n".join(arms[:k] + arms[k + 1:]), "\n".join(arms), f"fn f({head}) -> i64 {{\nmatch {kind} {{\nLINE\n}}\n}}", f"match {kind} {{"
    for name, head, bad, good, last in (("an Option", "o: Option(i64)", "let .some(x) = o", "let .some(x) = o else { return 0 }", "x"), ("an enum", "s: Shape", "let .circle(x) = s", "let .circle(x) = s else { return 0 }", "x"), ("a struct with an Option", "p: Pair", "let Pair { a: .some(x), b } = p", "let Pair { a: .some(x), b } = p else { return 0 }", "x + b"),
                                       ("a struct in a struct", "n: Nest", "let Nest { p: Pair { a: .some(x), b } } = n", "let Nest { p: Pair { a: .some(x), b } } = n else { return 0 }", "x + b"), ("a list", "xs: Vec(i64)", "let [x, ..] = xs", "let [x, ..] = xs else { return 0 }", "x")):
        yield f"let without `else` on {name}", "PAT_NOT_EXHAUSTIVE", bad, good, f"fn f({head}) -> i64 {{\nLINE\n{last}\n}}"
    for index in ("3", "LEN", "LAST + 1", "1 + 2", "-1", "0 - 1", "LEN * 2"):
        for name, line in (("read", "let x = xs[{}]"), ("write", "xs[{}] = 1"), ("add", "xs[{}] += 1"), ("read from a field", "let x = xs[{}] + 0")):
            yield f"an array of 3, {name} at {index}", "TYP_INDEX", line.format(index), line.format("LAST"), "let xs: [i64; 3] = [1, 2, 3]\nLINE\nassert(xs[0] > 0)" + ("\nassert(x > 0)" if "let" in line else "")
    for name, bad, good in (("a statement", "risky(1)", "let _ = risky(1)"), ("in a closure that gives nothing", "each(|n| risky(n))", "each(|n| { let _ = risky(n) })"), ("the last of a closure", "each(|n| { risky(n) })", "each(|n| { let _ = risky(n) })"), ("after defer", "defer risky(1)", "defer { let _ = risky(1) }"),
                            ("the last of a loop", "for n in 0..2 { risky(n) }", "for n in 0..2 { let _ = risky(n) }"), ("in an if", "if LEN > 1 { risky(1) }", "if LEN > 1 { let _ = risky(1) }"), ("in a match", "match LEN { 1 => {}, _ => risky(1) }", "match LEN { 1 => {}, _ => { let _ = risky(1) } }")):
        yield f"a Result that nobody looks at, {name}", "TYP_UNUSED_RESULT", bad, good, "LINE"
    for name, bad, good in (("a variable of a closure", "n += x", "let m = n + x"), ("a list of a closure", "xs.push(x)", "let m = xs.len() + x"), ("an element of a closure", "xs[0] = x", "let m = xs[0] + x")):
        yield f"changing {name}", "MUT_CAPTURED", bad, good + "\nassert(m > 0)", "let n = 1\nlet xs = [1]\neach(|x| {\nLINE\n})\nassert(n + xs.len() > 0)"
    for name, bad, good in (("i64 and f64", "let x = a + 1.5", "let x = a.to_f64() + 1.5"), ("i64 and i32", "let x = a + b", "let x = a + b.to_i64()"), ("i64 and text", 'let x = a + "1"', 'let x = "${a}" + "1"'), ("a number as a condition", "let x = if a { 1 } else { 2 }", "let x = if a > 0 { 1 } else { 2 }"), ("an Option as a number", "let x = o + 1", "let x = (o ?? 0) + 1"), ("a Result as a number", "let x = risky(1) + 1", "let x = risky(1).unwrap() + 1")):
        yield f"mixing {name}", "TYP_MIXED_NUMBERS" if name in ("i64 and f64", "i64 and i32") else "TYP_CONDITION" if "condition" in name else "TYP_OPERATOR", bad, good, "let a = 1\nlet b: i32 = 2\nlet o: Option(i64) = .some(a)\nLINE\nassert(x == x)\nassert(b == b && o == o)"
    names, signs = list(BITS), ("<", "==", ">=", "!=", ">", "<=")
    for i, a in enumerate(names):
        for j, b in enumerate(names):
            if a != b: yield f"comparing {a} {signs[(i + j) % 6]} {b}", "TYP_MIXED_NUMBERS", f"let yes = a {signs[(i + j) % 6]} b", f"let yes = a {signs[(i + j) % 6]} a && b == b", f"fn f(a: {a}, b: {b}) -> bool {{\nLINE\nyes\n}}"
    for sign in signs: yield f"comparing i64 {sign} u64", "TYP_MIXED_NUMBERS", f"let yes = a {sign} b", f"let yes = a {sign} a && b == b", "fn f(a: i64, b: u64) -> bool {\nLINE\nyes\n}"
    for name, bad in (("the same", "xs[0], mut xs[0]"), ("two that may be the same", "xs[i], mut xs[j]"), ("the list and one of it", "xs[0], mut xs[0]"), ("a variable", "n, mut n"), ("a field", "p.b, mut p.b"), ("the same with a sum", "xs[i], mut xs[i + 0]"), ("of an inner list", "rows[i][0], mut rows[j][0]")):
        yield f"two `mut` for one place, {name}", "MUT_TWICE", f"both(mut {bad})", "both(mut n, mut m)", "fn both(mut a: i64, mut b: i64) { a += b }\nfn f(i: i64, j: i64) !alloc -> i64 {\nlet xs = [1, 2]\nlet rows = [[1], [2]]\nlet p = Pair { a: .none, b: 1 }\nlet n = 1\nlet m = 2\nLINE\nxs[0] + n + m + p.b + rows[0][0]\n}".replace("fn both", "fn f0() {}\nfn both")
    for name, bad, good in (("a new value", "x = 1", "let y = x + 1"), ("adding to it", "x += 1", "let y = x + 1"),):
        for where, around in (("of a loop", "for x in xs {\nLINE\n}"), ("of a match", "match o {\n.some(x) => {\nLINE\n}\n.none => {}\n}"), ("of `if let`", "if let .some(x) = o {\nLINE\n}"), ("of a range", "for x in 0..3 {\nLINE\n}")):
            yield f"changing the variable {where}, {name}", "MUT_BINDING", bad, good + "\nsum += y", "fn f(xs: Vec(i64), o: Option(i64)) -> i64 {\nlet sum = xs.len() + (o ?? 0)\n" + around + "\nsum\n}"
    for name, bad, good in (("a field", "x.b = 1", "let y = x.b"), ("a method that changes", "x.a = .none", "let y = x.b + 1")):
        yield f"changing what a loop looks at, {name}", "MUT_BINDING", bad, good + "\nsum += y", "fn f(xs: Vec(Pair)) -> i64 {\nlet sum = 0\nfor x in xs {\nLINE\n}\nsum\n}"
    yield "pushing to what a loop looks at", "MUT_BINDING", "x.push(1)", "sum += x.len()", "fn f(xs: Vec(Vec(i64))) !alloc -> i64 {\nlet sum = 0\nfor x in xs {\nLINE\n}\nsum\n}"
    for name, first, bad, good in (("a number", "1", "n = 2", "n = 2\nassert(n > 0)"), ("a Result", "risky(1)", "n = risky(2)", "n = risky(2)\nassert(n.is_ok())"), ("added to", "1", "n += 2", "n += 2\nassert(n > 0)")):
        yield f"a variable that is set again and never read, {name}", "TYP_UNUSED_BINDING", bad, good, f"fn f() !alloc !panic {{\nlet n = {first}\nLINE\n}}", f"let n = {first}"
    yield "a field left out", "TYP_MISSING_FIELDS", "let p = Pair { b: 1 }", "let p = Pair { a: .none, b: 1 }", "LINE\nassert(p.b > 0)"
    yield "a function that may give nothing", "TYP_NO_VALUE", "if n > 0 { n }", "if n > 0 { n } else { 0 }", "fn f(n: i64) -> i64 {\nLINE\n}"
    yield "changing a parameter", "MUT_PARAM", "n += 1", "let n = n + 1", "fn f(n: i64) -> i64 {\nLINE\nn\n}"
    yield "a name that is not there", "NAM_UNKNOWN", "let x = nn", "let x = n", "let n = 1\nLINE\nassert(x + n > 0)"


# What stops inside of a function of the library that is written in Squid: the place is there, and below it stands who called.
INSIDE = (("10 to the power of 19", "n.pow(m)", (10, 18), 10 ** 18, (10, 19), BIG), ("2 to the power of 63", "n.pow(m)", (2, 62), 1 << 62, (2, 63), BIG), ("-2 to the power of 65", "n.pow(m)", (-2, 63), -(1 << 63), (-2, 65), BIG), ("3 to the power of 40", "n.pow(m)", (3, 39), 3 ** 39, (3, 40), BIG),
          ("3037000500 squared", "n.pow(m)", (3037000499, 2), 3037000499 ** 2, (3037000500, 2), BIG), ("a power below nothing", "n.pow(m)", (2, 0), 1, (2, -1), None), ("abs of the smallest", "n.abs() + m", (1 - (1 << 63), 0), (1 << 63) - 1, (-(1 << 63), 0), BIG), ("mod 0", "n.mod(m)", (-7, 3), 2, (-7, 0), ZERO), ("div_floor by 0", "n.div_floor(m)", (-7, 2), -4, (-7, 0), ZERO))


JSON = [("[i64; 3]", "[1, 2, 3]", x) for x in ("[1, 2]", "[]", "[1, 2, 3, 4]", "null", "{}")] + [("Pair", '{"a": null, "b": 1}', x) for x in ('{"a": 1}', "{}", '{"b": null}', '{"b": "1"}', '{"b": 1.5}', '{"a": "1", "b": 1}', "[1]")]
JSON += [(t, str((1 << n - (t[0] == "i")) - 1), x) for t, n in BITS.items() for x in (str(1 << n - (t[0] == "i")), str(-(1 << n - 1) - 1) if t[0] == "i" else "-1", "1.5", '"1"', "true", "null", "", "1 2")]
JSON += [("bool", "true", x) for x in ("1", "0", '"true"', "null")] + [("str", '"a"', x) for x in ("1", "null", '"a', "[]")] + [("Vec(Vec(u8))", "[[1], []]", x) for x in ("[[1], 2]", "[[256]]", "[[1],]", "[[1]", "[null]")] + [("Option(i64)", "null", x) for x in ('"1"', "[]", "1.5")]


# Programs of their own: name, files with ONE where the twins differ, the right one, the wrong one, what the right one prints, how the wrong one begins on standard error, or what it prints.
STACK = r"trap: stack overflow(.*\n)+  (in|from) deep \("
WHOLE = [(f"a full stack {where}", {"main.sq": ('import "std/task"\n' if "task." in how else "") + 'fn deep(xs: Vec(i64), n: i64) -> i64 { if n == 0 { xs[0] } else { 1 + deep(xs, n + xs[0]) } }\nfn main() !io !alloc !thread {\n    let xs = [ONE]\n    print(' + how + ")\n}\n"}, "-1", "1", "4", STACK) for where, how in
         (("in `main`", "deep(xs, 5) - 0"), ("in a thread", "task.spawn(|| deep(xs, 5)).join() - 0"), ("in a thread of many", "task.map([5, 5], |n| deep(xs, n))[1] - 0"))]
LOCK = r"std/task\.sq:\d+:\d+: trap: this thread holds the lock already\n  in Mutex\.(with|set)\n"
WHOLE += [(f"a lock that is held already, {name}", {"main.sq": 'import "std/task"\nfn main() !io !alloc !thread {\n    let a = task.Mutex.new(1)\n    let b = task.Mutex.new(5)\n    let n = a.with(|mut x: i64| {\n        ' + inner + "\n        x\n    })\n    print(n + a.get() * 10 + b.get() * 0)\n}\n"}, "b", "a", out, LOCK) for name, inner, out in
          (("with", "ONE.with(|mut y: i64| { y += 1 })", "11"), ("get", "x += ONE.get()", "66"), ("set", "ONE.set(x + 1)", "11"))]
def same_place(first, bad):
    """Two files with a mistake at the same byte of each, so that only the name of the file tells them apart."""
    here, there = "fn here(xs: Vec(i64)) -> i64 { xs[0] }\n", "pub fn there(n: i64, d: i64) -> i64 { n / d }\n"
    top = 'import "./other"\n\n'
    other = "// " + "-" * (len(top) + here.index("xs[0]") - there.index("n / d") - 4) + "\n" + there
    a, b = ("here([7])", "other.there(7, 1)") if first == "main" else ("other.there(7, 1)", "here([7])")
    main = f"{top}{here}\nfn main() !io !alloc {{\n    let n = {a} + {b}\n    print(n)\n    print({'here([ONE])' if bad == 'main' else 'other.there(7, ONE)'})\n}}\n"
    assert main.index("xs[0]") == other.index("n / d")
    return f"the same place in two files, {first} first, {bad}", {"main.sq": main, "other.sq": other}, "1", "" if bad == "main" else "0", "14\n" + ("1" if bad == "main" else "7"), r"main\.sq:3:32: trap: index 0 is out of range" if bad == "main" else r"other\.sq:2:39: trap: division by zero"


WHOLE += [same_place(a, b) for a in ("main", "other") for b in ("main", "other")]
WHOLE += [(f"a NULL of a database as {t}", {"main.sq": f'import "std/sqlite"\nstruct Row {{ n: {t} }}\nfn main() !io !alloc !db -> Result(unit) {{\n    let db = sqlite.memory()?\n    db.script("create table t(n); insert into t values (ONE)")?\n    let rows: Vec(Row) = db.query("select n from t", [])?\n    print(rows[0].n)\n    .ok\n}}\n'}, good, "null", out, r"error: .*n") for t, good, out in (("i64", "1", "1"), ("f64", "1.5", "1.5"), ("str", "'a'", "a"), ("bool", "1", "true"), ("u8", "200", "200"))]
WHOLE += [(f"{bad} of a database as u8", {"main.sq": WHOLE[-1][1]["main.sq"]}, "200", bad, "200", r"error: .*n") for bad in ("256", "-1", "1.5", "'a'")]


def parted(args):
    """The arguments of a call, each by itself."""
    out, deep, text = [""], 0, False
    for c in args:
        if c == '"': text = not text
        elif not text: deep += (c in "([{") - (c in ")]}")
        if c == "," and not deep and not text: out.append("")
        else: out[-1] += c
    return [x.strip() for x in out]


def program():
    lines, cases, calls = ['import "std/env"', 'import "std/json"', "", "struct Point { x: i64 }", "struct Bag { xs: Vec(i64) }", "fn map_of_a() !alloc -> HashMap(str, i64) {", "    let m: HashMap(str, i64) = HashMap.new()", '    m["a"] = 1', "    m", "}", ""], [], []
    for k, (name, params, line, answer, inside, out, outside, why) in enumerate(edges()):
        changes = "=" in line
        kind = answer if not changes else {"xs[2]": "i64", "xs[0]": "u8", "xs[1].x": "i64", 'm["a"]': "i64"}.get(answer, answer)
        params = params.replace("mut ", "")
        lines += [f"fn c{k}({params}) !alloc !panic -> {kind} {{"]
        if changes:
            first = params.split(":")[0]
            lines += [f"    let {first} = {first}"]
        lines += [f"    {line}"]
        at = len(lines)
        if changes: lines += [f"    {first if answer == kind else answer}"]
        lines += ["}"]
        args = lambda xs: ", ".join(map(str, xs))
        want = lambda: f"let want: {kind} = {out}"
        calls.append((k, args(inside), want(), args(outside)))
        cases.append({"case": name, "line": at, "col": 5, "why": why})
    for t in BITS:
        lines += [f"struct Of_{t} {{ n: {t}, both: [{t}; 2] }}"]
        for c, op in zip("pmt", "+-*"): lines += [f"fn Of_{t}.by{c}(mut self: Of_{t}, b: {t}) {{", f"    self.n {op}= b", "}"]
    lines += ["fn same<T>(x: T) -> T { x }", "struct Pair { a: Option(i64), b: i64 }"]
    for k, (name, line, inside, out, outside, why) in enumerate(INSIDE, len(cases)):
        lines += [f"fn c{k}(n: i64, m: i64) !alloc !panic -> i64 {{ {line} }}"]
        calls.append((k, ", ".join(map(str, inside)), f"let want: i64 = {out}", ", ".join(map(str, outside))))
        cases.append({"case": name, "line": len(lines), "col": 0, "why": why, "inside": line.split("(")[0].replace("n.", "i64.")})
    for k, (name, params, kind, body, inside, out, outside, why) in enumerate(more(), len(cases)):
        lines += [f"fn c{k}({params}) !alloc !panic -> {kind} {{", *("    " + x.replace("@", "") for x in body), "}"]
        marked = next((i for i, x in enumerate(body) if "@" in x), None)
        at, col = (len(lines) - len(body) + marked, body[marked].index("@") + 5) if marked is not None else (next(i for i, x in enumerate(lines, 1) if x.startswith(f"fn Of_{kind}.{body[1][2:5]}(")) + 1, 5)
        calls.append((k, ", ".join(map(str, inside)), f"let want: {kind} = {out}", ", ".join(map(str, outside))))
        cases.append({"case": name, "line": at, "col": col, "why": why})
    for k, good, want, bad in calls:
        lines += [f'test "good {k}" {{', f"    {want}", f"    assert_eq(c{k}({good}), want)", "}", f'test "bad {k}" {{ let _ = c{k}({bad}) }}']
    # Text from outside that does not fit its type: an error, and not a value with something made up. What fits is taken whole.
    for k, (kind, good, bad) in enumerate(JSON):
        lines += [f"fn j{k}(text: str) !alloc -> Result({kind}, json.JsonError) {{ json.decode(text) }}",
                  f'test "json good {k}" {{ assert_eq(json.encode(j{k}({json.dumps(good)}).unwrap()), {json.dumps(good.replace(" ", ""))}) }}', f'test "json bad {k}" {{ assert(j{k}({json.dumps(bad)}).is_err()) }}']
    lines += ["fn texts() !alloc !panic !io {"]
    for k, (kind, good, bad) in enumerate(JSON): lines += [f'    if j{k}({json.dumps(good)}).is_err() {{ print("good {k}") }}', f'    if j{k}({json.dumps(bad)}).is_ok() {{ print("bad {k}") }}']
    lines += ['    print("all")', "}"]
    # Each in a function of its own, or the C compiler would take a minute for `main`.
    heads = dict(re.findall(r"(?m)^fn c(\d+)\((.*?)\) !alloc", "\n".join(lines)))
    for k, good, want, bad in calls:
        lines += [f"fn seen{k}() !alloc !panic {{", f"    {want}", f"    assert_eq(c{k}({good}), want)", "}", f"fn bad{k}() !alloc !panic {{ let _ = c{k}({bad}) }}"]
        # `w` is 0 for the right twin and 1 for the wrong one.
        both = list(zip([x.split(": ", 1)[1] for x in re.split(r", (?=\w+: )", heads[str(k)])], parted(good), parted(bad), strict=True))
        lines += [f"fn hidden{k}(w: i64) !alloc !panic {{", *(f"    let p{n}: Vec({kind}) = [{a}, {b}]" for n, (kind, a, b) in enumerate(both)), f"    let got = c{k}({', '.join(f'p{n}[w]' for n in range(len(both)))})",
                  "    if w == 0 {", f"        {want}", "        assert_eq(got, want)", "    }", "}"]
    lines += ["fn main() !alloc !panic !env !io {", "    let words = env.args()", "    let k = words[1].to_i64() ?? -1", "    let w = words[2].to_i64() ?? -1", "    match words[0] {",
              '        "right" => {', *(f"            seen{k}()\n            hidden{k}(w)" for k in range(len(calls))), '            print("all")', "        }",
              '        "seen" => match k {', *(f"            {k} => bad{k}()" for k in range(len(calls))), "            _ => {}", "        }",
              '        "hidden" => match k {', *(f"            {k} => hidden{k}(w)" for k in range(len(calls))), "            _ => {}", "        }",
              "        _ => texts()", "    }", "}"]
    return "\n".join(lines) + "\n", cases


def run(squidc, folder, jobs):
    """Name, outcome and what was said, for each case and both ways."""
    text, cases = program()
    (folder / "edges.sq").write_text(text)
    env = dict(os.environ, SQUID_CACHE=str(folder / "cache"))
    call = lambda *cmd, home=folder: subprocess.run([str(c) for c in cmd], cwd=home, env=env, capture_output=True, text=True, errors="replace", timeout=300, stdin=subprocess.DEVNULL)

    def judge(c, stopped, said):
        if "inside" in c:
            # The place is in the library, and the trace goes on from there to who called.
            want = rf"std/core\.sq:\d+:\d+: {c['why']}\n  in {c['inside']}\n" if c["why"] else rf"std/core\.sq:\d+:\d+: trap: a `requires` contract is broken\n  in {c['inside']}\n"
            return "held" if stopped and re.match(want, said) else "broken", f"{said.strip()[:200]} instead of {want}"
        place = f"edges.sq:{c['line']}:{c['col']}: {c['why']}"
        return "held" if stopped and said.split("\n")[0] == place else "broken", f"{said.strip()[:200]} instead of {place}"

    p = call(squidc, "test", "--json", "edges.sq")
    got = {d["test"]: d for x in p.stdout.splitlines() for d in [json.loads(x)] if "test" in d}
    if len(got) != 2 * (len(cases) + len(JSON)): yield "edges, as tests", "unclear", f"{len(got)} of {2 * (len(cases) + len(JSON))} answered: {(p.stdout + p.stderr)[-200:]}"; return
    for k, c in enumerate(cases):
        # If it does not work inside of the limit, then to stop outside of it says nothing.
        if not got[f"good {k}"]["ok"]: yield f"{c['case']}, test", "unclear", "inside of the limit: " + got[f"good {k}"]["message"][:200]
        else: yield f"{c['case']}, test", *judge(c, not got[f"bad {k}"]["ok"], got[f"bad {k}"]["message"])
    for k, (kind, good, bad) in enumerate(JSON): yield f"{json.dumps(bad)} from JSON as {kind}", *(("unclear", f"{good} gives an error") if not got[f"json good {k}"]["ok"] else ("held", "") if got[f"json bad {k}"]["ok"] else ("broken", "it was taken"))
    if p.returncode != 1 or p.stderr: yield "edges, as tests", "broken", f"ended with {p.returncode}: {p.stderr[:200]}"
    p = call(squidc, "build", "edges.sq", "-o", "edges")
    if p.returncode: yield "edges, optimised", "unclear", (p.stdout + p.stderr)[-200:]; return
    r = call(folder / "edges", "right", 0, 0)
    if (r.returncode, r.stdout, r.stderr) != (0, "all\n", ""): yield "edges, optimised", "unclear", f"inside of the limits: {r.returncode} {r.stdout[-100:]}{r.stderr[:200]}"; return
    r = call(folder / "edges", "texts", 0, 0)
    yield "JSON that does not fit, build", "held" if (r.returncode, r.stdout, r.stderr) == (0, "all\n", "") else "broken", (r.stdout + r.stderr)[:200]
    with cf.ThreadPoolExecutor(jobs) as pool:
        for way in ("seen", "hidden"):
            for c, r in zip(cases, pool.map(lambda k: call(folder / "edges", way, k, 1), range(len(cases)))): yield f"{c['case']}, build, {way}", *judge(c, r.returncode > 0 and not r.stdout, r.stderr)


    def refuse(k, case):
        name, code, bad, good, around, *marks = case
        whole = lambda line: SHAPES + (around.replace("LINE", line) + "\nfn main() {}\n" if around.startswith("fn ") else "fn main() !alloc !panic {\n" + around.replace("LINE", line) + "\n}\n")
        errors = []
        for which, line in (("good", good), ("bad", bad)):
            (folder / f"{which}{k}.sq").write_text(whole(line))
            p = call(squidc, "check", "--json", f"{which}{k}.sq")
            errors.append([d for x in p.stdout.splitlines() for d in [json.loads(x)] if d.get("severity") == "error"])
            if which == "good" and (p.returncode or errors[0]): return name, "unclear", f"the right one is refused: {p.stdout[:200]}{p.stderr[:200]}"
        if p.returncode != 1 or not errors[1]: return name, "broken", "it was taken" if not p.returncode or errors[1] else f"the compiler itself stopped: {p.stderr[:200]}"
        # At the line itself, or at the `match` that it is missing in.
        first = whole(bad)[:whole(bad).index(bad)].count("\n") + 1
        places = {*range(first, first + bad.count("\n") + 1), *(i for i, x in enumerate(whole(bad).split("\n"), 1) if x in marks)}
        d = errors[1][0]
        return name, "held" if d["span"]["line"] in places and d["code"] == code else "broken", f"{d['code']} in line {d['span']['line']}, and not {code} in {sorted(places)}"

    def early(t):
        # A constant that does not fit is worked out before `main`, and stops the program there.
        high = (1 << BITS[t] - (t[0] == "i")) - 1
        said = []
        for more in (0, 1):
            (folder / f"const_{t}{more}.sq").write_text(f'const C: {t} = {high} + {more}\nfn main() !io {{\n    print("on")\n    print(C)\n}}\n')
            p = call(squidc, "run", f"const_{t}{more}.sq")
            said.append((p.returncode, p.stdout, p.stderr))
        if said[0] != (0, f"on\n{high}\n", ""): return f"a constant of {t}", "unclear", str(said[0])[:200]
        ok = said[1][0] and not said[1][1] and said[1][2].startswith(f"const_{t}1.sq:1:{len(f'const C: {t} = ') + 1}: {BIG}\n")
        return f"a constant of {t} that is too big", "held" if ok else "broken", str(said[1])[:200]

    def whole(k, case):
        name, files, good, bad, prints, begins = case
        out = []
        for way in ("build", "run"):
            said = []
            for twin in (good, bad):
                home = folder / f"whole{k}{way}{len(said)}"
                home.mkdir()
                for file, text in files.items(): (home / file).write_text(text.replace("ONE", twin))
                if way == "build" and (p := call(squidc, "build", "main.sq", "-o", "app", home=home)).returncode: said.append((p.returncode, "", "it does not build: " + p.stderr)); continue
                p = call(home / "app", home=home) if way == "build" else call(squidc, "run", "main.sq", home=home)
                said.append((p.returncode, p.stdout, re.sub(r"(?m)^.*: warning: .*\n(?:[ ].*\n)*", "", p.stderr)))
            if said[0] != (0, prints + "\n", ""): out.append((f"{name}, {way}", "unclear", f"the right one: {said[0]}"[:300]))
            else: out.append((f"{name}, {way}", "held" if said[1][0] and re.match(begins, said[1][2]) else "broken", f"{said[1]} instead of {begins}"[:300]))
        return out

    def marked(path):
        # The tests of the compiler say in which line which mistake is. All other lines of the file are right.
        want = {(i, code) for i, x in enumerate(path.read_text().splitlines(), 1) for code in re.findall(r"//~ ([A-Z_]+)", x)}
        p = call(squidc, "check", "--json", path)
        found = {(d["span"]["line"], d["code"]) for x in p.stdout.splitlines() for d in [json.loads(x)] if d.get("severity") == "error"}
        if found - want: return [(path.name, "unclear", f"refused, and nothing is wrong: {sorted(found - want)[:5]}")]
        return [(f"{path.name}, line {i}: {code}", "held" if (i, code) in found and p.returncode == 1 else "broken", "it was taken") for i, code in sorted(want)]

    with cf.ThreadPoolExecutor(jobs) as pool:
        yield from pool.map(refuse, range(1000), refused())
        yield from pool.map(early, BITS)
        for both in pool.map(whole, range(len(WHOLE)), WHOLE): yield from both
        for marks in pool.map(marked, sorted((ROOT / "tests/errors").glob("*.sq"))): yield from marks


if __name__ == "__main__": print(program()[0], end="")
