#!/usr/bin/env python3
"""Random programs about names for parts of something: `let row = grid[i].cells`.

Such a name looks at its part in place as long as nobody changes either (`viewed` in codegen.zig and codegen.sq). In the copy of each program
that is the judge, every such name is assigned once more, so it is changed and gets a value of its own. Both must print the same, also which
file locks are free at each step, and run clean under the sanitizers.

    tests/views.py [COUNT] [FIRST_SEED]
"""
import concurrent.futures as cf, os, pathlib, random, re, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
if os.path.dirname(SQUIDC): SQUIDC = os.path.abspath(SQUIDC)

# ---- what a name can stand for

T = {
 'H': ('struct', {'ps': 'VP', 'qs': 'VQ', 'm': 'MP', 'arr': 'AP', 'sm': 'AQ', 'g': 'VVS', 'q': 'Q', 'p': 'P', 'op': 'OP'}),
 'P': ('struct', {'words': 'VS', 'n': 'I', 'pad': 'AI', 'o': 'OVS', 's': 'S', 'q': 'Q'}),
 'Q': ('struct', {'words': 'VS', 's': 'S'}),
 'VP': ('vec', 'P'), 'VQ': ('vec', 'Q'), 'VVS': ('vec', 'VS'), 'VS': ('vec', 'S'),
 'MP': ('map', 'P'), 'AP': ('arr', 'P'), 'AQ': ('arr', 'Q'), 'AI': ('arr', 'I'),
 'OP': ('opt', 'P'), 'OVS': ('opt', 'VS'), 'S': ('s',), 'I': ('i',), 'SS': ('s',),
}
NAME = {'VP': 'Vec(P)', 'VQ': 'Vec(Q)', 'VVS': 'Vec(Vec(str))', 'VS': 'Vec(str)', 'MP': 'HashMap(str, P)', 'AP': '[P; 2]', 'AQ': '[Q; 2]',
 'AI': '[i64; 8]', 'OP': 'Option(P)', 'OVS': 'Option(Vec(str))', 'S': 'str', 'SS': 'str', 'I': 'i64', 'H': 'H', 'P': 'P', 'Q': 'Q'}
MAN = ['P', 'Q', 'VP', 'VQ', 'VVS', 'VS', 'MP', 'AP', 'AQ', 'OP', 'OVS', 'S']

PRE = '''
struct Q { words: Vec(str), s: str = "qqqq" }
struct P { words: Vec(str), n: i64 = 1, pad: [i64; 8] = [0; 8], o: Option(Vec(str)) = .none, s: str = "ssss", q: Q }
struct H { ps: Vec(P), qs: Vec(Q), m: HashMap(str, P), arr: [P; 2], sm: [Q; 2], g: Vec(Vec(str)), q: Q, p: P, op: Option(P) }
fn mkvs(k: i64) !alloc -> Vec(str) { ["aaa${k}", "bbb${k}"] }
fn mkq(k: i64) !alloc -> Q { Q { words: mkvs(k), s: "quite${k}" } }
fn mkp(k: i64) !alloc -> P { P { words: mkvs(k), n: k, o: if k % 3 == 0 { .none } else { .some(mkvs(k + 50)) }, s: "text${k}", q: mkq(k) } }
fn mkm(k: i64) !alloc -> HashMap(str, P) {
    let m: HashMap(str, P) = HashMap.new()
    m["x1"] = mkp(k)
    m["y1"] = mkp(k + 1)
    m
}
fn mkh(k: i64) !alloc -> H {
    H { ps: [mkp(k), mkp(k + 1)], qs: [mkq(k), mkq(k + 1)], m: mkm(k), arr: [mkp(k), mkp(k + 2)], sm: [mkq(k), mkq(k + 3)], g: [mkvs(k), mkvs(k + 9)], q: mkq(k), p: mkp(k), op: .some(mkp(k + 5)) }
}
fn next(mut k: i64) -> i64 {
    k += 1
    k % 2
}
fn swap_in<T>(mut x: T, y: T) -> T {
    let old = x
    x = y
    old
}
fn same<T>(x: T) -> T { x }
fn both<T: Show, U: Show>(mut a: T, b: U, v: T) !alloc -> str {
    let t = "${b}"
    a = v
    "${t}${b}"
}
fn behind<T: Show, U: Show>(b: U, mut a: T, v: T) !alloc -> str {
    let t = "${b}"
    a = v
    "${t}${b}${a}"
}
fn cut(s: str) -> str { if s.len() > 300 { s[..300] } else { s } }
'''


class Values:
    """Structs, lists, maps and options in one another."""
    def __init__(s, seed):
        s.r = random.Random(seed); s.n = 0; s.nf = 0; s.fns = []; s.trail = {}; s.tr = []
    def nm(s, p='v'):
        s.n += 1; return f'_{p}{s.n}'
    def vars(s, pred): return [v for sc in s.sc for v in sc if pred(v)]
    def idx(s, pure=False):
        r = s.r
        ms = s.vars(lambda v: v[1] == 'I' and v[2]); al = s.vars(lambda v: v[1] == 'I')
        c = r.random()
        if c < .2 and ms and not pure: return f'next(mut {r.choice(ms)[0]})'
        if c < .5 and al: return f'{r.choice(al)[0]} % 2'
        return str(r.randrange(2))
    def key(s):
        r = s.r; al = s.vars(lambda v: v[1] == 'I'); c = r.random()
        if c < .3: return '"x" + "${1}"'
        if c < .5 and al: return f'["x1", "y1"][{s.idx()}]'
        return r.choice(['"x1"', '"y1"'])
    def paths(s, want, mut=False, tries=30):
        """a place of type want"""
        r = s.r
        for _ in range(tries):
            vs = s.vars(lambda v: v[1] not in ('I',) and (v[2] or not mut))
            if not vs: return None
            # prefer recent
            v = vs[-1 - min(int(r.expovariate(.5)), len(vs) - 1)] if r.random() < .6 else r.choice(vs)
            e, t = v[0], v[1]; tr = s.tr = [(e, t)]
            for d in range(7):
                if tr[-1][0] != e: tr.append((e, t))
                if t == want and (r.random() < .7 or T[t][0] in 'si'): return e
                k = T[t]
                if k[0] == 'struct':
                    f = r.choice(list(k[1])); e += '.' + f; t = k[1][f]
                elif k[0] in ('vec', 'arr'): e += f'[{s.idx()}]'; t = k[1]
                elif k[0] == 'map': e += f'[{s.key()}]'; t = k[1]
                else: break
            if t == want:
                if tr[-1][0] != e: tr.append((e, t))
                return e
        return None
    def num(s):
        al = s.vars(lambda v: v[1] == 'I')
        return str(s.r.randrange(90)) if s.r.random() < .5 or not al else s.r.choice(al)[0]
    def fresh(s, t):
        k = s.num()
        return {'P': f'mkp({k})', 'Q': f'mkq({k})', 'VP': f'[mkp({k}), mkp({s.num()})]', 'VQ': f'[mkq({k}), mkq(1)]', 'VVS': f'[mkvs({k}), mkvs(2)]', 'VS': f'mkvs({k})',
                'MP': f'mkm({k})', 'AP': f'[mkp({k}), mkp(3)]', 'AQ': f'[mkq({k}), mkq(4)]', 'OP': f'.some(mkp({k}))', 'OVS': f'.some(mkvs({k}))', 'S': f'"ffff${{{k}}}"', 'I': k,
                'H': f'mkh({k})', 'AI': f'[{k}; 8]'}[t]
    def val(s, t, d=0):
        r = s.r; c = r.random(); p = s.paths(t)
        if p is None or c < .2: return s.fresh(t)
        if c < .65 or d > 1: return p
        if c < .72 and t not in ('OP', 'OVS'): return f'same({p})'
        if c < .8: return f'if {s.cond()} {{ {p} }} else {{ {s.val(t, d + 1)} }}'
        if c < .9:
            m = s.paths(t, True)
            if m and t not in ('OP', 'OVS'): return f'swap_in(mut {m}, {s.val(t, d + 1)})'
        if c < .97 and s.depth < 3: return s.blockval(t)
        return p
    def cond(s):
        r = s.r; c = r.random()
        if c < .4: return f'{s.idx()} == 0'
        a, b = s.paths('S'), s.paths('S')
        if a and b: return f'{a} {r.choice(["==", "!=", "<"])} {b}'
        return 'true'
    def show(s):
        r = s.r; out = []
        for _ in range(r.randrange(1, 4)):
            p = s.paths(r.choice(MAN))
            if r.random() < .15:
                t = r.choice(['P', 'VS', 'S', 'Q', 'VP']); m = s.paths(t, True); q = s.paths(r.choice(['P', 'VS', 'S', 'Q']))
                if m and q:
                    out.append('${%s}' % (f'both(mut {m}, {q}, {s.val(t, 2)})' if r.random() < .5 else f'behind({q}, mut {m}, {s.val(t, 2)})')); continue
            if p: out.append('${%s}' % p)
        return '"' + ' '.join(out) + '"'
    def use(s):
        """show the recent names"""
        vs = s.vars(lambda v: v[1] != 'I'); r = s.r
        ns = [vs[-1 - i] for i in range(min(len(vs), r.randrange(1, 4)))] if r.random() < .5 else [r.choice(vs) for _ in range(r.randrange(1, 3))]
        return '"' + ' '.join('${%s}' % v[0] for v in ns if v[1] != 'H') + '"'
    def let(s, ind):
        r = s.r
        t = r.choice(MAN + ['P', 'P', 'Q', 'VS', 'S'])
        for _ in range(4):
            p = s.paths(t)
            if p and not p.replace('_', 'a').isalnum(): break
        n = s.nm()
        if p is None: p = s.fresh(t)
        if p.startswith('.'): p = s.fresh(t := 'P')
        if t == 'S' and r.random() < .5 and not p.startswith('"') :
            p = p + r.choice(['[1..3]', '[..3]', '[1..]', '[0..4][1..3]', f'[{s.idx()}..3]']); t = 'SS'
        if p and p[0] in '_huz' and s.tr:
            tr = s.tr; root = tr[0][0]
            if root in s.trail: tr = s.trail[root] + [(s.trail[root][-1][0] + x[0][len(root):], x[1]) for x in tr[1:]]
            s.trail[n] = [(re.sub(r'next\(mut \w+\)', '0', x), y) for x, y in tr]
        s.sc[-1].append((n, t, True))
        return [f'{ind}let {n} = {p}']
    def aimed(s, ind):
        """changes what a name in reach was taken from, or a part of that"""
        r = s.r
        seen = {v[0]: v for v in s.vars(lambda v: True)}
        c = [n for n in seen if n in s.trail]
        r.shuffle(c)
        for n in c:
            tr = [x for x in s.trail[n] if all(w in seen for w in re.findall(r'_[a-z]\d+', x[0]))]
            root = re.match(r'\w+', s.trail[n][0][0])[0]
            if not tr or not seen.get(root, (0, 0, False))[2]: continue
            e, t = tr[-1 - min(int(r.expovariate(.7)), len(tr) - 1)]
            if r.random() < .3 and t == 'P': e, t = e + '.words', 'VS'
            if r.random() < .3 and t == 'P': e, t = e + '.s', 'S'
            if t == 'VS' and r.random() < .6: return [f'{ind}{e}' + r.choice(['.push("pushed")', '[0] = "other${1}"', '[1] += "more"'])]
            if t == 'VP' and r.random() < .5: return [f'{ind}{e}' + r.choice(['.push(mkp(5))', '[0].s += "more"', '[1].words.push("deep")', '[0] = mkp(6)'])]
            if t == 'S' and r.random() < .6: return [f'{ind}{e} += "tail"']
            if r.random() < .2: return [f'{ind}let _ = swap_in(mut {e}, {s.fresh(t)})']
            return [f'{ind}{e} = {s.fresh(t) if r.random() < .7 else s.val(t)}'] if t != 'I' else [f'{ind}{e} += 1']
        return []
    def mutate(s, ind):
        r = s.r; c = r.random()
        if r.random() < .6:
            a = s.aimed(ind)
            if a: return a
        if c < .55:
            t = r.choice(MAN + ['H']); m = s.paths(t, True)
            if m: return [f'{ind}{m} = {s.val(t)}']
        if c < .75:
            t, e = r.choice([('VS', 'S'), ('VP', 'P'), ('VQ', 'Q'), ('VVS', 'VS')]); m = s.paths(t, True)
            if m: return [f'{ind}{m}.push({s.val(e)})']
        if c < .9:
            m = s.paths('S', True)
            if m: return [f'{ind}{m} += {s.val("S")}']
        t = r.choice(['P', 'VS', 'S', 'Q', 'VP']); m = s.paths(t, True)
        if m: return [f'{ind}let _ = swap_in(mut {m}, {s.val(t)})']
        return []
    def block(s, ind, names=(), n=None, loop=None, tail=None, go=False):
        s.depth += 1
        old = s.loop
        if loop is not None: s.loop = loop
        s.sc.append(list(names)); out = []
        for _ in range(n or s.r.randrange(1, 6)): out += s.stmt(ind + '    ')
        if tail: out += [ind + '    ' + tail()]
        elif go and not s.nodefer and s.r.random() < .3: out += [ind + '    ' + s.leave()]
        s.sc.pop(); s.depth -= 1; s.loop = old
        return out
    def leave(s):
        if s.loop and s.r.random() < .6: return s.r.choice(['break', 'continue'])
        if s.inclosure: return f'print({s.use()})'
        return f'return {s.retval()}'
    def retval(s):
        v = s.vars(lambda v: v[1] == s.ret)
        if v and s.r.random() < .7: return v[-1][0]
        p = s.paths(s.ret)
        return p or s.fresh(s.ret)
    def blockval(s, t):
        r = s.r
        def tail():
            vs = s.sc[-1]; c = [v for v in vs if v[1] == t]
            if c and r.random() < .7: return c[-1][0]
            return s.paths(t) or s.fresh(t)
        ind = '    ' * (s.depth + 1)
        return '\n'.join(['{'] + s.block(ind, n=r.randrange(1, 4), tail=tail) + [ind + '}'])
    def chain(s, ind):
        """a name for a part of a name for a part, then a change to what is behind it, then a read"""
        r = s.r; out = []; last = None
        for t in [['P', 'Q', 'VP', 'AP', 'MP', 'H'], ['P', 'Q', 'VS', 'S', 'OVS', 'VP'], ['VS', 'S', 'Q', 'P']][:r.randrange(1, 4)]:
            keep = s.sc
            if last: s.sc = [[last]] + [[v for sc in keep for v in sc if v[1] == 'I']]
            for _ in range(6):
                p = s.paths(r.choice(t))
                if p and re.search(r'[.\[]', p): break
            s.sc = keep
            if not p or not re.search(r'[.\[]', p): break
            t2 = s.tr[-1][1]; n = s.nm(); tr = s.tr; root = tr[0][0]
            if root in s.trail: tr = s.trail[root] + [(s.trail[root][-1][0] + x[0][len(root):], x[1]) for x in tr[1:]]
            s.trail[n] = [(re.sub(r'next\(mut \w+\)', '0', x), y) for x, y in tr]
            last = (n, t2, True); s.sc[-1].append(last); out.append(f'{ind}let {n} = {p}')
            if t2 == 'S' or r.random() < .15: break
        if not last: return out
        if r.random() < .3: out += s.stmt(ind)
        n = last[0]
        if r.random() < .25: out.append(f'{ind}print({n})')
        full = s.trail; s.trail = {n: full[n]}
        m = s.aimed(ind) if r.random() < .85 else []
        s.trail = full
        c = r.random(); show = [f'{ind}print("${{{n}}}")']
        if c < .12: return out + [f'{ind}if {s.cond()} {{'] + ['    ' + x for x in m + show] + [ind + '}'] + (show if r.random() < .5 else [])
        if c < .24: return out + [f'{ind}for {s.nm("j")} in 0..2 {{'] + ['    ' + x for x in show + m] + [ind + '}']
        if c < .34 and not s.nodefer: return out + [f'{ind}{{', f'{ind}    defer {show[0].strip()}'] + ['    ' + x for x in m] + [ind + '}'] + (show if r.random() < .5 else [])
        if c < .44 and not s.nodefer: return out + [f'{ind}defer {show[0].strip()}'] + m
        if c < .54 and m and not s.nodefer: return out + [f'{ind}{{', f'{ind}    defer {{ {m[0].strip()} }}', '    ' + show[0], ind + '}'] + (show if r.random() < .5 else [])
        if c < .62: return out + [f'{ind}let {(q := s.nm("g"))} = || "${{{n}}}"'] + m + [f'{ind}print({q}())'] + (show if r.random() < .5 else [])
        if c < .70: return out + [f'{ind}let {(q := s.nm("t"))} = {{'] + ['    ' + x for x in m] + [f'{ind}    "${{{n}}}"', ind + '}', f'{ind}print({q})']
        return out + m + show + (s.aimed(ind) if r.random() < .5 else [])
    def stmt(s, ind):
        r = s.r; c = r.random()
        if r.random() < .22: return s.chain(ind)
        if c < .38: return s.let(ind)
        if c < .60: return s.mutate(ind)
        if c < .72: return [f'{ind}print({s.use() if r.random() < .6 else s.show()})']
        if s.depth > 3: return s.let(ind)
        if c < .77:
            e = r.random() < .4; o = [f'{ind}if {s.cond()} {{'] + s.block(ind, go=not e)
            if e: o += [f'{ind}}} else {{'] + s.block(ind)
            return o + [ind + '}']
        if c < .83:
            t = r.choice(['VP', 'VQ', 'VS', 'VVS', 'AP', 'AQ', 'MP']); p = s.paths(t)
            if p is None: return []
            a, b = s.nm('i'), s.nm('e'); e = T[t][1]
            return [f'{ind}for {a}, {b} in {p} {{'] + s.block(ind, [(b, e, False)] + ([(a, 'I', False)] if t != 'MP' else [(a, 'SS', False)]), loop=True) + [ind + '}']
        if c < .86:
            a = s.nm('i')
            return [f'{ind}for {a} in 0..2 {{'] + s.block(ind, [(a, 'I', False)], loop=True) + [ind + '}']
        if c < .90:
            t = r.choice(['OP', 'OVS']); p = s.paths(t)
            if p is None: return []
            b = s.nm('e'); e = T[t][1]
            if r.random() < .5:
                return [f'{ind}match {p} {{', f'{ind}    .some({b}) => {{'] + s.block(ind + '    ', [(b, e, False)]) + [f'{ind}    }}', f'{ind}    .none => {{'] + s.block(ind + '    ') + [f'{ind}    }}', ind + '}']
            return [f'{ind}if let .some({b}) = {p} && {s.cond()} {{'] + s.block(ind, [(b, e, False)], go=True) + [ind + '}']
        if c < .92: return [f'{ind}{{'] + s.block(ind) + [ind + '}']
        if c < .945 and not s.nodefer:
            s.nodefer += 1; old = s.loop; s.loop = None
            o = [f'{ind}defer {{'] + s.block(ind, n=r.randrange(1, 3)) + [ind + f'    print("deferred")', ind + '}']
            s.nodefer -= 1; s.loop = old
            return o
        if c < .975:
            # a closure: everything outside is read-only
            f = s.nm('f'); save = s.sc; s.sc = [[(n, t, False) for n, t, m in sc] for sc in save]
            l = s.loop; s.loop = None; s.inclosure += 1; s.nodefer += 1
            x = s.nm('a')
            o = [f'{ind}let {f} = |{x}: P| {{'] + s.block(ind, [(x, 'P', False)], n=r.randrange(1, 4), tail=lambda: f'cut({s.use()})') + [ind + '}']
            s.sc = save; s.loop = l; s.inclosure -= 1; s.nodefer -= 1
            m = s.mutate(ind) if r.random() < .6 else []
            p = s.paths('P') or 'mkp(1)'
            return o + m + [f'{ind}print({f}({p}))']
        t = r.choice(MAN); n = s.nm()
        if t in ('OP', 'OVS'): t = 'P'
        e = s.val(t)
        s.sc[-1].append((n, t, True))
        return [f'{ind}let {n} = {e}']
    def fn(s):
        r = s.r; s.nf += 1; s.ret = r.choice(['P', 'VS', 'S', 'Q', 'VP', 'H']); s.loop = None; s.depth = 0; s.inclosure = 0; s.nodefer = 0
        s.sc = [[('h', 'H', True), ('k', 'I', True), ('u', r.choice(['P', 'Q', 'VS', 'VP']), False), ('z', 'H', False)]]
        u = s.sc[0][2][1]
        head = f'fn f{s.nf}(mut h: H, mut k: i64, u: {NAME[u]}, z: H) !io !alloc -> {NAME[s.ret]} {{'
        body = ['    print(k)'] + s.block('', n=r.randrange(4, 12), tail=s.retval)
        if r.random() < .3: body = ['    let _l0 = h'] + body
        s.fns.append('\n'.join([head, '    let _ = "${k}${u}${z.p.n}${h.p.n}"'] + body + ['}']))
        return f'''    {{
        let h = mkh({s.nf})
        let k = {r.randrange(3)}
        print("--- {s.nf}")
        let r = f{s.nf}(mut h, mut k, {s.fresh0(u)}, mkh(70))
        print(r)
        print(h)
    }}'''
    def fresh0(s, t):
        o = s.sc; s.sc = [[]]; x = s.fresh(t); s.sc = o; return x
    def program(s, n):
        calls = [s.fn() for _ in range(n)]
        return PRE + '\n'.join(s.fns) + '\nfn main() !io !alloc {\n' + '\n'.join(calls) + '\n}\n'


# ---- the same with what is open until nobody has it any more

LT = {'H': ('struct', {'ls': 'VL', 'bs': 'VB', 'one': 'B', 'l': 'L', 'm': 'ML', 'o': 'OB', 'cb': 'VF', 'ar': 'AL', 'w': 'VS'}), 'B': ('struct', {'l': 'L', 'ks': 'VL', 's': 'S'}), 'L': ('struct', {'k': 'OK', 's': 'S'}),
     'VL': ('vec', 'L'), 'VB': ('vec', 'B'), 'ML': ('map', 'L'), 'VF': ('vec', 'F'), 'AL': ('arr', 'L'), 'OB': ('opt', 'B'), 'OK': ('opt', 'K'), 'S': ('s',), 'F': ('f',), 'K': ('k',), 'VS': ('vec', 'S')}
LOCK_PRE = '''import "std/fs"
struct L { k: Option(fs.Lock), s: str }
struct B { l: L, ks: Vec(L), s: str, pad: [i64; 7] = [0; 7] }
struct H { ls: Vec(L), bs: Vec(B), one: B, l: L, m: HashMap(str, L), o: Option(B), cb: Vec(fn() !alloc -> str), ar: [L; 2], w: Vec(str), p: str }
fn lk(p: str) !fs !alloc -> Option(fs.Lock) {
    match fs.try_lock(p) {
        .ok(l) => .some(l)
        .err(_) => .none
    }
}
fn mkl(p: str, i: i64) !fs !alloc -> L { L { k: lk("${p}${i % 7}"), s: "lock${i}" } }
fn mkb(p: str, i: i64) !fs !alloc -> B { B { l: mkl(p, i), ks: [mkl(p, i + 1), mkl(p, i + 2)], s: "box${i}" } }
fn mkm(p: str, i: i64) !fs !alloc -> HashMap(str, L) {
    let m: HashMap(str, L) = HashMap.new()
    m["x"] = mkl(p, i)
    m
}
fn mkf(l: L) !alloc -> fn() !alloc -> str { || { let s = l.s
    s + "f" } }
fn mkh(p: str) !fs !alloc -> H { H { ls: [mkl(p, 0), mkl(p, 1)], bs: [mkb(p, 2), mkb(p, 5)], one: mkb(p, 3), l: mkl(p, 4), m: mkm(p, 5), o: .some(mkb(p, 6)), cb: [mkf(mkl(p, 1)), mkf(mkl(p, 6))], ar: [mkl(p, 2), mkl(p, 3)], w: ["wa", "wb"], p } }
fn st(p: str) !fs !alloc -> str {
    let out = ""
    for i in 0..7 { out += if fs.try_lock("${p}${i}").is_ok() { "." } else { "#" } }
    out
}
fn same<T>(x: T) -> T { x }
fn swap_in<T>(mut x: T, y: T) -> T {
    let old = x
    x = y
    old
}
'''


class Locks:
    """The same with file locks inside, and after each step which of them are free."""
    def __init__(s, seed): s.r = random.Random(seed); s.n = 0; s.fns = []; s.trail = {}
    def nm(s, p='v'): s.n += 1; return f'_{p}{s.n}'
    def vars(s, pred): return [v for sc in s.sc for v in sc if pred(v)]
    def path(s, want, mut=False):
        r = s.r
        for _ in range(30):
            vs = s.vars(lambda v: v[2] or not mut)
            if not vs: return None
            v = vs[-1 - min(int(r.expovariate(.6)), len(vs) - 1)] if r.random() < .6 else r.choice(vs)
            e, t = v[0], v[1]; s.tr = [(e, t)]
            for _ in range(6):
                if s.tr[-1][0] != e: s.tr.append((e, t))
                if t in want and (r.random() < .6 or LT[t][0] in 'sfk'): return e, t
                k = LT[t]
                if k[0] == 'struct': f = r.choice(list(k[1]) if t != 'H' or r.random() < .4 else ['ls', 'bs', 'ls', 'bs', 'cb']); e += '.' + f; t = k[1][f]
                elif k[0] in ('vec', 'arr'): e += f'[{r.randrange(2)}]'; t = k[1]
                elif k[0] == 'map': e += '["x"]'; t = k[1]
                else: break
            if s.tr[-1][0] != e: s.tr.append((e, t))
            if t in want: return e, t
        return None
    def fresh(s, t):
        i = s.r.randrange(7)
        return {'L': f'mkl(h.p, {i})', 'B': f'mkb(h.p, {i})', 'VL': f'[mkl(h.p, {i}), mkl(h.p, {i + 3})]', 'VB': f'[mkb(h.p, {i}), mkb(h.p, {i + 1})]', 'ML': f'mkm(h.p, {i})', 'OB': s.r.choice(['.none', f'.some(mkb(h.p, {i}))']), 'OK': '.none',
          'VF': f'[mkf(mkl(h.p, {i})), mkf(mkl(h.p, {i + 1}))]', 'AL': f'[mkl(h.p, {i}), mkl(h.p, {i + 3})]', 'F': f'mkf(mkl(h.p, {i}))', 'S': '"new"', 'VS': '["wc", "wd"]', 'H': 'mkh(h.p)'}[t]
    ALL = ['L', 'B', 'VL', 'VB', 'ML', 'OB', 'OK', 'VF', 'AL', 'F', 'S', 'VS']
    def let(s, ind):
        for _ in range(5):
            x = s.path(s.ALL)
            if x and re.search(r'[.\[]', x[0]): break
        if not x: return []
        n = s.nm(); tr = s.tr; root = tr[0][0]
        if root in s.trail: tr = s.trail[root] + [(s.trail[root][-1][0] + y[0][len(root):], y[1]) for y in tr[1:]]
        s.trail[n] = tr
        s.sc[-1].append((n, x[1], True)); return [f'{ind}let {n} = {x[0]}']
    def aimed(s, ind):
        r = s.r; seen = {v[0]: v for v in s.vars(lambda v: True)}; c = [n for n in seen if n in s.trail]
        r.shuffle(c)
        for n in c[:3]:
            tr = s.trail[n]; root = re.match(r'\w+', tr[0][0])[0]
            if not seen.get(root, (0, 0, False))[2]: continue
            e, t = tr[-1 - min(int(r.expovariate(.8)), len(tr) - 1)]
            if t == 'H' and r.random() < .7: continue
            if t in ('VL', 'VB', 'VF') and r.random() < .5: return [f'{ind}{{ {e}.clear()', f'{ind}    print("cleared ${{st(h.p)}}")', f'{ind}    {e}.push({s.fresh(LT[t][1])})', f'{ind}    {e}.push({s.fresh(LT[t][1])}) }}']
            return [f'{ind}{e} = {s.fresh(t)}']
        return []
    def mutate(s, ind):
        r = s.r
        if r.random() < .75:
            a = s.aimed(ind)
            if a: return a
        x = s.path(s.ALL + ['L', 'VL', 'B', 'VB'], True)
        if not x: return []
        e, t = x; c = r.random(); y = s.path([t])
        v = y[0] if y and r.random() < .4 else s.fresh(t)
        if c < .2 and not v.startswith('.'): return [f'{ind}let _ = swap_in(mut {e}, {v})']
        if c < .4 and t in ('VL', 'VB', 'VF'): return [f'{ind}{e}.push({s.fresh(LT[t][1])})']
        return [f'{ind}{e} = {v}']
    def read(s, ind):
        x = s.path(['S']); return [f'{ind}print("${{{x[0]}}} ${{st(h.p)}}")'] if x else []
    def block(s, ind, names=(), n=None, loop=False):
        s.d += 1; s.sc.append(list(names)); old = s.loop; s.loop = s.loop or loop; out = []
        for _ in range(n or s.r.randrange(2, 6)): out += s.stmt(ind + '    ')
        s.loop = old; s.sc.pop(); s.d -= 1; return out
    def stmt(s, ind):
        r = s.r; c = r.random(); mark = [f'{ind}print("{s.n} ${{st(h.p)}}")']
        if c < .36: return s.let(ind) + (mark if r.random() < .3 else [])
        if c < .6: return s.mutate(ind) + mark
        if c < .68 or s.d > 3: return s.read(ind)
        if c < .75: return [f'{ind}{{'] + s.block(ind) + [ind + '}'] + mark
        if c < .80 and not s.nd:
            s.nd += 1; l = s.loop; s.loop = False; o = [f'{ind}defer {{'] + s.block(ind, n=2) + [f'{ind}    print("deferred ${{st(h.p)}}")', ind + '}']; s.nd -= 1; s.loop = l; return o
        if c < .86:
            x = s.path(['VL', 'VB', 'AL']); b = s.nm('e')
            return [f'{ind}for {b} in {x[0]} {{'] + s.block(ind, [(b, LT[x[1]][1], False)], loop=True) + [ind + '}'] + mark if x else []
        if c < .91:
            x = s.path(['OB', 'OK']); b = s.nm('e')
            return [f'{ind}if let .some({b}) = {x[0]} {{'] + s.block(ind, [(b, LT[x[1]][1], False)]) + [ind + '}'] + mark if x else []
        if c < .94:
            o = [f'{ind}if {s.r.choice(["h.ls.len()", "h.bs.len()", "h.w.len()"])} % 2 == {r.randrange(2)} {{'] + s.block(ind)
            if s.loop and not s.nd: o += [ind + '    ' + r.choice(['break', 'continue'])]
            elif not s.nd and r.random() < .5: o += [ind + '    ' + 'return ' + s.ret()]
            return o + [ind + '}'] + mark
        if c < .97:
            n = s.nm(); t = r.choice(['L', 'B', 'VL', 'F']); s.d += 1; s.sc.append([]); b = s.stmt(ind + '    ') + s.let(ind + '    ') + s.stmt(ind + '    '); x = s.path([t]); v = x[0] if x else s.fresh(t); s.sc.pop(); s.d -= 1
            s.sc[-1].append((n, t, True)); return [f'{ind}let {n} = {{'] + b + [f'{ind}    {v}', ind + '}'] + mark
        x = s.path(['F']); return [f'{ind}print("${{({x[0]})()}} ${{st(h.p)}}")'] if x else []
    def ret(s):
        x = s.path([s.rt]); return x[0] if x else s.fresh(s.rt)
    def fn(s, i):
        s.sc = [[('h', 'H', True)]]; s.d = 0; s.nd = 0; s.loop = False; s.rt = s.r.choice(['L', 'B', 'VL', 'S', 'F', 'AL'])
        NM = {'L': 'L', 'B': 'B', 'VL': 'Vec(L)', 'S': 'str', 'F': 'fn() !alloc -> str', 'AL': '[L; 2]'}
        own = s.r.random() < .4
        if own: s.sc[0].append(('_own', 'H', True))
        s.sc.append([]); b = []
        for _ in range(s.r.randrange(4, 11)): b += s.stmt('    ')
        b += ['    ' + s.ret()]
        s.fns.append(f'fn f{i}(mut h: H) !io !fs !alloc -> {NM[s.rt]} {{\n    print(h.p.len() > 0 && mkl(h.p, 0).s == "")\n' + ('    let _own = mkh(h.p)\n' if own else '') + '\n'.join(b) + '\n}')
        return f'    {{\n        let h = mkh(p)\n        print("--- {i} ${{st(p)}}")\n        let _r = f{i}(mut h)\n        print(st(p))\n        h = mkh(p)\n        print(st(p))\n    }}\n    print(st(p))'
    def program(s, n):
        c = [s.fn(i) for i in range(n)]
        return LOCK_PRE + '\n'.join(s.fns) + '\nfn main() !io !fs !alloc -> Result(unit, fs.FsError) {\n    let dir = fs.temp_dir()?\n    defer { let _ = fs.remove_all(dir) }\n    let p = dir + "/l"\n' + '\n'.join(c) + '\n    .ok\n}\n'


# ---- the test

def owned(text):
    """The same program without names that look at something in place."""
    out = []
    for l in text.split("\n"):
        out.append(l)
        m = re.match(r"( *)let (_v\d+) = (.*)$", l)
        if m and all(m[3].count(a) == m[3].count(b) for a, b in ("()", "[]", "{}")): out.append(f"{m[1]}{m[2]} = same({m[2]})")
    return "\n".join(out)


def one(seed, tmp):
    text = (Locks if seed % 2 else Values)(seed).program(8)
    f, g = (pathlib.Path(tmp) / f"views{seed}{x}.sq" for x in ("", "_owned"))
    f.write_text(text)
    g.write_text(owned(text))
    env = dict(os.environ, SQUID_CACHE=os.path.abspath(os.environ.get("SQUID_CACHE", str(pathlib.Path(tmp) / "cache"))), SQUID_CFLAGS="-O0")
    if env.get("SQUID_NATIVE") == "only": del env["SQUID_CFLAGS"]
    def run(p, *how):
        try: return subprocess.run([SQUIDC, "run", *how, p.name], cwd=tmp, capture_output=True, text=True, timeout=120, env=env, errors="replace")
        except subprocess.TimeoutExpired: return subprocess.CompletedProcess([], -1, "", "it hangs")
    want = run(g)
    # The generator knows little about types, so a few programs are none.
    if want.returncode and not want.stdout: return seed, "none", want.stderr[:300]
    got = run(f, *([] if os.environ.get("SQUID_NATIVE") == "only" else ["--sanitize"]))
    if got.stdout == want.stdout and got.returncode == want.returncode and "Sanitizer" not in got.stderr: return seed, "ok", ""
    a, b = got.stdout.splitlines(), want.stdout.splitlines()
    at = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    return seed, "FAIL", f"exit {got.returncode}, wanted {want.returncode}; line {at + 1}: {a[at:at + 1]} instead of {b[at:at + 1]}\n{got.stderr[:1500]}"


if __name__ == "__main__":
    count, first = int((sys.argv[1:] or [60])[0]), int((sys.argv[2:] or [1])[0])
    with tempfile.TemporaryDirectory() as tmp, cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as pool:
        done = list(pool.map(lambda s: one(s, tmp), range(first, first + count)))
        bad = [d for d in done if d[1] == "FAIL"]
        for seed, _, why in bad[:4]:
            keep = pathlib.Path(tempfile.gettempdir()) / f"views{seed}.sq"
            keep.write_text((pathlib.Path(tmp) / f"views{seed}.sq").read_text())
            print(f"seed {seed} ({keep}): {why}")
    none = [d for d in done if d[1] == "none"]
    print(f"{count - len(bad) - len(none)} of {count} programs do the same with names that look in place ({len(none)} do not compile)")
    # If most of them were none, this would test nothing.
    if len(none) > count // 5: print(none[0][2])
    sys.exit(bool(bad) or len(none) > count // 5)
