import re
import sys

LIMIT = 9000000000000000  # 90000000000000.00 in cents

NAME_RE = re.compile(r'[A-Za-z]{1,16}')
AMT_RE = re.compile(r'([0-9]+)\.([0-9]{2})')
UINT_RE = re.compile(r'[0-9]+')

BATCH_OPS = ('open', 'deposit', 'transfer', 'split', 'fee')


def parse_amount(s):
    m = AMT_RE.fullmatch(s)
    if not m:
        return None
    ip = m.group(1).lstrip('0')
    if len(ip) > 14:
        return None
    cents = int(ip or '0') * 100 + int(m.group(2))
    if cents <= 0 or cents > LIMIT:
        return None
    return cents


def parse_uint(s, lo, hi):
    if not UINT_RE.fullmatch(s):
        return None
    t = s.lstrip('0')
    if len(t) > 9:
        return None
    v = int(t or '0')
    if lo <= v <= hi:
        return v
    return None


def parse_name(s):
    if NAME_RE.fullmatch(s):
        return s
    return None


def parse_line(line):
    """Return (op, args...) with parsed values, or None if syntactically invalid."""
    toks = line.split(' ')
    op = toks[0]
    args = toks[1:]
    if op == 'open':
        if len(args) != 1:
            return None
        a = parse_name(args[0])
        return None if a is None else ('open', a)
    if op == 'deposit':
        if len(args) != 2:
            return None
        a = parse_name(args[0])
        amt = parse_amount(args[1])
        if a is None or amt is None:
            return None
        return ('deposit', a, amt)
    if op == 'transfer':
        if len(args) != 3:
            return None
        a = parse_name(args[0])
        b = parse_name(args[1])
        amt = parse_amount(args[2])
        if a is None or b is None or amt is None:
            return None
        return ('transfer', a, b, amt)
    if op == 'split':
        if len(args) < 4:
            return None
        a = parse_name(args[0])
        amt = parse_amount(args[1])
        n = parse_uint(args[2], 1, 100)
        if a is None or amt is None or n is None:
            return None
        if len(args) - 3 != n:
            return None
        recips = []
        for s in args[3:]:
            r = parse_name(s)
            if r is None:
                return None
            recips.append(r)
        return ('split', a, amt, recips)
    if op == 'fee':
        if len(args) != 2:
            return None
        a = parse_name(args[0])
        rate = parse_uint(args[1], 0, 10000)
        if a is None or rate is None:
            return None
        return ('fee', a, rate)
    if op == 'balance':
        if len(args) != 1:
            return None
        a = parse_name(args[0])
        return None if a is None else ('balance', a)
    return None


def execute(acc, cmd):
    """Apply a state-changing command to acc. Returns True on success.
    Validates fully before mutating, so a failure leaves acc unchanged."""
    op = cmd[0]
    if op == 'open':
        name = cmd[1]
        if name in acc:
            return False
        acc[name] = 0
        return True
    if op == 'deposit':
        name, amt = cmd[1], cmd[2]
        if name not in acc:
            return False
        new = acc[name] + amt
        if new > LIMIT:
            return False
        acc[name] = new
        return True
    if op == 'transfer':
        a, b, amt = cmd[1], cmd[2], cmd[3]
        if a == b or a not in acc or b not in acc:
            return False
        if acc[a] < amt or acc[b] + amt > LIMIT:
            return False
        acc[a] -= amt
        acc[b] += amt
        return True
    if op == 'split':
        a, amt, recips = cmd[1], cmd[2], cmd[3]
        n = len(recips)
        if a not in acc:
            return False
        if len({a, *recips}) != n + 1:
            return False
        if any(r not in acc for r in recips):
            return False
        if acc[a] < amt:
            return False
        q, r = divmod(amt, n)
        adds = []
        for i, rc in enumerate(recips):
            add = q + (1 if i < r else 0)
            if acc[rc] + add > LIMIT:
                return False
            adds.append(add)
        acc[a] -= amt
        for rc, add in zip(recips, adds):
            acc[rc] += add
        return True
    if op == 'fee':
        a, rate = cmd[1], cmd[2]
        if a not in acc:
            return False
        fee = (acc[a] * rate + 5000) // 10000
        acc[a] -= fee
        return True
    return False


def fmt(cents):
    return '%d.%02d' % (cents // 100, cents % 100)


def main():
    data = sys.stdin.buffer.read().decode('latin-1')
    lines = data.split('\n')
    if lines and lines[-1] == '':
        lines.pop()

    acc = {}
    out = []
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i]
        if line == 'begin':
            j = i + 1
            while j < n and lines[j] != 'end':
                j += 1
            complete = j < n
            body = lines[i + 1:j]
            i = j + 1
            if not complete:
                out.append('ERR')
                continue
            cmds = []
            valid = True
            for bl in body:
                c = parse_line(bl)
                if c is None or c[0] not in BATCH_OPS:
                    valid = False
                    break
                cmds.append(c)
            if not valid:
                out.append('ERR')
                continue
            snapshot = dict(acc)
            ok = True
            for c in cmds:
                if not execute(acc, c):
                    ok = False
                    break
            if ok:
                out.append('OK')
            else:
                acc.clear()
                acc.update(snapshot)
                out.append('ERR')
            continue

        i += 1
        cmd = parse_line(line)
        if cmd is None:
            out.append('ERR')
        elif cmd[0] == 'balance':
            name = cmd[1]
            if name in acc:
                out.append(fmt(acc[name]))
            else:
                out.append('ERR')
        else:
            out.append('OK' if execute(acc, cmd) else 'ERR')

    if out:
        sys.stdout.write('\n'.join(out) + '\n')
    sys.stdout.flush()


if __name__ == '__main__':
    main()
