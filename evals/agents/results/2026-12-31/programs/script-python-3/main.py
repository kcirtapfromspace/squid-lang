import sys
import threading

KEYWORDS = {'let', 'set', 'print', 'if', 'else', 'while', 'end', 'fn', 'return', 'call'}
INT_MIN = -(1 << 63)
INT_MAX = (1 << 63) - 1


class SyntaxErr(Exception):
    pass


class RunError(Exception):
    def __init__(self, line):
        super().__init__(line)
        self.line = line


class ReturnSignal(Exception):
    def __init__(self, value, line):
        super().__init__(line)
        self.value = value
        self.line = line


def is_digit(c):
    return '0' <= c <= '9'


def is_letter(c):
    return ('a' <= c <= 'z') or ('A' <= c <= 'Z')


def tokenize(text, lineno):
    toks = []
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if c in ' \t\r':
            i += 1
        elif c == '(':
            toks.append(('LP', '('))
            i += 1
        elif c == ')':
            toks.append(('RP', ')'))
            i += 1
        elif c == '"':
            j = text.find('"', i + 1)
            if j < 0:
                raise SyntaxErr(lineno)
            toks.append(('STR', text[i + 1:j]))
            i = j + 1
        elif is_letter(c):
            j = i
            while j < n and is_letter(text[j]):
                j += 1
            toks.append(('NAME', text[i:j]))
            i = j
        elif is_digit(c):
            j = i
            while j < n and is_digit(text[j]):
                j += 1
            toks.append(('INT', int(text[i:j])))
            i = j
        elif c == '-' and i + 1 < n and is_digit(text[i + 1]):
            j = i + 1
            while j < n and is_digit(text[j]):
                j += 1
            toks.append(('INT', -int(text[i + 1:j])))
            i = j
        elif c == '=' and i + 1 < n and text[i + 1] == '=':
            toks.append(('OP', '=='))
            i += 2
        elif c in '+-*/<':
            toks.append(('OP', c))
            i += 1
        else:
            raise SyntaxErr(lineno)
    return toks


def parse_expr(toks, pos, lineno):
    if pos >= len(toks):
        raise SyntaxErr(lineno)
    kind, val = toks[pos]
    if kind in ('INT', 'STR'):
        return ('lit', val, lineno), pos + 1
    if kind == 'NAME':
        if val in KEYWORDS:
            raise SyntaxErr(lineno)
        return ('var', val, lineno), pos + 1
    if kind == 'LP':
        pos += 1
        if toks[pos] == ('NAME', 'call'):
            pos += 1
            fname = toks[pos][1]
            pos += 1
            args = []
            while toks[pos][0] != 'RP':
                a, pos = parse_expr(toks, pos, lineno)
                args.append(a)
            return ('call', fname, args, lineno), pos + 1
        left, pos = parse_expr(toks, pos, lineno)
        k2, v2 = toks[pos]
        if k2 == 'OP':
            op = v2
            pos += 1
        elif k2 == 'INT' and v2 < 0:
            # "( a -1 )": the minus was glued to the literal; it is the operator.
            op = '-'
            toks[pos] = ('INT', -v2)
        else:
            raise SyntaxErr(lineno)
        right, pos = parse_expr(toks, pos, lineno)
        if toks[pos][0] != 'RP':
            raise SyntaxErr(lineno)
        return ('bin', op, left, right, lineno), pos + 1
    raise SyntaxErr(lineno)


class Parser:
    def __init__(self, lines):
        self.lines = lines  # list of (lineno, tokens), nonblank only
        self.i = 0
        self.functions = {}

    def parse_block(self, terminators):
        stmts = []
        while self.i < len(self.lines):
            lineno, toks = self.lines[self.i]
            first = toks[0]
            if first[0] == 'NAME' and first[1] in terminators:
                self.i += 1
                return stmts, first[1], lineno
            st = self.parse_stmt()
            if st is not None:
                stmts.append(st)
        return stmts, None, None

    def parse_stmt(self):
        lineno, toks = self.lines[self.i]
        self.i += 1
        kw = toks[0][1]
        if kw in ('let', 'set'):
            name = toks[1][1]
            e, _ = parse_expr(toks, 2, lineno)
            return (kw, lineno, name, e)
        if kw == 'print':
            e, _ = parse_expr(toks, 1, lineno)
            return ('print', lineno, e)
        if kw == 'return':
            e, _ = parse_expr(toks, 1, lineno)
            return ('return', lineno, e)
        if kw == 'if':
            cond, _ = parse_expr(toks, 1, lineno)
            then, term, _ = self.parse_block(('end', 'else'))
            els = []
            if term == 'else':
                els, _, _ = self.parse_block(('end',))
            return ('if', lineno, cond, then, els)
        if kw == 'while':
            cond, _ = parse_expr(toks, 1, lineno)
            body, _, _ = self.parse_block(('end',))
            return ('while', lineno, cond, body)
        if kw == 'fn':
            name = toks[1][1]
            params = [t[1] for t in toks[2:]]
            body, _, endline = self.parse_block(('end',))
            self.functions[name] = (params, body, endline)
            return None
        raise SyntaxErr(lineno)


class Scope:
    __slots__ = ('vars', 'parent')

    def __init__(self, vars, parent):
        self.vars = vars
        self.parent = parent


def check_int_range(v, lineno):
    if v < INT_MIN or v > INT_MAX:
        raise RunError(lineno)
    return v


def require_int(v, lineno):
    if type(v) is not int:
        raise RunError(lineno)
    return v


class Interp:
    def __init__(self, functions, out):
        self.functions = functions
        self.globals = Scope({}, None)
        self.out = out

    def run_block(self, stmts, scope):
        for st in stmts:
            self.exec(st, scope)

    def exec(self, st, scope):
        k = st[0]
        if k == 'let':
            _, ln, name, e = st
            v = self.eval(e, scope)
            if name in scope.vars:
                raise RunError(ln)
            scope.vars[name] = v
        elif k == 'set':
            _, ln, name, e = st
            v = self.eval(e, scope)
            s = scope
            while s is not None and name not in s.vars:
                s = s.parent
            if s is None:
                raise RunError(ln)
            s.vars[name] = v
        elif k == 'print':
            _, ln, e = st
            v = self.eval(e, scope)
            if type(v) is int:
                self.out.write(str(v) + "\n")
            else:
                self.out.write(v + "\n")
        elif k == 'if':
            _, ln, cond, then, els = st
            c = require_int(self.eval(cond, scope), ln)
            if c != 0:
                self.run_block(then, Scope({}, scope))
            else:
                self.run_block(els, Scope({}, scope))
        elif k == 'while':
            _, ln, cond, body = st
            while True:
                c = require_int(self.eval(cond, scope), ln)
                if c == 0:
                    break
                self.run_block(body, Scope({}, scope))
        elif k == 'return':
            _, ln, e = st
            v = self.eval(e, scope)
            raise ReturnSignal(v, ln)
        else:
            raise RunError(st[1])

    def eval(self, e, scope):
        k = e[0]
        if k == 'lit':
            return e[1]
        if k == 'var':
            _, name, ln = e
            s = scope
            while s is not None:
                if name in s.vars:
                    return s.vars[name]
                s = s.parent
            raise RunError(ln)
        if k == 'call':
            _, name, argnodes, ln = e
            args = [self.eval(a, scope) for a in argnodes]
            if name not in self.functions:
                raise RunError(ln)
            params, body, endline = self.functions[name]
            if len(args) != len(params):
                raise RunError(ln)
            fscope = Scope(dict(zip(params, args)), self.globals)
            try:
                self.run_block(body, fscope)
            except ReturnSignal as r:
                return r.value
            raise RunError(endline)
        if k == 'bin':
            _, op, le, re_, ln = e
            l = self.eval(le, scope)
            r = self.eval(re_, scope)
            if op == '+':
                if type(l) is int and type(r) is int:
                    return check_int_range(l + r, ln)
                if type(l) is str and type(r) is str:
                    return l + r
                raise RunError(ln)
            if op in ('-', '*', '/'):
                if type(l) is not int or type(r) is not int:
                    raise RunError(ln)
                if op == '-':
                    return check_int_range(l - r, ln)
                if op == '*':
                    return check_int_range(l * r, ln)
                if r == 0:
                    raise RunError(ln)
                q = abs(l) // abs(r)
                if (l < 0) != (r < 0):
                    q = -q
                return check_int_range(q, ln)
            if op == '<':
                if type(l) is not int or type(r) is not int:
                    raise RunError(ln)
                return 1 if l < r else 0
            if op == '==':
                if type(l) is not type(r):
                    raise RunError(ln)
                return 1 if l == r else 0
            raise RunError(ln)
        raise RunError(0)


def run(code_holder):
    data = sys.stdin.read()
    lines = []
    for idx, text in enumerate(data.split('\n')):
        toks = tokenize(text, idx + 1)
        if toks:
            lines.append((idx + 1, toks))
    parser = Parser(lines)
    stmts, _, _ = parser.parse_block(())
    out = sys.stdout
    interp = Interp(parser.functions, out)
    try:
        interp.run_block(stmts, interp.globals)
        code_holder.append(0)
    except RunError as e:
        out.flush()
        sys.stderr.write("ERROR %d\n" % e.line)
        code_holder.append(2)
    except ReturnSignal as r:
        out.flush()
        sys.stderr.write("ERROR %d\n" % r.line)
        code_holder.append(2)
    out.flush()


def main():
    sys.setrecursionlimit(1000000)
    threading.stack_size(512 * 1024 * 1024)
    code_holder = []
    t = threading.Thread(target=run, args=(code_holder,))
    t.start()
    t.join()
    sys.exit(code_holder[0] if code_holder else 1)


if __name__ == '__main__':
    main()
