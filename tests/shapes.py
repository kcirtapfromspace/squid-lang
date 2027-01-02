#!/usr/bin/env python3
"""Random programs out of tables of shapes, against a model that copies every value.

fuzz.py and flow.py each know a dozen types and what to do with them. Here every program draws types of its own (structs,
enums that contain themselves, maps of structs of lists, closures in fields), and what is done with them stands in tables:
a method of the library is one line of `LIB`, a statement or an expression is a short function, `s_…` or `x_…`. The order in
which Squid works things out is written down once, in `Gen.call` and `Gen.place`, so a new shape only says what it does.
Wherever two things stand side by side, the second may change what the first has read (`Gen.late`).

Each statement of `main` runs in the model as soon as it is written. One that would stop the program is thrown away, so
every program runs to its end, and prints what it has on the way and all of it at the end.

    tests/shapes.py [COUNT] [FIRST_SEED]     40 programs from seed 1; --census: which shapes run in them, and how often
"""
import collections, concurrent.futures as cf, os, pathlib, random, re, shutil, subprocess, sys, tempfile, threading

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
if os.path.dirname(SQUIDC): SQUIDC = os.path.abspath(SQUIDC)
TARGET = os.environ.get("SQUID_TARGET", "")

I, B, S = ("i64",), ("bool",), ("str",)
FAIL = ("enum", "Fail")
# Some of the words are keys, so that a key is often read from a variable.
WORDS = ["", "a", "b", "k", "bc", "def", "a,b", "x y"]
KEYS = {I: [0, 1, 2, 3], S: ["a", "b", "c", "k"], B: [True, False]}
NONE = ("none",)

PRELUDE = """import "std/json"
@IMPORTS@struct Pair(A, B) { a: A, b: B }
enum Fail { nothing, text(str), list(Vec(str)), code(i64) }
trait Weigh { fn weigh(self) -> i64 }
trait Grow { fn grow(mut self, by: str) !alloc }

fn around<T: Show>(x: T, y: T) !alloc -> T { json.decode<T>(json.encode(x)) ?? y }
fn same<T>(x: T) -> T { x }
fn first<T>(a: T, b: T) -> T { let _ = b
    a }
fn swap_in<T>(mut x: T, y: T) -> T {
    let old = x
    x = y
    old
}
fn took<T, U: Show>(mut x: T, y: T, v: U) !alloc -> str {
    x = y
    cut("${v}".replace("\\"", ""))
}
fn both<T, U>(mut a: T, b: U, mut c: U, d: T) -> U {
    let old = c
    c = b
    a = d
    old
}
fn cut(s: str) -> str { s[0..min(12, s.len())] }
fn apply<T, U>(f: fn(T) !any -> U, x: T) -> U { f(x) }
fn total<T: Weigh>(xs: Vec(T)) -> i64 { xs.fold(0, |a, x| (a + x.weigh()) % 1000) }
fn grow_all<T: Grow>(mut xs: Vec(T), by: str) !alloc {
    for i in 0..xs.len() { xs[i].grow(by) }
}
"""


# Parts of a list, as they are written and as Python takes them.
PARTS = [("{0}[{0}.len() / 2..]", lambda s: s[len(s) // 2:]), ("{0}[..{0}.len() / 2]", lambda s: s[:len(s) // 2]), ("{0}[min(1, {0}.len())..{0}.len()]", lambda s: s[1:])]


class Trap(Exception): pass


class TooBig(Exception): pass


class Leave(Exception):
    def __init__(self, kind, value=None): self.kind, self.value = kind, value


work = threading.local()


def dup(v):
    """A copy that shares nothing. What grows without end is given up."""
    work.left -= 1
    if work.left < 0: raise TooBig
    if isinstance(v, list): return [dup(x) for x in v]
    if isinstance(v, dict): return {k: dup(x) for k, x in v.items()}
    if isinstance(v, tuple): return tuple(dup(x) for x in v)
    if isinstance(v, str): work.left -= len(v) // 16
    return v


def step(n=1):
    work.steps -= n
    if work.steps < 0: raise TooBig


def small(x):
    """Numbers stay far from where they would overflow."""
    if not -(1 << 40) < x < 1 << 40: raise Trap
    return x


def within(i, n):
    if not 0 <= i < n: raise Trap
    return i


def spell(t):
    k = t[0]
    if k == "vec": return f"Vec({spell(t[1])})"
    if k == "arr": return f"[{spell(t[1])}; {t[2]}]"
    if k == "map": return f"HashMap({spell(t[1])}, {spell(t[2])})"
    if k == "set": return f"HashSet({spell(t[1])})"
    if k == "opt": return f"Option({spell(t[1])})"
    if k == "res": return f"Result({spell(t[1])}, {spell(t[2])})"
    if k == "pair": return f"Pair({spell(t[1])}, {spell(t[2])})"
    if k == "fn": return f"fn({', '.join(map(spell, t[1]))}) !alloc -> {spell(t[2])}"
    return t[1] if k in ("struct", "enum") else k


def unify(p, t, b):
    """Whether the pattern, with `T` and the like in it, fits the type; fills `b`."""
    if isinstance(p, str):
        if p in b: return b if b[p] == t else None
        b[p] = t
        return b
    if p[0] != t[0] or len(p) != len(t): return None
    for x, y in zip(p[1:], t[1:]):
        if isinstance(x, (tuple, str)) and not (isinstance(x, str) and len(x) > 1):
            if unify(x, y, b) is None: return None
        elif x != y: return None
    return b


def put(p, b):
    """The pattern with what `b` says."""
    if isinstance(p, str): return b[p] if len(p) == 1 else p
    return tuple(put(x, b) if isinstance(x, (tuple, str)) else x for x in p)


def simple(text): return re.fullmatch(r"[\w.]+", text) is not None


# What has places in it: fields, elements, entries.
INSIDE = ("struct", "pair", "vec", "arr", "map")
# A step of a path: a field, an element, an entry.
STEP = re.compile(r'\.(\w+)|\[(\d+)\]|\["(\w*)"\]')


def wrap(text): return text if simple(text) else f"({text})"


def head(text):
    """Before the `{` of a block, braces in an expression would be read as that block."""
    return f"({text})" if "{" in text and not (text[0] == "(" and text[-1] == ")") else text


def remove(m, k):
    """A map lets go of a key: the last one takes its place."""
    if k not in m: return NONE
    items, v = list(m.items()), m[k]
    at = [x for x, _ in items].index(k)
    items[at] = items[-1]
    m.clear()
    m.update(items[:-1])
    return ("some", v)


class N:
    """Text, and what it does to an environment. `reads` are the variables in it; `loose`: its type needs saying."""
    __slots__ = ("text", "ev", "reads", "loose")

    def __init__(self, text, ev, reads=(), kids=(), loose=False):
        self.text, self.ev, self.loose = text, ev, loose
        self.reads = frozenset(reads).union(*[k.reads for k in kids])


class P:
    """A place that can be changed: its text, the variable it is in, what works out its indexes, and what finds it."""
    __slots__ = ("text", "root", "prep", "at", "reads", "t")

    def __init__(self, text, root, prep, at, reads, t): self.text, self.root, self.prep, self.at, self.reads, self.t = text, root, prep, at, frozenset(reads), t


Var = collections.namedtuple("Var", "name t w")
Fn = collections.namedtuple("Fn", "name params ret body self_ io")

# The library: what it is called on (`mut`: changed in place), its name, what it takes, what it gives, and the same in Python.
# `at`: a place in the list; `n`: a small number; `key`: a key of the map; `less`: a closure that says which comes first.
T, U, K, V = "T", "U", "K", "V"
ordered = lambda g, b: b["T"] in (I, S)
eq = lambda g, b: g.plain(b["T"])
LIB = [
    (("vec", T), True, "push", [T], None, lambda g, b, xs, x: xs.append(x), None),
    (("vec", T), True, "pop", [], ("opt", T), lambda g, b, xs: ("some", xs.pop()) if xs else NONE, None),
    (("vec", T), True, "insert", ["at+", T], None, lambda g, b, xs, i, x: xs.insert(within(i, len(xs) + 1), x), None),
    (("vec", T), True, "remove", ["at"], T, lambda g, b, xs, i: xs.pop(within(i, len(xs))), None),
    (("vec", T), True, "swap", ["at", "at"], None, lambda g, b, xs, i, j: (lambda x, y: (xs.__setitem__(i, y), xs.__setitem__(j, x)))(xs[within(i, len(xs))], xs[within(j, len(xs))]) and None, None),
    (("vec", T), True, "extend", [("vec", T)], None, lambda g, b, xs, ys: xs.extend(ys), None),
    (("vec", T), True, "truncate", ["n"], None, lambda g, b, xs, n: xs.__delitem__(slice(n, None)), None),
    (("vec", T), True, "clear", [], None, lambda g, b, xs: xs.clear(), None),
    (("vec", T), True, "reverse", [], None, lambda g, b, xs: xs.reverse(), None),
    (("vec", T), True, "sort", [], None, lambda g, b, xs: xs.sort(), ordered),
    (("vec", T), True, "sort_by", ["less"], None, lambda g, b, xs, f: xs.sort(), ordered),
    (("vec", T), False, "len", [], I, lambda g, b, xs: len(xs), None),
    (("vec", T), False, "is_empty", [], B, lambda g, b, xs: not xs, None),
    (("vec", T), False, "get", ["n"], ("opt", T), lambda g, b, xs, i: ("some", xs[i]) if 0 <= i < len(xs) else NONE, None),
    (("vec", T), False, "first", [], ("opt", T), lambda g, b, xs: ("some", xs[0]) if xs else NONE, None),
    (("vec", T), False, "last", [], ("opt", T), lambda g, b, xs: ("some", xs[-1]) if xs else NONE, None),
    (("vec", T), False, "contains", [T], B, lambda g, b, xs, x: x in xs, eq),
    (("vec", T), False, "index_of", [T], ("opt", I), lambda g, b, xs, x: ("some", xs.index(x)) if x in xs else NONE, eq),
    (("vec", T), False, "join", [S], S, lambda g, b, xs, sep: (lambda x: x if len(x) <= 60 else g.trap())(sep.join(g.show(x, b["T"], False) for x in xs)), lambda g, b: g.plain(b["T"]) and b["T"][0] in ("i64", "str", "bool")),
    (("vec", T), False, "map", [("fn", (T,), U)], ("vec", U), lambda g, b, xs, f: [f(x) for x in xs], None),
    (("vec", T), False, "filter", [("fn", (T,), B)], ("vec", T), lambda g, b, xs, f: [x for x in xs if f(dup(x))], None),
    (("vec", T), False, "any", [("fn", (T,), B)], B, lambda g, b, xs, f: any(f(x) for x in xs), None),
    (("vec", T), False, "all", [("fn", (T,), B)], B, lambda g, b, xs, f: all(f(x) for x in xs), None),
    (("vec", T), False, "count", [("fn", (T,), B)], I, lambda g, b, xs, f: sum(1 for x in xs if f(x)), None),
    (("vec", T), False, "find", [("fn", (T,), B)], ("opt", T), lambda g, b, xs, f: next((("some", x) for x in xs if f(dup(x))), NONE), None),
    (("vec", T), False, "position", [("fn", (T,), B)], ("opt", I), lambda g, b, xs, f: next((("some", i) for i, x in enumerate(xs) if f(x)), NONE), None),
    (("vec", T), False, "fold", [U, ("fn", (U, T), U)], U, lambda g, b, xs, a, f: g.folded(xs, a, f), None),
    (("arr", T, 2), False, "to_vec", [], ("vec", T), lambda g, b, xs: xs, None),
    (("arr", T, 3), False, "to_vec", [], ("vec", T), lambda g, b, xs: xs, None),
    (("arr", T, 2), False, "len", [], I, lambda g, b, xs: 2, None),
    (S, False, "len", [], I, lambda g, b, s: len(s), None),
    (S, False, "is_empty", [], B, lambda g, b, s: not s, None),
    (S, False, "trim", [], S, lambda g, b, s: s.strip(" "), None),
    (S, False, "upper", [], S, lambda g, b, s: s.upper(), None),
    (S, False, "repeat", ["n"], S, lambda g, b, s, n: (s * n)[:40] if len(s) * n <= 40 else g.trap(), None),
    (S, False, "replace", [S, S], S, lambda g, b, s, x, y: s if not x else s.replace(x, y) if len(s.replace(x, y)) <= 40 else g.trap(), None),
    (S, False, "contains", [S], B, lambda g, b, s, x: x in s, None),
    (S, False, "starts_with", [S], B, lambda g, b, s, x: s.startswith(x), None),
    (S, False, "ends_with", [S], B, lambda g, b, s, x: s.endswith(x), None),
    (S, False, "find", [S], ("opt", I), lambda g, b, s, x: ("some", s.find(x)) if x in s else NONE, None),
    (S, False, "strip_prefix", [S], ("opt", S), lambda g, b, s, x: ("some", s[len(x):]) if s.startswith(x) else NONE, None),
    (S, False, "split", [S], ("vec", S), lambda g, b, s, x: s.split(x) if x else list(s), None),
    (S, False, "words", [], ("vec", S), lambda g, b, s: s.split(), None),
    (S, False, "chars", [], ("vec", S), lambda g, b, s: list(s), None),
    (S, False, "to_i64", [], ("opt", I), lambda g, b, s: ("some", int(s)) if re.fullmatch(r"\d{1,18}", s, re.A) else NONE if not re.fullmatch(r"[-+]?\d+", s, re.A) else g.trap(), None),
    (("map", K, V), True, "insert", ["key", V], None, lambda g, b, m, k, v: m.__setitem__(k, v), None),
    (("map", K, V), True, "remove", ["key"], ("opt", V), lambda g, b, m, k: remove(m, k), None),
    (("map", K, V), True, "clear", [], None, lambda g, b, m: m.clear(), None),
    (("map", K, V), False, "len", [], I, lambda g, b, m: len(m), None),
    (("map", K, V), False, "contains", ["key"], B, lambda g, b, m, k: k in m, None),
    (("map", K, V), False, "get", ["key"], ("opt", V), lambda g, b, m, k: ("some", m[k]) if k in m else NONE, None),
    (("map", K, V), False, "keys", [], ("vec", K), lambda g, b, m: list(m), None),
    (("map", K, V), False, "values", [], ("vec", V), lambda g, b, m: list(m.values()), None),
    (("set", K), True, "insert", ["key"], None, lambda g, b, m, k: m.setdefault(k, True) and None, None),
    (("set", K), True, "remove", ["key"], None, lambda g, b, m, k: remove(m, k) and None, None),
    (("set", K), False, "len", [], I, lambda g, b, m: len(m), None),
    (("set", K), False, "contains", ["key"], B, lambda g, b, m, k: k in m, None),
    (("set", K), False, "items", [], ("vec", K), lambda g, b, m: list(m), None),
    (("opt", T), False, "is_some", [], B, lambda g, b, o: o[0] == "some", None),
    (("opt", T), False, "is_none", [], B, lambda g, b, o: o[0] == "none", None),
    (("opt", T), False, "map", [("fn", (T,), U)], ("opt", U), lambda g, b, o, f: ("some", f(o[1])) if o[0] == "some" else NONE, None),
    (("opt", T), False, "ok_or", [U], ("res", T, U), lambda g, b, o, e: ("ok", o[1]) if o[0] == "some" else ("err", e), None),
    (("res", T, U), False, "is_ok", [], B, lambda g, b, x: x[0] == "ok", None),
    (("res", T, U), False, "to_option", [], ("opt", T), lambda g, b, x: ("some", x[1]) if x[0] == "ok" else NONE, None),
    (("res", T, U), False, "error", [], ("opt", U), lambda g, b, x: ("some", x[1]) if x[0] == "err" else NONE, None),
    (("res", T, U), False, "map_err", [("fn", (U,), S)], ("res", T, S), lambda g, b, x, f: x if x[0] == "ok" else ("err", f(x[1])), None),
]


class Gen:
    def __init__(self, seed):
        self.r, self.seed = random.Random(seed), seed
        self.n = 0
        self.vars, self.locked, self.only = [], [], None
        # Where the text being written stands: what its function gives (for `?` and `return`), in a loop, in a closure.
        self.ret, self.loop, self.pure, self.io, self.top = None, False, False, False, False
        self.live, self.out, self.fns, self.methods = None, [], [], {}
        # What a variable holds that the statement being written has just made.
        self.known = {}
        # What was written, and what of it ran in the model of the finished program.
        self.used, self.ran = collections.Counter(), collections.Counter()
        self.threads = False
        self.memo = {}
        self.types()

    def counted(self, name, x):
        """The same, and it says when it runs."""
        def ev(e):
            self.ran[name] += 1
            return x.ev(e)

        return N(x.text, ev, x.reads, loose=x.loose)

    def fresh(self, p="v"):
        self.n += 1
        return f"{p}{self.n}"

    def trap(self): raise Trap

    # ---- types

    def rtype(self, d, fn=False):
        r = self.r
        if d <= 0 or r.random() < 0.3: return r.choice([I, I, S, S, S, B])
        k = r.choice(["vec"] * 4 + ["arr", "opt", "opt", "res", "map", "map", "set", "pair"] + ["named"] * 4 + ["fn"] * fn)
        if k == "vec": return ("vec", self.rtype(d - 1, fn))
        if k == "arr": return r.choice([("arr", self.rtype(d - 1), r.choice([2, 2, 3])), ("arr", I, 20)])
        if k == "opt": return ("opt", self.rtype(d - 1))
        if k == "res": return ("res", self.rtype(d - 1), r.choice([S, S, I, FAIL]))
        if k == "map": return ("map", r.choice([S, S, I]), self.rtype(d - 1, fn))
        if k == "set": return ("set", r.choice([S, I]))
        if k == "pair": return ("pair", self.rtype(d - 1), self.rtype(d - 1))
        if k == "named": return r.choice(self.named) if self.named else S
        return ("fn", (self.rtype(1),), self.rtype(1))

    def types(self):
        r = self.r
        self.structs, self.enums, self.named, self.defaults = {}, {"Fail": [("nothing", []), ("text", [S]), ("list", [("vec", S)]), ("code", [I])]}, [], {}
        # What a field has when nothing is said, and a constant, are written out.
        self.still = True

        def enum(name):
            me = ("enum", name)
            self.enums[name] = [("v0", [])]
            self.named.append(me)
            self.enums[name] += [(f"v{j}", [r.choice([me, ("opt", me), ("vec", me), ("res", me, S)]) if r.random() < 0.35 else self.rtype(1) for _ in range(r.randrange(1, 3))]) for j in range(1, r.randrange(2, 5))]

        enum("E0")
        for i in range(r.randrange(2, 4)):
            name = f"R{i}"
            self.structs[name] = [(f"f{j}", self.rtype(2, fn=i > 0 and r.random() < 0.3)) for j in range(r.randrange(2, 5))]
            # The second one mostly keeps a closure. The first stays printable: lists and maps of it are always there.
            if i == 1 and r.random() < 0.7: self.structs[name].append((f"f{len(self.structs[name])}", ("fn", (self.rtype(1),), self.rtype(1))))
            for f, ft in self.structs[name][1:]:
                if ft[0] in ("i64", "str", "vec", "opt") and r.random() < 0.3: self.defaults[name, f] = self.lit(ft, 0)
            self.named.append(("struct", name))
        if r.random() < 0.6: enum("E1")
        self.universe = []
        # Some are always there: rows, a map that holds structs, a list of them, managed small arrays, what may be missing of a type that contains itself, and two results
        # whose failure holds memory.
        for t in [I, S, B, ("vec", I), ("vec", S)] + self.named + [("vec", ("vec", I)), ("map", S, ("struct", "R0")), ("vec", ("struct", "R0")), ("arr", ("vec", I), 3), ("arr", S, 3), ("opt", ("enum", "E0")), ("res", I, FAIL), ("res", ("vec", S), S)] + [self.rtype(2, fn=True) for _ in range(7)]:
            if t not in self.universe: self.universe.append(t)
        # What they are made of is there too, while there is room.
        for t in self.universe:
            for p in self.parts(t):
                if p not in self.universe and len(self.universe) < 28: self.universe.append(p)
        # Constants of types that are counted live as long as the program.
        self.consts = []
        for t in r.sample(self.universe, 4):
            if self.plain(t) and t[0] not in ("i64", "bool") and not self.holds(t, lambda x: x[0] in ("map", "set") or x[0] == "arr" and x[2] > 3, "const"):
                a = self.lit(t, 2)
                self.consts.append((f"K{len(self.consts)}", t, a, a.ev({})))
        self.still = False

    def parts(self, t):
        k = t[0]
        if k in ("struct", "pair"): return [ft for _, ft in self.fields(t)]
        if k == "enum": return [p for _, ps in self.variants(t) for p in ps]
        if k == "fn": return [*t[1], t[2]]
        return [x for x in t[1:] if isinstance(x, tuple)]

    def fields(self, t): return self.structs[t[1]] if t[0] == "struct" else [("a", t[1]), ("b", t[2])]

    def variants(self, t): return self.enums[t[1]] if t[0] == "enum" else [("some", [t[1]]), ("none", [])] if t[0] == "opt" else [("ok", [t[1]]), ("err", [t[2]])]

    def holds(self, t, what, key):
        """Whether there is something of this kind in the type, or in what it is made of. Types may contain themselves."""
        if (key, t) not in self.memo:
            seen, todo = set(), [t]
            while todo:
                x = todo.pop()
                if x in seen: continue
                seen.add(x)
                if what(x): break
                todo += self.parts(x)
            else: x = None
            self.memo[key, t] = x is not None
        return self.memo[key, t]

    def plain(self, t):
        """It can be printed and compared: there is no function in it."""
        return not self.holds(t, lambda x: x[0] == "fn", "fn")

    def jsonable(self, t):
        """What comes back from JSON as it went in. A set does not, nor `.some(.none)`, and the keys of an object are text."""
        return self.plain(t) and not self.holds(t, lambda x: x[0] == "set" or x[0] == "opt" and x[1][0] == "opt" or x[0] == "map" and x[1] == B or x[0] == "arr" and x[2] > 3, "json")

    def show(self, v, t, inner=True):
        k = t[0]
        if k == "i64": return str(v)
        if k == "bool": return "true" if v else "false"
        if k == "str": return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"' if inner else v
        if k in ("vec", "arr"): return "[" + ", ".join(self.show(x, t[1]) for x in v) + "]"
        if k == "map": return "{" + ", ".join(self.show(a, t[1]) + ": " + self.show(b, t[2]) for a, b in v.items()) + "}"
        if k == "set": return "HashSet { _map: {" + ", ".join(self.show(a, t[1]) + ": true" for a in v) + "} }"
        if k in ("struct", "pair"): return ("Pair" if k == "pair" else t[1]) + " { " + ", ".join(f"{f}: {self.show(v[f], ft)}" for f, ft in self.fields(t)) + " }"
        ps = dict(self.variants(t))[v[0]]
        return "." + v[0] + ("(" + ", ".join(self.show(x, p) for x, p in zip(v[1:], ps)) + ")" if ps else "")

    # ---- values without a past

    def lit(self, t, d=1):
        r, k = self.r, t[0]
        if k == "i64":
            v = r.randrange(6)
            return N(str(v), lambda e: v)
        if k == "bool":
            v = r.random() < 0.5
            return N("true" if v else "false", lambda e: v)
        if k == "str":
            v = r.choice(WORDS)
            # A text that is written out lies in the program itself and is never counted. Put together of two, it lies where the counted ones lie,
            # and only there a count that is wrong can be seen.
            if v and not self.still and r.random() < 0.5:
                at = r.randrange(len(v) + 1)
                return N(f'("{v[:at]}" + "{v[at:]}")', lambda e: v)
            return N(f'"{v}"', lambda e: v)
        if k == "vec":
            xs = [self.lit(t[1], d - 1) for _ in range(r.randrange(1, 4) if d > 0 and r.random() < 0.8 else 0)]
            return N("[" + ", ".join(x.text for x in xs) + "]", lambda e: [x.ev(e) for x in xs], loose=not xs or any(x.loose for x in xs))
        if k == "arr":
            if t[2] > 3 or r.random() < 0.3:
                x = self.lit(t[1], d - 1)
                return N(f"[{x.text}; {t[2]}]", lambda e: [x.ev(e) for _ in range(t[2])], loose=x.loose)
            xs = [self.lit(t[1], d - 1) for _ in range(t[2])]
            return N("[" + ", ".join(x.text for x in xs) + "]", lambda e: [x.ev(e) for x in xs], loose=True)
        if k == "map": return N("HashMap.new()", lambda e: {}, loose=True)
        if k == "set": return N("HashSet.new()", lambda e: {}, loose=True)
        if k in ("struct", "pair"):
            xs = [(f, self.lit(ft, d - 1)) for f, ft in self.fields(t)]
            return N(("Pair" if k == "pair" else t[1]) + " { " + ", ".join(f"{f}: {x.text}" for f, x in xs) + " }", lambda e: {f: x.ev(e) for f, x in xs}, loose=k == "pair" and any(x.loose for _, x in xs))
        if k == "fn":
            ps = [self.fresh("c") for _ in t[1]]
            x = self.lit(t[2], 0)
            body = N(x.text, lambda e: x.ev(e))
            return N("|" + ", ".join(f"{p}: {spell(pt)}" for p, pt in zip(ps, t[1])) + "| {\n" + "".join(f"let _ = {p}\n" for p in ps) + f"let {ps[0]}r: {spell(t[2])} = {x.text}\n{ps[0]}r }}", lambda e: self.closure(ps, body, e), loose=True)
        vs = self.variants(t)
        # A failure mostly holds something: a text or a list.
        if t == FAIL: vs = [vs[1], vs[1], vs[2], r.choice(vs)]
        name, ps = vs[-1] if k == "opt" and (d <= 0 or r.random() < 0.5) else vs[0] if k == "enum" and t != FAIL and (d <= 0 or r.random() < 0.4) else r.choice(vs)
        xs = [self.lit(p, d - 1) for p in ps]
        head = f"{t[1]}.{name}" if k == "enum" and r.random() < 0.3 else f".{name}"
        return N(head + ("(" + ", ".join(x.text for x in xs) + ")" if xs else ""), lambda e: (name, *[x.ev(e) for x in xs]), loose=head[0] == ".")

    def closure(self, params, body, e, mine=()):
        """A closure holds copies of what it uses."""
        held = {k: dup(e[k]) for k in body.reads if k in e and k not in params and k not in mine}

        def call(*args):
            step(5)
            self.ran["closure called"] += 1
            inner = dict(held)
            inner["$d"] = []
            inner.update(zip(params, args))
            try: return body.ev(inner)
            except Leave as l:
                if l.kind != "return": raise
                return l.value

        return call

    # ---- what is there

    def pick(self, t, writable=False):
        c = [v for v in self.vars if v.t == t and (not writable or v.w and v.name not in self.locked and self.only in (None, v.name))]
        return self.r.choice(c) if c else None

    def var(self, v):
        name = v.name
        return N(name, lambda e: dup(e[name]), [name])

    def leaf(self, t):
        v = self.pick(t)
        return self.var(v) if v and self.r.random() < 0.8 else self.lit(t)

    def now(self, text):
        """What lies at a path just now, where that is known: in `main`, before the statement that is being written."""
        m = re.match(r"\w+", text)
        live = self.known if m and m[0] in self.known else self.live
        if live is None or not m or m[0] not in live: return None
        v, at = live[m[0]], m.end()
        while at < len(text):
            s = STEP.match(text, at)
            if not s: return None
            try: v = v[s[1]] if s[1] is not None else v[int(s[2])] if s[2] is not None else v[s[3]]
            except (KeyError, IndexError, TypeError): return None
            at = s.end()
        return v

    def size(self, text):
        """How long the list at a path is just now, where that is known."""
        v = self.now(text)
        return len(v) if isinstance(v, (list, dict, str)) else None

    def index(self, base, d, n=None, more=0):
        """A number that is mostly a place in the list."""
        r = self.r
        if n is not None:
            k = r.randrange(n)
            return N(str(k), lambda e: k)
        size = self.size(base)
        k = r.randrange(size + more) if size else r.choice([0, 0, 0, 1, 2])
        if r.random() < 0.8: return N(str(k), lambda e: k)
        a, m = self.expr(I, d), max(size or 2, 1)
        return N(f"({a.text} % {m})", lambda e: a.ev(e) % m, kids=[a])

    def key(self, t, base, d):
        r = self.r
        if r.random() < 0.25: return self.expr(t, d)
        v, m = r.choice(KEYS[t]), self.now(base)
        if isinstance(m, dict) and m:
            # Mostly a key that is there: written out, or read from a variable that holds it just now, which is how keys come in programs.
            if r.random() < 0.3:
                vs = [w for w in self.vars if w.t == t and self.now(w.name) in m]
                if vs: return self.var(r.choice(vs))
            if r.random() < 0.6: v = r.choice(list(m))
        return N(self.show(v, t), lambda e: v)

    def place(self, t, d):
        """Somewhere that holds a `t` and can be changed: a variable, or down from one through fields, elements and entries that are there now."""
        r = self.r
        vs = [v for v in self.vars if v.w and v.name not in self.locked and self.only in (None, v.name)]
        own = [v for v in vs if v.t == t]
        if own and r.random() < 0.4: return self.whole(r.choice(own))
        vs = [v for v in vs if self.reaches(v.t, t, INSIDE)]
        for v in r.sample(vs, min(len(vs), 3)):
            q, best = self.whole(v), None
            for _ in range(4):
                if q.t == t:
                    best = q
                    if r.random() < 0.6: break
                k = q.t[0]
                if k in ("struct", "pair"): ways = [("f", f, ft) for f, ft in self.fields(q.t) if self.reaches(ft, t, INSIDE)]
                elif k in ("vec", "arr", "map"):
                    inner = q.t[2] if k == "map" else q.t[1]
                    ways = [("k" if k == "map" else "e", None, inner)] if self.size(q.text) != 0 and self.reaches(inner, t, INSIDE) else []
                else: ways = []
                if not ways: break
                how, f, ft = r.choice(ways)
                q = self.into(q, how, f, ft, d)
            if q.t == t: best = q
            if best: return best

    def whole(self, v): return P(v.name, v.name, lambda e: [], lambda e, ix, n=v.name: (e, n), [v.name], v.t)

    def into(self, q, how, f, t, d, i=None):
        """From a place to a field (`f`), an element (`e`) or an entry (`k`) of it. `i`: which one, if that is given."""
        if how == "f": return P(f"{q.text}.{f}", q.root, q.prep, lambda e, ix: (lambda box, key: (box[key], f))(*q.at(e, ix)), q.reads, t)
        u = q.t
        i = i or (self.key(u[1], q.text, d) if how == "k" else self.index(q.text, d, u[2] if u[0] == "arr" else None))

        def prep(e):
            ix = q.prep(e)
            ix.append(i.ev(e))
            return ix

        def at(e, ix):
            k = ix.pop()
            box, key = q.at(e, ix)
            if how == "k" and k not in box[key] or how == "e" and not 0 <= k < len(box[key]): raise Trap
            return box[key], k

        return P(f"{q.text}[{i.text}]", q.root, prep, at, q.reads | i.reads, t)

    def inside(self, v, d, along=None):
        """A place in this variable: all of it, or down to a field, an element or an entry that is there now.
        `along`: a path that was read in it. Then the place is mostly that path or a part of the way to it, so that a change there is one of what was read."""
        q = self.whole(v)
        if along and self.r.random() < 0.8:
            # `(x.f ?? y)` is read in `x.f`.
            along = along.lstrip("(")
            steps, at = [], len(v.name)
            while (s := STEP.match(along, at)) and along.startswith(v.name):
                steps.append(s)
                at = s.end()
            for s in steps[:self.r.randrange(len(steps) + 1)]:
                k = q.t[0]
                if s[1] is not None and k in ("struct", "pair"): q = self.into(q, "f", s[1], dict(self.fields(q.t))[s[1]], d)
                elif s[1] is None and k in ("vec", "arr", "map"):
                    i = s[3] if s[3] is not None else int(s[2])
                    q = self.into(q, "k" if k == "map" else "e", None, q.t[2] if k == "map" else q.t[1], d, N(s[0][1:-1], lambda e, i=i: i))
                else: break
            # A path that was the whole variable says nothing about where in it: then anywhere.
            if steps and self.r.random() < 0.7: return q
        for _ in range(3):
            k = q.t[0]
            if self.r.random() < 0.35: break
            if k in ("struct", "pair"):
                f, ft = self.r.choice(self.fields(q.t))
                q = self.into(q, "f", f, ft, d)
            elif k in ("vec", "arr", "map") and self.size(q.text) != 0: q = self.into(q, "k" if k == "map" else "e", None, q.t[2] if k == "map" else q.t[1], d)
            else: break
        return q

    def path(self, v, want, whole=False, soft=False, must=False):
        """A way from a variable down to a part of it of the type that is wanted, read where it lies: fields, elements, entries, `?`.
        `soft`: also through an `Option` with `??`, where `?` cannot stand. `must`: only a way that goes through `?` or `??`."""
        r = self.r
        for _ in range(6):
            t, text, steps, through = v.t, v.name, [], False
            for _ in range(4):
                k = t[0]
                if t == want and (steps or whole) and not (must and not through) and (r.random() < 0.6 or k not in ("struct", "pair", "vec", "arr", "map")): break
                if k in ("struct", "pair"):
                    f, t = r.choice(self.fields(t))
                    steps.append(lambda x, f=f: x[f])
                    text += f".{f}"
                elif k in ("vec", "arr", "map"):
                    n = t[2] if k == "arr" else self.size(text)
                    if n == 0: break
                    i = self.key(t[1], text, 0) if k == "map" else N(str(r.randrange(n or 2)), None)
                    if i.reads: break
                    i = i.ev({}) if k == "map" else int(i.text)
                    steps.append(lambda x, i=i, k=k: x[i] if (i in x if k == "map" else 0 <= i < len(x)) else self.trap())
                    text += f"[{self.show(i, t[1]) if k == 'map' else i}]"
                    t = t[2] if k == "map" else t[1]
                elif self.ret and (k == "opt" and self.ret[0] == "opt" or k == "res" and self.ret[0] == "res" and t[2] == self.ret[2]):
                    steps.append(lambda x: x[1] if x[0] in ("some", "ok") else (_ for _ in ()).throw(Leave("return", x)))
                    # Two in a row would read as `??`.
                    text, t = (f"({text})" if text.endswith("?") else text) + "?", t[1]
                    through = True
                elif soft and k == "opt" and r.random() < 0.6:
                    other = self.lit(t[1], 1)
                    steps.append(lambda x, other=other: x[1] if x[0] == "some" else other.ev({}))
                    text, t = f"({text} ?? {other.text})", t[1]
                    through = True
                else: break
            if t != want or not (steps or whole) or must and not through: continue

            def ev(e, steps=steps):
                x = e[v.name]
                for f in steps: x = f(x)
                return dup(x)

            return N(text, ev, [v.name])

    def near(self, q, t, d):
        """An argument next to a place that the statement changes: sometimes read from the very variable."""
        if isinstance(q, P) and self.r.random() < 0.35:
            v = next((v for v in self.vars if v.name == q.root), None)
            x = v and self.path(v, t, whole=True)
            if x and (t[0] == "vec" and self.r.random() < 0.35 or t == S and self.r.random() < 0.5) and re.fullmatch(r'\w+(?:\.\w+|\[\d+\]|\["\w*"\])*', x.text):
                # A part of the list or text, read from it while the statement changes it: `xs.extend(xs[1..])` or `f(mut s, s[1..])`.
                form, f = self.r.choice(PARTS)
                x = self.counted("slice of text next to mut" if t == S else "slice of vec next to mut", N(form.format(x.text), lambda e, x=x, f=f: f(x.ev(e)), x.reads))
            if x: return self.counted("read from the variable that is changed", x)
        return self.expr(t, d)

    def took(self, d, must=False, on=None):
        """`took(mut x, y, x.v?)`: what a call reads lies in what the same call empties, through fields, elements, entries, `?`, `??` and string slices.
        That is the fault of 0.2.0: the function puts `y` into `x` and only then looks at what it was given, and gives it back as text.
        What is read stands last. Before another argument the compiler keeps it for another reason, and the fault would not show."""
        r = self.r
        vs = [on] if on else [v for v in self.vars if v.w and v.name not in self.locked and self.only in (None, v.name)]
        for v in r.sample(vs, min(len(vs), 6)):
            # First what is counted by itself: a list, a text, a map, a set.
            for u in sorted(r.sample(self.universe, min(len(self.universe), 8)), key=lambda u: u[0] not in ("vec", "str", "map", "set")):
                same_str = u == S and v.t == S and not must
                if (u == v.t and not same_str) or u[0] == "bool" or not self.plain(u) or not self.reaches(v.t, u): continue
                x = self.var(v) if same_str else self.path(v, u, soft=True, must=must)
                if not x: continue
                if u == S and (same_str or r.random() < 0.5) and re.fullmatch(r'\w+(?:\.\w+|\[\d+\]|\["\w*"\])*', x.text):
                    form, f = r.choice(PARTS)
                    x = self.counted("took: string slice next to mut", N(form.format(x.text), lambda e, x=x, f=f: f(x.ev(e)), x.reads))
                if on:
                    # What was made for this call is made so that the call is reached: `?` finds something.
                    try: x.ev({on.name: dup(self.known[on.name])})
                    except (Leave, Trap): continue
                q = self.inside(v, 0, x.text)
                self.locked.append(v.name)
                try: y = self.expr(q.t, 0)
                finally: self.locked.pop()
                # Itself would empty nothing.
                if y.text == q.text: y = self.lit(q.t, 1)
                model = lambda p, b, a, u=u: (p[0].__setitem__(p[1], b), self.show(a, u, False).replace('"', "")[:12])[1]
                return self.counted("took: read from what the call empties", self.call("took(mut {0}, {1}, {2})", [q, y, x], model, d))

    def s_took(self, d, must=False):
        """What `Gen.took` gives gets a name and is looked at. Mostly the call is about a variable that was made for it just before:
        nobody else holds what is in it, so what the call empties is let go of at once."""
        r = self.r
        new = made = c = None
        ks = self.universe
        if must:
            # What `?` can be read from in this function.
            fit = [u for u in ks if u[0] == self.ret[0] and (u[0] == "opt" or u[2] == self.ret[2])]
            ks = [k for k in ks if any(self.reaches(k, o) for o in fit)]
        if must or r.random() < 0.5:
            for k in r.sample(ks, min(len(ks), 6)):
                if k[0] in ("fn", "bool", "i64") or (k == S and must): continue
                made = N('("ab" + "cde")', lambda e: "abcde") if k == S else self.lit(k, 2)
                new = Var(self.fresh(), k, True)
                self.vars.append(new)
                self.known[new.name] = made.ev({})
                try: c = self.took(d, must, new)
                finally: del self.known[new.name]
                if c: break
                self.vars.pop()
                new = None
        # At the head of a function the call is never about a parameter: its `?` would mostly leave before the rest of the function is reached.
        c = c or (None if must else self.took(d))
        if not c: return
        mine = Var(self.fresh(), S, True)
        self.vars.append(mine)
        after = self.uses([mine])
        text = (f"let {new.name}: {spell(new.t)} = {made.text}\n" if new else "") + f"let {mine.name}: str = {c.text}\n" + "\n".join(x.text for x in after)

        def ev(e):
            if new: e[new.name] = made.ev(e)
            e[mine.name] = c.ev(e)
            for x in after: x.ev(e)

        return N(text, ev, [mine.name], kids=[c, *after])

    def subject(self, u, d):
        """What a pattern or a loop looks into: mostly where it lies, in a variable that the body can change. Gives it, and a change of that variable."""
        if self.r.random() < 0.75:
            vs = [v for v in self.vars if v.w and v.name not in self.locked and self.only in (None, v.name) and self.reaches(v.t, u)]
            for v in self.r.sample(vs, min(len(vs), 8)):
                x = self.path(v, u, whole=True)
                if x: return x, (self.change(v.name, 1, x.text) if self.r.random() < 0.8 else None)
        return self.typed(u, d if self.r.random() < 0.5 else 0), None

    def reaches(self, t, want, through=INSIDE + ("opt", "res"), seen=()):
        """Whether something of the type that is wanted can lie in a `t`, by steps of the kinds that are named."""
        if t == want: return True
        k = t[0]
        if t in seen or k not in through: return False
        return any(self.reaches(p, want, through, seen + (t,)) for p in ([ft for _, ft in self.fields(t)] if k in ("struct", "pair") else [t[2] if k == "map" else t[1]]))

    def uses(self, names):
        """The names of a pattern, read once more at the end of what they are for."""
        out = []
        for v in names:
            if self.plain(v.t) and not self.pure and self.say(): out.append(N(f"print({v.name})", lambda e, v=v: self.out.append(self.show(e[v.name], v.t, False)), [v.name]))
            else: out.append(N(f"let _ = same({v.name})", lambda e: None, [v.name]))
        return out

    # ---- the order of things

    def late(self, parts, d, along=None):
        """Sometimes a later part changes what an earlier one has read, or the place that the call is about to change.
        `along`: what the call reads, where that is deeper than its first part: the row of `xs[1].len()`."""
        for j in range(1, len(parts)):
            if not isinstance(parts[j], N): continue
            # What was read where it lies, as a variable or a path into one, is what a change behind it would show in.
            bare = [p for p in parts[:j] if isinstance(p, P) or re.fullmatch(r'\w+(\.\w+|\[\w+\]|\["\w*"\])*\??', p.text)]
            if self.r.random() > (0.35 if bare else 0.06): continue
            roots = sorted({n for p in bare or parts[:j] for n in p.reads if any(v.name == n and v.w for v in self.vars) and n not in self.locked and self.only in (None, n)})
            if not roots: continue
            root = self.r.choice(roots)
            m = self.change(root, d, along if along and parts[0].text == root else next((p.text for p in bare if p.text.startswith(root)), None))
            if m:
                x = parts[j]
                parts[j] = self.counted("late: changed after it was read", N("{\n" + m.text + "\n" + x.text + " }", lambda e, m=m, x=x: (m.ev(e), x.ev(e))[1], kids=[m, x], loose=True))
        return parts

    def change(self, root, d, along=None):
        """A statement that changes this variable or something in it: it takes a place in it, and does what can be done to that."""
        v = next((v for v in self.vars if v.name == root), None)
        if not v: return
        keep, self.only, d = self.only, root, min(d, 1)
        try:
            for _ in range(4):
                q = self.inside(v, d, along)
                mine = [(entry, b) for entry in LIB if entry[1] for b in [unify(entry[0], q.t, {})] if b is not None]
                how = self.r.choice(["assign", "assign"] + ["fnmut", "fnmut"] * (q.t[0] != "fn") + ["add", "add"] * (q.t in (S, I)) + ["lib"] * 4 * bool(mine) + ["grow"] * (q.t[0] == "struct") + ["put"] * (v.t[0] == "map") + ["user"])
                if how == "lib":
                    entry, b = self.r.choice(mine)
                    s = self.method(entry, b, q.t, d, q)
                    if s and entry[4] is not None: s = N("let _ = " + s.text, s.ev, kids=[s])
                elif how == "fnmut":
                    y = self.expr(q.t, 0)
                    if y.text == q.text: y = self.lit(q.t, 1)
                    fnv, p1, p2 = self.fresh("fv"), self.fresh("a"), self.fresh("b")
                    ty_s = spell(q.t)
                    fmt = "{{\nlet " + fnv + ": fn(mut " + ty_s + ", " + ty_s + ") -> i64 = |mut " + p1 + ", " + p2 + "| {{\n" + p1 + " = " + p2 + "\n0\n}}\nlet _ = " + fnv + "(mut {0}, {1})\n}}"
                    s = self.counted("mutated through a function value", self.call(fmt, [q, y], lambda x, val: x[0].__setitem__(x[1], val), d))
                elif how == "grow": s = self.call("{0}.grow({1})", [q, self.near(q, S, d)], lambda x, by, u=q.t: self.grow(x[0][x[1]], u, by), d)
                else: s = getattr(self, "s_" + how)(d, *([q] if how in ("assign", "add") else []))
                if s: return s
        finally: self.only = keep

    def call(self, fmt, parts, model, d=0, loose=False, along=None):
        """Values from left to right, the indexes of places among them; then the places are found, and then it happens."""
        parts = self.late(list(parts), d, along)

        def ev(e):
            got = [p.prep(e) if isinstance(p, P) else p.ev(e) for p in parts]
            return model(*[p.at(e, g) if isinstance(p, P) else g for p, g in zip(parts, got)])

        return N(fmt.format(*[p.text for p in parts]), ev, [n for p in parts for n in p.reads], loose=loose)

    def typed(self, t, d):
        """An expression whose type is plain without help."""
        a = self.expr(t, d)
        if not a.loose: return a
        v = self.fresh()
        return N("{ let " + f"{v}: {spell(t)} = {a.text}\n{v} " + "}", a.ev, kids=[a])

    def scoped(self, make):
        n, ctx = len(self.vars), (self.ret, self.loop, self.pure)
        try: return make()
        finally:
            del self.vars[n:]
            self.ret, self.loop, self.pure = ctx

    def body(self, n, d, first=(), last=None, names=(), quiet=False, change=None):
        """A block in braces: what `defer` holds back runs when it ends, however it ends. With `last`, it has a value.
        `change`: a statement that changes what the names were taken from; they are read again after it."""
        def make():
            self.vars += names
            items = list(first) + ([self.counted("changed while its parts have names", change)] if change else []) + [self.stmt(d) for _ in range(n)] + (self.uses(names) if change else [])
            value = self.expr(last, d) if last else None
            if value and value.loose:
                # The last line of a block has no type to go by.
                v, a = self.fresh(), value
                value = N(f"let {v}: {spell(last)} = {a.text}\n{v}", a.ev, kids=[a])
            return items, value

        items, value = self.scoped(make)
        unused = "" if quiet else "".join(f"let _ = {v.name}\n" for v in names)

        def ev(e):
            e["$d"].append([])
            try:
                for s in items:
                    step()
                    s.ev(e)
                v = value.ev(e) if value else None
            except Leave:
                for f in reversed(e["$d"].pop()): f(e)
                raise
            for f in reversed(e["$d"].pop()): f(e)
            return v

        return N("{\n" + unused + "".join(s.text + "\n" for s in items) + (value.text + "\n" if value else "") + "}", ev, kids=[*items, *([value] if value else [])], loose=True)

    # ---- expressions

    def expr(self, t, d):
        """Text and what it gives: a value that nobody else holds."""
        r = self.r
        if d <= 0 or r.random() < 0.12: return self.leaf(t)
        k = t[0]
        ways = ["var", "var", "const", "field", "index", "get", "if", "match", "block", "call", "call", "user", "user", "lib", "lib", "lib", "new", "new", "json", "task", "try", "try"]
        if self.ret: ways += ["try"] * 5
        ways += {"i64": ["sum", "sum", "weigh"], "str": ["text", "text", "text"], "bool": ["cond", "cond"], "vec": ["slice", "filled"], "fn": ["new", "new"]}.get(k, [])
        for _ in range(8):
            w = r.choice(ways)
            x = getattr(self, "x_" + w)(t, d - 1)
            if x:
                self.used[w] += 1
                return self.counted(w, x)
        return self.leaf(t)

    def x_var(self, t, d):
        v = self.pick(t)
        return v and self.var(v)

    def x_const(self, t, d):
        c = [k for k in self.consts if k[1] == t]
        if c:
            name, _, _, value = self.r.choice(c)
            return N(name, lambda e: dup(value))

    def x_field(self, t, d):
        c = [(u, f) for u in self.universe if u[0] in ("struct", "pair") for f, ft in self.fields(u) if ft == t]
        if c:
            u, f = self.r.choice(c)
            a = self.typed(u, d if self.r.random() < 0.3 else 0)
            return N(f"{wrap(a.text)}.{f}", lambda e: a.ev(e)[f], kids=[a])

    def x_index(self, t, d):
        c = [u for u in self.universe if u[0] in ("vec", "arr") and u[1] == t or u[0] == "map" and u[2] == t]
        if c:
            u = self.r.choice(c)
            a = self.typed(u, d if self.r.random() < 0.3 else 0)
            i = self.key(u[1], a.text, d) if u[0] == "map" else self.index(a.text, d, u[2] if u[0] == "arr" else None)

            def get(x, k):
                if k not in x if u[0] == "map" else not 0 <= k < len(x): raise Trap
                return x[k]

            return self.call("{0}[{1}]", [N(wrap(a.text), a.ev, kids=[a]), i], get, d)

    def x_get(self, t, d):
        """What may not be there, and something else for that case, which is worked out only then."""
        c = [u for u in self.universe if u[0] in ("vec", "opt", "res") and u[1] == t or u[0] == "map" and u[2] == t]
        if not c: return
        u = self.r.choice(c)
        a, b = self.typed(u, d if self.r.random() < 0.4 else 0), self.expr(t, d)
        if u[0] in ("opt", "res"):
            return N(f"({a.text} ?? {b.text})", lambda e: (lambda x: x[1] if x[0] in ("some", "ok") else b.ev(e))(a.ev(e)), kids=[a, b])
        if u[0] == "map":
            k = self.key(u[1], a.text, d)
            return N(f"({wrap(a.text)}.get({k.text}) ?? {b.text})", lambda e: (lambda m, kk: m[kk] if kk in m else b.ev(e))(a.ev(e), k.ev(e)), kids=[a, k, b])
        how = self.r.choice(["first", "last", "get"])
        i = self.expr(I, d) if how == "get" else None

        def ev(e):
            xs = a.ev(e)
            k = 0 if how == "first" else len(xs) - 1 if how == "last" else i.ev(e)
            return xs[k] if 0 <= k < len(xs) else b.ev(e)

        return N(f"({wrap(a.text)}.{how}({i.text if i else ''}) ?? {b.text})", ev, kids=[a, b, *([i] if i else [])])

    def x_if(self, t, d):
        c, a, b = self.cond(d), self.expr(t, d), self.expr(t, d)
        return N(f"if {head(c.text)} {{ {a.text} }} else {{ {b.text} }}", lambda e: a.ev(e) if c.ev(e) else b.ev(e), kids=[c, a, b], loose=True)

    def x_block(self, t, d):
        u, v = self.r.choice(self.universe), self.fresh()
        a = self.expr(u, d)
        return self.body(self.r.randrange(3), d, [N(f"let {v}: {spell(u)} = {a.text}\nlet _ = {v}", lambda e: e.__setitem__(v, a.ev(e)), kids=[a])], t, [Var(v, u, True)], quiet=True)

    def x_match(self, t, d):
        return self.match(d, t)

    def x_call(self, t, d):
        """Through the functions that take anything."""
        r = self.r
        how = r.choice(["same", "first", "swap", "both", "took", "took", "apply", "apply"])
        if how == "took": return self.took(d) if t == S else None
        if how == "same":
            a = self.typed(t, d)
            return N(f"same({a.text})", a.ev, kids=[a])
        if how == "first": return self.call("first({0}, {1})", [self.typed(t, d), self.expr(t, d)], lambda a, b: a, d)
        if how == "swap":
            q = self.place(t, d)
            if q: return self.swap(q, d)
        if how == "both":
            u = r.choice(self.universe)
            p = self.place(u, d)
            if not p: return
            self.locked.append(p.root)
            try:
                b, q = self.typed(t, d), self.place(t, d)
                if not q: return
                self.locked.append(q.root)
                try: c = self.typed(u, d)
                finally: self.locked.pop()
            finally: self.locked.pop()

            def both(x, y, z, w):
                old = z[0][z[1]]
                z[0][z[1]] = y
                x[0][x[1]] = w
                return old

            return self.call("both(mut {0}, {1}, mut {2}, {3})", [p, b, q, c], both, d)
        # A closure that is kept somewhere, or a function by its name.
        c = [v for v in self.vars if v.t[0] == "fn" and v.t[2] == t]
        fs = [f for f in self.fns if f.ret == t and len(f.params) == 1 and not f.params[0][2] and not f.self_ and not (self.pure and f.io)]
        if c and (not fs or r.random() < 0.7):
            v = r.choice(c)
            a = self.expr(v.t[1][0], d)
            form = r.choice(["{0}({1})", "apply({0}, {1})"])
            return self.call(form, [self.var(v), a], lambda f, x: f(x), d)
        holders = [(u, f, ft) for u in self.universe if u[0] == "struct" for f, ft in self.fields(u) if ft[0] == "fn" and ft[2] == t]
        if holders and r.random() < 0.7:
            u, f, ft = r.choice(holders)
            o = self.typed(u, 0)
            a = self.expr(ft[1][0], d)
            return self.counted("closure in a field, called", N(f"({wrap(o.text)}.{f})({a.text})", lambda e: (lambda g, x: g(x))(o.ev(e)[f], a.ev(e)), kids=[o, a]))
        if fs:
            f = r.choice(fs)
            a = self.expr(f.params[0][1], d)
            self.io = self.io or f.io
            return N(f"apply({f.name}, {a.text})", lambda e: self.invoke(f, [a.ev(e)]), kids=[a])

    def swap(self, q, d):
        self.locked.append(q.root)
        try: b = self.near(q, q.t, d)
        finally: self.locked.pop()

        def swap_in(x, y):
            old = x[0][x[1]]
            x[0][x[1]] = y
            return old

        return self.call("swap_in(mut {0}, {1})", [q, b], swap_in, d)

    def x_user(self, t, d):
        """A function or a method of the program."""
        fs = [f for f in self.fns if f.ret == t and not (self.pure and f.io)]
        if not fs: return
        return self.invocation(self.r.choice(fs), d)

    def invocation(self, f, d):
        parts, locked = [], 0
        self.io = self.io or f.io
        try:
            for name, pt, is_mut in f.params:
                if is_mut:
                    q = self.place(pt, d)
                    if not q: return
                    self.locked.append(q.root)
                    locked += 1
                    parts.append(q)
                elif name == "self":
                    a = self.typed(pt, d if self.r.random() < 0.3 else 0)
                    parts.append(N(wrap(a.text), a.ev, kids=[a]))
                else: parts.append(self.near(next((p for p in parts if isinstance(p, P)), None), pt, d))
        finally:
            for _ in range(locked): self.locked.pop()
        rest = ", ".join(("mut " if m else "") + "{" + str(i) + "}" for i, (_, _, m) in enumerate(f.params) if not f.self_ or i > 0)
        return self.call(("{0}." + f.name.split(".")[1] if f.self_ else f.name) + f"({rest})", parts, lambda *args: self.invoke(f, list(args)), d)

    def invoke(self, f, args):
        step(5)
        e = {"$d": []}
        for (name, _, is_mut), a in zip(f.params, args): e[name] = a[0][a[1]] if is_mut else a
        try: v = f.body.ev(e)
        except Leave as l: v = l.value
        for (name, _, is_mut), a in zip(f.params, args):
            if is_mut: a[0][a[1]] = e[name]
        return v

    def x_try(self, t, d):
        """`?` where the function can give the failure back: among arguments, next to what the call changes."""
        if not self.ret: return
        wrapped = False
        if self.ret[0] == "opt": u, bad = ("opt", t), lambda x: NONE
        elif self.ret[2] == FAIL and self.r.random() < 0.75:
            # An error of another type goes into the one variant that holds it.
            wrapped = True
            inner = self.r.choice([S, ("vec", S), ("vec", S), I])
            u, bad = ("res", t, inner), lambda x: ("err", ({S: "text", I: "code"}.get(inner, "list"), x[1]))
        else: u, bad = ("res", t, self.ret[2]), lambda x: x
        if wrapped and inner != I and self.r.random() < 0.6:
            err_val = N('("e_" + "heap")', lambda e: "e_heap") if inner == S else N('[("e1_" + "h"), ("e2_" + "h")]', lambda e: ["e1_h", "e2_h"])
            ok_val = self.lit(t, 1)
            c = self.cond(0)
            v = self.fresh()
            a = N("{ let " + f"{v}: {spell(u)} = if {head(c.text)} {{ .ok({ok_val.text}) }} else {{ .err({err_val.text}) }}\n{v} " + "}", lambda e, c=c, ok_val=ok_val, err_val=err_val: ("ok", ok_val.ev(e)) if c.ev(e) else ("err", err_val.ev(e)), kids=[c, ok_val, err_val])
        else:
            a = self.typed(u, d)

        def ev(e):
            x = a.ev(e)
            if x[0] in ("none", "err"):
                holds = x[0] == "err" and (isinstance(x[1], str) and x[1] != "" or isinstance(x[1], list) or isinstance(x[1], tuple) and x[1][0] in ("text", "list"))
                self.ran["`?` leaves with a failure" + (" that holds memory" if holds else "")] += 1
                if wrapped and holds: self.ran["`?` wraps a failure that holds memory"] += 1
                raise Leave("return", bad(x))
            return x[1]

        return N(f"{wrap(a.text)}?", ev, kids=[a])

    def x_lib(self, t, d):
        c = []
        for entry in LIB:
            b = unify(entry[4], t, {}) if entry[4] is not None else None
            if b is None: continue
            us = [u for u in self.universe if unify(entry[0], u, dict(b)) is not None]
            if us: c.append((entry, b, us))
        if not c: return
        entry, b, us = self.r.choice(c)
        u = self.r.choice(us)
        return self.method(entry, unify(entry[0], u, dict(b)), u, d)

    def method(self, entry, b, u, d, at=None):
        recv_, is_mut, name, kinds, ret, model, needs = entry
        if needs and not needs(self, b): return
        for k in kinds:
            if isinstance(k, tuple) and any(isinstance(x, str) and len(x) == 1 and x not in b for x in self.flat(k)): b[[x for x in self.flat(k) if isinstance(x, str) and len(x) == 1 and x not in b][0]] = self.r.choice([I, S, ("vec", S)])
            elif isinstance(k, str) and len(k) == 1 and k not in b: b[k] = self.r.choice([I, S])
        if is_mut:
            recv = at or self.place(u, d)
            if not recv: return
            self.locked.append(recv.root)
        else:
            a = self.typed(u, d if self.r.random() < 0.3 else 0)
            recv = N(wrap(a.text), a.ev, kids=[a])
        try: args = [self.arg(k, b, recv, d) for k in kinds]
        finally:
            if is_mut: self.locked.pop()
        fmt = "{0}." + name + "(" + ", ".join("{" + str(i + 1) + "}" for i in range(len(args))) + ")"
        if name == "insert" and u[0] == "map" and self.r.random() < 0.7: fmt = "{0}[{1}] = {2}"
        return self.counted(f"{recv_[0] if len(recv_) > 1 else 'str'}.{name}", self.call(fmt, [recv, *args], lambda x, *a: model(self, b, x[0][x[1]] if is_mut else x, *a), d))

    def flat(self, p): return [y for x in p for y in (self.flat(x) if isinstance(x, tuple) else [x])]

    def arg(self, k, b, recv, d):
        r = self.r
        if k in ("at", "at+"): return self.index(recv.text, d, more=k == "at+")
        if k == "n":
            v = r.randrange(4)
            return N(str(v), lambda e: v) if r.random() < 0.7 else self.expr(I, d)
        if k == "key": return self.key(b["K"], recv.text, d)
        if k == "less":
            x, y = self.fresh("c"), self.fresh("c")
            return N(f"|{x}, {y}| {x} < {y}", lambda e: None)
        t = put(k, b)
        if t[0] == "fn" and isinstance(k, tuple): return self.lam(t, d)
        a = self.near(recv, t, d)
        return a if not a.loose else self.typed(t, d)

    def folded(self, xs, a, f):
        for x in xs: a = f(a, x)
        return a

    def x_new(self, t, d):
        """Made of parts, which are worked out in the order in which they stand."""
        r, k = self.r, t[0]
        if k == "vec":
            xs = [self.expr(t[1], d) for _ in range(r.randrange(1, 4))]
            return self.call("[" + ", ".join("{" + str(i) + "}" for i in range(len(xs))) + "]", xs, lambda *a: list(a), d, loose=True)
        if k == "arr":
            if t[2] > 3 or (not self.ret and r.random() < 0.3):
                a = self.typed(t[1], d)
                return N(f"[{a.text}; {t[2]}]", lambda e: (lambda x: [dup(x) for _ in range(t[2])])(a.ev(e)), kids=[a])
            if self.ret and t[1] not in (I, B) and t[2] >= 2 and r.random() < 0.65:
                xs = [self.expr(t[1], d), self.x_try(t[1], d)] + [self.expr(t[1], d) for _ in range(t[2] - 2)]
                return self.counted("array literal with `?` in an element", self.call("[" + ", ".join("{" + str(i) + "}" for i in range(len(xs))) + "]", xs, lambda *a: list(a), d, loose=True))
            xs = [self.expr(t[1], d) for _ in range(t[2])]
            return self.call("[" + ", ".join("{" + str(i) + "}" for i in range(len(xs))) + "]", xs, lambda *a: list(a), d, loose=True)
        if k in ("struct", "pair"):
            fs = self.fields(t)
            order = [f for f in fs if (t[1], f[0]) not in self.defaults or r.random() < 0.5] if k == "struct" else list(fs)
            r.shuffle(order)
            xs = [self.expr(ft, d) for _, ft in order]
            rest = {f: self.defaults[t[1], f] for f, _ in fs if (f, _) not in order} if k == "struct" else {}

            def make(*a):
                got = dict(zip([f for f, _ in order], a))
                got.update({f: x.ev({}) for f, x in rest.items()})
                return {f: got[f] for f, _ in fs}

            return self.call(("Pair" if k == "pair" else t[1]) + " {{ " + ", ".join(f + ": {" + str(i) + "}" for i, (f, _) in enumerate(order)) + " }}", xs, make, d, loose=k == "pair")
        if k in ("opt", "res", "enum"):
            vs = [v for v in self.variants(t) if v[1]] or self.variants(t)
            name, ps = r.choice(vs)
            xs = [self.expr(p, d) for p in ps]
            return self.call(f".{name}" + ("(" + ", ".join("{" + str(i) + "}" for i in range(len(xs))) + ")" if xs else ""), xs, lambda *a: (name, *a), d, loose=True)
        if k in ("map", "set"):
            v = self.fresh()
            pairs = [(self.key(t[1], "", d), self.expr(t[2], d) if k == "map" else None) for _ in range(r.randrange(1, 4))]
            lines = "".join(f"{v}[{a.text}] = {b.text}\n" if b else f"{v}.insert({a.text})\n" for a, b in pairs)

            def ev(e):
                m = {}
                for a, b in pairs:
                    kk = a.ev(e)
                    if b: m[kk] = b.ev(e)
                    else: m.setdefault(kk, True)
                return m

            return N("{\n" + f"let {v}: {spell(t)} = {'HashMap' if k == 'map' else 'HashSet'}.new()\n{lines}{v}\n" + "}", ev, kids=[x for p in pairs for x in p if x], loose=True)
        if k == "fn": return self.lam(t, d)

    def lam(self, t, d):
        """A closure. It sees what is around it as it is now, and cannot change it."""
        ps = [self.fresh("c") for _ in t[1]]

        def make():
            self.vars[:] = [Var(v.name, v.t, False) for v in self.vars] + [Var(p, pt, False) for p, pt in zip(ps, t[1])]
            # One that says what it returns can leave early, with `?` or `return`.
            self.ret, self.loop, self.pure = t[2] if leaves else None, False, True
            return self.body(self.r.randrange(2) + leaves, min(d, 2), last=t[2])

        leaves = t[2][0] in ("opt", "res") and self.r.random() < 0.5
        keep = list(self.vars)
        try: body = self.scoped(make)
        finally: self.vars[:] = keep
        head = "|" + ", ".join(f"{p}: {spell(pt)}" for p, pt in zip(ps, t[1])) + "| " + (f"-> {spell(t[2])} " if leaves else "")
        return N(head + "{\n" + "".join(f"let _ = {p}\n" for p in ps) + body.text[2:], lambda e: self.closure(ps, body, e), [n for n in body.reads if n not in ps], loose=True)

    def x_json(self, t, d):
        if self.jsonable(t) and t[0] not in ("i64", "bool") and self.r.random() < 0.5:
            a, b = self.typed(t, d), self.expr(t, 0)
            return self.call("around({0}, {1})", [a, b], lambda x, y: x, d)

    def x_task(self, t, d):
        """Through another thread, which gets copies."""
        if self.pure or not self.top or self.r.random() > 0.15: return
        self.threads = True
        f = self.lam(("fn", (), t), d)
        return N(f"task.spawn({f.text}).join()", lambda e: f.ev(e)(), kids=[f], loose=False)

    def x_sum(self, t, d):
        a, b = self.typed(I, d), self.typed(I, d)
        op, m = self.r.choice([("+", 7), ("+", 100), ("*", 11)])
        return self.call("(({0} " + op + " {1}) % " + str(m) + ")", [a, b], lambda x, y: small(x + y if op == "+" else x * y) % m, d)

    def x_weigh(self, t, d):
        us = [u for u in self.universe if u[0] == "struct"]
        if not us: return
        u = self.r.choice(us)
        if self.r.random() < 0.5:
            a = self.typed(u, d)
            return N(f"{wrap(a.text)}.weigh()", lambda e: self.weigh(a.ev(e), u), kids=[a])
        a = self.typed(("vec", u), d)
        return N(f"total({a.text})", lambda e: self.folded(a.ev(e), 0, lambda n, x: (n + self.weigh(x, u)) % 1000), kids=[a])

    def weigh(self, v, t):
        n = 0
        for f, ft in self.fields(t): n += v[f] % 100 if ft == I else len(v[f]) if ft[0] in ("str", "vec", "map") else 1
        return n

    def grow(self, v, t, by):
        for f, ft in self.fields(t):
            if ft == S: v[f] = (v[f] + by)[:12]
            elif ft == ("vec", S): v[f].append(by)
            elif ft == I: v[f] = (v[f] + len(by)) % 100
            else: continue
            return

    def x_text(self, t, d):
        r = self.r
        how = r.choice(["join", "join", "interp", "interp", "slice", "slice"])
        if how == "join": return self.call("cut({0} + {1})", [self.typed(S, d), self.typed(S, d)], lambda a, b: (a + b)[:12], d)
        if how == "interp":
            vs = [v for v in self.vars if self.plain(v.t)]
            if len(vs) > 1:
                v, w = r.choice(vs), r.choice(vs)
                return N(f'cut("${{{v.name}}}:${{{w.name}}}".replace("\\"", ""))', lambda e: (self.show(e[v.name], v.t, False) + ":" + self.show(e[w.name], w.t, False)).replace('"', "")[:12], [v.name, w.name])
        a = self.typed(S, 0 if r.random() < 0.7 else d)
        if not simple(a.text): return
        form, f = r.choice([("{0}[{0}.len() / 2..]", lambda s: s[len(s) // 2:]), ("{0}[..{0}.len() / 2]", lambda s: s[:len(s) // 2]), ("{0}[{0}.len() / 2..{0}.len()]", lambda s: s[len(s) // 2:]), ("{0}[min(1, {0}.len())..]", lambda s: s[1:])])
        return N(form.format(a.text), lambda e: f(a.ev(e)), kids=[a])

    def x_slice(self, t, d):
        v = self.pick(t)
        if v:
            form, f = self.r.choice([("{0}[{0}.len() / 2..]", lambda s: s[len(s) // 2:]), ("{0}[..{0}.len() / 2]", lambda s: s[:len(s) // 2]), ("{0}[min(1, {0}.len())..{0}.len()]", lambda s: s[1:])])
            return N(form.format(v.name), lambda e: dup(f(e[v.name])), [v.name])

    def x_filled(self, t, d):
        a = self.typed(t[1], d)
        n = self.r.randrange(4)
        return N(f"Vec.filled({n}, {a.text})", lambda e: (lambda x: [dup(x) for _ in range(n)])(a.ev(e)), kids=[a])

    def x_cond(self, t, d): return self.cond(d)

    def cond(self, d):
        r = self.r
        k = r.randrange(5)
        if k == 0:
            x = self.x_lib(B, d)
            if x: return x
        ts = [u for u in self.universe if self.plain(u)]
        t = r.choice(ts)
        a, b = self.typed(t, d), self.typed(t, d)
        same = self.call("(({0}) == ({1}))", [a, b], lambda x, y: x == y, d)
        if k < 2: return same
        c = self.typed(I, d)
        if k == 2: return N(f"(!{same.text} && {c.text} > 1)", lambda e: not same.ev(e) and c.ev(e) > 1, kids=[same, c])
        if k == 3: return N(f"({c.text} < 2 || {same.text})", lambda e: c.ev(e) < 2 or same.ev(e), kids=[same, c])
        t = r.choice([I, S])
        return self.call("(({0}) < ({1}))", [self.typed(t, d), self.typed(t, d)], lambda x, y: x < y, d)

    # ---- patterns

    def pattern(self, t, d, names, bind=True):
        """Text, what says whether a value fits and puts its parts under their names, and whether anything may not fit."""
        r, k = self.r, t[0]
        if d <= 0 or r.random() < 0.3 or k in ("map", "set", "fn", "bool"):
            if not bind or r.random() < 0.2: return "_", lambda v, e: True, False
            m = self.fresh("m")
            names.append(Var(m, t, False))
            return m, lambda v, e: (e.__setitem__(m, v), True)[1], False
        if k == "i64":
            n = r.randrange(4)
            return str(n), lambda v, e: v == n, True
        if k == "str":
            w = r.choice(WORDS[:4])
            return f'"{w}"', lambda v, e: v == w, True
        if k in ("struct", "pair"):
            fs = r.sample(self.fields(t), r.randrange(1, min(3, len(self.fields(t)) + 1)))
            subs = [(f, self.pattern(ft, d - 1, names, bind)) for f, ft in fs]
            return ("Pair" if k == "pair" else t[1]) + " { " + ", ".join(f"{f}: {s[0]}" for f, s in subs) + ", .. }", lambda v, e: all(s[1](v[f], e) for f, s in subs), any(s[2] for _, s in subs)
        if k in ("vec", "arr"):
            n = t[2] if k == "arr" else r.randrange(4)
            front = r.randrange(min(n, 2) + 1) if k == "vec" or n > 3 else r.choice([n, 1])
            rest = k == "vec" and r.random() < 0.6 or k == "arr" and front < n
            back = 0 if not rest else r.randrange(2) if k == "vec" else min(1, n - front) if n <= 3 else 1
            if k == "arr" and not rest: front, back = n, 0
            ps = [self.pattern(t[1], d - 1, names, bind) for _ in range(front + back)]
            text = "[" + ", ".join([p[0] for p in ps[:front]] + [".."] * rest + [p[0] for p in ps[front:]]) + "]"

            def fit(v, e):
                if len(v) < front + back or not rest and len(v) != front + back: return False
                return all(p[1](x, e) for p, x in zip(ps, v[:front] + (v[len(v) - back:] if back else [])))

            return text, fit, k == "vec" and not (rest and front + back == 0) or any(p[2] for p in ps)
        name, ps = r.choice(self.variants(t))
        subs = [self.pattern(p, d - 1, names, bind) for p in ps]
        return f".{name}" + ("(" + ", ".join(s[0] for s in subs) + ")" if subs else ""), lambda v, e: v[0] == name and all(s[1](x, e) for s, x in zip(subs, v[1:])), True

    def match(self, d, t=None):
        """`match` with arms that cannot hide one another: one for each of some cases, and `_` for the rest. With `t` it has a value."""
        r = self.r
        us = [u for u in self.universe if u[0] in ("opt", "res", "enum", "vec", "arr", "struct", "pair", "i64", "str")]
        u = r.choice(us)
        a, change = self.subject(u, d)
        arms, open_ = [], True
        k = u[0]
        if k in ("opt", "res", "enum"):
            vs = list(self.variants(u))
            r.shuffle(vs)
            take = vs[:r.randrange(1, len(vs) + 1)]
            if len(take) > 1 and r.random() < 0.3:
                # Two cases in one arm name nothing.
                two = take[:2]
                text = " | ".join(f".{n}" + ("(" + ", ".join("_" for _ in ps) + ")" if ps else "") for n, ps in two)
                arms.append((text, lambda v, e, two=two: v[0] in [n for n, _ in two], [], False))
                take = take[2:]
            for name, ps in take:
                names = []
                subs = [self.pattern(p, d - 1, names) for p in ps]
                arms.append((f".{name}" + ("(" + ", ".join(s[0] for s in subs) + ")" if subs else ""), lambda v, e, name=name, subs=subs: v[0] == name and all(s[1](x, e) for s, x in zip(subs, v[1:])), names, any(s[2] for s in subs)))
            open_ = len(take) + (2 if len(arms) > len(take) else 0) < len(vs) or any(x[3] for x in arms)
        elif k in ("i64", "str"):
            for w in r.sample(range(4) if k == "i64" else WORDS[:4], r.randrange(1, 3)): arms.append((str(w) if k == "i64" else f'"{w}"', lambda v, e, w=w: v == w, [], True))
        elif k == "vec" and r.random() < 0.5:
            x, y, z = self.fresh("m"), self.fresh("m"), self.fresh("m")
            arms = [("[]", lambda v, e: not v, [], True), (f"[{x}]", lambda v, e: len(v) == 1 and (e.__setitem__(x, v[0]), True)[1], [Var(x, u[1], False)], True),
                    (f"[{y}, .., {z}]", lambda v, e: len(v) > 1 and (e.__setitem__(y, v[0]), e.__setitem__(z, v[-1]), True)[2], [Var(y, u[1], False), Var(z, u[1], False)], False)]
            open_ = False
        else:
            names = []
            text, fit, fails = self.pattern(u, max(d, 1), names)
            if fails: arms.append((text, fit, names, True))
        out = []
        for text, fit, names, fails in arms:
            guard = self.scoped(lambda: (self.vars.extend(names), self.cond(0))[1]) if r.random() < 0.25 else None
            open_ = open_ or guard is not None
            out.append((text, fit, guard, self.body(r.randrange(2), d, last=t, names=names, change=change if names else None)))
        if open_ or not out:
            m = self.fresh("m")
            names = [Var(m, u, False)] if r.random() < 0.3 else []
            out.append((m if names else "_", (lambda v, e: (e.__setitem__(m, v), True)[1]) if names else (lambda v, e: True), None, self.body(r.randrange(2), d, last=t, names=names)))

        def ev(e):
            v = a.ev(e)
            for _, fit, guard, b in out:
                if fit(v, e) and (guard is None or guard.ev(e)): return b.ev(e)
            raise AssertionError("no arm")

        return self.counted(f"match on {k}", N(f"match {head(a.text)} {{\n" + "".join(f"{text}{' if ' + head(g.text) if g else ''} => {b.text}\n" for text, _, g, b in out) + "}", ev, kids=[a] + [x for _, _, g, b in out for x in (g, b) if x], loose=True))

    # ---- statements

    def stmt(self, d):
        ways = ["let", "let", "let", "assign", "assign", "assign", "add", "lib", "lib", "lib", "lib", "put", "copy", "copy", "took", "user", "call", "call", "call", "print", "if", "iflet", "match", "letelse", "letpat", "each", "each", "range", "walk", "walk",
                "while", "whilelet", "defer", "leave", "leave", "grow", "pieces", "thread", "drop", "build", "rows", "kept", "kept"]
        for _ in range(10):
            w = self.r.choice(ways)
            s = getattr(self, "s_" + w)(d - 1)
            if s:
                self.used["stmt " + w] += 1
                return self.counted("stmt " + w, s)
        return N("let _ = 0", lambda e: None)

    def s_let(self, d):
        if self.ret and self.r.random() < 0.35:
            t, v = self.r.choice([("arr", ("vec", I), 3), ("arr", S, 3)]), self.fresh()
            a = self.x_new(t, max(d, 1))
        else:
            t, v = self.r.choice(self.universe), self.fresh()
            a = self.expr(t, d)
        self.vars.append(Var(v, t, True))
        return N(f"let {v}: {spell(t)} = {a.text}\nlet _ = {v}", lambda e: e.__setitem__(v, a.ev(e)), [v], kids=[a])

    def s_assign(self, d, q=None):
        t = q.t if q else self.r.choice(self.universe)
        q = q or self.place(t, d)
        if not q: return
        a = self.near(q, t, d)
        # Itself is no change: now and then it stays, since `x = x` is a shape of its own, and else something other is looked for.
        for _ in range(4):
            if a.text != q.text: break
            a = self.expr(t, d)
        if a.text == q.text and self.r.random() > 0.1: return
        return self.call("{0} = {1}", [q, a], lambda x, y: x[0].__setitem__(x[1], y), d)

    def s_copy(self, d):
        """A copy under a name of its own, of a variable or of something in it, and then a change of one of the two: the other stays as it was."""
        r = self.r
        vs = [v for v in self.vars if v.w and v.t[0] not in ("i64", "bool", "fn") and v.name not in self.locked and self.only in (None, v.name)]
        if not vs: return
        v, b = r.choice(vs), self.fresh()
        a, t = self.var(v), v.t
        if r.random() < 0.4:
            # Something in it: a field, an element, an entry.
            for u in r.sample(self.universe, min(len(self.universe), 6)):
                x = u != v.t and u[0] not in ("i64", "bool", "fn") and self.path(v, u)
                if x:
                    a, t = x, u
                    break
        n = len(self.vars)
        self.vars.append(Var(b, t, True))
        m = self.change(r.choice([v.name, b]), 1, a.text)
        if not m:
            del self.vars[n:]
            return
        # Both are looked at afterwards: the one that was changed, and the one that has to be as it was.
        after = self.uses([Var(b, t, True), v])
        return N(f"let {b}: {spell(t)} = {a.text}\n{m.text}\n" + "\n".join(s.text for s in after), lambda e: (e.__setitem__(b, a.ev(e)), m.ev(e), [s.ev(e) for s in after]) and None, [b], kids=[a, m, *after])

    def s_add(self, d, q=None):
        t = q.t if q else self.r.choice([S, S, I])
        q = q or self.place(t, d)
        if not q: return
        if t == S: return self.call("{0} += {1}", [q, self.near(q, S, d)], lambda x, y: x[0].__setitem__(x[1], x[0][x[1]] + y) if len(x[0][x[1]]) + len(y) <= 60 else self.trap(), d)
        op = self.r.choice(["+", "+", "*"])
        return self.call("{0} " + op + "= {1}", [q, self.near(q, I, d)], lambda x, y: x[0].__setitem__(x[1], small(x[0][x[1]] + y if op == "+" else x[0][x[1]] * y)), d)

    def s_lib(self, d):
        c = [(entry, u) for entry in LIB if entry[1] for u in self.universe if unify(entry[0], u, {}) is not None]
        for _ in range(4):
            entry, u = self.r.choice(c)
            x = self.method(entry, unify(entry[0], u, {}), u, d)
            if x: return x if entry[4] is None else N("let _ = " + x.text, x.ev, kids=[x])

    def s_put(self, d):
        """`m[k] = …` with what was there before in it, which is looked up once."""
        ms = [u for u in self.universe if u[0] == "map"]
        if not ms: return
        u = self.r.choice(ms)
        q = self.pick(u, True)
        if not q: return
        k, b = self.key(u[1], q.name, d), self.expr(u[2], d)
        # The map is read before the key is worked out, which may change it.
        old = N(f"({q.name}.get({k.text}) ?? {b.text})", lambda e: (lambda m, kk: m[kk] if kk in m else b.ev(e))(dup(e[q.name]), k.ev(e)), [q.name], kids=[k, b])
        new = self.call("first({0}, {1})", [old, self.expr(u[2], d)], lambda x, y: x, d)
        return N(f"{q.name}[{k.text}] = {new.text}", lambda e: (lambda kk, v: e[q.name].__setitem__(kk, v))(k.ev(e), new.ev(e)), [q.name], kids=[k, new])

    def s_user(self, d):
        fs = [f for f in self.fns if any(m for _, _, m in f.params) and not (self.pure and f.io)]
        if not fs: return
        f = self.r.choice(fs)
        x = self.invocation(f, d)
        return x and (x if f.ret is None else N("let _ = " + x.text, x.ev, kids=[x]))

    def s_call(self, d):
        """A function of the program, whatever it takes and gives. What it gives has a name afterwards."""
        fs = [f for f in self.fns if not (self.pure and f.io)]
        if not fs: return
        f = self.r.choice(fs)
        x = self.invocation(f, d)
        if not x or f.ret is None: return x
        v = self.fresh()
        self.vars.append(Var(v, f.ret, True))
        return N(f"let {v}: {spell(f.ret)} = {x.text}\nlet _ = {v}", lambda e: e.__setitem__(v, x.ev(e)), [v], kids=[x])

    def s_grow(self, d):
        us = [u for u in self.universe if u[0] == "struct"]
        if not us: return
        u = self.r.choice(us)
        if self.r.random() < 0.6:
            q = self.place(u, d)
            if q: return self.call("{0}.grow({1})", [q, self.near(q, S, d)], lambda x, by: self.grow(x[0][x[1]], u, by), d)
        q = self.place(("vec", u), d)
        if q:
            def all_(x, by):
                for v in x[0][x[1]]: self.grow(v, u, by)

            return self.call("grow_all(mut {0}, {1})", [q, self.expr(S, d)], all_, d)

    def say(self):
        self.io = True
        return True

    def s_kept(self, d):
        """A closure that was kept, in a variable, a field, a list or a map, is called where it lies."""
        fts = [u for u in self.universe if u[0] == "fn"]
        if not fts: return
        ft = self.r.choice(fts)
        for v in self.r.sample(self.vars, min(len(self.vars), 10)):
            f = self.path(v, ft, whole=True)
            if not f: continue
            where = f.text if re.fullmatch(r"\w+(\[[^\]]*\])*", f.text) else f"({f.text})"
            x = self.call("{0}({1})", [N(where, f.ev, f.reads), self.expr(ft[1][0], d)], lambda g, y: g(y), d)
            if self.plain(ft[2]) and not self.pure and self.say(): return N(f"print({x.text})", lambda e: self.out.append(self.show(x.ev(e), ft[2], False)), kids=[x])
            return N("let _ = " + x.text, x.ev, kids=[x])

    def s_drop(self, d):
        a = self.typed(self.r.choice(self.universe), d)
        return N("let _ = " + a.text, a.ev, kids=[a])

    def s_print(self, d):
        if self.pure: return
        self.io = True
        t = self.r.choice([u for u in self.universe if self.plain(u)])
        a = self.typed(t, d)
        return N(f"print({a.text})", lambda e: self.out.append(self.show(a.ev(e), t, False)), kids=[a])

    def s_if(self, d):
        c = self.cond(d)
        a = self.body(self.r.randrange(1, 3), d)
        if self.r.random() < 0.5: return N(f"if {head(c.text)} {a.text}", lambda e: a.ev(e) if c.ev(e) else None, kids=[c, a])
        b = self.body(self.r.randrange(1, 3), d)
        return N(f"if {head(c.text)} {a.text} else {b.text}", lambda e: a.ev(e) if c.ev(e) else b.ev(e), kids=[c, a, b])

    def s_match(self, d): return self.match(d)

    def refutable(self, d):
        """Something to look into, and a pattern for it that may not fit."""
        for _ in range(6):
            u = self.r.choice([x for x in self.universe if x[0] in ("opt", "res", "enum", "vec")])
            names = []
            text, fit, fails = self.pattern(u, max(d, 1), names)
            if fails and text != "_": return u, text, fit, names
        return None

    def s_iflet(self, d):
        live_opt = [v for v in self.vars if v.w and v.t[0] in ("opt", "res") and v.name not in self.locked and self.only in (None, v.name) and isinstance(self.now(v.name), tuple) and self.now(v.name)[0] in ("some", "ok")]
        if live_opt and self.r.random() < 0.55:
            v = self.r.choice(live_opt)
            m, tag = self.fresh("m"), self.now(v.name)[0]
            u, text, names = v.t, f".{tag}({m})", [Var(m, v.t[1], False)]
            fit = lambda val, e, tag=tag, m=m: val[0] == tag and (e.__setitem__(m, val[1]), True)[1]
            a, change = self.var(v), self.change(v.name, 1, v.name)
        else:
            got = self.refutable(d)
            if not got: return
            u, text, fit, names = got
            a, change = self.subject(u, d)
        in_cond = bool(change and names and self.r.random() < 0.6)
        if in_cond:
            base = self.scoped(lambda: (self.vars.extend(names), self.cond(0))[1]) if self.r.random() < 0.4 else N("true", lambda e: True)
            c = self.counted("if let subject changed in later condition", N("{\n" + change.text + "\n" + base.text + "\n}", lambda e, m=change, b=base: (m.ev(e), b.ev(e))[1], kids=[change, base]))
            roots = sorted(a.reads)
            self.locked.extend(roots)
            try: yes = self.body(self.r.randrange(1, 3), d, first=self.uses(names), names=names)
            finally:
                for _ in roots: self.locked.pop()
            no = self.body(1, d)
        else:
            c = self.scoped(lambda: (self.vars.extend(names), self.cond(0))[1]) if self.r.random() < 0.4 else None
            yes, no = self.body(self.r.randrange(1, 3), d, names=names, change=change), self.body(1, d)
        return N(f"if let {text} = {head(a.text)}{' && ' + head(c.text) if c else ''} {yes.text} else {no.text}", lambda e: yes.ev(e) if fit(a.ev(e), e) and (c is None or c.ev(e)) else no.ev(e), kids=[a, yes, no, *([c] if c else [])])

    def leaving(self, d):
        """A way out of here, if there is one."""
        ways = (["break", "continue"] if self.loop else []) + (["return"] if self.ret else [])
        if not ways: return None
        how = self.r.choice(ways)
        if how != "return": return N(how, lambda e, how=how: (_ for _ in ()).throw(Leave(how)))
        a = self.expr(self.ret, d)
        return N(f"return {a.text}", lambda e: (_ for _ in ()).throw(Leave("return", a.ev(e))), kids=[a])

    def s_leave(self, d):
        out = self.leaving(d)
        if not out: return
        c = self.cond(d)
        pre = self.scoped(lambda: self.stmt(d)) if self.r.random() < 0.5 else None
        return N(f"if {head(c.text)} {{\n{pre.text + chr(10) if pre else ''}{out.text}\n}}", lambda e: (pre and pre.ev(e), out.ev(e)) if c.ev(e) else None, kids=[c, out, *([pre] if pre else [])])

    def s_letelse(self, d):
        out, got = self.leaving(d), self.refutable(d)
        if not out or not got: return
        u, text, fit, names = got
        if not names: return
        a, change = self.subject(u, d)
        self.vars += names
        after = [change, *self.uses(names)] if change else []

        def ev(e):
            if not fit(a.ev(e), e): out.ev(e)
            for s in after: s.ev(e)

        return N(f"let {text} = {a.text} else {{ {out.text} }}\n" + "".join(f"let _ = {v.name}\n" for v in names) + "\n".join(s.text for s in after), ev, [v.name for v in names], kids=[a, out, *after])

    def s_letpat(self, d):
        """A struct or an array taken apart."""
        us = [u for u in self.universe if u[0] in ("struct", "pair") or u[0] == "arr" and u[2] <= 3]
        if not us: return
        u = self.r.choice(us)
        names = []
        if u[0] == "arr":
            ms = [self.fresh("m") for _ in range(u[2])]
            names = [Var(m, u[1], False) for m in ms]
            text, fit = "[" + ", ".join(ms) + "]", lambda v, e: [e.__setitem__(m, x) for m, x in zip(ms, v)]
        else:
            fs = self.r.sample(self.fields(u), self.r.randrange(1, min(3, len(self.fields(u)) + 1)))
            ms = [self.fresh("m") for _ in fs]
            names = [Var(m, ft, False) for m, (_, ft) in zip(ms, fs)]
            text, fit = ("Pair" if u[0] == "pair" else u[1]) + " { " + ", ".join(f"{f}: {m}" for (f, _), m in zip(fs, ms)) + ", .. }", lambda v, e: [e.__setitem__(m, v[f]) for m, (f, _) in zip(ms, fs)]
        a = self.typed(u, d)
        self.vars += names
        return N(f"let {text} = {a.text}\n" + "\n".join(f"let _ = {m}" for m in ms), lambda e: fit(a.ev(e), e) and None, ms, kids=[a])

    def loop_body(self, n, d, names, change=None):
        def make():
            self.loop = True
            return self.body(n, d, names=names, change=change)

        return self.scoped(make)

    def run_loop(self, e, items, bind, b):
        for x in items:
            step(3)
            bind(e, x)
            try: b.ev(e)
            except Leave as l:
                if l.kind == "return": raise
                if l.kind == "break": break

    def s_each(self, d):
        """Through a list, an array, a map or a list without a name, as it was when the loop began."""
        r = self.r
        us = [u for u in self.universe if u[0] in ("vec", "arr", "map", "set")]
        u = r.choice(us)
        x, i = self.fresh("x"), self.fresh("i")
        if u[0] == "set": u = ("vec", u[1])
        if u[0] == "map":
            a, change = self.subject(u, d)
            b = self.loop_body(r.randrange(1, 3), d, [Var(i, u[1], False), Var(x, u[2], False)], change)
            return N(f"for {i}, {x} in {head(a.text)} {b.text}", lambda e: self.run_loop(e, list(a.ev(e).items()), lambda e, kv: (e.__setitem__(i, kv[0]), e.__setitem__(x, kv[1])), b), kids=[a, b])
        if u[0] == "vec" and r.random() < 0.25:
            xs = [self.typed(u[1], d) for _ in range(r.randrange(1, 4))]
            b = self.loop_body(r.randrange(1, 3), d, [Var(x, u[1], False)])
            return N(f"for {x} in [{', '.join(a.text for a in xs)}] {b.text}", lambda e: self.run_loop(e, [a.ev(e) for a in xs], lambda e, v: e.__setitem__(x, v), b), kids=[*xs, b])
        a, change = self.subject(u, d)
        if r.random() < 0.5:
            b = self.loop_body(r.randrange(1, 3), d, [Var(x, u[1], False)], change)
            return N(f"for {x} in {head(a.text)} {b.text}", lambda e: self.run_loop(e, a.ev(e), lambda e, v: e.__setitem__(x, v), b), kids=[a, b])
        b = self.loop_body(r.randrange(1, 3), d, [Var(i, I, False), Var(x, u[1], False)], change)
        return N(f"for {i}, {x} in {head(a.text)} {b.text}", lambda e: self.run_loop(e, list(enumerate(a.ev(e))), lambda e, kv: (e.__setitem__(i, kv[0]), e.__setitem__(x, kv[1])), b), kids=[a, b])

    def s_pieces(self, d):
        """Through the pieces of a text, which are taken out of it one at a time."""
        r = self.r
        x = self.fresh("x")
        how, cutter = r.choice([('split(",")', lambda s: s.split(",")), ('split(" ")', lambda s: s.split(" ")), ("words()", lambda s: s.split()), ("chars()", lambda s: list(s))])
        # Mostly a text where it lies, in a variable that the body changes: the pieces are those of the text as it was.
        a, change = self.subject(S, d)
        if r.random() < 0.3:
            # With a name of its own that only the loop uses.
            v = self.fresh()
            b = self.loop_body(r.randrange(1, 3), d, [Var(x, S, False)], change)
            return N(f"if true {{\nlet {v} = {wrap(a.text)}.{how}\nfor {x} in {v} {b.text}\n}}", lambda e: self.run_loop(e, cutter(a.ev(e)), lambda e, p: e.__setitem__(x, p), b), kids=[a, b])
        b = self.loop_body(r.randrange(1, 3), d, [Var(x, S, False)], change)
        return N(f"for {x} in {wrap(a.text)}.{how} {b.text}", lambda e: self.run_loop(e, cutter(a.ev(e)), lambda e, p: e.__setitem__(x, p), b), kids=[a, b])

    def s_range(self, d):
        i, n = self.fresh("i"), self.r.randrange(1, 4)
        b = self.loop_body(self.r.randrange(1, 3), d, [Var(i, I, False)])
        return N(f"for {i} in 0..{n} {b.text}", lambda e: self.run_loop(e, range(n), lambda e, k: e.__setitem__(i, k), b), kids=[b])

    def s_walk(self, d):
        """A loop that reads and writes one list by its index. There the compiler keeps the address and the length of the list."""
        r = self.r
        us = [u for u in self.universe if u[0] in ("vec", "arr")]
        u = r.choice(us)
        q = self.place(u, 0)
        if not q or not simple(q.text): return
        i, n, of, p = self.fresh("i"), r.randrange(1, 5), u[1], q.text
        fixed = u[2] if u[0] == "arr" else None
        snap = self.fresh("snap") if not fixed and r.random() < 0.45 and self.plain(u) and not self.pure and self.say() else ""
        if snap: n = max(n, 2)
        by = r.randrange(1, 3) if snap else r.randrange(3)

        def it(e):
            box, key = q.at(e, q.prep(e))
            return box[key]

        def turn(e):
            xs, k = it(e), e[i]
            y = dup(xs[within((k + by) % max(len(xs), 1), len(xs))])
            within(k, len(xs))
            xs[k] = y + 1 if of == I else (y + "x")[:12] if of == S else y

        other = f"{p}[({i} + {by}) % {p}.len()]"
        change = f"{p}[{i}] = " + (other + " + 1" if of == I else f'cut({other} + "x")' if of == S else other)
        steps = []

        def make():
            self.loop = True
            self.vars.append(Var(i, I, False))
            if snap:
                steps.append(N(change, turn, [q.root, i]))
                if of not in (I, S):
                    a = self.lit(of, 1)
                    steps.append(N(f"{p}[{i}] = {a.text}", lambda e, a=a: (lambda y: it(e).__setitem__(within(e[i], len(it(e))), y))(a.ev(e)), [q.root, i], kids=[a]))
                return
            for _ in range(r.randrange(1, 4)):
                w = r.randrange(9)
                if w < 3: steps.append(N(change, turn, [q.root, i]))
                elif w == 3 and self.plain(of) and not self.pure and self.say(): steps.append(N(f"print({p}[{i}])", lambda e: self.out.append(self.show(it(e)[within(e[i], len(it(e)))], of, False)), [q.root, i]))
                elif w == 4 and of == ("vec", I):
                    z = self.fresh("z")
                    steps.append(N(f"for {z} in 0..{p}[{i}].len() {{ {p}[{i}][{z}] += {i} }}", lambda e: it(e)[within(e[i], len(it(e)))].__setitem__(slice(None), [x + e[i] for x in it(e)[e[i]]]), [q.root, i]))
                elif w == 5 and of[0] == "struct":
                    steps.append(N(f'{p}[{i}].grow("g")', lambda e: self.grow(it(e)[within(e[i], len(it(e)))], of, "g"), [q.root, i]))
                elif w == 6:
                    t = r.choice([x for x in self.universe if x == of] or [of])
                    a = self.expr(t, d)
                    steps.append(N(f"{p}[{i}] = {a.text}", lambda e, a=a: (lambda y: it(e).__setitem__(within(e[i], len(it(e))), y))(a.ev(e)), [q.root, i], kids=[a]))
                else: steps.append(self.stmt(d))

        self.scoped(make)
        guard = "" if fixed else f"if {i} >= {p}.len() {{ break }}\n"
        copy = "" if snap else (self.fresh() if r.random() < 0.4 and self.plain(u) and not self.pure and self.say() else "")

        def ev(e):
            if copy: e[copy] = dup(it(e))
            held = []
            for k in range(n if not fixed else min(n, fixed)):
                step(3)
                e[i] = k
                try:
                    for s in steps:
                        if not fixed and k >= len(it(e)): raise Leave("break")
                        s.ev(e)
                    if snap and k == 0:
                        self.ran["walk: closure captures list written by index"] += 1
                        held = dup(it(e))
                except Leave as l:
                    if l.kind == "return": raise
                    if l.kind == "break": break
            if copy: self.out.append(self.show(e[copy], u, False))
            if snap: self.out.append(self.show(held, u, False))

        body = "".join(guard + s.text + "\n" for s in steps)
        if snap:
            z = self.fresh("z")
            body += f"if {i} == 0 {{ {snap} = || {p} }}\n"
            return N(f"if true {{\nlet {snap}: fn() -> {spell(u)} = || {{\nlet {z}: {spell(u)} = []\n{z}\n}}\nfor {i} in 0..{n} {{\n{body}}}\nprint({snap}())\n}}", ev, [q.root, *q.reads], kids=steps)
        return N("if true {\n" + (f"let {copy} = {p}\n" if copy else "") + f"for {i} in 0..{min(n, fixed) if fixed else n} {{\n{body}}}" + (f"\nprint({copy})" if copy else "") + "\n}", ev, [q.root, *q.reads], kids=steps)

    def s_rows(self, d):
        """Rows of a list of lists, read and written by two numbers in a loop, where the compiler keeps the address and the length of a row."""
        r = self.r
        q = self.pick(("vec", ("vec", I)), True)
        n = q and self.size(q.name)
        if not n: return
        p, a, b, j, grows = q.name, r.randrange(n), r.randrange(n), self.fresh("j"), r.random() < 0.3
        # Every look at a row is a call with parts of its own, so that the number of the row can be what changes the list (`Gen.late`).
        num, length = lambda k: N(str(k), lambda e: k), lambda xs, i: len(xs[within(i, len(xs))])
        # Rows are mostly short or empty by the time they come here, and then the loop would not run: some get numbers first,
        # and the loop goes as far as a row is long or a few times whatever the rows hold.
        more = {k: [r.randrange(10) for _ in range(r.randrange(1, 4))] for k in sorted({a, b}) if r.random() < 0.5}
        times = r.randrange(2, 4)
        bound = self.call("{0}[{1}].len()", [self.var(q), num(a)], length, d, along=f"{p}[{a}]") if r.random() < 0.5 else num(times)

        def make():
            self.loop = True
            self.vars.append(Var(j, I, False))
            # The row is read, and its number looked at, before the second number is worked out: a call in a call.
            row = self.call("{0}[{1}]", [self.var(q), num(b)], lambda xs, i: xs[within(i, len(xs))], d, along=f"{p}[{b}]")
            get = self.call("{0}[{1}]", [row, N(j, lambda e: e[j], [j])], lambda xs, k: xs[within(k, len(xs))], d)
            return self.call("{0}[{1}].len()", [self.var(q), num(a)], length, d, along=f"{p}[{a}]"), self.call("{0}[{1}].len()", [self.var(q), num(b)], length, d, along=f"{p}[{b}]"), get

        la, lb, get = self.scoped(make)
        # What the lengths were is added up in a variable that stays.
        n = self.fresh()
        self.vars.append(Var(n, I, True))

        def turn(e, k):
            if grows and k == 0: e[p].append([k])
            x = la.ev(e)
            e[n] = small(e[n] + x)
            if x > k and lb.ev(e) > k:
                v = get.ev(e)
                row = e[p][within(a, len(e[p]))]
                row[within(k, len(row))] = small(v + k)

        def ev(e):
            for k, xs in more.items(): e[p][within(k, len(e[p]))].extend(xs)
            e[n] = 0
            # A part of a row's number may leave the loop: that is this loop, and not one around it.
            self.run_loop(e, range(bound.ev(e)), lambda e, k: e.__setitem__(j, k), N("", lambda e: turn(e, e[j])))

        push = f"if {j} == 0 {{ {p}.push([{j}]) }}\n" if grows else ""
        x = self.fresh()
        text = "".join(f"{p}[{k}].extend({xs})\n" for k, xs in more.items()) + f"let {n} = 0\nfor {j} in 0..{head(bound.text)} {{\n{push}let {x} = {la.text}\n{n} += {x}\nif {head(x + ' > ' + j + ' && ' + lb.text + ' > ' + j)} {{ {p}[{a}][{j}] = {get.text} + {j} }}\n}}"
        shown = self.uses([Var(n, I, True)])[0]
        return N(text + "\n" + shown.text, lambda e: (ev(e), shown.ev(e)) and None, [p, n], kids=[bound, la, lb, get])

    def s_while(self, d):
        j, n = self.fresh("j"), self.r.randrange(1, 4)
        c = self.cond(0)
        b = self.loop_body(self.r.randrange(1, 3), d, [])

        def ev(e):
            e[j] = 0
            while e[j] < n and c.ev(e):
                step(3)
                e[j] += 1
                try: b.ev(e)
                except Leave as l:
                    if l.kind == "return": raise
                    if l.kind == "break": break

        return N(f"let {j} = 0\nwhile {j} < {n} && {head(c.text)} {{\n{j} += 1\n" + b.text[2:], ev, [j], kids=[c, b])

    def s_whilelet(self, d):
        """`while let` takes from a list until it is empty; the body may put something back."""
        us = [u for u in self.universe if u[0] == "vec"]
        u = self.r.choice(us)
        q = self.place(u, 0)
        if not q: return
        x = self.fresh("x")
        b = self.loop_body(self.r.randrange(1, 3), d, [Var(x, u[1], False)])

        def ev(e):
            while True:
                step(3)
                box, key = q.at(e, q.prep(e))
                if not box[key]: break
                e[x] = box[key].pop()
                try: b.ev(e)
                except Leave as l:
                    if l.kind == "return": raise
                    if l.kind == "break": break

        return N(f"while let .some({x}) = {q.text}.pop() {b.text}", ev, q.reads, kids=[b])

    def s_defer(self, d):
        """What is put off runs when the block ends, and sees what is there then."""
        def make():
            self.ret, self.loop = None, False
            return self.r.choice([self.s_print, self.s_lib, self.s_assign, self.s_add])(0)

        if self.ret and self.r.random() < 0.5:
            # What `return` gives back is taken out of its variable, which a `defer` may still read or change.
            v, a, ret = self.fresh(), self.expr(self.ret, d), self.ret

            def rest():
                mine = Var(v, ret, True)
                self.vars.append(mine)
                self.ret, self.loop = None, False
                use = (self.change(v, 1) if self.r.random() < 0.4 else None) or self.uses([mine])[0]
                self.ret = ret
                return use, [self.stmt(d) for _ in range(self.r.randrange(2))], self.cond(0)

            use, mid, c = self.scoped(rest)

            def ev(e):
                e[v] = a.ev(e)
                try:
                    for x in mid: x.ev(e)
                    if c.ev(e): raise Leave("return", dup(e[v]))
                finally: use.ev(e)

            return self.counted("returned while a defer still reads it", N("{\n" + f"let {v}: {spell(ret)} = {a.text}\ndefer {{ {use.text} }}\n" + "".join(x.text + "\n" for x in mid) + f"if {head(c.text)} {{ return {v} }}\n" + "}", ev, kids=[a, use, c, *mid]))
        late = self.scoped(make)
        if not late or "\n" in late.text: return
        first = N(f"defer {late.text}" if self.r.random() < 0.5 else f"defer {{ {late.text} }}", lambda e: e["$d"][-1].append(late.ev), kids=[late])
        b = self.body(self.r.randrange(1, 3), d, [first])
        return N(b.text, b.ev, kids=[b])

    def s_build(self, d):
        """Text that grows in a loop, and sliced text that grows in place."""
        q = self.place(S, 0)
        if not q: return
        if self.r.random() < 0.5:
            sv = self.pick(S, True)
            p = self.whole(sv) if sv else (q if simple(q.text) else None)
            if p:
                def ev(e):
                    for _ in range(5):
                        step(2)
                        box, key = p.at(e, p.prep(e))
                        s = box[key]
                        if len(s) >= 6: s = s[len(s) // 2:]
                        if len(s) + 7 > 60: raise Trap
                        box[key] = s + "abcdefg"

                return self.counted("sliced string grown in place", N(f'for _ in 0..5 {{\nif {p.text}.len() >= 6 {{ {p.text} = {p.text}[{p.text}.len() / 2..] }}\n{p.text} += "abcdefg"\n}}', ev, p.reads))
        vs = [v for v in self.vars if v.t[0] == "vec" and self.plain(v.t)]
        if not vs: return
        v, x = self.r.choice(vs), self.fresh("x")
        return N(f'for {x} in {v.name} {{\nif {q.text}.len() < 40 {{ {q.text} += "${{{x}}}," }}\n}}', lambda e: [(lambda ref: ref[0].__setitem__(ref[1], ref[0][ref[1]] + self.show(y, v.t[1], False) + ",") if len(ref[0][ref[1]]) < 40 else None)(q.at(e, q.prep(e))) for y in dup(e[v.name])] and None, [v.name, *q.reads])

    def s_thread(self, d):
        """Values that go to another thread and come back, while this one changes what it gave."""
        r = self.r
        if self.pure or not self.top or self.loop or r.random() > 0.4: return
        ts = [u for u in self.universe if self.plain(u)]
        t = r.choice(ts)
        self.threads = True
        how = r.choice(["join", "join", "channel", "mutex", "group"])
        job, v = self.fresh("job"), self.fresh()
        if how == "join":
            f = self.lam(("fn", (), t), d)
            between = self.scoped(lambda: [self.stmt(1) for _ in range(r.randrange(3))])
            self.vars.append(Var(v, t, True))

            def ev(e):
                got = f.ev(e)()
                for s in between: s.ev(e)
                e[v] = got

            return N(f"let {job} = task.spawn({f.text})\n" + "".join(s.text + "\n" for s in between) + f"let {v}: {spell(t)} = {job}.join()\nlet _ = {v}", ev, [v], kids=[f, *between])
        if how == "channel":
            ch, x, got = self.fresh("ch"), self.fresh("x"), self.fresh("got")
            xs = [self.expr(t, d) for _ in range(r.randrange(1, 4))]
            self.vars.append(Var(v, ("vec", t), True))
            text = f"let {ch}: task.Channel({spell(t)}) = task.Channel.new(8)\nlet {job} = task.spawn(|| {{\nlet {got}: Vec({spell(t)}) = []\nwhile let .some({x}) = {ch}.receive() {{ {got}.push({x}) }}\n{got}\n}})\n"
            text += "".join(f"let _ = {ch}.send({a.text})\n" for a in xs) + f"{ch}.close()\nlet {v}: Vec({spell(t)}) = {job}.join()\nlet _ = {v}"
            return N(text, lambda e: e.__setitem__(v, [a.ev(e) for a in xs]), [v], kids=xs)
        if how == "mutex":
            mu, x = self.fresh("mu"), self.fresh("c")
            a = self.expr(t, d)

            def make():
                self.vars[:] = [Var(w.name, w.t, False) for w in self.vars] + [Var(x, t, True)]
                self.ret, self.loop, self.pure = None, False, True
                return self.change(x, 1)

            keep = list(self.vars)
            try: m = self.scoped(make)
            finally: self.vars[:] = keep
            if not m: return
            self.vars.append(Var(v, t, True))

            def ev(e):
                # The first value is worked out before the closure takes its copies.
                start = a.ev(e)
                inner = {k: dup(e[k]) for k in m.reads if k in e and k != x}
                inner["$d"], inner[x] = [], start
                m.ev(inner)
                e[v] = inner[x]

            return N(f"let {mu} = task.Mutex.new({self.wrapped(a, t)})\nlet {job} = task.spawn(|| {{\n{mu}.with(|mut {x}| {{\n{m.text}\n}})\n0\n}})\nlet _ = {job}.join()\nlet {v}: {spell(t)} = {mu}.get()\nlet _ = {v}", ev, [v], kids=[a, m])
        g = self.fresh("g")
        f, h = self.lam(("fn", (), t), d), self.lam(("fn", (), t), d)
        self.vars.append(Var(v, ("vec", t), True))
        one, two = self.fresh("job"), self.fresh("job")
        return N(f"let {v}: Vec({spell(t)}) = task.group(|mut {g}| {{\nlet {one} = {g}.spawn({f.text})\nlet {two} = {g}.spawn({h.text})\n[{one}.join(), {two}.join()]\n}})\nlet _ = {v}", lambda e: e.__setitem__(v, [f.ev(e)(), h.ev(e)()]), [v], kids=[f, h])

    def wrapped(self, a, t):
        if not a.loose: return a.text
        v = self.fresh()
        return "{ let " + f"{v}: {spell(t)} = {a.text}\n{v} " + "}"

    # ---- the program

    def function(self, i):
        """A function of the program, or a method of one of its structs. It is tried before anybody calls it."""
        r = self.r
        owner = r.choice([u for u in self.universe if u[0] == "struct"]) if r.random() < 0.4 else None
        for _ in range(6):
            ret = ("res", I, FAIL) if i == 0 and not owner else r.choice([None] + [u for u in self.universe if u[0] != "fn"] + [u for u in self.universe if u[0] in ("opt", "res")] * 6)
            if ret is None and not owner and r.random() < 0.7: continue
            params = [(self.fresh("p"), r.choice(self.universe), r.random() < 0.4) for _ in range(r.randrange(1, 4))]
            if owner: params[0] = ("self", owner, r.random() < 0.6)
            if ret is None and not any(m for _, _, m in params): continue
            name = f"{owner[1]}.m{i}" if owner else f"f{i}"

            def make():
                self.vars[:] = [Var(n, t, m) for n, t, m in params]
                self.ret, self.loop, self.pure, self.io, self.top = ret if ret and ret[0] in ("opt", "res") else None, False, False, False, False
                first = self.s_took(2, True) if self.ret and r.random() < 0.8 else None
                return self.body(r.randrange(1, 4), 2, first=[first] if first else (), last=ret), self.io

            keep, live = list(self.vars), self.live
            self.live = None
            try: body, io = self.scoped(make)
            finally: self.vars[:], self.live = keep, live
            f = Fn(name, params, ret, body, owner is not None, io)
            good = 0
            for _ in range(4):
                work.steps = 3000
                try:
                    args = [self.lit(t, 2).ev({}) for _, t, _ in params]
                    self.invoke(f, [({0: a}, 0) if m else a for a, (_, _, m) in zip(args, params)])
                    good += 1
                except (Trap, TooBig, RecursionError): pass
            del self.out[:]
            self.ran.clear()
            if good < 2: continue
            sig = ", ".join(("mut " if m else "") + f"{n}: {spell(t)}" for n, t, m in params)
            self.fns.append(f)
            return f"fn {name}({sig}){' !io' * io} !alloc{' -> ' + spell(ret) if ret else ''} {body.text}\n"
        return ""

    def impls(self):
        out = ""
        for name, fs in self.structs.items():
            weigh = " + ".join(f"self.{f} % 100" if ft == I else f"self.{f}.len()" if ft[0] in ("str", "vec", "map") else "1" for f, ft in fs)
            grow = next((f"self.{f} = cut(self.{f} + by)" if ft == S else f"self.{f}.push(by)" if ft == ("vec", S) else f"self.{f} = (self.{f} + by.len()) % 100" for f, ft in fs if ft in (S, I, ("vec", S))), "let _ = by")
            out += f"impl Weigh for {name} {{ fn weigh(self) -> i64 {{ {weigh} }} }}\nimpl Grow for {name} {{\nfn grow(mut self, by: str) !alloc {{ {grow} }}\n}}\n"
        return out

    def program(self, size=None):
        """The text and what it prints. Programs come in three sizes: small ones are cheap, and large ones mix more."""
        r = self.r
        size = size or (20, 40, 80)[self.seed % 3]
        work.left, work.steps = 400_000, 10_000
        decls = "".join(f"struct {name} {{ " + ", ".join(f"{f}: {spell(ft)}" + (f" = {self.defaults[name, f].text}" if (name, f) in self.defaults else "") for f, ft in fs) + " }\n" for name, fs in self.structs.items())
        decls += "".join(f"enum {name} {{ " + ", ".join(v + ("(" + ", ".join(map(spell, ps)) + ")" if ps else "") for v, ps in vs) + " }\n" for name, vs in self.enums.items() if name != "Fail")
        decls += "".join(f"const {name}: {spell(t)} = {a.text}\n" for name, t, a, _ in self.consts) + self.impls()
        fns = "".join(self.function(i) for i in range(r.randrange(2, 5)))
        env, lines, first = {"$d": [[]]}, [], []
        self.live, self.top = env, True
        for t in self.universe:
            for _ in range(2 if len(first) < 6 else 1):
                v = self.fresh()
                for _ in range(8):
                    a = self.x_new(t, 1) if t[0] in ("map", "set") and r.random() < 0.8 else self.expr(t, 1)
                    if self.attempt(N(f"let {v}: {spell(t)} = {a.text}\nlet _ = {v}", lambda e, a=a, v=v: e.__setitem__(v, a.ev(e)), kids=[a]), env, lines):
                        self.vars.append(Var(v, t, True))
                        first.append((v, t))
                        break
        top = len(self.vars)
        for _ in range(size):
            keep = list(self.vars)
            if not self.attempt(self.stmt(3), env, lines): self.vars[:] = keep
            elif r.random() < 0.35:
                v = r.choice(self.vars[:top])
                if self.plain(v.t):
                    lines.append(f"print({v.name})")
                    self.out.append(self.show(env[v.name], v.t, False))
        for v, t in first:
            if self.plain(t):
                lines.append(f"print({v})")
                self.out.append(self.show(env[v], t, False))
            elif t[0] == "fn" and self.plain(t[2]):
                # A closure that was kept all the while is called at the end.
                a = self.lit(t[1][0], 1)
                work.left, work.steps = 200_000, 4000
                try: got = self.show(env[v](a.ev({})), t[2], False)
                except (Trap, TooBig, RecursionError): continue
                lines.append(f"print({v}({self.wrapped(a, t[1][0])}))")
                self.out.append(got)
        threads = any("task." in line for line in lines)
        text = PRELUDE.replace("@IMPORTS@", 'import "std/task"\n' if threads else "") + decls + fns + f"\nfn main() !io !alloc{' !thread' if threads else ''} {{\n" + "\n".join(lines) + "\n}\n"
        ty = r.choice([u for u in self.universe if self.plain(u) and not self.holds(u, lambda x: x[0] == "arr" and x[2] > 3, "wide")])
        text += f'test "copy" (x: {spell(ty)}, y: {spell(ty)}) {{\n    let copy = x\n    assert_eq(swap_in(mut copy, y), x)\n    assert_eq(copy, y)\n}}\n'
        return text, "".join(line + "\n" for line in self.out)

    def attempt(self, s, env, lines):
        """Runs a statement of `main` in the model. One that would stop the program, or never end, leaves nothing behind."""
        work.left = 1 << 40
        held, n, ran = dup(env), len(self.out), self.ran.copy()
        work.left, work.steps = 200_000, 4000
        try:
            s.ev(env)
            if sum(map(len, self.out[n:])) > 20_000: raise TooBig
            work.left = 60_000
            dup(env)
        except (Trap, TooBig, RecursionError):
            env.clear()
            env.update(held)
            del self.out[n:]
            self.ran = ran
            self.ran["thrown away: it would stop the program"] += 1
            return False
        lines.append(s.text)
        return True


def one(seed, folder, ways=None):
    """None if the program agrees with the model in every way of running it, or what went wrong."""
    sys.setrecursionlimit(10_000)
    text, want = Gen(seed).program()
    path = pathlib.Path(folder) / f"shapes{seed}.sq"
    path.write_text(text)
    env = dict(os.environ, SQUID_CACHE=os.path.abspath(os.environ.get("SQUID_CACHE", str(pathlib.Path(folder) / "cache"))))
    # Without the sanitizers memory comes from elsewhere (`SqPool` in squid.h): every second program runs both ways.
    for how in ways or ([[]] if os.environ.get("SQUID_NATIVE") == "only" else [["--sanitize"], []][: 1 + seed % 2]):
        cmd = [SQUIDC, "run", *how, *(["--target", TARGET] if TARGET else []), path.name]
        try: p = subprocess.run(cmd, cwd=path.parent, capture_output=True, env=env, timeout=300)
        except subprocess.TimeoutExpired: return f"seed {seed}: {path}\n  it hangs with {' '.join(how)}"
        # Byte for byte: as text, Python would make one kind of line end of all.
        if p.returncode or p.stdout != want.encode():
            got, wanted = p.stdout.decode(errors="replace").splitlines(), want.splitlines()
            at = next((i for i, (a, b) in enumerate(zip(got, wanted)) if a != b), min(len(got), len(wanted)))
            return f"seed {seed}: {path}\n  {' '.join(how) or 'plain'}: line {at}: got {got[at:at + 1]}, wanted {wanted[at:at + 1]}; exit {p.returncode}\n  {p.stderr.decode(errors='replace')[:1500]}"
    if seed % 4 == 0 and not TARGET and not ways:
        try: p = subprocess.run([SQUIDC, "test", path.name], cwd=path.parent, capture_output=True, text=True, env=env, timeout=300)
        except subprocess.TimeoutExpired: return f"seed {seed}: {path}\n  its tests do not end"
        if p.returncode: return f"seed {seed}: {path}\n{p.stdout[-1500:]}{p.stderr[-1500:]}"
    path.unlink()
    return None


def census(count, start):
    """Which shapes the programs are made of: how many of them have each, and how often it stands there in all."""
    sys.setrecursionlimit(10_000)
    some, total, written = collections.Counter(), collections.Counter(), collections.Counter()
    for seed in range(start, start + count):
        g = Gen(seed)
        g.program()
        total.update(g.ran)
        some.update(g.ran.keys())
        written.update(g.used.keys())
    print(f"{'shape':46}{'runs in':>8}{'times':>9}   of {count} programs")
    for k in sorted(set(total) | set(written)): print(f"{k:46}{100 * some[k] / count:>7.0f}%{total[k]:>9}")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    count, start = int((args[0:] or [40])[0]), int((args[1:] or [1])[0])
    if "--census" in sys.argv: return census(count, start)
    folder = tempfile.mkdtemp(prefix="squid-shapes-")
    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as ex:
        bad = [r for r in ex.map(lambda s: one(s, folder), range(start, start + count)) if r]
    size = lambda r: pathlib.Path(r.split()[2]).stat().st_size
    print("\n".join(sorted(bad, key=size)[:4]))
    # The programs that do not agree stay where they are, to be looked at.
    if not bad: shutil.rmtree(folder, ignore_errors=True)
    print(f"{count - len(bad)} of {count} programs agree with the model")
    sys.exit(bool(bad))


if __name__ == "__main__": main()
