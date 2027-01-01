#!/usr/bin/env python3
"""Random programs about order: what runs, what does not, and when.

Every step leaves a trace. Early exits, `defer`, `?`, `??`, `&&`, `||`, `if`, `match` and blocks stand inside
other expressions wherever they may. Each program must print what the model here prints, and run clean
under the sanitizers.

    tests/flow.py [COUNT] [FIRST_SEED]
"""
import concurrent.futures as cf, os, pathlib, random, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
if os.path.dirname(SQUIDC): SQUIDC = os.path.abspath(SQUIDC)
TARGET = os.environ.get("SQUID_TARGET", "")
I, B, S, O, R, V, A = "i64", "bool", "str", "Option(i64)", "Result(i64, str)", "Vec(i64)", "[i64; 2]"

PRELUDE = """fn say(text: str) !io { print(text) }
fn seen<T: Show>(label: str, x: T) !io !alloc -> T {
    print("${label} ${x}")
    x
}
fn text<T: Show>(x: T) !alloc -> str { "${x}" }
fn two(a: [i64; 2]) -> [i64; 2] { a }
fn at(i: i64) -> i64 { i }
fn good(x: i64) -> Result(i64, str) { .ok(x) }
fn bad() -> Result(i64, str) { .err("e") }
struct Node { s: str, children: Vec(Node) }
fn grow(mut xs: Vec(str)) !alloc -> str {
    xs.push(text(xs.len()))
    xs[0] + "!"
}
fn replace(old: Vec(str), mut xs: Vec(str)) -> str {
    xs = []
    old[0]
}
fn deferred(x: str) !alloc -> str {
    let y = x + "!"
    defer { y = text(0) }
    return y
}
fn middle(a: str, n: i64, b: str) !alloc -> i64 { a.len() + n + b.len() }
fn attempt(x: str, n: Option(i64)) !alloc -> Option(i64) {
    .some(middle(x + "a", n?, x + "b"))
}
fn snapshot<T>(x: T) !alloc -> fn() -> T { || x }
fn ownership(n: i64) !io !alloc {
    let x = text(n)
    let xs = [x]
    xs[0] = grow(mut xs)
    xs.extend(xs)
    print(xs.len())
    print(replace(xs, mut xs))
    let a = Node { s: x, children: [] }
    a.children.push(a)
    a = Node { s: a.s + "!", children: a.children }
    print(a.children[0].s + a.s)
    let opt = Option.some(x + "!")
    match opt {
        .some(v) => {
            opt = .none
            print(v)
        }
        .none => say("-")
    }
    let nested = [Option.some([x + "!"])]
    let saved = snapshot(nested)
    match nested {
        [.some([s])] => {
            defer say(s)
            nested = []
        }
        _ => say("-")
    }
    print(saved() == [Option.some([x + "!"])])
    print(deferred(x))
    let fs: Vec(fn() -> i64) = []
    for i in 0..n { fs.push(|| fs.len()) }
    print(fs[n - 1]())
    print(attempt(x, if n % 2 == 0 { nothing() } else { Option.some(n) }))
    for i in 0..n {
        let outer = x + text(i)
        if true {
            let inner = [outer + "!"]
            defer say(inner[0])
            if i < n - 1 { continue }
            break
        }
    }
}
fn nothing() -> Option(i64) { .none }
"""


class Leave(Exception):
    def __init__(self, kind, value=None): self.kind, self.value = kind, value


class Trap(Exception): pass  # with the word that the program's own trap says


class Slow(Exception): pass


def show(v, inner=False):
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, str): return f'"{v}"' if inner else v
    if isinstance(v, list): return "[" + ", ".join(show(x, True) for x in v) + "]"
    if isinstance(v, tuple): return "." + v[0] + (f"({show(v[1], True)})" if len(v) > 1 else "")
    return str(v)


class Gen:
    """Makes text and, beside it, a function that does the same: (text, run(env))."""

    def __init__(self, seed):
        self.r = random.Random(seed)
        self.n = 0
        self.fns = []
        self.out = []
        self.steps = 0

    def name(self):
        self.n += 1
        return f"_v{self.n}"

    def label(self):
        self.n += 1
        return f"t{self.n}"

    def step(self):
        self.steps += 1
        if self.steps > 20000: raise Slow

    # ---- expressions

    def expr(self, t, scope, depth, ctx):
        r = self.r
        if depth <= 0 or r.random() < 0.15: return self.leaf(t, scope)
        kinds = ["leaf", "seen", "if", "match", "block", "call", "coalesce", "own", "own", "own"]
        if ctx["ret"] in (O, R) and t == I and not ctx["defer"]: kinds += ["try", "try"]
        kind = r.choice(kinds)
        sub = lambda t2, d=1: self.expr(t2, scope, depth - d, ctx)
        if kind == "seen":
            (a, fa), l = sub(t), self.label()
            def run(env, fa=fa, l=l):
                v = fa(env)
                self.out.append(f"{l} {show(v)}")
                return v
            return f'seen("{l}", {a})', run
        if kind == "if":
            c, fc = sub(B)
            a, fa, ea = self.block(t, scope, depth - 1, ctx, True)
            b, fb, _ = self.block(t, scope, depth - 1, ctx, not ea)
            return f"if {c} {a} else {b}", lambda env: fa(env) if fc(env) else fb(env)
        if kind == "match":
            return self.match(t, scope, depth, ctx, False)
        if kind == "block":
            a, fa, _ = self.block(t, scope, depth - 1, ctx, False)
            return f"if true {a} else {a}", fa
        if kind == "call":
            fits = [f for f in self.fns if f[2] == t]
            if fits:
                name, params, _, call = r.choice(fits)
                args = [sub(p) for p in params]
                return f"{name}({', '.join(a for a, _ in args)})", lambda env: call([f(env) for _, f in args])
        if kind == "coalesce" and t == I:
            (a, fa), (b, fb) = sub(r.choice([O, R])), sub(I)
            def run(env):
                v = fa(env)
                return v[1] if v[0] in ("some", "ok") else fb(env)
            return f"({a} ?? {b})", run
        if kind == "try":
            a, fa = sub(ctx["ret"])
            def run(env):
                v = fa(env)
                if v[0] in ("none", "err"): raise Leave("return", v)
                return v[1]
            return f"{self.tight(a)}?", run
        return self.own(t, sub)

    def near(self, a, fa):
        """An index into an array of two, mostly a good one."""
        if self.r.random() < 0.2: return f"at({a})", fa
        return f"at({a} % 2)", lambda env: (lambda x: abs(x) % 2 * (1 if x >= 0 else -1))(fa(env))

    def tight(self, a): return a if a[0] in "_s" and " " not in a.split("(")[0] else f"({a})"

    def own(self, t, sub):
        r = self.r
        if t == I:
            op = r.choice(["+", "-", "*", "%", "index", "index", "len"])
            if op == "index":
                t2 = r.choice([V, A])
                (a, fa), (b, fb) = sub(t2), sub(I)
                # The compiler refuses a number that is too large for an array.
                if t2 == A: b, fb = self.near(b, fb)
                def run(env):
                    xs, i = fa(env), fb(env)
                    if not 0 <= i < len(xs): raise Trap("index")
                    return xs[i]
                return f"{self.tight(a)}[{b}]", run
            if op == "len":
                a, fa = sub(r.choice([V, S, A]))
                return f"{self.tight(a)}.len()", lambda env: len(fa(env))
            (a, fa), (b, fb) = sub(I), sub(I)
            if op == "%":
                def run(env):
                    x, y = fa(env), fb(env)
                    if y == 0: raise Trap("division")
                    return abs(x) % abs(y) * (1 if x >= 0 else -1)
                return f"({a} % {b})", run
            # Kept small, so that nothing overflows.
            f = {"+": lambda x, y: x + y, "-": lambda x, y: x - y, "*": lambda x, y: x * y}[op]
            def run(env):
                x = f(fa(env), fb(env))
                return abs(x) % 11 * (1 if x >= 0 else -1)
            return f"(({a} {op} {b}) % 11)", run
        if t == B:
            op = r.choice(["&&", "||", "&&", "||", "!", "<", "==", "s=="])
            if op == "!":
                a, fa = sub(B)
                return f"!({a})", lambda env: not fa(env)
            if op in ("&&", "||"):
                (a, fa), (b, fb) = sub(B), sub(B)
                return f"({a} {op} {b})", (lambda env: fa(env) and fb(env)) if op == "&&" else (lambda env: fa(env) or fb(env))
            t2 = S if op == "s==" else I if op == "<" else r.choice([I, O, V, B, A])
            (a, fa), (b, fb) = sub(t2), sub(t2)
            if op == "<": return f"({a} < {b})", lambda env: fa(env) < fb(env)
            return f"({a} == {b})", lambda env: fa(env) == fb(env)
        if t == S:
            t2 = r.choice([I, S, O, B, V, A])
            (a, fa), (b, fb) = sub(S), sub(t2)
            if r.random() < 0.5 and t2 == S:
                return f"({a} + {b})", lambda env: fa(env) + fb(env)
            # Text in quotes stays on one line.
            code = f'({a} + ":" + text({b}))' if "\n" in a + b else f'"${{{a}}}:${{{b}}}"'
            return code, lambda env: f"{fa(env)}:{show(fb(env))}"
        if t == V:
            xs = [sub(I) for _ in range(r.randint(1, 3))]
            return "[" + ", ".join(a for a, _ in xs) + "]", lambda env: [f(env) for _, f in xs]
        if t == A:
            if r.random() < 0.3:
                a, fa = sub(I)
                return f"two([{a}; 2])", lambda env: [fa(env)] * 2
            (a, fa), (b, fb) = sub(I), sub(I)
            return f"two([{a}, {b}])", lambda env: [fa(env), fb(env)]
        a, fa = sub(I)
        tag = "some" if t == O else "ok"
        return f"{'Option.some' if t == O else 'good'}({a})", lambda env: (tag, fa(env))

    def leaf(self, t, scope):
        r = self.r
        mine = [v for v, t2 in scope if t2 == t]
        if mine and r.random() < 0.7:
            v = r.choice(mine)
            return v, lambda env: env[v]
        if t == I:
            n = r.randint(0, 5)
            return str(n), lambda env: n
        if t == B:
            b = r.random() < 0.5
            return show(b), lambda env: b
        if t == S:
            s = r.choice(["", "a", "bc"])
            return f'"{s}"', lambda env: s
        if t == V:
            xs = [r.randint(0, 5) for _ in range(r.randint(1, 3))]
            return show(xs), lambda env: list(xs)
        if t == A:
            xs = [r.randint(0, 5) for _ in range(2)]
            return f"two({show(xs)})", lambda env: list(xs)
        if t == O:
            if r.random() < 0.5: return "nothing()", lambda env: ("none",)
            n = r.randint(0, 5)
            return f"Option.some({n})", lambda env: ("some", n)
        if r.random() < 0.5: return "bad()", lambda env: ("err", "e")
        n = r.randint(0, 5)
        return f"good({n})", lambda env: ("ok", n)

    def match(self, t, scope, depth, ctx, statement):
        """Over a number, an Option or a Result. The arms are blocks; in a statement they give nothing."""
        r = self.r
        on = r.choice([I, O, R])
        c, fc = self.expr(on, scope, depth - 1, ctx)
        v = self.name()
        if on == I:
            keys = r.sample(range(6), r.randint(1, 3))
            pats = [(str(k), None, lambda x, k=k: x == k) for k in keys] + [("_", None, lambda x: True)]
            if r.random() < 0.5: pats[-1] = (v, I, lambda x: True)
        elif on == O: pats = [(f".some({v})", I, lambda x: x[0] == "some"), (".none", None, lambda x: True)]
        else: pats = [(f".err({v})", S, lambda x: x[0] == "err"), (f".ok({v})", I, lambda x: True)]
        arms, may = [], True
        ends = True
        for i, (p, bound, test) in enumerate(pats):
            inner = scope + [(v, bound)] if bound else scope
            guard, fg = "", None
            if i < len(pats) - 1 and on == I and r.random() < 0.3:
                g, fg = self.expr(B, inner, 1, ctx)
                guard = f" if {g}"
            last = i == len(pats) - 1
            b, fb, e = self.block(t, inner, depth - 1, ctx, not last or not ends)
            ends = ends and e
            arms.append((p + guard, test, fg, b, fb, bound))
        text = f"match {c} {{\n" + "\n".join(f"{p} => {b}" for p, _, _, b, _, _ in arms) + "\n}"
        def run(env):
            x = fc(env)
            for _, test, fg, _, fb, bound in arms:
                if not test(x): continue
                if bound: env[v] = x if on == I else x[1]
                if fg and not fg(env): continue
                return fb(env)
        if statement: return text, run, ends
        return text, run

    # ---- statements

    def block(self, t, scope, depth, ctx, may_end):
        """A block that gives a `t` (None: nothing). The third result: it never reaches its end."""
        r = self.r
        scope = list(scope)
        lines, runs = [], []
        ends = False
        for _ in range(r.choice([0, 0, 1, 2] if depth > 0 else [0])):
            text, run, ends = self.statement(scope, depth, ctx, may_end)
            lines.append(text)
            runs.append(run)
            if ends: break
        value = None
        if t and not ends:
            a, value = self.expr(t, scope, depth - 1, ctx)
            lines.append(a)
        elif not t and not lines: lines.append('say("-")'); runs.append(lambda env: self.out.append("-"))
        def go(env):
            deferred = []
            env["defer"] = (deferred, env.get("defer"))
            try:
                for run in runs:
                    self.step()
                    run(env)
                v = value(env) if value else None
            except Leave:
                env["defer"] = env["defer"][1]
                for d in reversed(deferred): d(env)
                raise
            env["defer"] = env["defer"][1]
            for d in reversed(deferred): d(env)
            return v
        return "{\n" + "\n".join(lines) + "\n}", go, ends

    def statement(self, scope, depth, ctx, may_end):
        r = self.r
        kinds = ["let", "let", "assign", "say", "if", "while", "for", "each", "match", "iflet", "letelse", "push", "put"]
        if not ctx["defer"]: kinds += ["defer"]
        if may_end and not ctx["defer"]: kinds += ["return"] + (["break", "continue"] * 2 if ctx["loop"] else [])
        kind = r.choice(kinds)
        ex = lambda t, s=scope, d=1: self.expr(t, s, depth - d, ctx)
        if kind == "assign":
            mine = [(v, t) for v, t in scope if v in ctx["lets"]]
            if mine:
                v, t = r.choice(mine)
                a, fa = ex(t)
                if t == S and r.random() < 0.5:
                    def run(env):
                        x = fa(env)
                        env[v] = env[v] + x
                    return f"if {v}.len() < 40 {{\n{v} += {a}\n}}", (lambda env: run(env) if len(env[v]) < 40 else None), False
                def run(env): env[v] = fa(env)
                return f"{v} = {a}", run, False
        if kind == "push":
            mine = [v for v, t in scope if v in ctx["lets"] and t == V]
            if mine:
                v = r.choice(mine)
                a, fa = ex(I)
                def run(env):
                    x = fa(env)
                    if len(env[v]) < 6: env[v] = env[v] + [x]
                w = self.name()
                return f"let {w} = {a}\nif {v}.len() < 6 {{ {v}.push({w}) }}", run, False
        if kind == "put":
            mine = [v for v, t in scope if v in ctx["lets"] and t == A]
            v, start = r.choice(mine) if mine else self.name(), None
            if not mine:
                c, start = ex(A)
                scope.append((v, A))
                ctx["lets"].add(v)
            (a, fa), (b, fb), more = self.near(*ex(I)), ex(I), r.random() < 0.5
            def run(env):
                if start: env[v] = start(env)
                i, x = fa(env), fb(env)
                if not 0 <= i < 2: raise Trap("index")
                env[v] = [(y + x if more else x) if k == i else y for k, y in enumerate(env[v])]
                self.out.append(show(env[v]))
            return (f"let {v}: {A} = {c}\n" if start else "") + f"{v}[{a}] {'+=' if more else '='} {b}\nsay(\"${{{v}}}\")", run, False
        if kind == "if":
            c, fc = ex(B)
            a, fa, ea = self.block(None, scope, depth - 1, ctx, True)
            if r.random() < 0.5: return f"if {c} {a}", lambda env: fa(env) if fc(env) else None, False
            b, fb, eb = self.block(None, scope, depth - 1, ctx, may_end or not ea)
            return f"if {c} {a} else {b}", (lambda env: fa(env) if fc(env) else fb(env)), ea and eb
        if kind == "iflet":
            v = self.name()
            (c, fc), (g, fg) = ex(O), self.expr(B, scope + [(v, I)], depth - 1, ctx)
            a, fa, _ = self.block(None, scope + [(v, I)], depth - 1, ctx, True)
            b, fb, _ = self.block(None, scope, depth - 1, ctx, False)
            def run(env):
                x = fc(env)
                if x[0] == "some":
                    env[v] = x[1]
                    if fg(env): return fa(env)
                fb(env)
            return f"if let .some({v}) = {self.tight(c)} && {g} {a} else {b}", run, False
        if kind == "letelse" and not ctx["defer"]:
            v = self.name()
            c, fc = ex(O)
            leave, fl = self.leave(scope, depth, ctx)
            def run(env):
                x = fc(env)
                if x[0] == "none": fl(env)
                env[v] = x[1]
            scope.append((v, I))
            return f"let .some({v}) = {c} else {{ {leave} }}", run, False
        if kind in ("while", "for", "each") and depth > 0:
            inner = dict(ctx, loop=True)
            k = self.name()
            a, fa, _ = self.block(None, scope + [(k, I)], depth - 1, inner, True)
            def loop(env, items):
                for x in items:
                    self.step()
                    env[k] = x
                    try: fa(env)
                    except Leave as l:
                        if l.kind == "break": break
                        if l.kind == "return": raise
            if kind == "for":
                n = r.randint(0, 3)
                b, fb = ex(I)
                return f"for {k} in {n}..{b} invariant {k} >= {n} {a}", (lambda env: loop(env, range(n, fb(env)))), False
            if kind == "each":
                b, fb = ex(r.choice([V, A]))
                return f"for {k} in {b} {a}", (lambda env: loop(env, list(fb(env)))), False
            # The count is stepped in the condition, so that `continue` cannot skip it.
            n = r.randint(1, 3)
            c, fc = self.expr(B, scope + [(k, I)], depth - 1, inner)
            def run(env):
                env[k] = 0
                while True:
                    self.step()
                    try:
                        env[k] += 1
                        if not (env[k] <= n and fc(env)): break
                        fa(env)
                    except Leave as l:
                        if l.kind == "break": break
                        if l.kind == "return": raise
            return f"let {k} = 0\nwhile {{\n{k} += 1\n{k} <= {n} && {c}\n}} {a}", run, False
        if kind == "match" and depth > 0:
            text, run, ends = self.match(None, scope, depth, ctx if may_end else dict(ctx), True) if may_end else (None, None, None)
            if text: return text, run, ends
        if kind == "defer":
            a, fa = self.expr(S, scope, 1, dict(ctx, defer=True, loop=False))
            def run(env): env["defer"][0].append(lambda e: self.out.append("defer " + fa(e)))
            return f'defer say("defer " + {a})', run, False
        if kind in ("return", "break", "continue"):
            text, run = self.leave(scope, depth, ctx, kind)
            return text, run, True
        if kind == "say":
            a, fa = ex(S)
            return f"say({a})", (lambda env: self.out.append(fa(env))), False
        t = r.choice([I, B, S, O, R, V, A])
        v = self.name()
        a, fa = ex(t)
        def run(env): env[v] = fa(env)
        scope.append((v, t))
        ctx["lets"].add(v)
        return f"let {v}: {t} = {a}", run, False

    def leave(self, scope, depth, ctx, kind=None):
        kind = kind or self.r.choice(["return"] + (["break", "continue"] if ctx["loop"] else []))
        if kind != "return":
            def run(env): raise Leave(kind)
            return kind, run
        a, fa = self.expr(ctx["ret"], scope, depth - 1, ctx)
        def run(env): raise Leave("return", fa(env))
        return f"return {a}", run

    def function(self, i):
        r = self.r
        params = [r.choice([I, B, S, O, V, A]) for _ in range(r.randint(0, 3))]
        names = [self.name() for _ in params]
        ret = r.choice([I, B, S, O, R, V, O, R, A])
        ctx = {"ret": ret, "loop": False, "defer": False, "lets": set()}
        text, run, _ = self.block(ret, list(zip(names, params)), 4, ctx, False)
        def call(args):
            self.step()
            env = dict(zip(names, args))
            try: return run(env)
            except Leave as l: return l.value
        self.fns.append((f"f{i}", params, ret, call))
        post = f" ensures old({names[0]}) == {names[0]}" if names else ""
        return f"fn f{i}({', '.join(f'{n}: {t}' for n, t in zip(names, params))}) !io !alloc -> {ret}{post} {text}\n"

    def program(self):
        text = PRELUDE + "".join(self.function(i) for i in range(5))
        lines = []
        for name, params, _, call in self.fns:
            for _ in range(3):
                args = [self.leaf(p, []) for p in params]
                lines.append((f'print("{name} ${{{name}({", ".join(a for a, _ in args)})}}")', name, call, [f({}) for _, f in args]))
        n = self.r.randint(1, 12)
        x = str(n)
        self.out.extend(["4", x + "!", x + x + "!", x + "!", x + "!", "true", x + "!", str(n - 1),
                         ".none" if n % 2 == 0 else f".some({2 * (len(x) + 1) + n})"])
        self.out.extend(f"{x}{i}!" for i in range(n))
        text += "fn main() !io !alloc {\nownership(" + x + ")\n" + "\n".join(l[0] for l in lines) + "\n}\n"
        ty = self.r.choice([I, B, S, O, R, V, A])
        text += f'test "short circuit" (xs: Vec({ty}), i: i64) requires i >= 0 {{ assert(i >= xs.len() || xs[i] == xs[i]) }}\n'
        code, self.trap = 0, ""
        try:
            for _, name, call, args in lines: self.out.append(f"{name} {show(call(args))}")
        except Trap as t: code, self.trap = 134, t.args[0]
        return text, "".join(l + "\n" for l in self.out), code


def one(seed, tmp):
    g = Gen(seed)
    try: text, want, code = g.program()
    except (Slow, RecursionError): return seed, "slow", ""
    if len(want) > 200000: return seed, "slow", ""
    f = pathlib.Path(tmp) / f"flow{seed}.sq"
    f.write_text(text)
    env = dict(os.environ, SQUID_CACHE=os.environ.get("SQUID_CACHE", str(pathlib.Path(tmp) / "cache")), SQUID_CFLAGS="-O0")
    if env.get("SQUID_NATIVE") == "only": del env["SQUID_CFLAGS"]
    # Keep the random temporary directory out of generated trap locations.
    env["SQUID_CACHE"] = os.path.abspath(env["SQUID_CACHE"])
    # Without the sanitizers memory comes from elsewhere (`SqPool` in squid.h): every second program runs both ways.
    for how in [[]] if os.environ.get("SQUID_NATIVE") == "only" else [["--sanitize"], []][: 1 + seed % 2]:
        cmd = [SQUIDC, "run", *how, *(["--target", TARGET] if TARGET else []), f.name]
        try: p = subprocess.run(cmd, cwd=f.parent, capture_output=True, text=True, timeout=120, env=env, errors="replace")
        except subprocess.TimeoutExpired: return seed, "FAIL", "it hangs"
        if p.returncode != code or p.stdout != want: break
    else:
        if seed % 4 or TARGET: return seed, "trap" if code else "ok", ""
        p = subprocess.run([SQUIDC, "test", f.name], cwd=f.parent, capture_output=True, text=True, timeout=120, env=env, errors="replace")
        return (seed, "FAIL", p.stdout[-1500:] + p.stderr[-1500:]) if p.returncode else (seed, "trap" if code else "ok", "")
    got, wanted = p.stdout.splitlines(), want.splitlines()
    at = next((i for i, (a, b) in enumerate(zip(got, wanted)) if a != b), min(len(got), len(wanted)))
    return seed, "FAIL", f"exit {p.returncode}, wanted {code}; line {at + 1}: {got[at:at + 1]} instead of {wanted[at:at + 1]}\n{p.stderr[:1500]}"


if __name__ == "__main__":
    count, first = int((sys.argv[1:] or [200])[0]), int((sys.argv[2:] or [1])[0])
    with tempfile.TemporaryDirectory() as tmp, cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as pool:
        done = list(pool.map(lambda s: one(s, tmp), range(first, first + count)))
        bad = [d for d in done if d[1] == "FAIL"]
        for seed, _, why in bad[:4]:
            keep = pathlib.Path(tempfile.gettempdir()) / f"flow{seed}.sq"
            keep.write_text((pathlib.Path(tmp) / f"flow{seed}.sq").read_text())
            print(f"seed {seed} ({keep}): {why}")
    kinds = [d[1] for d in done]
    print(f"{count - len(bad) - kinds.count('slow')} of {count} programs agree with the model ({kinds.count('trap')} end in the trap that it foresees, {kinds.count('slow')} too long to run)")
    sys.exit(bool(bad))
