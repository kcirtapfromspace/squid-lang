import sys


def parse_record(data, i):
    """Parse one record starting at index i.

    Returns (fields, rec_end, next_index, None) on success, or
    (None, None, error_index, True) on a quoting syntax violation.
    """
    n = len(data)
    fields = []
    while True:
        if i < n and data[i] == 0x22:  # quoted field
            i += 1
            buf = bytearray()
            while True:
                if i >= n:
                    return None, None, n, True  # EOF inside quotes
                c = data[i]
                if c == 0x22:
                    if i + 1 < n and data[i + 1] == 0x22:
                        buf.append(0x22)
                        i += 2
                        continue
                    i += 1
                    break
                buf.append(c)
                i += 1
            fields.append(bytes(buf))
            if i >= n:
                return fields, n, n, None
            c = data[i]
            if c == 0x2C:  # comma: next field
                i += 1
                continue
            if c == 0x0A:  # LF record end
                return fields, i, i + 1, None
            if c == 0x0D and i + 1 < n and data[i + 1] == 0x0A:  # CRLF
                return fields, i, i + 2, None
            return None, None, i, True  # illegal char after closing quote
        else:  # unquoted field
            j = i
            while j < n:
                c = data[j]
                if c == 0x2C or c == 0x0A:
                    break
                if c == 0x0D and j + 1 < n and data[j + 1] == 0x0A:
                    break
                if c == 0x22:
                    return None, None, j, True  # quote in unquoted field
                j += 1
            fields.append(bytes(data[i:j]))
            if j >= n:
                return fields, n, n, None
            c = data[j]
            if c == 0x2C:
                i = j + 1
                continue
            if c == 0x0A:
                return fields, j, j + 1, None
            return fields, j, j + 2, None  # CRLF


def is_digits(s):
    return len(s) > 0 and all('0' <= ch <= '9' for ch in s)


def escape_label(text):
    out = []
    for ch in text:
        if ch == '\\':
            out.append('\\\\')
        elif ch == '\r':
            out.append('\\r')
        elif ch == '\n':
            out.append('\\n')
        else:
            out.append(ch)
    return ''.join(out)


def main():
    data = sys.stdin.buffer.read()
    n = len(data)
    i = 0
    if data[:3] == b'\xef\xbb\xbf':
        i = 3

    lines = []
    accepted_ids = set()
    acc = 0
    rej = 0
    num = 0

    while i < n:
        num += 1
        start = i
        fields, rec_end, nxt, syntax_err = parse_record(data, i)
        if syntax_err:
            rej += 1
            lines.append("ERR %d SYNTAX" % num)
            # error_index is stored in nxt
            j = data.find(b'\n', nxt)
            i = n if j < 0 else j + 1
            continue

        i = nxt
        raw = bytes(data[start:rec_end])
        try:
            raw.decode('utf-8')
        except UnicodeDecodeError:
            rej += 1
            lines.append("ERR %d UTF8" % num)
            continue

        if len(fields) != 3:
            rej += 1
            lines.append("ERR %d COUNT" % num)
            continue

        id_s = fields[0].decode('ascii')
        label = fields[1].decode('utf-8')
        qty_s = fields[2].decode('ascii')

        if not (is_digits(id_s) and 1 <= int(id_s) <= 2147483647):
            rej += 1
            lines.append("ERR %d ID" % num)
            continue

        neg = qty_s.startswith('-')
        digits = qty_s[1:] if neg else qty_s
        if not is_digits(digits):
            rej += 1
            lines.append("ERR %d QTY" % num)
            continue
        qty = int(digits)
        if neg:
            qty = -qty
        if not (-2147483648 <= qty <= 2147483647):
            rej += 1
            lines.append("ERR %d QTY" % num)
            continue

        id_val = int(id_s)
        if id_val in accepted_ids:
            rej += 1
            lines.append("ERR %d DUP" % num)
            continue

        accepted_ids.add(id_val)
        acc += 1
        lines.append("OK %d %d %d %s" % (num, id_val, qty, escape_label(label)))

    lines.append("END %d %d" % (acc, rej))
    sys.stdout.buffer.write(("\n".join(lines) + "\n").encode('utf-8'))
    sys.stdout.flush()


if __name__ == '__main__':
    main()
