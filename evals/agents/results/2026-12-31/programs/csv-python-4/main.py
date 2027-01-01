import re
import sys

QUOTE = 0x22
COMMA = 0x2C
LF = 0x0A
CR = 0x0D

ID_RE = re.compile(r"[0-9]+")
QTY_RE = re.compile(r"-?[0-9]+")

ID_MAX = 2147483647
QTY_MIN = -2147483648
QTY_MAX = 2147483647


def parse_record(data, pos):
    """Parse one record starting at pos.

    Returns (fields, end_pos) on success, or (None, violation_pos) on a
    quoting syntax violation.
    """
    n = len(data)
    fields = []
    while True:
        if pos < n and data[pos] == QUOTE:
            pos += 1
            buf = bytearray()
            while True:
                if pos >= n:
                    return None, pos  # EOF inside quotes
                c = data[pos]
                if c == QUOTE:
                    if pos + 1 < n and data[pos + 1] == QUOTE:
                        buf.append(QUOTE)
                        pos += 2
                    else:
                        pos += 1
                        break
                else:
                    buf.append(c)
                    pos += 1
            fields.append(bytes(buf))
            if pos >= n:
                return fields, pos
            c = data[pos]
            if c == COMMA:
                pos += 1
                continue
            if c == LF:
                return fields, pos + 1
            if c == CR and pos + 1 < n and data[pos + 1] == LF:
                return fields, pos + 2
            return None, pos  # closing quote not followed by separator/end
        else:
            start = pos
            while pos < n:
                c = data[pos]
                if c == COMMA or c == LF:
                    break
                if c == CR and pos + 1 < n and data[pos + 1] == LF:
                    break
                if c == QUOTE:
                    return None, pos  # quote inside unquoted field
                pos += 1
            fields.append(bytes(data[start:pos]))
            if pos >= n:
                return fields, pos
            c = data[pos]
            if c == COMMA:
                pos += 1
                continue
            if c == LF:
                return fields, pos + 1
            return fields, pos + 2  # CRLF


def to_magnitude(digits):
    t = digits.lstrip("0")
    if not t:
        return 0
    if len(t) > 18:
        return 10 ** 18  # certainly out of range
    return int(t)


def main():
    data = sys.stdin.buffer.read()
    if data.startswith(b"\xef\xbb\xbf"):
        data = data[3:]
    n = len(data)
    pos = 0
    num = 0
    accepted = 0
    rejected = 0
    seen = set()
    out = []

    while pos < n:
        num += 1
        start = pos
        fields, res = parse_record(data, pos)
        if fields is None:
            idx = data.find(b"\n", res)
            pos = idx + 1 if idx >= 0 else n
            out.append("ERR %d SYNTAX\n" % num)
            rejected += 1
            continue

        pos = res
        raw = data[start:pos]
        try:
            raw.decode("utf-8")
        except UnicodeDecodeError:
            out.append("ERR %d UTF8\n" % num)
            rejected += 1
            continue

        if len(fields) != 3:
            out.append("ERR %d COUNT\n" % num)
            rejected += 1
            continue

        id_s = fields[0].decode("utf-8")
        label = fields[1].decode("utf-8")
        qty_s = fields[2].decode("utf-8")

        if not ID_RE.fullmatch(id_s):
            out.append("ERR %d ID\n" % num)
            rejected += 1
            continue
        id_val = to_magnitude(id_s)
        if id_val < 1 or id_val > ID_MAX:
            out.append("ERR %d ID\n" % num)
            rejected += 1
            continue

        if not QTY_RE.fullmatch(qty_s):
            out.append("ERR %d QTY\n" % num)
            rejected += 1
            continue
        neg = qty_s.startswith("-")
        mag = to_magnitude(qty_s[1:] if neg else qty_s)
        qty_val = -mag if neg else mag
        if qty_val < QTY_MIN or qty_val > QTY_MAX:
            out.append("ERR %d QTY\n" % num)
            rejected += 1
            continue

        if id_val in seen:
            out.append("ERR %d DUP\n" % num)
            rejected += 1
            continue
        seen.add(id_val)

        esc = label.replace("\\", "\\\\").replace("\r", "\\r").replace("\n", "\\n")
        out.append("OK %d %d %d %s\n" % (num, id_val, qty_val, esc))
        accepted += 1

    out.append("END %d %d\n" % (accepted, rejected))
    sys.stdout.buffer.write("".join(out).encode("utf-8"))
    sys.stdout.flush()
    sys.exit(0)


if __name__ == "__main__":
    main()
