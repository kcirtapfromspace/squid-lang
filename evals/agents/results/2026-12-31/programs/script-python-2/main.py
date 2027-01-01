import re
import sys

KEYWORDS = {'let', 'set', 'print', 'if', 'else', 'while', 'end', 'fn', 'return', 'call'}
NAME_RE = re.compile(r'[A-Za-z]+')
INT_RE = re.compile(r'-?[0-9]+')
LO = -(1 << 63)
HI = (1 << 63) - 1


class RunErr(Exception):
    def __init__(self, line):
        Exception.__init__(self, line)
        self.line = line


class Scope:
    __slots__ = ('vars', 'parent')

    def __init__(self, parent):
        self.vars = {}
        self.parent = parent


GLOBAL = None
FUNCS = {}  # name -> (params, body, end_line)


def tokenize(s):
    toks = []
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c in ' \t\r':
            i += 1
        elif c in '()':
            toks.append(c)
            i += 1
        elif c == '"':
            j = s.find('"', i + 1)
            if j < 0:
                raise ValueError('unterminated string')
            toks.append(s[i:j + 1])
            i = j + 1
        else:
            j = i
            while j < n and s[j] not in ' \t\r()"':
                j += 1
            toks.append(s[i:j])
            i = j
    return toks


# ---------- parsing ----------

def parse_expr(toks, i):
    t = toks[i]
    if t == '(':
        if toks[i + 1] == 'call':
            name = toks[i + 2]
            if not NAME_RE.fullmatch(name) or name in KEYWORDS:
                raise ValueError('bad function name')
            i += 3
            args = []
            while toks[i] != ')':
                e, i = parse_expr(toks, i)
                args.append(e)
            return ('call', name, args), i + 1
        left, i = parse_expr(toks, i + 1)
        op = toks[i]
        if op not in ('+', '-', '*', '/', '<', '=='):
            raise ValueError('bad operator')
        right, i = parse_expr(toks, i + 1)
        if toks[i] != ')':
            raise ValueError('expected )')
        return ('bin', op, left, right), i + 1
    if t.startswith('"'):
        return ('lit', t[1:-1]), i + 1
    if INT_RE.fullmatch(t):
        v = int(t)
        if LO <= v <= HI:
            return ('lit', v), i + 1
        return ('bad',), i + 1
    if NAME_RE.fullmatch(t) and t not in KEYWORDS:
        return ('var', t), i + 1
    raise ValueError('bad expression')


def parse_full(toks, start):
    e, i = parse_expr(toks, start)
    if i != len(toks):
        raise ValueError('trailing tokens')
    return e


def parse_block(lines, pos, terms):
    """Parse statements until a terminator keyword in terms (or end of input).
    Returns (stmts, pos_of_terminator_or_len, terminator_keyword_or_None)."""
    stmts = []
    n = len(lines)
    while pos < n:
        ln, toks = lines[pos]
        if toks[0] in terms:
            return stmts, pos, toks[0]
        st, pos = parse_stmt(lines, pos)
        if st is not None:
            stmts.append(st)
    return stmts, pos, None


def parse_stmt(lines, pos):
    ln = lines[pos][0]
    try:
        return _parse_stmt(lines, pos)
    except (ValueError, IndexError):
        raise RunErr(ln)


def _parse_stmt(lines, pos):
    ln, toks = lines[pos]
    kw = toks[0]
    if kw in ('let', 'set'):
        if len(toks) < 2 or not NAME_RE.fullmatch(toks[1]) or toks[1] in KEYWORDS:
            raise ValueError('bad name')
        e = parse_full_from(toks, 2)
        return (kw, ln, toks[1], e), pos + 1
    if kw in ('print', 'return'):
        e = parse_full_from(toks, 1)
        return (kw, ln, e), pos + 1
    if kw in ('if', 'while'):
        cond = parse_full_from(toks, 1)
        body, p, term = parse_block(lines, pos + 1, ('else', 'end') if kw == 'if' else ('end',))
        if term is None:
            raise ValueError('missing end')
        if kw == 'while':
            return ('while', ln, cond, body), p + 1
        els = []
        if term == 'else':
            els, p, term = parse_block(lines, p + 1, ('end',))
            if term is None:
                raise ValueError('missing end')
        return ('if', ln, cond, body, els), p + 1
    if kw == 'fn':
        name = toks[1]
        if not NAME_RE.fullmatch(name) or name in KEYWORDS:
            raise ValueError('bad fn name')
        params = toks[2:]
        for p_ in params:
            if not NAME_RE.fullmatch(p_) or p_ in KEYWORDS:
                raise ValueError('bad param')
        if len(set(params)) != len(params):
            raise ValueError('duplicate param')
        body, p, term = parse_block(lines, pos + 1, ('end',))
        if term is None:
            raise ValueError('missing end')
        end_ln = lines[p][0]
        if name in FUNCS:
            raise ValueError('duplicate function')
        FUNCS[name] = (params, body, end_ln)
        return None, p + 1
    raise ValueError('unexpected keyword')


def parse_full_from(toks, start):
    return parse_full(toks, start)


# ---------- execution ----------

def find(scope, name):
    while scope is not None:
        if name in scope.vars:
            return scope
        scope = scope.parent
    return None


def tdiv(a, b):
    q = abs(a) // abs(b)
    return q if (a < 0) == (b < 0) else -q


def check_range(v, ln):
    if v < LO or v > HI:
        raise RunErr(ln)
    return v


def binop(op, l, r, ln):
    if op == '+':
        if type(l) is int and type(r) is int:
            return check_range(l + r, ln)
        if type(l) is str and type(r) is str:
            return l + r
        raise RunErr(ln)
    if op in ('-', '*', '/', '<'):
        if type(l) is not int or type(r) is not int:
            raise RunErr(ln)
        if op == '-':
            return check_range(l - r, ln)
        if op == '*':
            return check_range(l * r, ln)
        if op == '/':
            if r == 0:
                raise RunErr(ln)
            return check_range(tdiv(l, r), ln)
        return 1 if l < r else 0
    if op == '==':
        if type(l) is not type(r):
            raise RunErr(ln)
        return 1 if l == r else 0
    raise RunErr(ln)


def ev(e, scope, ln):
    k = e[0]
    if k == 'lit':
        return e[1]
    if k == 'var':
        s = find(scope, e[1])
        if s is None:
            raise RunErr(ln)
        return s.vars[e[1]]
    if k == 'bin':
        l = ev(e[2], scope, ln)
        r = ev(e[3], scope, ln)
        return binop(e[1], l, r, ln)
    if k == 'call':
        args = [ev(a, scope, ln) for a in e[2]]
        return call_fn(e[1], args, ln)
    raise RunErr(ln)


def call_fn(name, args, ln):
    f = FUNCS.get(name)
    if f is None or len(f[0]) != len(args):
        raise RunErr(ln)
    params, body, end_ln = f
    sc = Scope(GLOBAL)
    sc.vars = dict(zip(params, args))
    r = exec_block(body, sc)
    if r is None:
        raise RunErr(end_ln)
    return r[1]


def exec_block(stmts, scope):
    for st in stmts:
        r = exec_stmt(st, scope)
        if r is not None:
            return r
    return None


def exec_stmt(st, scope):
    k = st[0]
    if k == 'let':
        ln, name, e = st[1], st[2], st[3]
        v = ev(e, scope, ln)
        if name in scope.vars:
            raise RunErr(ln)
        scope.vars[name] = v
        return None
    if k == 'set':
        ln, name, e = st[1], st[2], st[3]
        v = ev(e, scope, ln)
        s = find(scope, name)
        if s is None:
            raise RunErr(ln)
        s.vars[name] = v
        return None
    if k == 'print':
        ln, e = st[1], st[2]
        v = ev(e, scope, ln)
        sys.stdout.write(v if type(v) is str else str(v))
        sys.stdout.write('\n')
        return None
    if k == 'return':
        ln, e = st[1], st[2]
        v = ev(e, scope, ln)
        return ('ret', v, ln)
    if k == 'if':
        ln, cond, then_b, else_b = st[1], st[2], st[3], st[4]
        c = ev(cond, scope, ln)
        if type(c) is not int:
            raise RunErr(ln)
        branch = then_b if c != 0 else else_b
        return exec_block(branch, Scope(scope))
    if k == 'while':
        ln, cond, body = st[1], st[2], st[3]
        while True:
            c = ev(cond, scope, ln)
            if type(c) is not int:
                raise RunErr(ln)
            if c == 0:
                return None
            r = exec_block(body, Scope(scope))
            if r is not None:
                return r
    raise RunErr(st[1])


def main():
    global GLOBAL
    data = sys.stdin.buffer.read().decode('latin-1')
    lines = []
    status = 0
    err_line = None
    try:
        for ln, text in enumerate(data.split('\n'), 1):
            try:
                toks = tokenize(text)
            except ValueError:
                raise RunErr(ln)
            if toks:
                lines.append((ln, toks))

        top, _, _ = parse_block(lines, 0, ())

        GLOBAL = Scope(None)
        r = exec_block(top, GLOBAL)
        if r is not None:
            raise RunErr(r[2])
    except RunErr as e:
        status = 2
        err_line = e.line
    finally:
        sys.stdout.flush()

    if status != 0:
        sys.stderr.write('ERROR %d\n' % err_line)
        sys.stderr.flush()
    sys.exit(status)


if __name__ == '__main__':
    sys.setrecursionlimit(20000)
    main()
