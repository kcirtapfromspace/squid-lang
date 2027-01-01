import re
import sys

LIMIT = 9000000000000000  # 90000000000000.00 in cents
BATCH_OK = {"open", "deposit", "transfer", "split", "fee"}


class Fail(Exception):
    pass


def name_ok(t):
    return re.fullmatch(r"[A-Za-z]{1,16}", t) is not None


def amount(t):
    """Return the amount in cents, or None if invalid (must be positive, <= LIMIT)."""
    m = re.fullmatch(r"([0-9]+)\.([0-9]{2})", t)
    if not m:
        return None
    whole = m.group(1).lstrip("0")
    if len(whole) > 14:
        return None
    cents = int(whole or "0") * 100 + int(m.group(2))
    if cents <= 0 or cents > LIMIT:
        return None
    return cents


def uint(t, lo, hi):
    if re.fullmatch(r"[0-9]+", t) is None:
        return None
    s = t.lstrip("0")
    if len(s) > 6:
        return None
    v = int(s or "0")
    if lo <= v <= hi:
        return v
    return None


def run_op(acc, toks):
    """Apply one operation to acc. Raises Fail before any mutation on error."""
    if not toks:
        raise Fail
    cmd = toks[0]

    if cmd == "open" and len(toks) == 2 and name_ok(toks[1]):
        if toks[1] in acc:
            raise Fail
        acc[toks[1]] = 0

    elif cmd == "deposit" and len(toks) == 3 and name_ok(toks[1]):
        a = amount(toks[2])
        if a is None or toks[1] not in acc:
            raise Fail
        nb = acc[toks[1]] + a
        if nb > LIMIT:
            raise Fail
        acc[toks[1]] = nb

    elif cmd == "transfer" and len(toks) == 4:
        src, dst = toks[1], toks[2]
        if not (name_ok(src) and name_ok(dst)) or src == dst:
            raise Fail
        if src not in acc or dst not in acc:
            raise Fail
        a = amount(toks[3])
        if a is None:
            raise Fail
        if acc[src] < a or acc[dst] + a > LIMIT:
            raise Fail
        acc[src] -= a
        acc[dst] += a

    elif cmd == "split" and len(toks) >= 4:
        src = toks[1]
        if not name_ok(src):
            raise Fail
        a = amount(toks[2])
        n = uint(toks[3], 1, 100)
        if a is None or n is None or len(toks) != 4 + n:
            raise Fail
        recips = toks[4:]
        names = [src] + recips
        if not all(name_ok(x) for x in names):
            raise Fail
        if len(set(names)) != len(names):
            raise Fail
        if any(x not in acc for x in names):
            raise Fail
        if acc[src] < a:
            raise Fail
        q, r = divmod(a, n)
        shares = [q + (1 if i < r else 0) for i in range(n)]
        for x, s in zip(recips, shares):
            if acc[x] + s > LIMIT:
                raise Fail
        acc[src] -= a
        for x, s in zip(recips, shares):
            acc[x] += s

    elif cmd == "fee" and len(toks) == 3 and name_ok(toks[1]):
        rate = uint(toks[2], 0, 10000)
        if rate is None or toks[1] not in acc:
            raise Fail
        bal = acc[toks[1]]
        fee = (bal * rate + 5000) // 10000  # round half up
        acc[toks[1]] = bal - fee

    else:
        raise Fail


def fmt(c):
    return "%d.%02d" % (c // 100, c % 100)


def main():
    data = sys.stdin.buffer.read().decode("latin-1")
    lines = data.split("\n")
    if lines and lines[-1] == "":
        lines.pop()

    acc = {}
    out = []
    i = 0
    while i < len(lines):
        line = lines[i]
        i += 1
        if line == "begin":
            batch = []
            found_end = False
            while i < len(lines):
                l = lines[i]
                i += 1
                if l == "end":
                    found_end = True
                    break
                batch.append(l)
            snapshot = dict(acc)
            ok = found_end
            if ok:
                try:
                    for l in batch:
                        toks = l.split(" ")
                        if toks[0] not in BATCH_OK:
                            raise Fail
                        run_op(acc, toks)
                except Fail:
                    ok = False
            if not ok:
                acc.clear()
                acc.update(snapshot)
                out.append("ERR")
            else:
                out.append("OK")
        else:
            toks = line.split(" ")
            if (toks[0] == "balance" and len(toks) == 2
                    and name_ok(toks[1]) and toks[1] in acc):
                out.append(fmt(acc[toks[1]]))
            else:
                try:
                    run_op(acc, toks)
                    out.append("OK")
                except Fail:
                    out.append("ERR")

    if out:
        sys.stdout.write("\n".join(out) + "\n")
    sys.stdout.flush()


if __name__ == "__main__":
    main()
