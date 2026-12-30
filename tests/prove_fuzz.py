#!/usr/bin/env python3
"""Looks for a wrong "proved".

Makes random functions full of indexes, slices, sums, loops and contracts, asks `squidc prove` about them, and
runs each with many inputs. A check that was called proved must never fail, and every failure must be a check
that `prove` has listed.

    tests/prove_fuzz.py [PROGRAMS] [FIRST_SEED]
"""
import collections, concurrent.futures as cf, json, os, pathlib, random, re, subprocess, sys, tempfile
from prover import prover

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = prover()
if os.path.dirname(SQUIDC): SQUIDC = os.path.abspath(SQUIDC)
I, U, B, S, V, O, P, W, M, E = "i64", "u8", "bool", "str", "Vec(i64)", "Option(i64)", "Pair", "Vec(Vec(i64))", "HashMap(i64, i64)", "Shape"
FUNCTIONS, INPUTS = 12, 60

PRELUDE = """extern fn fork() !ffi -> i32 from "c"
extern fn waitpid(pid: i32, status: i64, options: i32) !ffi -> i32 from "c"
extern fn ualarm(micros: u32, again: u32) !ffi -> u32 from "c"

enum Shape {
    dot
    line(i64)
    box(i64, Vec(i64))
}

struct Pair { a: i64, b: i64, xs: Vec(i64), s: str }

const TEN = 10
const TABLE = [3, 1, 2, 0, 5]

fn dice(k: i64, n: i64) -> i64 { (k * 7919 + n * 104729 + 13) % 1000003 }
fn an_i64(k: i64) -> i64 {
    let all = [0, 1, 2, 3, 4, 5, -1, -2, 7, 0, 1, 2, 3, 1, 2, 9223372036854775807, 9223372036854775806, -9223372036854775807 - 1, -9223372036854775807, 4611686018427387904, 255, 97]
    all[k % all.len()]
}
fn a_u8(k: i64) -> u8 {
    let all: Vec(u8) = [0, 1, 2, 97, 98, 127, 128, 254, 255, 32]
    all[k % all.len()]
}
fn a_bool(k: i64) -> bool { k % 2 == 0 }
fn a_str(k: i64) !alloc -> str {
    let all = ["", "a", "ab", "abc", "é", "aé", "éa", "日", "a日b", "aa", "ba", " a ", "a,b", "aba", "😀"]
    all[k % all.len()]
}
fn a_vec(k: i64) !alloc -> Vec(i64) {
    let out: Vec(i64) = []
    for i in 0..(k / 3) % 5 { out.push(an_i64(dice(k, i))) }
    out
}
fn a_option(k: i64) -> Option(i64) { if k % 3 == 0 { .none } else { .some(an_i64(k / 3)) } }
fn a_pair(k: i64) !alloc -> Pair { Pair { a: an_i64(dice(k, 1)), b: an_i64(dice(k, 2)), xs: a_vec(dice(k, 3)), s: a_str(dice(k, 4)) } }
fn a_grid(k: i64) !alloc -> Vec(Vec(i64)) {
    let out: Vec(Vec(i64)) = []
    for i in 0..(k / 5) % 4 { out.push(a_vec(dice(k, i + 9))) }
    out
}
fn a_map(k: i64) !alloc -> HashMap(i64, i64) {
    let out: HashMap(i64, i64) = HashMap.new()
    for i in 0..(k / 3) % 4 { out[an_i64(dice(k, i))] = an_i64(dice(k, i + 7)) }
    out
}
fn a_shape(k: i64) !alloc -> Shape { if k % 3 == 0 { .dot } else if k % 3 == 1 { .line(an_i64(k / 3)) } else { .box(an_i64(k / 3), a_vec(dice(k, 2))) } }

fn half(n: i64) -> i64 { n / 2 }
fn last(xs: Vec(i64)) -> i64 { xs.len() - 1 }
fn grow(mut xs: Vec(i64), x: i64) !alloc { xs.push(x) }
fn shrink(mut xs: Vec(i64)) !alloc -> i64 { xs.pop() ?? 0 }
fn clamp(x: i64, n: i64) -> i64 { if x < 0 { 0 } else if x > n { n } else { x } }
fn bump(mut p: Pair) { if p.a < 100 { p.a += 1 } }
fn either(c: bool, x: i64, y: i64) -> i64 {
    if c { return x }
    y
}
"""
MAKE = {I: "an_i64", U: "a_u8", B: "a_bool", S: "a_str", V: "a_vec", O: "a_option", P: "a_pair", W: "a_grid", M: "a_map", E: "a_shape"}


class Gen:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.n = 0
        self.lines = []
        self.contracts = []

    def name(self, stem="v"):
        self.n += 1
        return f"_{stem}{self.n}"

    def one(self, *xs): return self.r.choice(xs)

    def of(self, scope, ty, mut=False):
        """Something of this type that has a name, and may be written to if `mut`."""
        out = []
        for n, t, m in scope:
            if mut and not m: continue
            if t == ty: out += [n, n]
            if t == P: out += {I: [n + ".a", n + ".b"], V: [n + ".xs"], S: [n + ".s"]}.get(ty, [])
        return self.r.choice(out) if out else None

    # ---- expressions

    def expr(self, ty, scope, d=2):
        r = self.r
        if ty == I: return self.int(scope, d)
        if ty == B: return self.cond(scope, d)
        have = self.of(scope, ty)
        if have and (d <= 0 or r.random() < 0.6): return have
        if ty == V:
            xs = self.of(scope, V)
            if xs and r.random() < 0.7:
                return self.one(f"{xs}[{self.int(scope, d - 1)}..{self.int(scope, d - 1)}]", f"{xs}[{self.int(scope, d - 1)}..]", f"{xs}[..{self.int(scope, d - 1)}]",
                                f"{xs}.map(|x| if x < 9 {{ x }} else {{ 1 }})", f"{xs}.filter(|x| x > 1)", f"Vec.filled(clamp({self.int(scope, 0)}, 5), {self.lit()})")
            return "[" + ", ".join(self.int(scope, 0) for _ in range(r.randint(1, 3))) + "]"
        if ty == S:
            s = self.of(scope, S)
            if s and r.random() < 0.75:
                return self.one(f"{s}[{self.int(scope, d - 1)}..{self.int(scope, d - 1)}]", f"{s}[{self.int(scope, d - 1)}..]", f"{s}[..{self.int(scope, d - 1)}]", f"{s}.trim()",
                                f"{s} + {self.one(s, chr(34) + 'a' + chr(34))}", f'({s}.strip_prefix("a") ?? {s})')
            return self.one('""', '"a"', '"aé"', '"a,b"', '"日"')
        if ty == O:
            xs, s = self.of(scope, V), self.of(scope, S)
            some = [f"Option.some({self.int(scope, d - 1)})"]
            if xs: some += [f"{xs}.get({self.int(scope, d - 1)})", f"{xs}.position(|x| x > 1)", f"{xs}.index_of({self.int(scope, 0)})", f"{xs}.last()"]
            if s: some += [f'{s}.find("a")', f'{s}.find_from("a", {self.int(scope, 0)})', f'{s}.find_last("é")', f"{s}.to_i64()"]
            return self.one(*some)
        if ty == U:
            s = self.of(scope, S)
            some = [str(r.choice([0, 1, 97, 200, 255]))]
            if s: some += [f"{s}.byte({self.int(scope, d - 1)})"] * 2
            if have: some += [f"{have} {self.one('+', '-', '/', '%', '&', '|', '^')} {self.one('1', '2', have, '100')}"]
            return self.one(*some)
        if ty == P: return f"Pair {{ a: {self.int(scope, d - 1)}, b: {self.int(scope, 0)}, xs: {self.expr(V, scope, d - 1)}, s: {self.expr(S, scope, d - 1)} }}"
        if ty == M: return "HashMap.new()"
        if ty == E: return self.one(".dot", f".line({self.int(scope, d - 1)})", f".box({self.int(scope, 0)}, {self.expr(V, scope, d - 1)})").replace(".", "Shape.", 1)
        if ty == W: return f"[{self.expr(V, scope, d - 1)}, {self.expr(V, scope, 0)}]"

    def lit(self): return self.one("0", "0", "1", "1", "2", "3", "-1", "7", "TEN", "TABLE.len()", "100", "4611686018427387904", "9223372036854775807")

    def int(self, scope, d=2):
        r = self.r
        i, xs, s, g = self.of(scope, I), self.of(scope, V), self.of(scope, S), self.of(scope, W)
        if i and r.random() < 0.45: return i
        some = [self.lit()]
        ys = self.of(scope, V, True)
        if ys and d > 0: some += [f"shrink(mut {ys})"]
        if xs: some += [f"{xs}.len()", f"{xs}.len() - 1", f"{xs}.len() / 2", f"last({xs})"]
        if s: some += [f"{s}.len()", f"{s}.len() - 1"]
        if g: some += [f"{g}.len()"]
        if i: some += [f"{i} + 1", f"{i} - 1", f"{i} / 2", f"half({i})", f"-{i}", f"{i} % 5"]
        if i and xs: some += [f"{xs}.len() - 1 - {i}", f"{i} % {xs}.len()", f"clamp({i}, {xs}.len())", f"{xs}.len() - {i}"]
        if d > 0:
            a, b = self.int(scope, d - 1), self.int(scope, d - 1)
            some += [f"({a}) {self.one('+', '-', '*', '/', '%', '&', '|', '^', '<<', '>>')} ({b})", f"max({a}, {b})", f"min({a}, {b})", f"either({self.cond(scope, 0)}, {a}, {b})"]
            if xs: some += [f"{xs}[{a}]"] * 3 + [f"({xs}.get({a}) ?? {b})", f"{xs}.count(|x| x > 0)"]
            if g: some += [f"{g}[{a}].len()", f"{g}[{a}][{b}]"]
            if s: some += [f"{s}.byte({a}).to_i64()"]
            m, e = self.of(scope, M), self.of(scope, E)
            if m: some += [f"{m}[{a}]"] * 3 + [f"{m}.len()", f"({m}.get({a}) ?? {b})"]
            if e: some += [f"(match {e} {{ .dot => {a}, .line(q) => {self.one('q', 'q + 1', b)}, .box(q, qs) => {self.one('q', 'qs.len() - 1', 'qs[q]', 'qs[0]')} }})"] * 2
            some += [f"TABLE[{a}]", f"({self.expr(O, scope, d - 1)} ?? {b})", f"(if {self.cond(scope, d - 1)} {{ {a} }} else {{ {b} }})",
                     f"(match {a} {{ 0 => {b}, 1 | 2 => {self.int(scope, 0)}, _ => {a} }})"]
        return r.choice(some)

    def cond(self, scope, d=2, total=False):
        """Often what a careful person would ask, and often that with a small mistake."""
        r = self.r
        i, xs, s, o, b, u = (self.of(scope, t) for t in (I, V, S, O, B, U))
        near = lambda: self.one("<", "<", "<=", ">", ">=", "==", "!=")
        some = [self.one("true", "false")]
        if b: some += [b, f"!{b}"]
        if i:
            some += [f"{i} {near()} {self.lit()}", f"{i} >= 0", f"{i} > 0"]
            j = self.of(scope, I)
            some += [f"{i} {near()} {j}"]
        if i and xs: some += [f"0 <= {i} && {i} < {xs}.len()"] * 3 + [f"{i} {self.one('<', '<', '<=')} {xs}.len()"] * 3 + [f"{i} >= 0 && {i} <= {xs}.len()"]
        if i and s: some += [f"0 <= {i} && {i} < {s}.len()", f"{i} < {s}.len()", f"{s}.is_boundary({i})"]
        if xs: some += [f"!{xs}.is_empty()", f"{xs}.len() {near()} {self.one('0', '1', '2')}"]
        if s: some += [s + self.one('.starts_with("a")', '.starts_with("é")', '.starts_with("")', '.ends_with("a")', '.ends_with("é")', ' == "a"', ' != ""')] * 2
        if o: some += [f"{o}.is_some()", f"{o} == .none"]
        m = self.of(scope, M)
        if m and i: some += [f"{m}.contains({i})"] * 3
        if u: some += [f"{u} {near()} {self.one('0', '97', '200')}"]
        if d > 0:
            some += [f"({self.cond(scope, d - 1, total)}) {self.one('&&', '||')} ({self.cond(scope, d - 1, total)})", f"!({self.cond(scope, d - 1, total)})"]
            if not total and xs: some += [f"{xs}[{self.int(scope, 0)}] {near()} {self.int(scope, 0)}", f"{self.int(scope, 1)} {near()} {self.int(scope, 1)}"]
        return r.choice(some)

    # ---- statements

    def put(self, d, text): self.lines.append("    " * d + text)

    def body(self, d, scope, n, loop, ret):
        scope = list(scope)
        for _ in range(n): self.statement(d, scope, loop, ret)
        return scope

    def statement(self, d, scope, loop, ret):
        r = self.r
        deep = d < 4
        kinds = ["let"] * 4 + ["set"] * 4 + ["list"] * 4 + ["map"] * 2 + ["assert"] * 3 + ["use"] * 3
        if deep: kinds += ["if"] * 5 + ["while"] * 3 + ["for"] * 3 + ["each"] * 2 + ["iflet"] * 3 + ["found"] * 3 + ["keep"] * 5 + ["shape"] * 2 + ["match"] * 2 + ["defer", "closure"]
        if loop: kinds += ["leave"]
        if d > 1: kinds += ["return"]
        k = r.choice(kinds)
        if k == "let":
            ty = self.one(I, I, I, V, S, O, B, U, P, W, M, E)
            v = self.name()
            self.put(d, f"let {v}: {ty} = {self.expr(ty, scope)}")
            scope.append((v, ty, True))
        elif k == "set":
            ty = self.one(I, I, I, V, S, U)
            v = self.of(scope, ty, True)
            if not v: return
            if ty in (I, U) and r.random() < 0.6: self.put(d, f"{v} {self.one('+=', '-=', '+=', '*=')} {self.one('1', '1', '2', self.expr(ty, scope, 1))}")
            else: self.put(d, f"{v} = {self.expr(ty, scope)}")
        elif k == "list":
            xs, g = self.of(scope, V, True), self.of(scope, W, True)
            if g and r.random() < 0.3:
                return self.put(d, self.one(f"{g}[{self.int(scope, 1)}][{self.int(scope, 1)}] = {self.int(scope, 0)}", f"{g}[{self.int(scope, 1)}].push(1)", f"{g}.push({self.expr(V, scope, 1)})", f"{g}[{self.int(scope, 1)}] = {self.expr(V, scope, 1)}"))
            if not xs: return
            a, b = self.int(scope, 1), self.int(scope, 1)
            self.put(d, self.one(f"{xs}.push({a})", f"{xs}.push({a})", f"{xs}[{a}] = {b}", f"{xs}[{a}] = {b}", f"{xs}[{a}] += 1", f"let _ = {xs}.pop()", f"let _ = {xs}.remove({a})", f"{xs}.insert({a}, {b})",
                                 f"{xs}.truncate({a})", f"{xs}.clear()", f"{xs}.reverse()", f"{xs}.sort()", f"{xs}.swap({a}, {b})", f"{xs}.extend({self.expr(V, scope, 1)})", f"grow(mut {xs}, {a})", f"let _ = shrink(mut {xs})"))
        elif k == "map":
            m, g, p = self.of(scope, M, True), self.of(scope, W, True), self.of(scope, P, True)
            a, b = self.int(scope, 1), self.int(scope, 0)
            some = []
            if m: some += [f"{m}[{a}] = {b}", f"{m}[{a}] = {b}", f"{m}[{a}] += 1", f"let _ = {m}.remove({a})", f"{m} = HashMap.new()"]
            if g: some += [f"grow(mut {g}[{a}], {b})", f"let _ = shrink(mut {g}[{a}])", f"{g}[{a}].insert({b}, 1)"]
            if p: some += [f"bump(mut {p})", f"grow(mut {p}.xs, {b})", f"{p}.xs[{a}] = {b}", f"{p} = Pair {{ a: {b}, b: {p}.a, xs: {p}.xs, s: {p}.s }}"]
            if some: self.put(d, self.one(*some))
        elif k == "assert": self.put(d, f"assert({self.cond(scope)})")
        elif k == "use":
            v = self.name()
            self.put(d, f"let {v} = {self.int(scope)}")
            scope.append((v, I, True))
        elif k == "if":
            c = self.cond(scope)
            self.put(d, f"if {c} {{")
            self.body(d + 1, scope, r.randint(1, 3), loop, ret)
            if r.random() < 0.5:
                if r.random() < 0.3:
                    self.put(d, f"}} else if {self.cond(scope)} {{")
                    self.body(d + 1, scope, r.randint(1, 2), loop, ret)
                self.put(d, "} else {")
                self.body(d + 1, scope, r.randint(1, 2), loop, ret)
            self.put(d, "}")
        elif k == "while":
            xs, s = self.of(scope, V), self.of(scope, S)
            i = self.name("i")
            start = self.one("0", "0", "0", "1", self.int(scope, 1))
            end = self.one(*([f"{xs}.len()"] * 3 if xs else []), *([f"{s}.len()"] * 2 if s else []), "4", self.int(scope, 0))
            down = r.random() < 0.25
            if down: start, end = f"{end} - 1", "0"
            self.put(d, f"let {i} = {start}")
            inner = scope + [(i, I, True)]
            more = self.one("", "", "", f" && {self.cond(inner, 0)}")
            inv = f" invariant {self.one(f'0 <= {i}', f'{i} <= {end}', self.cond(inner, 1, True))}" if r.random() < 0.25 and not down else ""
            self.put(d, f"while {i} {self.one('>=', '>=', '>') if down else self.one('<', '<', '<', '<=', '!=')} {end}{more}{inv} {{")
            self.body(d + 1, inner, r.randint(1, 3), True, ret)
            self.put(d + 1, f"{i} {'-=' if down else '+='} {self.one('1', '1', '1', '2')}")
            self.put(d, "}")
            scope.append((i, I, True))
        elif k == "for":
            xs, s = self.of(scope, V), self.of(scope, S)
            i = self.name("i")
            end = self.one(*([f"{xs}.len()"] * 3 if xs else []), *([f"{s}.len()"] if s else []), "3", self.int(scope, 0))
            self.put(d, f"for {i} in {self.one('0', '0', '1', self.int(scope, 0))}..{end} {{")
            self.body(d + 1, scope + [(i, I, False)], r.randint(1, 3), True, ret)
            self.put(d, "}")
        elif k == "each":
            xs = self.of(scope, V)
            if not xs: return
            x, i = self.name("x"), self.name("i")
            two = r.random() < 0.5
            self.put(d, f"for {i + ', ' if two else ''}{x} in {xs} {{")
            self.body(d + 1, scope + [(x, I, False)] + ([(i, I, False)] if two else []), r.randint(1, 3), True, ret)
            self.put(d, "}")
        elif k == "keep":
            # Something is made sure of, something changes, then it is relied on.
            where = self.of(scope, V, r.random() < 0.7) or self.of(scope, V)
            i = self.of(scope, I, True)
            if not where: return
            g, p = self.of(scope, W, True), self.of(scope, P, True)
            if g and r.random() < 0.3: where = f"{g}[0]"
            at = self.one(*[i] * 4 if i else ["0"], f"{where}[0]", *([f"{p}.a"] * 2 if p else []), *([f"{g}[0][0]"] if g else []), "0")
            free = at[0] == "_"
            deep_ok = f"!{where}.is_empty() && " if "[0]" in at and "[0]" not in where else ""
            if g and (where.startswith(g) or at.startswith(g)): deep_ok = f"!{g}.is_empty() && !{g}[0].is_empty() && " + deep_ok
            self.put(d, f"if {deep_ok}0 <= {at} && {at} < {where}.len() {{")
            loops = r.random() < 0.35
            e = d + 1
            if loops:
                self.put(e, self.one(f"for _ in 0..{self.one('2', '3', where + '.len()')} {{", f"while {self.cond(scope, 1)} {{", f"for _x in {where} {{"))
                e += 1
            for _ in range(r.randint(1, 2)):
                self.change(e, scope, at if free else None, where, loops)
                if r.random() < 0.4: self.put(e, f"let _ = {where}[{at}]")
            if loops:
                self.put(e, f"let _ = {where}[{at}]")
                self.change(e, scope, at if free else None, where, loops)
                e -= 1
                self.put(e, "}")
            self.put(e, f"let _ = {where}[{at}]")
            self.put(d, "}")
        elif k == "found":
            s = self.of(scope, S)
            if not s: return
            x, v = self.name("x"), self.name()
            part = self.one('"a"', '"a"', '"b"', '"é"', '"ab"', '""', "TEXT")
            if part == "TEXT": part = self.of(scope, S)
            self.put(d, f"if let .some({x}) = {s}.{self.one('find', 'find', 'find_last')}({part}) {{")
            inner = scope + [(x, I, False)]
            self.put(d + 1, f"let {v} = {self.one(f'{s}[{x}..]', f'{s}[..{x}]', f'{s}[{x} + 1..]', f'{s}[{x} + {part}.len()..]', f'{s}[..{x} + 1]', f'{s}.byte({x})', f'{s}.byte({x} + 1)', f'{s}.byte({x} + {part}.len())', f'{s}[{x}..{x} + 1]')}")
            self.body(d + 1, inner, r.randint(0, 2), loop, ret)
            self.put(d, "}")
        elif k == "shape":
            e = self.of(scope, E)
            if not e: return
            x, y = self.name("x"), self.name("y")
            self.put(d, f"match {e} {{")
            self.put(d + 1, f".line({self.one(x, '0', '1 | 2')}) => {{")
            line = self.lines[-1]
            self.body(d + 2, scope + ([(x, I, False)] if x in line else []), r.randint(1, 2), loop, ret)
            self.put(d + 1, "}")
            self.put(d + 1, f".box({x}, {y}){self.one('', '', f' if {x} < {y}.len()', f' if {x} >= 0')} => {{")
            self.body(d + 2, scope + [(x, I, False), (y, V, False)] * 2, r.randint(1, 3), loop, ret)
            self.put(d + 1, "}")
            self.put(d + 1, "_ => {")
            self.body(d + 2, scope, 1, loop, ret)
            self.put(d + 1, "}")
            self.put(d, "}")
        elif k == "iflet":
            x = self.name("x")
            self.put(d, f"if let .some({x}) = {self.expr(O, scope)}{self.one('', '', f' && {x} >= 0')} {{")
            self.body(d + 1, scope + [(x, I, False)], r.randint(1, 3), loop, ret)
            self.put(d, "}")
        elif k == "match":
            x = self.name("x")
            self.put(d, f"match {self.expr(O, scope)} {{")
            self.put(d + 1, f".some({x}){self.one('', f' if {self.cond(scope + [(x, I, False)], 0)}')} => {{")
            self.body(d + 2, scope + [(x, I, False)], r.randint(1, 2), loop, ret)
            self.put(d + 1, "}")
            self.put(d + 1, "_ => {")
            self.body(d + 2, scope, 1, loop, ret)
            self.put(d + 1, "}")
            self.put(d, "}")
        elif k == "defer":
            v = self.of(scope, I, True)
            if v: self.put(d, f"defer {{ {v} = {self.lit()} }}")
        elif k == "closure":
            f, v = self.name("f"), self.of(scope, V)
            if not v: return
            self.put(d, f"let {f} = |k: i64| {v}[{self.one('k', 'k % ' + v + '.len()', '0', self.int(scope, 0))}]")
            v = self.name()
            self.put(d, f"let {v} = {f}({self.int(scope, 0)})")
            scope.append((v, I, True))
        elif k == "leave": self.put(d, f"if {self.cond(scope, 1)} {{ {self.one('break', 'continue')} }}")
        elif k == "return": self.put(d, f"if {self.cond(scope, 1)} {{ return {self.expr(ret, scope, 1)} }}")

    def change(self, d, scope, at, where, loop):
        r = self.r
        mut = [n for n, t, m in scope if m]
        writable = where.split(".")[0].split("[")[0] in mut
        some = [f"let _ = {self.int(scope, 1)}"]
        if at and at.split(".")[0].split("[")[0] in mut:
            some += [f"{at} = {self.lit()}", f"{at} += 1", f"{at} -= 1", f"{at} = {self.int(scope, 1)}", f"{at} = {at} / 2", f"{at} = clamp({at}, {where}.len())"]
        if writable:
            some += [f"{where}.push({self.lit()})", f"let _ = {where}.pop()", f"let _ = {where}.remove(0)", f"{where}.truncate({self.lit()})", f"{where} = []", f"{where}[0] = {self.int(scope, 0)}",
                     f"{where}.reverse()", f"{where}.sort()", f"let _ = shrink(mut {where})", f"grow(mut {where}, {self.lit()})", f"{where}.insert(0, {self.lit()})", f"{where}.extend({where})"]
        p = self.of(scope, P, True)
        if p: some += [f"bump(mut {p})", f"{p} = Pair {{ a: {self.lit()}, b: 0, xs: {p}.xs, s: {p}.s }}"]
        x = self.one(*some)
        how = r.random()
        c = self.cond(scope, 1)
        if how < 0.4: self.put(d, x)
        elif how < 0.55: self.put(d, f"if {c} {{ {x} }}")
        elif how < 0.65 and not x.startswith("let"): self.put(d, f"if {c} {{ defer {{ {x} }} }}")
        elif how < 0.75: self.put(d, f"for _ in 0..{self.one('1', '2', where + '.len()')} {{ {x} }}")
        elif loop:
            self.put(d, f"if {c} {{")
            self.put(d + 1, x)
            self.put(d + 1, self.one("break", "continue", "continue"))
            self.put(d, "}")
        else: self.put(d, f"let _ = if {c} {{ {x}; 1 }} else {{ 2 }}".replace("; 1", "\n" + "    " * d + "    1"))

    def function(self, k, helpers):
        r = self.r
        name = f"work{k}"
        params = [(self.name("p"), self.one(I, I, V, V, S, S, B, U, O, P, W, M, E)) for _ in range(r.randint(2, 4))]
        ret = self.one(I, I, V, S, O)
        scope = [(n, t, False) for n, t in params]
        pre = [self.cond(scope, 1, True) for _ in range(self.one(0, 0, 1, 1, 2))]
        post = [self.cond(scope + [("result", ret, False)] * 4, 1, True) for _ in range(self.one(0, 0, 0, 1, 2))]
        self.put(0, f"fn {name}({', '.join(f'{n}: {t}' for n, t in params)}) -> {ret}")
        for c in pre: self.put(1, f"requires {c}")
        for c in post: self.put(1, f"ensures {c}")
        self.put(0, "{")
        # Copies that may be written to.
        for n, t in params[:]:
            if r.random() < 0.6:
                v = self.name()
                self.put(1, f"let {v} = {n}")
                scope.append((v, t, True))
        inner = self.body(1, scope, r.randint(3, 6), False, ret)
        # One place calls each function that asks for something, so that a broken `requires` has one cause.
        if helpers and r.random() < 0.6:
            h, ps, hret = helpers.pop()
            v = self.name()
            self.put(1, f"let {v} = {h}({', '.join(self.expr(t, inner, 1) for _, t in ps)})")
            inner.append((v, hret, True))
            for _ in range(2): self.statement(1, inner, False, ret)
        self.put(1, self.expr(ret, inner, 1))
        self.put(0, "}")
        self.put(0, "")
        return name, params, ret, pre

    def program(self):
        helpers, calls = [], []
        for k in range(FUNCTIONS):
            name, params, ret, pre = self.function(k, helpers)
            helpers.append((name, params, ret))
            calls.append((name, params, pre))
        self.put(0, "fn main() !io !alloc !ffi !panic {")
        self.put(1, "let only = -1")
        self.put(1, f"for k in 0..{INPUTS} {{")
        for f, (name, params, pre) in enumerate(calls):
            self.put(2, f"if fork() == 0 {{")
            self.put(3, "let _ = ualarm(50000, 0)")
            for j, (n, t) in enumerate(params): self.put(3, f"let {n} = {MAKE[t]}(dice(k * {FUNCTIONS} + {f}, {j}))")
            asked = " && ".join(f"({c})" for c in pre) or "true"
            args = ", ".join(n for n, _ in params)
            self.put(3, f"if {asked} {{")
            self.put(4, f"let r = {name}({args})")
            self.put(4, f'eprint("ran {f}")')
            self.put(4, "let _ = r")
            self.put(3, "}")
            self.put(3, "return")
            self.put(2, "}")
            self.put(2, "let _ = waitpid(-1, 0, 0)")
        self.put(1, "}")
        self.put(0, "}")
        return PRELUDE + "\n" + "\n".join(self.lines) + "\n"


def run(args, **kw): return subprocess.run(args, capture_output=True, text=True, errors="replace", **kw)


def one(seed, tmp):
    f = tmp / f"p{seed}.sq"
    f.write_text(Gen(seed).program())
    c = run([SQUIDC, "fix", str(f)])
    c = run([SQUIDC, "check", str(f)])
    if c.returncode: return "refused", c.stdout + c.stderr, None
    try: p = run([SQUIDC, "prove", str(f), "--filter", "work", "--json"], timeout=300)
    except subprocess.TimeoutExpired: return "slow", str(f), None
    if "trap:" in p.stderr or p.returncode not in (0, 1): return "BROKEN", f"seed {seed}: prove itself failed: {p.stderr[-600:]}", None
    checks = [json.loads(x) for x in p.stdout.splitlines() if x.startswith("{")]
    b = run([SQUIDC, "build", f.name, "-o", f"p{seed}"], cwd=tmp)
    if b.returncode: return "BROKEN", f"seed {seed}: {b.stdout}{b.stderr}", None
    out = run([str(tmp / f"p{seed}")]).stderr
    (tmp / f"p{seed}").unlink()
    fired = collections.Counter(re.findall(r":(\d+):(\d+): trap: (.*)", out))
    stats = collections.Counter(checks=len(checks), proved=sum(c["proved"] for c in checks), traps=sum(fired.values()), ran=out.count("ran "))
    text = f.read_text().split("\n")
    bad = []
    at = collections.defaultdict(list)
    for c in checks: at[c["line"], c["col"]].append(c)
    for (line, col, what), n in fired.items():
        line, col = int(line), int(col)
        if "stack overflow" in what or "out of memory" in what: continue
        if line <= PRELUDE.count("\n"): continue
        if "`requires`" in what:
            # Reported at the contract. `prove` reports it at the only call.
            name = next(re.match(r"fn (\w+)", x)[1] for x in reversed(text[:line]) if x.startswith("fn "))
            here = [c for c in checks if c["what"] == f"the `requires` of `{name}` may not hold"]
        else: here = at[line, col]
        if not here: bad.append(f"seed {seed}: not listed: {line}:{col}: {what}\n    {text[line - 1]}")
        elif all(c["proved"] for c in here): bad.append(f"seed {seed}: PROVED BUT FAILS: {line}:{col}: {what}\n    {text[line - 1]}")
    return "BROKEN" if bad else "ok", "\n".join(bad), stats


def main():
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 60
    first = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    total, kinds, slow = collections.Counter(), collections.Counter(), []
    broken = 0
    with tempfile.TemporaryDirectory() as t:
        tmp = pathlib.Path(os.environ.get("KEEP", t))
        with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as pool:
            for kind, text, stats in pool.map(lambda s: one(s, tmp), range(first, first + count)):
                kinds[kind] += 1
                if stats: total += stats
                if kind == "refused" and os.environ.get("SHOW"): print(text[:1500])
                if kind == "slow": print("slow:", text)
                if kind == "BROKEN":
                    broken += 1
                    print(text, flush=True)
    print(f"{kinds['ok']} programs held, {broken} did not, {kinds['refused']} refused, {kinds['slow']} slow; "
          f"{total['proved']} of {total['checks']} checks proved; {total['traps']} runs stopped at a check, {total['ran']} ended")
    sys.exit(1 if broken or kinds["ok"] < count / 3 else 0)


main()
