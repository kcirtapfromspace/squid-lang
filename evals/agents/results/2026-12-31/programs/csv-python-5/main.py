import re
import sys

LIMIT_ID = 2147483647
MIN_QTY = -2147483648
MAX_QTY = 2147483647

ID_RE = re.compile(rb"[0-9]+")
QTY_RE = re.compile(rb"-?[0-9]+")


def skip_to_lf(data, pos):
    k = data.find(b"\n", pos)
    return len(data) if k < 0 else k + 1


def read_record(data, pos):
    """Parse one record starting at pos.

    Returns (ok, fields, next_pos). When ok is False the record has a
    quoting violation and next_pos is the position where the violation
    was detected (the caller skips from there to the next LF/EOF).
    """
    n = len(data)
    fields = []
    while True:
        if pos < n and data[pos] == 0x22:
            # quoted field
            pos += 1
            buf = bytearray()
            while True:
                if pos >= n:
                    # EOF inside quotes
                    return False, None, n
                c = data[pos]
                if c == 0x22:
                    if pos + 1 < n and data[pos + 1] == 0x22:
                        buf.append(0x22)
                        pos += 2
                        continue
                    pos += 1
                    break
                buf.append(c)
                pos += 1
            fields.append(bytes(buf))
            # a closing quote must be followed by separator, record end or EOF
            if pos >= n:
                return True, fields, n
            c = data[pos]
            if c == 0x2C:
                pos += 1
                continue
            if c == 0x0A:
                return True, fields, pos + 1
            if c == 0x0D and pos + 1 < n and data[pos + 1] == 0x0A:
                return True, fields, pos + 2
            return False, None, pos
        else:
            # unquoted field
            buf = bytearray()
            ended_record = False
            next_pos = None
            while True:
                if pos >= n:
                    ended_record = True
                    next_pos = n
                    break
                c = data[pos]
                if c == 0x2C:
                    pos += 1
                    break
                if c == 0x0A:
                    ended_record = True
                    next_pos = pos + 1
                    pos += 1
                    break
                if c == 0x0D and pos + 1 < n and data[pos + 1] == 0x0A:
                    ended_record = True
                    next_pos = pos + 2
                    pos += 2
                    break
                if c == 0x22:
                    # quote inside an unquoted field
                    return False, None, pos
                buf.append(c)
                pos += 1
            fields.append(bytes(buf))
            if ended_record:
                return True, fields, next_pos


def escape_label(label):
    return (
        label.replace(b"\\", b"\\\\")
        .replace(b"\r", b"\\r")
        .replace(b"\n", b"\\n")
    )


def main():
    data = sys.stdin.buffer.read()
    if data.startswith(b"\xef\xbb\xbf"):
        data = data[3:]

    out = []
    seen = set()
    accepted = 0
    rejected = 0
    pos = 0
    total = len(data)
    number = 0

    while pos < total:
        number += 1
        ok, fields, next_pos = read_record(data, pos)
        if not ok:
            pos = skip_to_lf(data, next_pos)
            rejected += 1
            out.append(f"ERR {number} SYNTAX\n".encode("ascii"))
            continue
        pos = next_pos

        try:
            b",".join(fields).decode("utf-8")
        except UnicodeDecodeError:
            rejected += 1
            out.append(f"ERR {number} UTF8\n".encode("ascii"))
            continue

        if len(fields) != 3:
            rejected += 1
            out.append(f"ERR {number} COUNT\n".encode("ascii"))
            continue

        id_raw, label, qty_raw = fields

        if not ID_RE.fullmatch(id_raw) or not (1 <= int(id_raw) <= LIMIT_ID):
            rejected += 1
            out.append(f"ERR {number} ID\n".encode("ascii"))
            continue

        if not QTY_RE.fullmatch(qty_raw):
            rejected += 1
            out.append(f"ERR {number} QTY\n".encode("ascii"))
            continue
        qty = int(qty_raw)
        if not (MIN_QTY <= qty <= MAX_QTY):
            rejected += 1
            out.append(f"ERR {number} QTY\n".encode("ascii"))
            continue

        rec_id = int(id_raw)
        if rec_id in seen:
            rejected += 1
            out.append(f"ERR {number} DUP\n".encode("ascii"))
            continue

        seen.add(rec_id)
        accepted += 1
        out.append(
            f"OK {number} {rec_id} {qty} ".encode("ascii")
            + escape_label(label)
            + b"\n"
        )

    out.append(f"END {accepted} {rejected}\n".encode("ascii"))
    sys.stdout.buffer.write(b"".join(out))
    sys.stdout.buffer.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
