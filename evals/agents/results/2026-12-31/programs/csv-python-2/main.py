import re
import sys


class SyntaxErr(Exception):
    def __init__(self, pos):
        super().__init__(pos)
        self.pos = pos


def parse_record(data, i, n):
    """Parse one record starting at i. Returns (fields, next_index).
    Raises SyntaxErr(pos) on a quoting violation."""
    fields = []
    while True:
        buf = bytearray()
        if i < n and data[i] == 0x22:  # quoted field
            i += 1
            while True:
                if i >= n:
                    raise SyntaxErr(n)  # EOF inside quotes
                b = data[i]
                if b == 0x22:
                    if i + 1 < n and data[i + 1] == 0x22:
                        buf.append(0x22)
                        i += 2
                        continue
                    i += 1  # closing quote
                    break
                buf.append(b)
                i += 1
            fields.append(bytes(buf))
            if i >= n:
                return fields, i
            c = data[i]
            if c == 0x2C:  # comma
                i += 1
                continue
            if c == 0x0A:  # LF
                return fields, i + 1
            if c == 0x0D and i + 1 < n and data[i + 1] == 0x0A:  # CRLF
                return fields, i + 2
            raise SyntaxErr(i)
        else:  # unquoted field
            while i < n:
                c = data[i]
                if c == 0x2C or c == 0x0A:
                    break
                if c == 0x0D and i + 1 < n and data[i + 1] == 0x0A:
                    break
                if c == 0x22:
                    raise SyntaxErr(i)
                buf.append(c)
                i += 1
            fields.append(bytes(buf))
            if i >= n:
                return fields, i
            c = data[i]
            if c == 0x2C:
                i += 1
                continue
            if c == 0x0A:
                return fields, i + 1
            return fields, i + 2  # CRLF


ID_RE = re.compile(rb"[0-9]+")
QTY_RE = re.compile(rb"-?[0-9]+")


def escape_label(s):
    return s.replace("\\", "\\\\").replace("\r", "\\r").replace("\n", "\\n")


def main():
    data = sys.stdin.buffer.read()
    if data.startswith(b"\xef\xbb\xbf"):
        data = data[3:]
    n = len(data)
    i = 0
    recno = 0
    accepted = 0
    rejected = 0
    seen = set()
    out = []

    while i < n:
        recno += 1
        try:
            fields, i = parse_record(data, i, n)
        except SyntaxErr as e:
            j = data.find(b"\n", e.pos)
            i = n if j < 0 else j + 1
            rejected += 1
            out.append(f"ERR {recno} SYNTAX")
            continue

        # UTF-8 validity of the record (separators and quotes are ASCII,
        # so checking each field is equivalent to checking the record).
        texts = []
        bad_utf8 = False
        for f in fields:
            try:
                texts.append(f.decode("utf-8"))
            except UnicodeDecodeError:
                bad_utf8 = True
                break
        if bad_utf8:
            rejected += 1
            out.append(f"ERR {recno} UTF8")
            continue

        if len(fields) != 3:
            rejected += 1
            out.append(f"ERR {recno} COUNT")
            continue

        id_raw, label, qty_raw = fields[0], texts[1], fields[2]

        if not ID_RE.fullmatch(id_raw):
            rejected += 1
            out.append(f"ERR {recno} ID")
            continue
        rec_id = int(id_raw)
        if not (1 <= rec_id <= 2147483647):
            rejected += 1
            out.append(f"ERR {recno} ID")
            continue

        if not QTY_RE.fullmatch(qty_raw):
            rejected += 1
            out.append(f"ERR {recno} QTY")
            continue
        qty = int(qty_raw)
        if not (-2147483648 <= qty <= 2147483647):
            rejected += 1
            out.append(f"ERR {recno} QTY")
            continue

        if rec_id in seen:
            rejected += 1
            out.append(f"ERR {recno} DUP")
            continue
        seen.add(rec_id)
        accepted += 1
        out.append(f"OK {recno} {rec_id} {qty} {escape_label(label)}")

    out.append(f"END {accepted} {rejected}")
    sys.stdout.buffer.write(("\n".join(out) + "\n").encode("utf-8"))
    sys.stdout.flush()
    sys.exit(0)


if __name__ == "__main__":
    main()
