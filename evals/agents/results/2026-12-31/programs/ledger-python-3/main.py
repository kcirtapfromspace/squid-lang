import re
import sys

LIMIT = 9000000000000000  # 90000000000000.00 in cents
NAME_RE = re.compile(r'[A-Za-z]{1,16}')
AMOUNT_RE = re.compile(r'[0-9]+\.[0-9]{2}')
UINT_RE = re.compile(r'[0-9]+')
BATCH_OPS = ('open', 'deposit', 'transfer', 'split', 'fee')


def parse_amount(s):
    if not AMOUNT_RE.fullmatch(s):
        return None
    v = int(s.replace('.', ''))
    if v <= 0 or v > LIMIT:
        return None
    return v


def parse_uint(s):
    if not UINT_RE.fullmatch(s):
        return None
    return int(s)


def fmt(c):
    return "%d.%02d" % (c // 100, c % 100)


def apply_op(st, toks):
    """Apply one account operation to dict st. Returns (ok, output_or_None).
    st is only mutated on success."""
    if not toks:
        return False, None
    cmd = toks[0]

    if cmd == 'open':
        if len(toks) != 2 or not NAME_RE.fullmatch(toks[1]):
            return False, None
        if toks[1] in st:
            return False, None
        st[toks[1]] = 0
        return True, None

    if cmd == 'deposit':
        if len(toks) != 3 or not NAME_RE.fullmatch(toks[1]):
            return False, None
        a = toks[1]
        amt = parse_amount(toks[2])
        if amt is None or a not in st:
            return False, None
        if st[a] + amt > LIMIT:
            return False, None
        st[a] += amt
        return True, None

    if cmd == 'transfer':
        if len(toks) != 4:
            return False, None
        a, b = toks[1], toks[2]
        if not NAME_RE.fullmatch(a) or not NAME_RE.fullmatch(b) or a == b:
            return False, None
        amt = parse_amount(toks[3])
        if amt is None or a not in st or b not in st:
            return False, None
        if st[a] < amt or st[b] + amt > LIMIT:
            return False, None
        st[a] -= amt
        st[b] += amt
        return True, None

    if cmd == 'split':
        if len(toks) < 4:
            return False, None
        a = toks[1]
        if not NAME_RE.fullmatch(a):
            return False, None
        amt = parse_amount(toks[2])
        n = parse_uint(toks[3])
        if amt is None or n is None or n < 1 or n > 100:
            return False, None
        if len(toks) != 4 + n:
            return False, None
        recips = toks[4:]
        for r in recips:
            if not NAME_RE.fullmatch(r):
                return False, None
        names = [a] + recips
        if len(set(names)) != len(names):
            return False, None
        if a not in st or any(r not in st for r in recips):
            return False, None
        if st[a] < amt:
            return False, None
        q, rem = divmod(amt, n)
        shares = [q + (1 if i < rem else 0) for i in range(n)]
        for r, sh in zip(recips, shares):
            if st[r] + sh > LIMIT:
                return False, None
        st[a] -= amt
        for r, sh in zip(recips, shares):
            st[r] += sh
        return True, None

    if cmd == 'fee':
        if len(toks) != 3 or not NAME_RE.fullmatch(toks[1]):
            return False, None
        a = toks[1]
        rate = parse_uint(toks[2])
        if rate is None or rate > 10000 or a not in st:
            return False, None
        fee = (st[a] * rate + 5000) // 10000
        st[a] -= fee
        return True, None

    if cmd == 'balance':
        if len(toks) != 2 or not NAME_RE.fullmatch(toks[1]):
            return False, None
        if toks[1] not in st:
            return False, None
        return True, fmt(st[toks[1]])

    return False, None


def main():
    data = sys.stdin.buffer.read().decode('latin-1')
    lines = data.split('\n')
    if lines and lines[-1] == '':
        lines.pop()

    out = []
    st = {}
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i]
        i += 1
        if line == 'begin':
            batch = []
            closed = False
            while i < n:
                l2 = lines[i]
                i += 1
                if l2 == 'end':
                    closed = True
                    break
                batch.append(l2)
            if not closed:
                out.append('ERR')
                continue
            valid = True
            for l2 in batch:
                toks = l2.split(' ')
                if not toks or toks[0] not in BATCH_OPS:
                    valid = False
                    break
            if not valid:
                out.append('ERR')
                continue
            trial = dict(st)
            ok = True
            for l2 in batch:
                good, _ = apply_op(trial, l2.split(' '))
                if not good:
                    ok = False
                    break
            if ok:
                st = trial
                out.append('OK')
            else:
                out.append('ERR')
            continue

        toks = line.split(' ')
        trial = dict(st)
        good, res = apply_op(trial, toks)
        if not good:
            out.append('ERR')
        elif toks[0] == 'balance':
            out.append(res)
        else:
            st = trial
            out.append('OK')

    if out:
        sys.stdout.write('\n'.join(out) + '\n')
    sys.stdout.flush()


if __name__ == '__main__':
    main()
