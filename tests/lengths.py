#!/usr/bin/env python3
"""Constants that are lengths of arrays. The compiler works those out before it checks anything, with rules of its own
for types and overflow. A random expression has to give what the model here gives, which is also what a function with
the same expression returns, or no length where the program would stop. The function does stop there.

    tests/lengths.py [COUNT] [FIRST_SEED]
"""
import json, os, pathlib, random, re, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.path.abspath(os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc")))
# Bits for the number itself, and whether there is one for the sign.
TYPES = {f"{s}{b}": (b - (s == "i"), s == "i") for s in "iu" for b in (8, 16, 32, 64)}
EACH = 60


class Stop(Exception): pass


def fits(v, t):
    n, signed = TYPES[t]
    if not (-(1 << n) if signed else 0) <= v < 1 << n: raise Stop
    return v


def work_out(op, x, y, t):
    n, signed = TYPES[t]
    if op in "/%":
        if y == 0: raise Stop
        q = abs(x) // abs(y) * (1 if (x < 0) == (y < 0) else -1)
        return fits(q, t) if op == "/" else x - q * y
    if op in ("<<", ">>"):
        if not 0 <= y < n + signed: raise Stop
        return x >> y if op == ">>" else fits(x << y, t) if signed else (x << y) % (1 << n)
    return fits({"+": x + y, "-": x - y, "*": x * y, "&": x & y, "|": x | y, "^": x ^ y}[op], t)


class Gen:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.known = []  # (name, type, value, whether it is large)
        self.large = False  # Something in the expression needs more than an i64, and then there may be no length.

    def expr(self, t, depth):
        """Text, value (None: the program stops), and whether a name in it says the type."""
        r = self.r
        n, signed = TYPES[t]
        named = [k for k in self.known if k[1] == t]
        if named and r.random() < 0.4: return self.name(r.choice(named))
        if depth == 0 or r.random() < 0.2:
            v = r.choice([0, 1, 2, 3, 7, r.randrange(1 << n), (1 << n) - 1, r.randrange(256) % (1 << n)])
            self.large |= v >= 1 << 63
            if signed and r.random() < 0.3: v = -v
            return str(v), v, False
        if signed and r.random() < 0.1:
            a, x, says = self.expr(t, depth - 1)
            return f"-({a})", self.attempt(lambda: fits(-x, t), x), says
        op = r.choice(["+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", "+", "-"])
        a, x, says = self.expr(t, depth - 1)
        shift = op in ("<<", ">>")
        # How far may be of another type if it has a name.
        if shift and self.known and r.random() < 0.5: b, y, _ = self.name(r.choice(self.known))
        elif shift and r.random() < 0.7: y = r.randrange(n + 2); b = str(y)
        else:
            b, y, also = self.expr(t, depth - 1)
            says = says or also and not shift
        if op == "<<" and None not in (x, y) and 0 <= y < 64: self.large |= n > 62 and (y == 63 or abs(x << y) >= 1 << 63)
        return f"({a} {op} {b})", self.attempt(lambda: work_out(op, x, y, t), x, y), says

    def name(self, k):
        self.large |= k[3]
        return k[0], k[2], True

    def attempt(self, f, *xs):
        if None in xs: return None
        try: v = f()
        except Stop: return None
        self.large |= v >= 1 << 63
        return v


def squidc(*args):
    p = subprocess.run([SQUIDC, *args], capture_output=True, text=True, timeout=300)
    return p.returncode, p.stdout, p.stderr


def one(seed, tmp):
    g = Gen(seed)
    constants, functions, prints, others, stops, no_length, large = [], [], [], [], [], [], []
    for i in range(EACH):
        t = g.r.choice(list(TYPES))
        g.large = False
        text, v, says = g.expr(t, 3)
        line = f"const C{i}{'' if says and g.r.random() < 0.5 else f': {t}'} = {text}"
        if v is not None:
            constants.append(line)
            g.known.append((f"C{i}", t, v, g.large))
            functions.append(f"fn g{i}() -> {t} {{ {text} }}")
            prints.append((f"C{i}", f"${{C{i}}} ${{g{i}()}}", v))
            if g.large and 0 <= v <= 65536: large.append(f"C{i}")
        else:
            others.append(line)
            stops.append(f"fn h{i}() -> {t} {{ {text} }}")
        if v is None or not g.large and not 0 <= v <= 65536: no_length.append((f"C{i}", v))
    path = pathlib.Path(tmp) / f"lengths{seed}.sq"
    # The compiler may say that it cannot work these out. If it does not, it has to be right.
    path.write_text("\n".join(constants) + "\n\nfn main() {\n" + "\n".join(f"    let _ = [true; {name}]" for name in large) + "\n}\n")
    code, out, err = squidc("check", "--json", str(path))
    refused = set(re.findall(r"`(C\d+)` cannot be a length", out))
    if len(refused) != len(out.splitlines()): return f"seed {seed}: {out[:600]}"
    lines = [f'print("{shown}{f" ${{[true; {name}].len()}}" if 0 <= v <= 65536 and name not in refused else ""}")' for name, shown, v in prints]
    want = [f"{v} {v}" + (f" {v}" if ".len()" in line else "") for line, (_, _, v) in zip(lines, prints)]
    path.write_text("\n".join(constants + functions) + "\n\nfn main() !io !alloc {\n" + "\n".join(lines) + "\n}\n")
    code, out, err = squidc("run", str(path))
    got = out.splitlines()
    if code or got != want:
        at = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
        return f"seed {seed}: exit {code}, {got[at:at + 1]} instead of {want[at:at + 1]}: {lines[at:at + 1]}\n{err[:600]}"
    cases = "\n".join(f'"{i}" => print(h{re.match("fn h([0-9]+)", s)[1]}())' for i, s in enumerate(stops))
    path.write_text('import "std/env"\n\n' + "\n".join(constants + stops) + f"\n\nfn main() !io !env !alloc {{\nmatch env.args()[0] {{\n{cases}\n_ => {{}}\n}}\n}}\n")
    code, out, err = squidc("build", str(path), "-o", str(path.with_suffix("")))
    if code: return f"seed {seed}: {err[:600]}{out[:600]}"
    for i, s in enumerate(stops):
        p = subprocess.run([path.with_suffix(""), str(i)], capture_output=True, text=True, timeout=60)
        if p.returncode != 134 or p.stdout: return f"seed {seed}: exit {p.returncode}, {p.stdout!r} from {s}"
    path.write_text("\n".join(constants + others) + "\n\nfn main() {\n" + "\n".join(f"    let _ = [true; {name}]" for name, _ in no_length) + "\n}\n")
    code, out, err = squidc("check", "--json", str(path))
    got = [json.loads(line)["message"] for line in out.splitlines()]
    want = [f"`{name}` cannot be a length" if v is None else f"an array has 0 to 65536 elements, not {v};" for name, v in no_length]
    lacks = [w for w in want if not any(m.startswith(w) for m in got)] + [m for m in got if not any(m.startswith(w) for w in want)]
    return f"seed {seed}: {path.read_text()}\n{lacks}" if lacks or len(got) != len(want) else None


def main():
    count, first = int((sys.argv[1:] or [20])[0]), int((sys.argv[2:] or [1])[0])
    with tempfile.TemporaryDirectory() as tmp:
        bad = [why for why in (one(seed, tmp) for seed in range(first, first + count)) if why]
    print("\n".join(bad[:3]))
    print(f"{count - len(bad)} of {count} programs with {EACH} constants each agree with the model")
    sys.exit(bool(bad))


main()
