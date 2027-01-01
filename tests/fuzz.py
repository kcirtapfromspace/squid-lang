#!/usr/bin/env python3
"""Random programs against a model that copies every value.

The compiler shares buffers and borrows where it can. Whether it does so rightly shows only when values
are read and changed in the same breath, so that is all these programs do. Each runs with the
sanitizers and the leak count, and must print what the model prints.

    tests/fuzz.py [COUNT] [FIRST_SEED]
"""
import concurrent.futures as cf, os, pathlib, random, subprocess, sys, tempfile, threading

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
if os.path.dirname(SQUIDC): SQUIDC = os.path.abspath(SQUIDC)
TARGET = os.environ.get("SQUID_TARGET", "")

I, S = "i64", "str"
VI, VS, VVI, R, OS, OV, MV, T, F = "Vec(i64)", "Vec(str)", "Vec(Vec(i64))", "Rec", "Option(str)", "Option(Vec(str))", "HashMap(str, Vec(i64))", "Tree", "fn(str) !alloc -> str"
N, ON = "Nest", "Option(Nest)"
DATA = [I, S, VI, VS, VVI, R, OS, OV, MV, T, N, ON]
# Arrays of fixed size, in every other pair of programs. A large one goes to functions as a pointer.
AI, AS, AV, AR, AAS, AL, AN = "[i64; 2]", "[str; 2]", "[Vec(i64); 2]", "[Rec; 2]", "[[str; 2]; 2]", "[i64; 20]", "[Nest; 3]"
VA, OA, P = "Vec([str; 2])", "Option([str; 2])", "Pack"
ARRAYS = [AI, AS, AV, AR, AAS, AL, AN, VA, OA, P]
FIELDS = {"n": I, "s": S, "v": VS, "g": VVI, "o": OV}
PARTS = {R: FIELDS, P: {"p": AS, "q": AL, "r": AAS, "n": I}}

PRELUDE = """
import "std/json"

struct Pack { p: [str; 2], q: [i64; 20], r: [[str; 2]; 2], n: i64 }
struct Rec { n: i64, s: str, v: Vec(str), g: Vec(Vec(i64)), o: Option(Vec(str)) }
enum Tree { leaf, node(Tree, str, Tree) }
enum Nest { empty, maybe(Option(Nest)), told(str, Result(Nest, Nest)) }

fn around<T: Show>(x: T, y: T) !alloc -> T { json.decode<T>(json.encode(x)) ?? y }
fn same<T>(x: T) -> T { x }
fn first<T>(a: T, b: T) -> T { let _ = b
    a }
fn swap_in<T>(mut x: T, y: T) -> T {
    let old = x
    x = y
    old
}
fn push_len<T>(mut xs: Vec(T), x: T) !alloc -> i64 {
    xs.push(x)
    xs.len()
}
fn both<T, U>(mut a: T, b: U, mut c: U, d: T) -> U {
    let old = c
    c = b
    a = d
    old
}
fn Rec.absorb(mut self: Rec, other: Rec) !alloc -> i64 {
    self.v.extend(other.v)
    self.s += other.s
    self.g = other.g
    self.v.len()
}
fn Tree.text(self: Tree) !alloc -> str {
    match self {
        .leaf => "."
        .node(l, s, r) => "(" + l.text() + s + r.text() + ")"
    }
}
fn Tree.grow(mut self: Tree, s: str) !alloc {
    self = match self {
        .leaf => .node(.leaf, s, .leaf)
        .node(l, t, r) if t.len() % 2 == 0 => .node(r, s, .node(l, t, .leaf))
        .node(l, t, r) => .node(l, t + s, r)
    }
}
fn Nest.inner(self: Nest) !alloc -> Option(Nest) {
    match self {
        .empty => .none
        .maybe(x) => x
        .told(_, .ok(x)) => .some(x)
        .told(s, .err(x)) => .some(.told(s + "!", .ok(x)))
    }
}
fn Nest.twice(self: Nest) !alloc -> Option(Nest) {
    let a = self.inner()?
    let b = self.inner()?.inner() ?? self
    .some(.told("t", if a == b { .ok(self.inner()?) } else { .err(b) }))
}
fn Nest.outcome(self: Nest) !alloc -> Result(Nest, Nest) {
    match self {
        .told(_, r) => r
        _ => .err(self)
    }
}
fn Nest.turned(self: Nest) !alloc -> Result(Nest, Nest) {
    let x = self.outcome()?
    .ok(.maybe(.some(x)))
}
fn Nest.any(self: Nest) !alloc -> Nest {
    match self.turned() {
        .ok(x) => x
        .err(x) => .told("e", .err(x))
    }
}
"""


class Trap(Exception):
    pass


class TooBig(Exception):
    pass


work = threading.local()


def dup(v):
    """A copy that shares nothing. Programs that double their data for ever are given up."""
    work.left -= 1
    if work.left < 0:
        raise TooBig
    if isinstance(v, str):
        work.left -= len(v) // 16
        return v
    if isinstance(v, list):
        return [dup(x) for x in v]
    if isinstance(v, tuple):
        return tuple(dup(x) for x in v)
    if isinstance(v, dict):
        return {k: dup(x) for k, x in v.items()}
    return v


def elem(t):
    """What a list or an array holds."""
    return t[4:-1] if t.startswith("Vec(") else t[1:-1].rsplit("; ", 1)[0] if t[0] == "[" else None


def count(t):
    return int(t[1:-1].rsplit("; ", 1)[1])


def show(v, t, inner=True):
    if t == I:
        return str(v)
    if t == S:
        return '"' + v + '"' if inner else v
    if elem(t):
        return "[" + ", ".join(show(x, elem(t)) for x in v) + "]"
    if t.startswith("Option("):
        return ".none" if v is None else ".some(" + show(v[0], t[7:-1]) + ")"
    if t in PARTS:
        return t + " { " + ", ".join(f"{k}: {show(v[k], ft)}" for k, ft in PARTS[t].items()) + " }"
    if t == MV:
        return "{" + ", ".join(show(k, S) + ": " + show(x, VI) for k, x in v.items()) + "}"
    if t == N:
        if v is None:
            return ".empty"
        return f".maybe({show(v[1], ON)})" if v[0] == "maybe" else f".told({show(v[1], S)}, .{v[2][0]}({show(v[2][1], N)}))"
    if t == T:
        return ".leaf" if v is None else f".node({show(v[0], T)}, {show(v[1], S)}, {show(v[2], T)})"
    raise ValueError(t)


def tree_text(t):
    return "." if t is None else "(" + tree_text(t[0]) + t[1] + tree_text(t[2]) + ")"


def grow(t, s):
    if t is None:
        return (None, s, None)
    l, x, r = t
    return (r, s, (l, x, None)) if len(x) % 2 == 0 else (l, x + s, r)


def inner(n):
    if n is None:
        return None
    if n[0] == "maybe":
        return n[1]
    return (n[2][1],) if n[2][0] == "ok" else (("told", n[1] + "!", ("ok", n[2][1])),)


def twice(n):
    a = inner(n)
    if a is None:
        return None
    b = inner(a[0])
    b = n if b is None else b[0]
    return (("told", "t", ("ok", a[0]) if a[0] == b else ("err", b)),)


def any_(n):
    if n is not None and n[0] == "told" and n[2][0] == "ok":
        return ("maybe", (n[2][1],))
    return ("told", "e", ("err", n[2][1] if n is not None and n[0] == "told" else n))


class Gen:
    """Makes text and, next to it, functions on an environment (a list of scopes' one dict)."""

    def __init__(self, seed):
        self.r = random.Random(seed)
        self.n = 0
        self.arrays = seed // 2 % 2 == 0
        self.data = DATA + ARRAYS if self.arrays else DATA
        self.vars = []  # (name, type, writable)
        self.locked = []  # roots that a `mut` argument of the call being built has taken

    def fresh(self, p="v"):
        self.n += 1
        return f"{p}{self.n}"

    def pick(self, t, writable=False):
        c = [v for v in self.vars if v[1] == t and (v[2] or not writable) and not (writable and v[0] in self.locked)]
        return self.r.choice(c) if c else None

    def lit(self, t):
        r = self.r
        if t == I:
            v = r.randrange(5)
            return str(v), lambda e: v
        if t == S:
            v = r.choice(["", "a", "bc", "def"])
            return f'"{v}"', lambda e: v
        if t.startswith("Vec("):
            if r.random() < 0.15:
                return "[]", lambda e: []
            xs = [self.lit(t[4:-1]) for _ in range(3)]
            return "[" + ", ".join(x[0] for x in xs) + "]", lambda e: [x[1](e) for x in xs]
        if t[0] == "[":
            n = count(t)
            if n > 3 or r.random() < 0.2:
                a, fa = self.lit(elem(t))
                return f"[{a}; {n}]", lambda e: [fa(e) for _ in range(n)]
            xs = [self.lit(elem(t)) for _ in range(n)]
            return "[" + ", ".join(x[0] for x in xs) + "]", lambda e: [x[1](e) for x in xs]
        if t == P:
            return 'Pack { p: ["p", ""], q: [3; 20], r: [["r", "s"]; 2], n: 0 }', lambda e: {"p": ["p", ""], "q": [3] * 20, "r": [["r", "s"], ["r", "s"]], "n": 0}
        if t.startswith("Option("):
            return ".none", lambda e: None
        if t == R:
            return 'Rec { n: 1, s: "r", v: ["x"], g: [[1]], o: .none }', lambda e: {"n": 1, "s": "r", "v": ["x"], "g": [[1]], "o": None}
        if t == MV:
            return "HashMap.new()", lambda e: {}
        if t == T:
            return ".leaf", lambda e: None
        if t == N:
            return ".empty", lambda e: None

    def expr(self, t, d):
        """Text and evaluator. The evaluator returns a value nobody else holds."""
        r = self.r
        if d <= 0 or r.random() < 0.12:
            v = self.pick(t)
            if v and r.random() < 0.8:
                n = v[0]
                return n, lambda e: dup(e[n])
            return self.lit(t)
        ways = ["var", "var", "field", "index", "same", "first", "block", "if", "swap", "match", "coalesce", "both", "fold"]
        ways += {I: ["sum", "len", "push", "absorb", "behind"], S: ["join", "interp", "slice", "text", "call"], R: ["rec"], T: ["node"], N: ["nest", "nest", "any", "peel", "peel"], ON: ["twice", "twice", "inner"], MV: ["put"]}.get(t, [])
        if t.startswith("Vec("):
            ways += ["vec", "vec", "vslice", "map"]
        if t.startswith("Option("):
            ways += ["some", "pop", "get"]
        if self.arrays:
            ways += ["apart", "late"]
            if t[0] == "[": ways += ["array", "array", "repeat", "around"]
            if t == P: ways += ["pack", "around"]
            if t.startswith("Vec("): ways += ["listed"]
        for _ in range(8):
            x = getattr(self, "x_" + r.choice(ways))(t, d - 1)
            if x:
                return x
        return self.lit(t)

    def small(self, d, w=VI):
        """An index that is mostly in range."""
        if w[0] == "[" and self.r.random() < 0.1:
            i, fi = self.expr(I, d)
            return f"same({i})", fi  # The compiler refuses a number that is too large.
        i, fi = self.expr(I, d) if w[0] != "[" and self.r.random() < 0.1 else self.r.choice([("0", lambda e: 0)] * 3 + [("1", lambda e: 1)]) if self.r.random() < 0.7 else self.halved(d)
        return i, fi

    def halved(self, d):
        a, fa = self.typed(I, d)
        return f"{a} % 2", lambda e: fa(e) % 2

    def x_var(self, t, d):
        v = self.pick(t)
        if v:
            return v[0], lambda e, n=v[0]: dup(e[n])

    def x_field(self, t, d):
        f = [(u, k) for u in PARTS if u in self.data for k, ft in PARTS[u].items() if ft == t]
        if f:
            u, k = self.r.choice(f)
            a, fa = self.expr(u, d if self.r.random() < 0.3 else 0)
            if a.startswith(("Rec {", "Pack {")):
                a = f"({a})"
            return f"{a}.{k}", lambda e: fa(e)[k]

    def x_index(self, t, d):
        ws = [w for w in self.data if elem(w) == t]
        if ws:
            w = self.r.choice(ws)
            a, fa = self.typed(w, d if self.r.random() < 0.3 else 0)
            if a[0] in "[{":
                a = f"({a})"
            i, fi = self.small(d, w)

            def f(e):
                x, k = fa(e), fi(e)
                if not 0 <= k < len(x):
                    raise Trap
                return x[k]

            return f"{a}[{i}]", f
        if t == VI and self.pick(MV):
            m = self.pick(MV)[0]
            k, fk = self.expr(S, d)
            return f"({m}.get({k}) ?? [7])", lambda e: (lambda mm, kk: mm.get(kk, [7]))(dup(e[m]), fk(e))

    def x_same(self, t, d):
        a, fa = self.typed(t, d)
        return f"same({a})", fa

    def typed(self, t, d):
        """An expression whose type is plain without help."""
        a, fa = self.expr(t, d)
        if a.startswith((".", "[", "HashMap.new", "{", "if", "match")):
            v = self.fresh()
            return "{ let " + f"{v}: {t} = {a}\n{v} " + "}", fa
        return a, fa

    def x_first(self, t, d):
        (a, fa), (b, fb) = self.typed(t, d), self.expr(t, d)
        return f"first({a}, {b})", lambda e: (fa(e), fb(e))[0]

    def scoped(self, make):
        n = len(self.vars)
        x = make()
        del self.vars[n:]
        return x

    def x_block(self, t, d):
        def make():
            u, v = self.r.choice(self.data), self.fresh()
            a, fa = self.expr(u, d)
            self.vars.append((v, u, True))
            s, fs = self.stmts(self.r.randrange(3), d)
            b, fb = self.expr(t, d)

            def f(e):
                e[v] = fa(e)
                fs(e)
                return fb(e)

            return "{\n" + f"let {v}: {u} = {a}\nlet _ = {v}\n{s}{b}\n" + "}", f

        return self.scoped(make)

    def x_if(self, t, d):
        (c, fc), (a, fa), (b, fb) = self.cond(d), self.expr(t, d), self.expr(t, d)
        return f"if {c} {{ {a} }} else {{ {b} }}", lambda e: fa(e) if fc(e) else fb(e)

    def cond(self, d):
        t = self.r.choice([I, S, VI, OS, T, R] + [AS, AI, AAS, P] * self.arrays)
        a, fa = self.typed(t, d)
        b, fb = self.typed(t, d)
        k = self.r.randrange(3)
        if k == 0:
            return f"(({a}) == ({b}))", lambda e: (lambda x, y: x == y)(fa(e), fb(e))
        c, fc = self.typed(I, d)
        if k == 1:
            return f"((({a}) != ({b})) && {c} > 1)", lambda e: (lambda x, y: x != y)(fa(e), fb(e)) and fc(e) > 1
        return f"({c} < 2 || (({a}) == ({b})))", lambda e: fc(e) < 2 or (lambda x, y: x == y)(fa(e), fb(e))

    def place(self, t, d):
        """A writable place: text, the root, a function that works out its indexes, and one that finds it."""
        r = self.r
        v = self.pick(t, True)
        ways = [(u, k) for u in PARTS if u in self.data for k, ft in PARTS[u].items() if ft == t]
        if ways and r.random() < 0.4:
            u, k = r.choice(ways)
            q = self.place(u, d)
            if q:
                return q[0] + "." + k, q[1], q[2], lambda e, ix: (lambda box, key: (box[key], k))(*q[3](e, ix))
        ws = [w for w in self.data if elem(w) == t]
        if ws and r.random() < 0.5:
            w = r.choice(ws)
            q = self.place(w, d)
            if q:
                i, fi = self.small(d, w)

                def prep(e):
                    ix = q[2](e)
                    ix.append(fi(e))
                    return ix

                def at(e, ix):
                    k = ix.pop()
                    box, key = q[3](e, ix)
                    if not 0 <= k < len(box[key]):
                        raise Trap
                    return box[key], k

                return f"{q[0]}[{i}]", q[1], prep, at
        if v:
            return v[0], v[0], lambda e: [], lambda e, ix, n=v[0]: (e, n)

    def x_swap(self, t, d):
        q = self.place(t, d)
        if q:
            self.locked.append(q[1])
            b, fb = self.expr(t, d)
            self.locked.pop()

            def f(e):
                ix = q[2](e)
                y = fb(e)
                box, k = q[3](e, ix)
                old = box[k]
                box[k] = y
                return old

            return f"swap_in(mut {q[0]}, {b})", f

    def x_both(self, t, d):
        u = self.r.choice(self.data)
        p = self.place(u, d)
        if not p:
            return
        self.locked.append(p[1])
        b, fb = self.typed(t, d)
        q = self.place(t, d)
        if q:
            self.locked.append(q[1])
            c, fc = self.typed(u, d)
            self.locked.pop()
        self.locked.pop()
        if not q:
            return

        def f(e):
            i1 = p[2](e)
            y = fb(e)
            i2 = q[2](e)
            z = fc(e)
            # Both addresses are found before the call changes anything.
            b1, k1 = p[3](e, i1)
            b2, k2 = q[3](e, i2)
            old = b2[k2]
            b2[k2] = y
            b1[k1] = z
            return old

        return f"both(mut {p[0]}, {b}, mut {q[0]}, {c})", f

    def x_match(self, t, d):
        if self.r.random() < 0.3:
            return self.x_tree(t, d)
        u = self.r.choice([OS, OV, ON] + [OA] * self.arrays)
        a, fa = self.typed(u, d)

        def make():
            v = self.fresh("m")
            self.vars.append((v, u[7:-1], False))
            g, fg = self.expr(I, d)
            s, fs = self.stmts(self.r.randrange(2), d)
            b, fb = self.expr(t, d)
            return v, g, fg, s, fs, b, fb

        v, g, fg, s, fs, b, fb = self.scoped(make)
        c, fc = self.expr(t, d)

        def f(e):
            x = fa(e)
            if x is not None:
                e[v] = x[0]
                if fg(e) > 1:
                    fs(e)
                    return fb(e)
            return fc(e)

        return f"match {a} {{\n.some({v}) if {g} > 1 => {{\nlet _ = {v}\n{s}{b} }}\n_ => {c}\n}}", f

    def x_tree(self, t, d):
        a, fa = self.typed(T, d)

        def make():
            vs = [self.fresh("m") for _ in range(3)]
            for v, u in zip(vs, (T, S, T)):
                self.vars.append((v, u, False))
            s, fs = self.stmts(self.r.randrange(2), d)
            return vs, s, fs, *self.expr(t, d)

        (l, x, r), s, fs, b, fb = self.scoped(make)
        c, fc = self.expr(t, d)

        def f(e):
            v = fa(e)
            if v is None:
                return fc(e)
            e[l], e[x], e[r] = v
            fs(e)
            return fb(e)

        return f"match {a} {{\n.node({l}, {x}, {r}) => {{\nlet _ = {l}\nlet _ = {x}\nlet _ = {r}\n{s}{b} }}\n.leaf => {c}\n}}", f

    def x_coalesce(self, t, d):
        u = f"Option({t})"
        if u in self.data:
            a, fa = self.typed(u, d)
            b, fb = self.expr(t, d)

            def f(e):
                x = fa(e)
                return fb(e) if x is None else x[0]

            return f"({a} ?? {b})", f

    def x_sum(self, t, d):
        (a, fa), (b, fb) = self.typed(I, d), self.typed(I, d)
        return f"(({a} + {b}) % 7)", lambda e: (fa(e) + fb(e)) % 7

    def x_len(self, t, d):
        a, fa = self.typed(self.r.choice([VI, VS, VVI, S] + [AS, AL] * self.arrays), d)
        return f"({a}).len()", lambda e: len(fa(e))

    def x_behind(self, t, d):
        """The length of a row that its own index changes: it is the row from before."""
        v = self.pick(VVI, True)
        if v:
            how = self.r.choice(["= []", "= [4, 5]", ".push(3)"])

            def f(e):
                g = e[v[0]]
                if not g:
                    raise Trap
                n = len(g[0])
                if how == ".push(3)":
                    g[0].append(3)
                else:
                    g[0] = [] if how == "= []" else [4, 5]
                return n

            return f"{v[0]}[{{\n{v[0]}[0]{'' if how[0] == '.' else ' '}{how}\n0 }}].len()", f

    def x_push(self, t, d):
        u = self.r.choice([VI, VS, VVI] + [VA] * self.arrays)
        q = self.place(u, d)
        if q:
            self.locked.append(q[1])
            b, fb = self.expr(u[4:-1], d)
            self.locked.pop()

            def f(e):
                ix = q[2](e)
                y = fb(e)
                box, k = q[3](e, ix)
                box[k].append(y)
                return len(box[k])

            return f"push_len(mut {q[0]}, {b})", f

    def x_absorb(self, t, d):
        q = self.place(R, d)
        if q:
            self.locked.append(q[1])
            b, fb = self.expr(R, d)
            self.locked.pop()

            def f(e):
                ix = q[2](e)
                o = fb(e)
                box, k = q[3](e, ix)
                x = box[k]
                x["v"] = x["v"] + o["v"]
                x["s"] = dup(x["s"] + o["s"])
                x["g"] = o["g"]
                return len(x["v"])

            return f"{q[0]}.absorb({b})", f

    def x_join(self, t, d):
        (a, fa), (b, fb) = self.typed(S, d), self.typed(S, d)
        return f"(({a} + {b})[0..min(12, ({a}).len() + ({b}).len())])" if False else f"cut({a} + {b})", lambda e: (fa(e) + fb(e))[:12]

    def x_interp(self, t, d):
        u = self.r.choice([I, S, VS, OS])
        v, w = self.pick(u), self.pick(S)
        if v and w:
            return f'cut("${{{v[0]}}}-${{{w[0]}}}".replace("\\"", ""))', lambda e: (show(e[v[0]], u, False) + "-" + e[w[0]]).replace('"', "")[:12]

    def x_slice(self, t, d):
        v = self.pick(S)
        if v:
            return f"{v[0]}[{v[0]}.len() / 2..{v[0]}.len()]", lambda e: e[v[0]][len(e[v[0]]) // 2 :]

    def x_text(self, t, d):
        v = self.pick(T)
        if v:
            return f"cut({v[0]}.text())", lambda e: tree_text(e[v[0]])[:12]

    def x_call(self, t, d):
        v = self.pick(F)
        if v:
            a, fa = self.expr(S, d)
            return f"{v[0]}({a})", lambda e: (lambda g, x: g(x))(e[v[0]], fa(e))

    def x_vec(self, t, d):
        xs = [self.expr(t[4:-1], d) for _ in range(self.r.randrange(1, 4))]
        return "[" + ", ".join(x[0] for x in xs) + "]", lambda e: [x[1](e) for x in xs]

    def x_array(self, t, d):
        n = count(t)
        if n > 3:
            return
        xs = [self.expr(elem(t), d) for _ in range(n)]
        return "[" + ", ".join(x[0] for x in xs) + "]", lambda e: [x[1](e) for x in xs]

    def x_repeat(self, t, d):
        a, fa = self.typed(elem(t), d)
        n = count(t)
        return f"[{a}; {n}]", lambda e: (lambda x: [dup(x) for _ in range(n)])(fa(e))

    def x_listed(self, t, d):
        us = [u for u in ARRAYS if u[0] == "[" and elem(u) == elem(t)]
        if us:
            a, fa = self.typed(self.r.choice(us), d)
            return f"({a}).to_vec()", fa

    def x_around(self, t, d):
        """By way of JSON."""
        a, fa = self.typed(t, d)
        b, fb = self.expr(t, 0)
        return f"around({a}, {b})", lambda e: (fa(e), fb(e))[0]

    def x_pack(self, t, d):
        order = list(PARTS[P])
        self.r.shuffle(order)
        xs = [(k, *self.expr(PARTS[P][k], d)) for k in order]

        def f(e):
            got = {k: g(e) for k, _, g in xs}
            return {k: got[k] for k in PARTS[P]}

        return "Pack { " + ", ".join(f"{k}: {a}" for k, a, _ in xs) + " }", f

    def x_late(self, t, d):
        """A value that is written to, or in, after it was read and before it is used."""
        c = [v for v in self.vars if v[2] and v[0] not in self.locked and (v[1] == t or t in PARTS.get(v[1], {}).values())]
        if not c:
            return
        v = self.r.choice(c)
        path = [] if v[1] == t else [self.r.choice([k for k, ft in PARTS[v[1]].items() if ft == t])]

        def make():
            self.vars = [v]
            ways = [t, *PARTS.get(t, {}).values(), *([elem(t)] if elem(t) else [])]
            u = self.r.choice(ways)
            q = self.place(u, 1)
            return (q, self.expr(u, d)) if q else None

        keep = self.vars
        x = make()
        self.vars = keep
        if not x:
            return
        q, (a, fa) = x
        b, fb = self.expr(t, 0)

        def f(e):
            old = dup(e[v[0]][path[0]] if path else e[v[0]])
            ix = q[2](e)
            y = fa(e)
            box, k = q[3](e, ix)
            box[k] = y
            fb(e)
            return old

        return f"first({'.'.join([v[0], *path])}, {{\n{q[0]} = {a}\n{b} }})", f

    def x_apart(self, t, d):
        """The elements of an array by their places."""
        u = self.r.choice([AI, AS, AV, AR, AAS, AL, AN])
        a, fa = self.typed(u, d)

        def make():
            x, y = self.fresh("m"), self.fresh("m")
            self.vars += [(x, elem(u), False), (y, elem(u), False)]
            c, fc = self.cond(0)
            s, fs = self.stmts(self.r.randrange(2), d)
            return x, y, c, fc, s, fs, *self.expr(t, d)

        def last():
            z = self.fresh("m")
            self.vars.append((z, elem(u), False))
            return z, *self.expr(t, d)

        x, y, c, fc, s, fs, b, fb = self.scoped(make)
        z, g, fg = self.scoped(last)

        def f(e):
            v = fa(e)
            e[x], e[y] = v[0], v[-1]
            if fc(e):
                fs(e)
                return fb(e)
            e[z] = v[1]
            return fg(e)

        both = f"[{x}, {y}]" if count(u) == 2 else f"[{x}, .., {y}]"
        return f"match {a} {{\n{both} if {c} => {{\nlet _ = {x}\nlet _ = {y}\n{s}{b} }}\n[_, {z}{', ..' if count(u) > 2 else ''}] => {{\nlet _ = {z}\n{g} }}\n}}", f

    def x_vslice(self, t, d):
        v = self.pick(t)
        if v:
            return f"{v[0]}[{v[0]}.len() / 2..{v[0]}.len()]", lambda e: dup(e[v[0]][len(e[v[0]]) // 2 :])

    def x_map(self, t, d):
        a, fa = self.typed(VS, d)

        def make():
            v = self.fresh("c")
            keep = self.vars
            # A closure may read what is outside, but not change it.
            self.vars = [(n, u, False) for n, u, _ in keep] + [(v, S, False)]
            x = self.typed(t[4:-1], d)
            self.vars = keep
            return v, *x

        v, b, fb = make()

        def f(e):
            out = []
            for x in fa(e):
                inner = dup({k: w for k, w in e.items() if not callable(w)})
                inner.update({k: w for k, w in e.items() if callable(w)})
                inner["out"] = e["out"]
                inner[v] = x
                out.append(fb(inner))
            return out

        return f"({a}).map(|{v}| {{\nlet _ = {v}\n{b} }})", f

    def x_fold(self, t, d):
        """A closure that starts with `let m = acc` has the total for itself, unless it says `acc` again."""
        (a, fa), (b, fb) = self.typed(VS, d), self.typed(t, d)
        acc, m, c = self.fresh("acc"), self.fresh("m"), self.fresh("c")
        again = self.r.random() < 0.3
        keep = self.vars
        self.vars = [(n, u, False) for n, u, _ in keep] + [(c, S, False), (m, t, True)] + [(acc, t, False)] * again
        s, fs = self.stmts(self.r.randrange(1, 3), d)
        g, fg = (m, lambda e: dup(e[m])) if self.r.random() < 0.6 else self.expr(t, 0)
        write = {VI: (f"{m}.push(1)\n", lambda e: e[m].append(1)), VS: (f"{m}.push({c})\n", lambda e: e[m].append(e[c])),
                 VVI: (f"{m}.push([2])\n", lambda e: e[m].append([2])), S: (f"{m} = cut({m} + {c})\n", lambda e: e.__setitem__(m, (e[m] + e[c])[:12])),
                 MV: (f'{m}["b"] = [3]\n', lambda e: e[m].__setitem__("b", [3])), R: (f'{m}.v.push({c})\n', lambda e: e[m]["v"].append(e[c]))}.get(t, ("", lambda e: None))
        self.vars = keep

        def f(e):
            xs, total = fa(e), fb(e)
            held = {k: w if callable(w) else dup(w) for k, w in e.items() if k != "out"}
            for x in xs:
                inner = {k: w if callable(w) else dup(w) for k, w in held.items()}
                inner.update({"out": e["out"], c: x, m: total, acc: dup(total)})
                write[1](inner)
                fs(inner)
                if again:
                    e["out"].append(show(inner[acc], t, False))
                total = fg(inner)
            return total

        # `let _ = m` holds the value to the end of the block, so it comes last: before it, writes go in place.
        s = write[0] + s + (f"print({acc})\n" if again else "") + f"let _ = {m}\n"
        return f"({a}).fold({b}, |{acc}, {c}| {{\nlet {m} = {acc}\nlet _ = {c}\n{s}{g} }})", f

    def x_some(self, t, d):
        a, fa = self.expr(t[7:-1], d)
        return f".some({a})", lambda e: (fa(e),)

    def x_pop(self, t, d):
        u = f"Vec({t[7:-1]})"
        q = self.place(u, d) if u in self.data else None
        if q:

            def f(e):
                box, k = q[3](e, q[2](e))
                return (box[k].pop(),) if box[k] else None

            return f"{q[0]}.pop()", f

    def x_get(self, t, d):
        u = f"Vec({t[7:-1]})"
        v = self.pick(u) if u in self.data else None
        if v:
            i, fi = self.expr(I, d)

            def f(e):
                x = dup(e[v[0]])
                k = fi(e)
                return (x[k],) if k < len(x) else None

            return f"{v[0]}.get({i})", f

    def x_rec(self, t, d):
        order = list(FIELDS)
        self.r.shuffle(order)
        xs = [(k, *self.expr(FIELDS[k], d)) for k in order]

        def f(e):
            got = {k: g(e) for k, _, g in xs}
            return {k: got[k] for k in FIELDS}

        return "Rec { " + ", ".join(f"{k}: {a}" for k, a, _ in xs) + " }", f

    def x_node(self, t, d):
        (a, fa), (b, fb), (c, fc) = self.expr(T, d), self.expr(S, d), self.expr(T, 0)
        return f".node({a}, {b}, {c})", lambda e: (fa(e), fb(e), fc(e))

    def x_nest(self, t, d):
        if self.r.random() < 0.4:
            a, fa = self.expr(ON, d)
            return f".maybe({a})", lambda e: ("maybe", fa(e))
        (a, fa), (b, fb), w = self.expr(S, d), self.expr(N, d), self.r.choice(["ok", "err"])
        return f".told({a}, .{w}({b}))", lambda e: ("told", fa(e), (w, fb(e)))

    def x_any(self, t, d):
        a, fa = self.typed(N, d)
        return f"{a}.any()", lambda e: any_(fa(e))

    def x_inner(self, t, d):
        a, fa = self.typed(N, d)
        return f"{a}.inner()", lambda e: inner(fa(e))

    def x_twice(self, t, d):
        a, fa = self.typed(N, d)
        return f"{a}.twice()", lambda e: twice(fa(e))

    def x_peel(self, t, d):
        (a, fa), (b, fb) = self.typed(N, d), self.expr(N, d)

        def f(e):
            x = twice(fa(e))
            return fb(e) if x is None else x[0]

        return f"({a}.twice() ?? {b})", f

    def x_put(self, t, d):
        return None

    # ---- statements

    def stmts(self, n, d):
        out = [self.stmt(d) for _ in range(n)]

        def f(e):
            for _, g in out:
                g(e)

        return "".join(t + "\n" for t, _ in out), f

    def stmt(self, d):
        for _ in range(8):
            s = getattr(self, "s_" + self.r.choice(["let", "let", "assign", "assign", "assign", "add", "push", "loop", "loop", "count", "walk", "walk", "map", "iflet", "if", "grow", "print", "early", "literal", "rows", "rows", "drop", "closure", "insert", "defer"]))(d - 1)
            if s:
                return s
        return "", lambda e: None

    def s_let(self, d):
        t, v = self.r.choice(self.data), self.fresh()
        a, fa = self.expr(t, d)
        self.vars.append((v, t, True))
        return f"let {v}: {t} = {a}\nlet _ = {v}", lambda e: e.__setitem__(v, fa(e))

    def s_assign(self, d):
        t = self.r.choice(self.data)
        q = self.place(t, d)
        if q:
            a, fa = self.expr(t, d)

            def f(e):
                ix = q[2](e)
                y = fa(e)
                box, k = q[3](e, ix)
                box[k] = y

            return f"{q[0]} = {a}", f

    def s_add(self, d):
        q = self.place(S, d)
        if q:
            a, fa = self.expr(S, d)

            def f(e):
                ix = q[2](e)
                y = fa(e)
                box, k = q[3](e, ix)
                box[k] = dup(box[k] + y)

            return f"{q[0]} += {a}", f

    def s_push(self, d):
        x = self.x_push(I, d)
        return x and (f"let _ = {x[0]}", x[1])

    def s_drop(self, d):
        a, fa = self.typed(self.r.choice(self.data), d)
        return f"let _ = {a}", fa

    def s_print(self, d):
        t = self.r.choice(self.data)
        a, fa = self.typed(t, d)
        return f"print({a})", lambda e: e["out"].append(show(fa(e), t, False))

    def s_loop(self, d):
        t = self.r.choice([VI, VS, VVI] + [AS, AL, AAS, VA] * self.arrays)
        v = self.pick(t)
        if not v:
            return

        def make():
            i, x = self.fresh("i"), self.fresh("x")
            self.vars += [(i, I, False), (x, elem(t), False)]
            stop, fstop = self.cond(0)
            s, fs = self.stmts(self.r.randrange(1, 3), d)
            return i, x, s, fs, stop, fstop

        i, x, s, fs, stop, fstop = self.scoped(make)

        def f(e):
            for k, y in enumerate(dup(e[v[0]])[:6]):
                e[i], e[x] = k, y
                if fstop(e):
                    continue
                fs(e)

        return f"for {i}, {x} in {v[0]} {{\nlet _ = {x}\nif {i} == 6 {{ break }}\nif {stop} {{ continue }}\n{s}}}", f

    def s_literal(self, d):
        """The elements of a list without a name lie on the stack."""
        t = self.r.choice(self.data)
        xs = [self.typed(t, d) for _ in range(self.r.randrange(1, 4))]

        def make():
            x = self.fresh("x")
            self.vars.append((x, t, False))
            return x, self.cond(0), self.stmts(self.r.randrange(1, 3), d)

        x, (c, fc), (s, fs) = self.scoped(make)
        way = self.r.choice(["continue", "break"])

        def f(e):
            for y in [fx(e) for _, fx in xs]:
                e[x] = y
                if fc(e):
                    if way == "break":
                        break
                    continue
                fs(e)

        return f"for {x} in [{', '.join(a for a, _ in xs)}] {{\nlet _ = {x}\nif {c} {{ {way} }}\n{s}}}", f

    def s_rows(self, d):
        """`g[a][i]` and `g[b][i]`, which may be the same row, or one list under two numbers."""
        r = self.r
        ways = [(v[0], (v[0],)) for v in self.vars if v[2] and v[1] == VVI] + [(f"{v[0]}.g", (v[0], "g")) for v in self.vars if v[2] and v[1] == R]
        if not ways:
            return
        g, path = r.choice(ways)
        a, b, i = self.fresh("a"), self.fresh("b"), self.fresh("i")
        (sa, fa), (sb, fb) = self.small(d), self.small(d)
        n = r.randrange(0, 4)
        same = r.random() < 0.3

        def rows(e):
            x = e
            for k in path:
                x = x[k]
            return x

        def at(e, k, j):
            xs = rows(e)
            if not 0 <= k < len(xs) or not 0 <= j < len(xs[k]):
                raise Trap
            return xs[k]

        def add(e):
            y = at(e, e[b], e[i])[e[i]]
            at(e, e[a], e[i])[e[i]] = (at(e, e[a], e[i])[e[i]] + y) % 1000

        def put(e):
            y = e[i]
            at(e, e[b], y)[y] = y

        def step(e):
            e[a] = 1 - e[a] if e[a] in (0, 1) else e[a]

        def keep(e):
            if not 0 <= e[a] < len(rows(e)):
                raise Trap
            e["out"].append(show(rows(e)[e[a]], VI, False))

        def hold(e):
            if not 0 <= e[a] < len(rows(e)):
                raise Trap
            e[kept].append(dup(rows(e)[e[a]]))

        kept = self.fresh("kept")

        def make():
            self.vars += [(a, I, False), (b, I, False), (i, I, False)]
            steps = []
            for _ in range(r.randrange(1, 4)):
                steps.append(r.choice([(f"{g}[{a}][{i}] = ({g}[{a}][{i}] + {g}[{b}][{i}]) % 1000", add)] * 3 + [(f"{g}[{b}][{i}] = {i}", put)] * 2 + [(f"if {a} == 0 {{ {a} = 1 }} else if {a} == 1 {{ {a} = 0 }}", step), (f"print({g}[{a}])", keep), None] + [(f"{kept}.push({g}[{a}])", hold)] * 2) or self.stmt(d))
            return steps

        steps = self.scoped(make)

        def f(e):
            e[a], e[b], e[kept] = fa(e), fb(e), []
            if same and rows(e):
                rows(e)[:] = [dup(rows(e)[0]) for _ in rows(e)]
            for k in range(n):
                e[i] = k
                xs = rows(e)
                if guard and not (e[a] < len(xs) and e[b] < len(xs) and k < len(xs[e[a]]) and k < len(xs[e[b]])):
                    break
                for _, s in steps:
                    s(e)
            e["out"].append(show(e[kept], VVI, False))

        guard = f"if {a} >= {g}.len() || {b} >= {g}.len() || {i} >= {g}[{a}].len() || {i} >= {g}[{b}].len() {{ break }}\n" if r.random() < 0.8 else ""
        one = f"if {g}.len() > 0 {{ {g} = Vec.filled({g}.len(), {g}[0]) }}\n" if same else ""
        body = "".join(x + "\n" for x, _ in steps)
        return f"if true {{\nlet {a} = {sa}\nlet {b} = {sb}\nlet _ = {a} + {b}\nlet {kept}: {VVI} = []\n{one}for {i} in 0..{n} {{\nlet _ = {i}\n{guard}{body}}}\nprint({kept})\n}}", f

    def s_count(self, d):
        s, fs = self.scoped(lambda: self.stmts(self.r.randrange(1, 3), d))
        n = self.r.randrange(1, 4)

        def f(e):
            for _ in range(n):
                fs(e)

        return f"for _ in 0..{n} {{\n{s}}}", f

    def s_walk(self, d):
        """A loop that mostly reads and writes one list by index. There the compiler keeps its address and length."""
        r = self.r
        ways = [(v[0], v[1], (v[0],)) for v in self.vars if v[2] and v[1] in (VI, VS, VVI)]
        ways += [(f"{v[0]}.{k}", FIELDS[k], (v[0], k)) for v in self.vars if v[2] and v[1] == R for k in "vg"]
        ways += [(v[0], v[1], (v[0],)) for v in self.vars if v[2] and v[1] in (AI, AS, AV, AAS, AL)]
        ways += [(f"{v[0]}.{k}", PARTS[P][k], (v[0], k)) for v in self.vars if v[2] and v[1] == P for k in "pqr"]
        if not ways:
            return
        p, t, path = r.choice(ways)
        n = r.randrange(1, 5)
        of = elem(t)
        i = self.fresh("i")

        def it(e):
            x = e
            for k in path:
                x = x[k]
            return x

        def turn(e, k, by):
            xs = it(e)
            y = dup(xs[(k + by) % len(xs)])
            xs[k] = y + 1 if of == I else (y + "x")[:12] if of == S else y

        by = r.randrange(3)
        other = f"{p}[({i} + {by}) % {p}.len()]"
        change = f"{p}[{i}] = " + (other + " + 1" if of == I else f'cut({other} + "x")' if of == S else other)

        def inner(e, k):
            for z in range(len(it(e)[k])):
                it(e)[k][z] += k

        def make():
            self.vars.append((i, I, False))
            steps = []
            for _ in range(r.randrange(1, 4)):
                w = r.randrange(8)
                if w < 4:
                    steps.append((change, lambda e: turn(e, e[i], by)))
                elif w == 4:
                    steps.append((f"print({p}[{i}])", lambda e: e["out"].append(show(it(e)[e[i]], of, False))))
                elif w == 5 and of == VI:
                    z = self.fresh("z")
                    steps.append((f"for {z} in 0..{p}[{i}].len() {{ {p}[{i}][{z}] += {i} }}", lambda e: inner(e, e[i])))
                elif w == 6:
                    steps.append((f"{{\ndefer {{ {change} }}\nif {i} == 1 {{ continue }}\nprint({p}.len())\n}}", "defer"))
                else:
                    steps.append(self.stmt(d))
            return steps

        steps = self.scoped(make)
        copy = self.fresh() if r.random() < 0.5 else ""
        push = r.random() < 0.3 and t[0] != "["
        more = {VI: "7", VS: '"q"', VVI: "[7]"}.get(t)

        def f(e):
            if copy:
                e[copy] = dup(it(e))
            k = 0
            while k < n and k < len(it(e)):
                e[i] = k
                for _, g in steps:
                    if g == "defer":
                        if k != 1:
                            e["out"].append(str(len(it(e))))
                        turn(e, k, by)
                        if k == 1:
                            break
                    else:
                        g(e)
                    if k >= len(it(e)):
                        break
                k += 1
            if push:
                it(e).append({VI: 7, VS: "q", VVI: [7]}[t])
            if copy:
                e["out"].append(show(e[copy], t, False))

        guard = f"if {i} >= {p}.len() {{ break }}\n"
        body = "".join(guard + x + "\n" for x, _ in steps)
        if r.random() < 0.5:
            head = f"for {i} in 0..{n} {{\n{body}}}"
        else:
            j = self.fresh("j")
            head = f"let {j} = 0\nwhile {j} < {n} && {j} < {p}.len() {{\nlet {i} = {j}\n{j} += 1\n{body}}}"
        before = (f"let {copy} = {p}\n" if copy else "") + (f"defer {p}.push({more})\n" if push else "")
        after = f"\nprint({copy})" if copy else ""
        if push:
            # The copy is printed before the push; the order does not show.
            return "{\n" + before + head + after + "\n}", f
        return "if true {\n" + before + head + after + "\n}", f

    def s_map(self, d):
        v = self.pick(MV)
        if not v:
            return

        def make():
            k, x = self.fresh("k"), self.fresh("x")
            self.vars += [(k, S, False), (x, VI, False)]
            return k, x, *self.stmts(self.r.randrange(1, 3), d)

        k, x, s, fs = self.scoped(make)

        def f(e):
            for i, (a, b) in enumerate(dup(e[v[0]]).items()):
                e[k], e[x] = a, b
                fs(e)

        return f"for {k}, {x} in {v[0]} {{\nlet _ = {k}\nlet _ = {x}\n{s}}}", f

    def s_insert(self, d):
        v = self.pick(MV, True)
        if v:
            a, fa = self.expr(VI, d)
            k = self.r.choice(["a", "b", "c"])

            def f(e):
                y = fa(e)  # The value comes first, and may put another map in the variable.
                e[v[0]][k] = y

            return f'{v[0]}["{k}"] = {a}', f

    def s_early(self, d):
        """Out of the middle of `m[k] = … m.get(k) …`, past something that changes `m`."""
        v = self.pick(MV, True)
        if v:
            m, k = v[0], self.r.choice(["a", "b"])
            c, fc = self.cond(0)
            a, fa = self.expr(VI, d)
            way = self.r.choice(["break", "continue"])

            def remove(e):
                keys = list(e[m])
                if k in keys:  # The last one takes its place.
                    keys[keys.index(k)] = keys[-1]
                    e[m] = {x: e[m][x] for x in keys[:-1]}

            change, do = self.r.choice([(f"{m} = HashMap.new()", lambda e: e.__setitem__(m, {})), (f'{m}["{k}"] = [5]', lambda e: e[m].__setitem__(k, [5])), (f'let _ = {m}.remove("{k}")', remove)])

            def f(e):
                old = dup(e[m].get(k, [7]))
                if not fc(e):
                    fa(e)
                    e[m][k] = old
                do(e)
                e["out"].append(show(e[m].get(k, [8]), VI, False))

            return f'for _ in 0..1 {{\ndefer {{ print({m}.get("{k}") ?? [8]) }}\ndefer {{ {change} }}\n{m}["{k}"] = first({m}.get("{k}") ?? [7], {{\nif {c} {{ {way} }}\n{a} }})\n}}', f

    def s_iflet(self, d):
        u = self.r.choice([OS, OV, ON] + [OA] * self.arrays)
        a, fa = self.typed(u, d)

        def make():
            v = self.fresh("m")
            self.vars.append((v, u[7:-1], False))
            c = self.cond(d)
            return v, c, self.stmts(self.r.randrange(1, 3), d)

        v, (c, fc), (s, fs) = self.scoped(make)
        z, fz = self.scoped(lambda: self.stmts(1, d))

        def f(e):
            x = fa(e)
            if x is not None:
                e[v] = x[0]
                if fc(e):
                    return fs(e)
            fz(e)

        return f"if let .some({v}) = {a} && {c} {{\nlet _ = {v}\n{s}}} else {{\n{z}}}", f

    def s_if(self, d):
        c, fc = self.cond(d)
        s, fs = self.scoped(lambda: self.stmts(self.r.randrange(1, 3), d))
        return f"if {c} {{\n{s}}}", lambda e: fs(e) if fc(e) else None

    def s_grow(self, d):
        q = self.place(T, d)
        if q:
            a, fa = self.expr(S, d)

            def f(e):
                ix = q[2](e)
                y = fa(e)
                box, k = q[3](e, ix)
                box[k] = grow(box[k], y)

            return f"{q[0]}.grow({a})", f

    def s_closure(self, d):
        w = self.pick(S)
        if w:
            v = self.fresh("f")
            self.vars.append((v, F, False))

            def f(e):
                held = e[w[0]]
                e[v] = lambda x: (x + held)[:12]

            return f"let {v} = |x: str| cut(x + {w[0]})\nlet _ = {v}", f

    def s_defer(self, d):
        v = self.pick(S)
        if v:
            s, fs = self.scoped(lambda: self.stmts(1, d))

            def f(e):
                fs(e)
                e["out"].append("deferred " + e[v[0]])

            return f"{{\ndefer print(\"deferred \" + {v[0]})\n{s}}}", f

    def program(self, size):
        for t in self.data:
            for _ in range(min(size, 2)):
                v = self.fresh()
                self.vars.append((v, t, True))
        first = list(self.vars)
        head, set_up = [], []
        self.vars = []
        for v, t, _ in first:
            a, fa = self.expr(t, size - 1)
            head.append(f"let {v}: {t} = {a}")
            set_up.append((v, fa))
            self.vars.append((v, t, True))
        s, fs = self.stmts(4 * size, size)
        tail = "".join(f"print({v})\n" for v, _, _ in first)
        text = PRELUDE + "fn cut(s: str) -> str { s[0..min(12, s.len())] }\n\nfn main() !io !alloc {\n" + "\n".join(head) + "\n" + s + tail + "}\n"

        ty = self.r.choice(self.data)
        text += f'test "copy" (x: {ty}, y: {ty}) {{\n    let copy = x\n    assert_eq(swap_in(mut copy, y), x)\n    assert_eq(copy, y)\n}}\n'
        e = {"out": []}
        self.env = e
        return text, set_up, fs, first

    def model(self, set_up, fs, first):
        e = self.env
        try:
            for v, fa in set_up:
                e[v] = fa(e)
            fs(e)
        except Trap:
            return e["out"], True
        return e["out"] + [show(e[v], t, False) for v, t, _ in first], False


def one(seed, folder):
    g = Gen(seed)
    text, *rest = g.program(seed % 3 + 1)
    work.left = 300_000
    try:
        want, trap = g.model(*rest)
    except (TooBig, RecursionError):
        return None
    if sum(map(len, want)) > 1 << 20:
        return None
    path = pathlib.Path(folder) / f"fuzz{seed}.sq"
    path.write_text(text)
    env = dict(os.environ, SQUID_CACHE=os.environ.get("SQUID_CACHE", str(pathlib.Path(folder) / "cache")))
    # Keep the random temporary directory out of generated trap locations.
    env["SQUID_CACHE"] = os.path.abspath(env["SQUID_CACHE"])
    # Without the sanitizers memory comes from elsewhere (`SqPool` in squid.h): every second program runs both ways.
    for how in [[]] if os.environ.get("SQUID_NATIVE") == "only" else [["--sanitize"], []][: 1 + seed % 2]:
        cmd = [SQUIDC, "run", *how, *(["--target", TARGET] if TARGET else []), path.name]
        p = subprocess.run(cmd, cwd=path.parent, capture_output=True, text=True, env=env, timeout=300)
        got = p.stdout.splitlines()
        ok = got == want and (p.returncode == 134 and "index" in p.stderr if trap else p.returncode == 0)
        if not ok:
            break
    if ok and seed % 4 == 0 and not TARGET:
        p = subprocess.run([SQUIDC, "test", path.name], cwd=path.parent, capture_output=True, text=True, env=env, timeout=300)
        if p.returncode: return f"seed {seed}: {path}\n{p.stdout[-1500:]}{p.stderr[-1500:]}"
    if ok:
        path.unlink()
        for f in (pathlib.Path(folder) / "cache/build").glob(f"fuzz{seed}-*"):
            subprocess.run(["rm", "-rf", str(f)])
        return trap
    at = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
    return f"seed {seed}: {path}\n  line {at}: got {got[at:at + 1]}, wanted {want[at:at + 1]}{' and a trap' if trap else ''}; exit {p.returncode}\n  {p.stderr[:1500]}"


def main():
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 200
    start = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    folder = tempfile.mkdtemp(prefix="squid-fuzz-")
    bad = traps = skipped = 0
    worst = []
    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as ex:
        for r in ex.map(lambda s: one(s, folder), range(start, start + count)):
            if isinstance(r, str):
                bad += 1
                worst.append(r)
            traps += r is True
            skipped += r is None
    size = lambda r: pathlib.Path(r.split()[2]).stat().st_size
    print("\n".join(sorted(worst, key=size)[:4]))
    print(f"{count - bad} of {count} programs agree with the model ({traps} end in the trap that it foresees, {skipped} too long to run)")
    sys.exit(bad > 0)


if __name__ == "__main__": main()
