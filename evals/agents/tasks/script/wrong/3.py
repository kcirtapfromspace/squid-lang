import sys

sys.setrecursionlimit(50000)
MIN = -(1 << 63)
MAX = (1 << 63) - 1
functions = {}
root = [{}]


class Returned(Exception):
    pass


def fail(line):
    print(f'ERROR {line}', file=sys.stderr)
    raise SystemExit(2)


def tokenize(s):
    quoted = False
    word = ''
    for c in s + ' ':
        if c == '"':
            quoted = not quoted
        if c == ' ' and not quoted:
            if word:
                yield word
                word = ''
        else:
            word += c


def block(lines):
    body = []
    for n, tokens in lines:
        if not tokens:
            continue
        op, *args = tokens
        if op in ('else', 'end'):
            return body, op, n
        children = other = None
        if op in ('fn', 'if', 'while'):
            children, marker, last = block(lines)
            if marker == 'else':
                other, _, last = block(lines)
            if op == 'fn':
                functions[args[0]] = args[1:], children, last
                continue
        body.append((n, op, args, children, other))
    return body, None, None


def lookup(scope, key, line):
    for frame in reversed(scope):
        if key in frame:
            return frame
    fail(line)


def binary(a, op, b, line):
    if type(a) != type(b):
        fail(line)
    if op == '==':
        return int(a == b)
    if op == '+':
        result = a + b
    elif isinstance(a, str):
        fail(line)
    elif op == '<':
        return int(a < b)
    elif op == '-':
        result = a - b
    elif op == '*':
        result = a * b
    else:
        if b == 0:
            fail(line)
        result = (abs(a) // abs(b)) * (-1 if (a < 0) != (b < 0) else 1)
    if isinstance(result, int) and not MIN <= result <= MAX:
        fail(line)
    return result


def expression(tokens, scope, line):
    token = tokens.pop()
    if token.startswith('"'):
        return token[1:-1]
    if token[0] in '-0123456789':
        return int(token.lstrip('-0') or '0') * (-1 if token.startswith('-') else 1)
    if token != '(':
        return lookup(scope, token, line)[token]
    if tokens[-1] == 'call':
        tokens.pop()
        name = tokens.pop()
        values = []
        while tokens[-1] != ')':
            values.append(expression(tokens, scope, line))
        tokens.pop()
        if name not in functions:
            fail(line)
        params, body, last = functions[name]
        if len(params) != len(values):
            fail(line)
        try:
            execute(body, root + [dict(zip(params, values))])
        except Returned as result:
            return result.args[0]
        fail(last)
    left = expression(tokens, scope, line)
    op = tokens.pop()
    right = expression(tokens, scope, line)
    tokens.pop()
    return binary(left, op, right, line)


def execute(body, scope):
    for line, op, args, children, other in body:
        assignment = op in ('let', 'set')
        words = args[1:] if assignment else args
        while True:
            value = expression(words[::-1], scope, line)
            if assignment:
                name = args[0]
                if op == 'let':
                    if any(name in frame for frame in scope):
                        fail(line)
                    scope[-1][name] = value
                else:
                    lookup(scope, name, line)[name] = value
            elif op == 'print':
                print(value)
            elif op == 'return':
                raise Returned(value)
            else:
                if not isinstance(value, int):
                    fail(line)
                if value:
                    execute(children, scope + [{}])
                    if op == 'while':
                        continue
                elif other:
                    execute(other, scope + [{}])
            break


if __name__ == '__main__':
    lines = ((n, list(tokenize(s))) for n, s in enumerate(sys.stdin.read().split('\n'), 1))
    execute(block(lines)[0], root)
