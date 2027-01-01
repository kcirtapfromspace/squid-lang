import re
import sys

LIMIT = 9000000000000000  # 90000000000000.00 in cents
NAME_RE = re.compile(r"[A-Za-z]{1,16}")
AMOUNT_RE = re.compile(r"([0-9]+)\.([0-9]{2})")
UINT_RE = re.compile(r"[0-9]+")
BATCH_OPS = {"open", "deposit", "transfer", "split", "fee"}


def parse_name(s):
    if NAME_RE.fullmatch(s):
        return s
    return None


def parse_amount(s):
    m = AMOUNT_RE.fullmatch(s)
    if not m:
        return None
    ip = m.group(1).lstrip("0") or "0"
    if len(ip) > 16:
        return None
    cents = int(ip) * 100 + int(m.group(2))
    if cents <= 0 or cents > LIMIT:
        return None
    return cents


def parse_uint(s):
    if not UINT_RE.fullmatch(s):
        return None
    t = s.lstrip("0") or "0"
    if len(t) > 12:
        return None
    return int(t)


def fmt(cents):
    return "%d.%02d" % (cents // 100, cents % 100)


def apply(toks, acc):
    """Validate and, only if valid, apply one state-changing command.
    Returns True on success. Mutates acc only on success."""
    if not toks:
        return False
    cmd = toks[0]

    if cmd == "open":
        if len(toks) != 2:
            return False
        a = parse_name(toks[1])
        if a is None or a in acc:
            return False
        acc[a] = 0
        return True

    if cmd == "deposit":
        if len(toks) != 3:
            return False
        a = parse_name(toks[1])
        amt = parse_amount(toks[2])
        if a is None or amt is None or a not in acc:
            return False
        if acc[a] + amt > LIMIT:
            return False
        acc[a] += amt
        return True

    if cmd == "transfer":
        if len(toks) != 4:
            return False
        a = parse_name(toks[1])
        b = parse_name(toks[2])
        amt = parse_amount(toks[3])
        if a is None or b is None or amt is None:
            return False
        if a == b or a not in acc or b not in acc:
            return False
        if acc[a] < amt or acc[b] + amt > LIMIT:
            return False
        acc[a] -= amt
        acc[b] += amt
        return True

    if cmd == "split":
        if len(toks) < 4:
            return False
        a = parse_name(toks[1])
        amt = parse_amount(toks[2])
        n = parse_uint(toks[3])
        if a is None or amt is None or n is None or not (1 <= n <= 100):
            return False
        if len(toks) != 4 + n:
            return False
        recips = []
        for t in toks[4:]:
            r = parse_name(t)
            if r is None or r not in acc or r == a or r in recips:
                return False
            recips.append(r)
        if a not in acc or acc[a] < amt:
            return False
        q, rem = divmod(amt, n)
        shares = [q + (1 if i < rem else 0) for i in range(n)]
        for r, s in zip(recips, shares):
            if acc[r] + s > LIMIT:
                return False
        acc[a] -= amt
        for r, s in zip(recips, shares):
            acc[r] += s
        return True

    if cmd == "fee":
        if len(toks) != 3:
            return False
        a = parse_name(toks[1])
        rate = parse_uint(toks[2])
        if a is None or rate is None or a not in acc or rate > 10000:
            return False
        bal = acc[a]
        fee = (bal * rate + 5000) // 10000
        acc[a] -= fee
        return True

    return False


def main():
    data = sys.stdin.buffer.read().decode("latin-1")
    if data.endswith("\n"):
        data = data[:-1]
    lines = data.split("\n") if data != "" else []

    acc = {}
    out = []
    i = 0
    while i < len(lines):
        line = lines[i]
        i += 1
        if line == "begin":
            saved = dict(acc)
            ok = True
            closed = False
            while i < len(lines):
                l = lines[i]
                i += 1
                if l == "end":
                    closed = True
                    break
                if ok:
                    toks = l.split(" ")
                    if toks[0] not in BATCH_OPS or not apply(toks, acc):
                        ok = False
            if closed and ok:
                out.append("OK")
            else:
                acc.clear()
                acc.update(saved)
                out.append("ERR")
            continue

        toks = line.split(" ")
        if toks[0] == "balance":
            a = parse_name(toks[1]) if len(toks) == 2 else None
            if a is None or a not in acc:
                out.append("ERR")
            else:
                out.append(fmt(acc[a]))
            continue

        out.append("OK" if apply(toks, acc) else "ERR")

    if out:
        sys.stdout.write("\n".join(out) + "\n")
    sys.stdout.flush()
    sys.exit(0)


if __name__ == "__main__":
    main()
