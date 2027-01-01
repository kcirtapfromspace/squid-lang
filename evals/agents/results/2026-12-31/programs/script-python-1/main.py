import re
import sys

INT_MIN = -(1 << 63)
INT_MAX = (1 << 63) - 1

OUT = []
FUNCS = {}
GLOBAL = None


class RunError(Exception):
    def __init__(self, line):
        Exception.__init__(self)
        self.line = line


class ReturnSignal(Exception):
    def __init__(self, value, line):
        Exception.__init__(self)
        self.value = value
        self.line = line


class Scope:
    def __init__(self, parent):
        self.vars = {}
        self.parent = parent


class Func:
    def __init__(self, name, params, body, end_line):
        self.name = name
        self.params = params
        self.body = body
        self.end_line = end_line


TOKEN_SEPS = ' \t\r()"+*/<='


def tokenize(s):
    toks = []
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c in ' \t\r':
            i += 1
        elif c in '()':
            toks.append(('P', c))
            i += 1
        elif c == '"':
            j = s.find('"', i + 1)
            if j < 0:
                j = n
            toks.append(('S', s[i + 1:j]))
            i = j + 1
        elif c == '=' and s.startswith('==', i):
            toks.append(('W', '=='))
            i += 2
        elif c in '+*/<=':
            toks.append(('W', c))
            i += 1
        else:
            j = i
            while j < n and s[j] not in TOKEN_SEPS:
                j += 1
            toks.append(('W', s[i:j]))
            i = j
    return toks


def make_lit(text, line):
    v = int(text)
    if INT_MIN <= v <= INT_MAX:
        return ('lit', v)
    return ('bad', line)


def parse_expr(toks, p, line):
    if p >= len(toks):
        return ('bad', line), p
    k, tx = toks[p]
    if k == 'S':
        return ('lit', tx), p + 1
    if k == 'W':
        if re.fullmatch(r'-?[0-9]+', tx):
            return make_lit(tx, line), p + 1
        if re.fullmatch(r'[A-Za-z]+', tx):
            return ('var', tx), p + 1
        return ('bad', line), p + 1
    if tx == '(':
        if p + 1 < len(toks) and toks[p + 1] == ('W', 'call'):
            name = toks[p + 2][1]
            p += 3
            args = []
            while p < len(toks) and toks[p] != ('P', ')'):
                a, p = parse_expr(toks, p, line)
                args.append(a)
            return ('call', name, args), p + 1
        left, p = parse_expr(toks, p + 1, line)
        k2, t2 = toks[p]
        if k2 == 'W' and re.fullmatch(r'-[0-9]+', t2):
            # operator '-' written directly before a number, e.g. "( a -1 )"
            op = '-'
            right = make_lit(t2[1:], line)
            p += 1
        else:
            op = t2
            p += 1
            right, p = parse_expr(toks, p, line)
        return ('bin', op, left, right), p + 1
    return ('bad', line), p + 1


class Parser:
    def __init__(self, lines):
        self.lines = lines
        self.i = 0

    def block(self):
        stmts = []
        L = self.lines
        while self.i < len(L):
            line, toks = L[self.i]
            kw = toks[0][1] if toks[0][0] == 'W' else None
            if kw in ('end', 'else'):
                return stmts, kw
            self.i += 1
            if kw == 'let' or kw == 'set':
                e, _ = parse_expr(toks, 2, line)
                stmts.append((kw, line, toks[1][1], e))
            elif kw == 'print':
                e, _ = parse_expr(toks, 1, line)
                stmts.append(('print', line, e))
            elif kw == 'return':
                e, _ = parse_expr(toks, 1, line)
                stmts.append(('return', line, e))
            elif kw == 'if':
                cond, _ = parse_expr(toks, 1, line)
                then, term = self.block()
                els = None
                if term == 'else':
                    self.i += 1
                    els, _ = self.block()
                self.i += 1  # the closing end
                stmts.append(('if', line, cond, then, els))
            elif kw == 'while':
                cond, _ = parse_expr(toks, 1, line)
                body, _ = self.block()
                self.i += 1  # the closing end
                stmts.append(('while', line, cond, body))
            elif kw == 'fn':
                name = toks[1][1]
                params = [t[1] for t in toks[2:]]
                body, _ = self.block()
                end_line = L[self.i][0] if self.i < len(L) else line
                self.i += 1
                FUNCS[name] = Func(name, params, body, end_line)
            else:
                pass
        return stmts, None


def find_scope(sc, name):
    while sc is not None:
        if name in sc.vars:
            return sc
        sc = sc.parent
    return None


def binop(op, l, r, line):
    if op == '==':
        if type(l) is not type(r):
            raise RunError(line)
        return 1 if l == r else 0
    if op == '+' and type(l) is str and type(r) is str:
        return l + r
    if type(l) is not int or type(r) is not int:
        raise RunError(line)
    if op == '+':
        v = l + r
    elif op == '-':
        v = l - r
    elif op == '*':
        v = l * r
    elif op == '/':
        if r == 0:
            raise RunError(line)
        q = abs(l) // abs(r)
        v = q if (l < 0) == (r < 0) else -q
    elif op == '<':
        return 1 if l < r else 0
    else:
        raise RunError(line)
    if not (INT_MIN <= v <= INT_MAX):
        raise RunError(line)
    return v


def ev(e, sc, line):
    tag = e[0]
    if tag == 'lit':
        return e[1]
    if tag == 'var':
        s = find_scope(sc, e[1])
        if s is None:
            raise RunError(line)
        return s.vars[e[1]]
    if tag == 'bin':
        l = ev(e[2], sc, line)
        r = ev(e[3], sc, line)
        return binop(e[1], l, r, line)
    if tag == 'call':
        args = [ev(a, sc, line) for a in e[2]]
        f = FUNCS.get(e[1])
        if f is None or len(f.params) != len(args):
            raise RunError(line)
        return call(f, args)
    raise RunError(line)


def call(f, args):
    sc = Scope(GLOBAL)
    sc.vars = dict(zip(f.params, args))
    try:
        exec_block(f.body, sc)
    except ReturnSignal as r:
        return r.value
    raise RunError(f.end_line)


def cond(e, sc, line):
    v = ev(e, sc, line)
    if type(v) is not int:
        raise RunError(line)
    return v != 0


def exec_block(stmts, sc):
    for s in stmts:
        exec_stmt(s, sc)


def exec_stmt(s, sc):
    k = s[0]
    line = s[1]
    if k == 'let':
        v = ev(s[3], sc, line)
        if s[2] in sc.vars:
            raise RunError(line)
        sc.vars[s[2]] = v
    elif k == 'set':
        v = ev(s[3], sc, line)
        t = find_scope(sc, s[2])
        if t is None:
            raise RunError(line)
        t.vars[s[2]] = v
    elif k == 'print':
        v = ev(s[2], sc, line)
        OUT.append((v if type(v) is str else str(v)) + '\n')
    elif k == 'if':
        if cond(s[2], sc, line):
            exec_block(s[3], Scope(sc))
        elif s[4] is not None:
            exec_block(s[4], Scope(sc))
    elif k == 'while':
        while cond(s[2], sc, line):
            exec_block(s[3], Scope(sc))
    elif k == 'return':
        v = ev(s[2], sc, line)
        raise ReturnSignal(v, line)


def flush_out():
    sys.stdout.buffer.write(''.join(OUT).encode('latin-1'))
    sys.stdout.buffer.flush()


def fail(line):
    flush_out()
    sys.stderr.write("ERROR %d\n" % line)
    sys.stderr.flush()
    sys.exit(2)


def main():
    global GLOBAL
    sys.setrecursionlimit(20000)
    data = sys.stdin.buffer.read().decode('latin-1')
    lines = []
    for n, raw in enumerate(data.split('\n'), 1):
        toks = tokenize(raw)
        if toks:
            lines.append((n, toks))
    p = Parser(lines)
    stmts = []
    while p.i < len(lines):
        s, term = p.block()
        stmts.extend(s)
        if term is not None:
            p.i += 1  # stray terminator at top level; skip it
    GLOBAL = Scope(None)
    try:
        exec_block(stmts, GLOBAL)
    except RunError as e:
        fail(e.line)
    except ReturnSignal as e:
        fail(e.line)
    flush_out()
    sys.exit(0)


if __name__ == '__main__':
    main()
