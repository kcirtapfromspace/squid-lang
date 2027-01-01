import re
import sys

LIMIT = 9000000000000000  # 90000000000000.00 in cents


def is_name(s):
    return re.fullmatch(r'[A-Za-z]{1,16}', s) is not None


def parse_amount(s):
    if re.fullmatch(r'[0-9]+\.[0-9]{2}', s) is None:
        return None
    cents = int(s.replace('.', ''))
    if cents <= 0 or cents > LIMIT:
        return None
    return cents


def parse_uint(s):
    if re.fullmatch(r'[0-9]+', s) is None:
        return None
    return int(s)


def parse_op(tokens):
    """Return a syntactically valid operation tuple, or None."""
    if not tokens:
        return None
    cmd = tokens[0]
    n = len(tokens)
    if cmd == 'open' and n == 2 and is_name(tokens[1]):
        return ('open', tokens[1])
    if cmd == 'deposit' and n == 3 and is_name(tokens[1]):
        c = parse_amount(tokens[2])
        if c is not None:
            return ('deposit', tokens[1], c)
        return None
    if cmd == 'transfer' and n == 4 and is_name(tokens[1]) and is_name(tokens[2]):
        c = parse_amount(tokens[3])
        if c is not None:
            return ('transfer', tokens[1], tokens[2], c)
        return None
    if cmd == 'split' and n >= 4 and is_name(tokens[1]):
        c = parse_amount(tokens[2])
        k = parse_uint(tokens[3])
        if c is None or k is None or not (1 <= k <= 100):
            return None
        if n != 4 + k:
            return None
        recs = tokens[4:]
        if not all(is_name(r) for r in recs):
            return None
        return ('split', tokens[1], c, k, recs)
    if cmd == 'fee' and n == 3 and is_name(tokens[1]):
        rate = parse_uint(tokens[2])
        if rate is not None and rate <= 10000:
            return ('fee', tokens[1], rate)
        return None
    if cmd == 'balance' and n == 2 and is_name(tokens[1]):
        return ('balance', tokens[1])
    return None


def execute(state, op):
    """Apply a validated operation to state. Return True on success.
    Nothing is modified unless the operation succeeds."""
    k = op[0]
    if k == 'open':
        a = op[1]
        if a in state:
            return False
        state[a] = 0
        return True
    if k == 'deposit':
        a, c = op[1], op[2]
        if a not in state or state[a] + c > LIMIT:
            return False
        state[a] += c
        return True
    if k == 'transfer':
        a, b, c = op[1], op[2], op[3]
        if a == b or a not in state or b not in state:
            return False
        if state[a] < c or state[b] + c > LIMIT:
            return False
        state[a] -= c
        state[b] += c
        return True
    if k == 'split':
        a, c, n, recs = op[1], op[2], op[3], op[4]
        if a not in state or any(r not in state for r in recs):
            return False
        if a in recs or len(set(recs)) != n:
            return False
        if state[a] < c:
            return False
        q, r = divmod(c, n)
        shares = [q + 1 if i < r else q for i in range(n)]
        for rec, sh in zip(recs, shares):
            if state[rec] + sh > LIMIT:
                return False
        state[a] -= c
        for rec, sh in zip(recs, shares):
            state[rec] += sh
        return True
    if k == 'fee':
        a, rate = op[1], op[2]
        if a not in state:
            return False
        fee = (state[a] * rate + 5000) // 10000  # round half up
        state[a] -= fee
        return True
    return False


def format_cents(c):
    return '%d.%02d' % (c // 100, c % 100)


def main():
    data = sys.stdin.buffer.read().decode('latin-1')
    lines = data.split('\n')
    if lines and lines[-1] == '':
        lines.pop()

    state = {}
    out = []
    i = 0
    total = len(lines)
    while i < total:
        line = lines[i]
        i += 1
        if line == 'begin':
            batch = []
            closed = False
            while i < total:
                l = lines[i]
                i += 1
                if l == 'end':
                    closed = True
                    break
                batch.append(l)
            if not closed:
                out.append('ERR')
                continue
            ops = [parse_op(l.split(' ')) for l in batch]
            if any(op is None or op[0] == 'balance' for op in ops):
                out.append('ERR')
                continue
            work = dict(state)
            ok = True
            for op in ops:
                if not execute(work, op):
                    ok = False
                    break
            if ok:
                state.clear()
                state.update(work)
                out.append('OK')
            else:
                out.append('ERR')
            continue

        op = parse_op(line.split(' '))
        if op is None:
            out.append('ERR')
            continue
        if op[0] == 'balance':
            a = op[1]
            if a in state:
                out.append(format_cents(state[a]))
            else:
                out.append('ERR')
            continue
        out.append('OK' if execute(state, op) else 'ERR')

    if out:
        sys.stdout.write('\n'.join(out) + '\n')
    sys.stdout.flush()


if __name__ == '__main__':
    main()
