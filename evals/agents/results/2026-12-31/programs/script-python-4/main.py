import re
import sys
import threading

INT_MIN = -(1 << 63)
INT_MAX = (1 << 63) - 1
KEYWORDS = {"let", "set", "print", "if", "else", "while", "end", "fn", "return", "call"}
OPS = {"+", "-", "*", "/", "<", "=="}
INT_RE = re.compile(r"-?[0-9]+\Z")
NAME_RE = re.compile(r"[A-Za-z]+\Z")

FUNCS = {}
GLOBAL = {}
OUT = sys.stdout


class Fail(Exception):
    def __init__(self, line=None):
        super().__init__(line)
        self.line = line


class Ret(Exception):
    def __init__(self, value):
        super().__init__()
        self.value = value


class Ctx:
    def __init__(self, stack, is_func):
        self.stack = stack      # list of block frames, innermost last
        self.is_func = is_func


def is_value(tok):
    return tok == ")" or tok[0] == '"' or tok[0].isalnum() or (tok[0] == "-" and len(tok) > 1)


def tokenize(s):
    toks = []
    i = 0
    n = len(s)
    space = True
    while i < n:
        c = s[i]
        if c == " " or c == "\t":
            space = True
            i += 1
            continue
        prev_val = bool(toks) and is_value(toks[-1])
        if c == "(" or c == ")":
            toks.append(c)
            i += 1
        elif c == '"':
            j = s.find('"', i + 1)
            if j < 0:
                j = n - 1
            toks.append(s[i:j + 1])
            i = j + 1
        elif c in "+*/<":
            toks.append(c)
            i += 1
        elif c == "=":
            toks.append("==")
            i += 2
        elif c == "-":
            if i + 1 < n and s[i + 1].isdigit() and not (prev_val and not space):
                j = i + 1
                while j < n and s[j].isdigit():
                    j += 1
                toks.append(s[i:j])
                i = j
            else:
                toks.append("-")
                i += 1
        else:
            j = i
            while j < n and s[j].isalnum():
                j += 1
            if j == i:
                j = i + 1
            toks.append(s[i:j])
            i = j
        space = False
    return toks


def chk(v):
    if INT_MIN <= v <= INT_MAX:
        return v
    raise Fail()


def parse_expr(t, i):
    if i >= len(t):
        raise Fail()
    tok = t[i]
    if tok == "(":
        if i + 1 < len(t) and t[i + 1] == "call":
            if i + 2 >= len(t) or not NAME_RE.match(t[i + 2]) or t[i + 2] in KEYWORDS:
                raise Fail()
            name = t[i + 2]
            j = i + 3
            args = []
            while True:
                if j >= len(t):
                    raise Fail()
                if t[j] == ")":
                    break
                a, j = parse_expr(t, j)
                args.append(a)
            return ("call", name, args), j + 1
        left, j = parse_expr(t, i + 1)
        if j >= len(t) or t[j] not in OPS:
            raise Fail()
        op = t[j]
        right, j = parse_expr(t, j + 1)
        if j >= len(t) or t[j] != ")":
            raise Fail()
        return ("bin", op, left, right), j + 1
    if tok[0] == '"':
        if len(tok) >= 2 and tok.endswith('"'):
            return ("str", tok[1:-1]), i + 1
        raise Fail()
    if INT_RE.match(tok):
        v = int(tok)
        if not (INT_MIN <= v <= INT_MAX):
            raise Fail()
        return ("int", v), i + 1
    if NAME_RE.match(tok) and tok not in KEYWORDS:
        return ("var", tok), i + 1
    raise Fail()


def parse_full(t, start):
    node, j = parse_expr(t, start)
    if j != len(t):
        raise Fail()
    return node


def valid_name(s):
    return bool(NAME_RE.match(s)) and s not in KEYWORDS


class Parser:
    def __init__(self, lines):
        self.lines = lines
        self.pos = 0

    def expect_end(self):
        if self.pos >= len(self.lines) or self.lines[self.pos][1][0] != "end":
            raise Fail(self.lines[-1][0] if self.lines else 0)
        self.pos += 1

    def parse_body(self, stops):
        body = []
        while self.pos < len(self.lines):
            ln, t = self.lines[self.pos]
            if t[0] in ("end", "else"):
                if t[0] in stops:
                    return body
                raise Fail(ln)
            self.pos += 1
            try:
                node = self.parse_stmt(ln, t)
            except Fail as e:
                if e.line is None:
                    e.line = ln
                raise
            except IndexError:
                raise Fail(ln)
            if node is not None:
                body.append(node)
        if stops:
            raise Fail(self.lines[-1][0] if self.lines else 0)
        return body

    def parse_stmt(self, ln, t):
        head = t[0]
        if head in ("let", "set"):
            if len(t) < 2 or not valid_name(t[1]):
                raise Fail()
            return (head, ln, t[1], parse_full(t, 2))
        if head == "print":
            return ("print", ln, parse_full(t, 1))
        if head == "return":
            return ("return", ln, parse_full(t, 1))
        if head == "if":
            cond = parse_full(t, 1)
            then = self.parse_body({"else", "end"})
            els = None
            if self.pos < len(self.lines) and self.lines[self.pos][1][0] == "else":
                self.pos += 1
                els = self.parse_body({"end"})
            self.expect_end()
            return ("if", ln, cond, then, els)
        if head == "while":
            cond = parse_full(t, 1)
            body = self.parse_body({"end"})
            self.expect_end()
            return ("while", ln, cond, body)
        if head == "fn":
            if len(t) < 2 or not valid_name(t[1]):
                raise Fail()
            name = t[1]
            params = t[2:]
            for p in params:
                if not valid_name(p):
                    raise Fail()
            body = self.parse_body({"end"})
            end_ln = self.lines[self.pos][0]
            self.expect_end()
            if name in FUNCS:
                raise Fail()
            FUNCS[name] = (params, body, end_ln)
            return None
        raise Fail()


def lookup(ctx, name):
    for d in reversed(ctx.stack):
        if name in d:
            return d[name]
    if name in GLOBAL:
        return GLOBAL[name]
    raise Fail()


def assign(ctx, name, v):
    for d in reversed(ctx.stack):
        if name in d:
            d[name] = v
            return
    if name in GLOBAL:
        GLOBAL[name] = v
        return
    raise Fail()


def ev(node, ctx):
    k = node[0]
    if k == "int" or k == "str":
        return node[1]
    if k == "var":
        return lookup(ctx, node[1])
    if k == "bin":
        op = node[1]
        l = ev(node[2], ctx)
        r = ev(node[3], ctx)
        if op == "==":
            if type(l) is not type(r):
                raise Fail()
            return 1 if l == r else 0
        if op == "+" and type(l) is str and type(r) is str:
            return l + r
        if type(l) is not int or type(r) is not int:
            raise Fail()
        if op == "+":
            return chk(l + r)
        if op == "-":
            return chk(l - r)
        if op == "*":
            return chk(l * r)
        if op == "/":
            if r == 0:
                raise Fail()
            q = abs(l) // abs(r)
            if (l < 0) != (r < 0):
                q = -q
            return chk(q)
        if op == "<":
            return 1 if l < r else 0
        raise Fail()
    if k == "call":
        args = [ev(a, ctx) for a in node[2]]
        name = node[1]
        if name not in FUNCS:
            raise Fail()
        params, body, end_ln = FUNCS[name]
        if len(params) != len(args):
            raise Fail()
        c = Ctx([dict(zip(params, args))], True)
        try:
            exec_list(body, c)
        except Ret as r:
            return r.value
        raise Fail(end_ln)
    raise Fail()


def exec_list(stmts, ctx):
    for st in stmts:
        try:
            exec_stmt(st, ctx)
        except Fail as e:
            if e.line is None:
                e.line = st[1]
            raise


def exec_stmt(st, ctx):
    kind = st[0]
    if kind == "let":
        v = ev(st[3], ctx)
        d = ctx.stack[-1]
        if st[2] in d:
            raise Fail()
        d[st[2]] = v
    elif kind == "set":
        v = ev(st[3], ctx)
        assign(ctx, st[2], v)
    elif kind == "print":
        v = ev(st[2], ctx)
        OUT.write(str(v) + "\n")
    elif kind == "return":
        v = ev(st[2], ctx)
        if not ctx.is_func:
            raise Fail()
        raise Ret(v)
    elif kind == "if":
        c = ev(st[2], ctx)
        if type(c) is not int:
            raise Fail()
        branch = st[3] if c != 0 else st[4]
        if branch is not None:
            ctx.stack.append({})
            exec_list(branch, ctx)
            ctx.stack.pop()
    elif kind == "while":
        while True:
            c = ev(st[2], ctx)
            if type(c) is not int:
                raise Fail()
            if c == 0:
                break
            ctx.stack.append({})
            exec_list(st[3], ctx)
            ctx.stack.pop()
    else:
        raise Fail()


RESULT = [0]


def run():
    data = sys.stdin.buffer.read().decode("latin-1")
    lines = []
    for idx, raw in enumerate(data.split("\n"), 1):
        t = tokenize(raw.rstrip("\r"))
        if t:
            lines.append((idx, t))
    try:
        parser = Parser(lines)
        body = parser.parse_body(set())
    except Fail as e:
        OUT.flush()
        sys.stderr.write("ERROR %d\n" % (e.line or 0))
        RESULT[0] = 2
        return
    ctx = Ctx([GLOBAL], False)
    try:
        exec_list(body, ctx)
    except Fail as e:
        OUT.flush()
        sys.stderr.write("ERROR %d\n" % (e.line or 0))
        RESULT[0] = 2
        return
    OUT.flush()
    RESULT[0] = 0


def main():
    sys.setrecursionlimit(1000000)
    threading.stack_size(256 * 1024 * 1024)
    th = threading.Thread(target=run)
    th.start()
    th.join()
    sys.stdout.flush()
    sys.exit(RESULT[0])


if __name__ == "__main__":
    main()
