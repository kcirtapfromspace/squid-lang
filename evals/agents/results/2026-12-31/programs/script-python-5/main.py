import re
import sys
import threading

INT_MIN = -(1 << 63)
INT_MAX = (1 << 63) - 1
INT_RE = re.compile(r'-?[0-9]+')


class Err(Exception):
    """Runtime (or static) error at a given source line."""

    def __init__(self, line):
        super().__init__(line)
        self.line = line


class Ret(Exception):
    """Return signal carrying the value and the line of the return."""

    def __init__(self, value, line):
        super().__init__(line)
        self.value = value
        self.line = line


def tokenize(line):
    toks = []
    i = 0
    n = len(line)
    while i < n:
        c = line[i]
        if c in ' \t\r':
            i += 1
        elif c in '()':
            toks.append(c)
            i += 1
        elif c == '"':
            j = line.find('"', i + 1)
            if j < 0:
                j = n - 1
            toks.append(line[i:j + 1])
            i = j + 1
        else:
            j = i
            while j < n and line[j] not in ' \t\r()"':
                j += 1
            toks.append(line[i:j])
            i = j
    return toks


def parse_expr(toks, i, line):
    if i >= len(toks):
        raise Err(line)
    t = toks[i]
    if t == '(':
        if i + 1 < len(toks) and toks[i + 1] == 'call':
            if i + 2 >= len(toks):
                raise Err(line)
            name = toks[i + 2]
            j = i + 3
            args = []
            while j < len(toks) and toks[j] != ')':
                node, j = parse_expr(toks, j, line)
                args.append(node)
            if j >= len(toks):
                raise Err(line)
            return ('call', name, args), j + 1
        left, j = parse_expr(toks, i + 1, line)
        if j >= len(toks):
            raise Err(line)
        op = toks[j]
        right, k = parse_expr(toks, j + 1, line)
        if k >= len(toks) or toks[k] != ')':
            raise Err(line)
        return ('bin', op, left, right), k + 1
    if t.startswith('"'):
        s = t[1:]
        if s.endswith('"'):
            s = s[:-1]
        return ('str', s), i + 1
    if INT_RE.fullmatch(t):
        return ('int', int(t)), i + 1
    return ('var', t), i + 1


def expr_from(toks, line):
    node, i = parse_expr(toks, 0, line)
    if i != len(toks):
        raise Err(line)
    return node


def parse_program(entries):
    """entries: list of (lineno, tokens) for nonblank lines.
    Returns (top-level statements, function table)."""
    funcs = {}

    def block(pos, terms):
        stmts = []
        while True:
            if pos >= len(entries):
                raise Err(entries[-1][0])
            line, toks = entries[pos]
            kw = toks[0]
            if kw in ('else', 'end'):
                if kw in terms:
                    return stmts, pos + 1, kw, line
                raise Err(line)
            pos, st = statement(pos)
            if st is not None:
                stmts.append(st)

    def statement(pos):
        line, toks = entries[pos]
        kw = toks[0]
        if kw == 'let':
            return pos + 1, ('let', line, toks[1], expr_from(toks[2:], line))
        if kw == 'set':
            return pos + 1, ('set', line, toks[1], expr_from(toks[2:], line))
        if kw == 'print':
            return pos + 1, ('print', line, expr_from(toks[1:], line))
        if kw == 'return':
            return pos + 1, ('return', line, expr_from(toks[1:], line))
        if kw == 'if':
            cond = expr_from(toks[1:], line)
            then, p2, k2, _ = block(pos + 1, ('else', 'end'))
            if k2 == 'else':
                els, p3, _, _ = block(p2, ('end',))
                return p3, ('if', line, cond, then, els)
            return p2, ('if', line, cond, then, None)
        if kw == 'while':
            cond = expr_from(toks[1:], line)
            body, p2, _, _ = block(pos + 1, ('end',))
            return p2, ('while', line, cond, body)
        if kw == 'fn':
            name = toks[1]
            params = toks[2:]
            body, p2, _, end_line = block(pos + 1, ('end',))
            funcs[name] = (params, body, end_line)
            return p2, None
        raise Err(line)

    top = []
    pos = 0
    while pos < len(entries):
        pos, st = statement(pos)
        if st is not None:
            top.append(st)
    return top, funcs


def check_int(v, line):
    if not (INT_MIN <= v <= INT_MAX):
        raise Err(line)
    return v


class Interp:
    def __init__(self, funcs):
        self.funcs = funcs
        self.top = {}

    def find(self, name, scopes):
        for d in reversed(scopes):
            if name in d:
                return d
        if scopes[0] is not self.top and name in self.top:
            return self.top
        return None

    def ev(self, e, scopes, line):
        t = e[0]
        if t == 'int':
            return check_int(e[1], line)
        if t == 'str':
            return e[1]
        if t == 'var':
            d = self.find(e[1], scopes)
            if d is None:
                raise Err(line)
            return d[e[1]]
        if t == 'call':
            args = [self.ev(a, scopes, line) for a in e[2]]
            return self.call(e[1], args, line)
        if t == 'bin':
            op = e[1]
            left = self.ev(e[2], scopes, line)
            right = self.ev(e[3], scopes, line)
            return self.binop(op, left, right, line)
        raise Err(line)

    def binop(self, op, l, r, line):
        if op == '+':
            if type(l) is int and type(r) is int:
                return check_int(l + r, line)
            if type(l) is str and type(r) is str:
                return l + r
            raise Err(line)
        if op in ('-', '*', '/'):
            if type(l) is not int or type(r) is not int:
                raise Err(line)
            if op == '-':
                return check_int(l - r, line)
            if op == '*':
                return check_int(l * r, line)
            if r == 0:
                raise Err(line)
            q = abs(l) // abs(r)
            if (l < 0) != (r < 0):
                q = -q
            return check_int(q, line)
        if op == '<':
            if type(l) is not int or type(r) is not int:
                raise Err(line)
            return 1 if l < r else 0
        if op == '==':
            if type(l) is not type(r):
                raise Err(line)
            return 1 if l == r else 0
        raise Err(line)

    def call(self, name, args, line):
        if name not in self.funcs:
            raise Err(line)
        params, body, end_line = self.funcs[name]
        if len(args) != len(params):
            raise Err(line)
        frame = [dict(zip(params, args))]
        try:
            self.exec_list(body, frame)
        except Ret as r:
            return r.value
        raise Err(end_line)

    def run_block(self, stmts, scopes):
        scopes.append({})
        try:
            self.exec_list(stmts, scopes)
        finally:
            scopes.pop()

    def exec_list(self, stmts, scopes):
        for st in stmts:
            self.exec_stmt(st, scopes)

    def exec_stmt(self, st, scopes):
        kind = st[0]
        line = st[1]
        if kind == 'let':
            v = self.ev(st[3], scopes, line)
            d = scopes[-1]
            if st[2] in d:
                raise Err(line)
            d[st[2]] = v
        elif kind == 'set':
            v = self.ev(st[3], scopes, line)
            d = self.find(st[2], scopes)
            if d is None:
                raise Err(line)
            d[st[2]] = v
        elif kind == 'print':
            v = self.ev(st[2], scopes, line)
            if type(v) is int:
                sys.stdout.write(str(v) + "\n")
            else:
                sys.stdout.write(v + "\n")
        elif kind == 'return':
            v = self.ev(st[2], scopes, line)
            raise Ret(v, line)
        elif kind == 'if':
            c = self.ev(st[2], scopes, line)
            if type(c) is not int:
                raise Err(line)
            if c != 0:
                self.run_block(st[3], scopes)
            elif st[4] is not None:
                self.run_block(st[4], scopes)
        elif kind == 'while':
            while True:
                c = self.ev(st[2], scopes, line)
                if type(c) is not int:
                    raise Err(line)
                if c == 0:
                    break
                self.run_block(st[3], scopes)
        else:
            raise Err(line)


def main():
    data = sys.stdin.buffer.read().decode('latin-1')
    entries = []
    for idx, raw in enumerate(data.split('\n')):
        toks = tokenize(raw)
        if toks:
            entries.append((idx + 1, toks))

    result = {'code': 0}
    try:
        top, funcs = parse_program(entries)
        interp = Interp(funcs)
        scopes = [interp.top]
        try:
            interp.exec_list(top, scopes)
        except Ret as r:
            raise Err(r.line)
    except Err as e:
        sys.stdout.flush()
        sys.stderr.write("ERROR %d\n" % e.line)
        sys.stderr.flush()
        result['code'] = 2
    sys.stdout.flush()
    result_code = result['code']
    return result_code


if __name__ == '__main__':
    sys.setrecursionlimit(100000)
    threading.stack_size(256 * 1024 * 1024)
    box = {'code': 0}

    def runner():
        box['code'] = main()

    t = threading.Thread(target=runner)
    t.start()
    t.join()
    sys.exit(box['code'])
