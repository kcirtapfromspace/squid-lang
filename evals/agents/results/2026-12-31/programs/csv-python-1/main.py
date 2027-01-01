import re
import sys

LF = 0x0A
CR = 0x0D
COMMA = 0x2C
QUOTE = 0x22

INT_MIN = -2147483648
INT_MAX = 2147483647

QTY_RE = re.compile(r'-?[0-9]+')
DIGITS_RE = re.compile(r'[0-9]+')


def parse_records(data):
    """Split data into records.

    Each result is either a list of raw (bytes) fields, or None for a
    record that has a quoting syntax violation.
    """
    n = len(data)
    pos = 0
    results = []
    while pos < n:
        fields = []
        error = False
        ended = False
        while not ended and not error:
            if pos < n and data[pos] == QUOTE:
                # Quoted field.
                pos += 1
                buf = bytearray()
                closed = False
                while pos < n:
                    c = data[pos]
                    if c == QUOTE:
                        if pos + 1 < n and data[pos + 1] == QUOTE:
                            buf.append(QUOTE)
                            pos += 2
                            continue
                        pos += 1
                        closed = True
                        break
                    buf.append(c)
                    pos += 1
                if not closed:
                    # EOF inside quotes.
                    error = True
                    break
                fields.append(bytes(buf))
                # What follows the closing quote.
                if pos >= n:
                    ended = True
                elif data[pos] == COMMA:
                    pos += 1
                elif data[pos] == LF:
                    pos += 1
                    ended = True
                elif data[pos] == CR and pos + 1 < n and data[pos + 1] == LF:
                    pos += 2
                    ended = True
                else:
                    error = True
            else:
                # Unquoted field.
                start = pos
                while pos < n:
                    c = data[pos]
                    if c == COMMA or c == LF:
                        break
                    if c == CR and pos + 1 < n and data[pos + 1] == LF:
                        break
                    if c == QUOTE:
                        error = True
                        break
                    pos += 1
                if error:
                    break
                fields.append(bytes(data[start:pos]))
                if pos >= n:
                    ended = True
                elif data[pos] == COMMA:
                    pos += 1
                elif data[pos] == LF:
                    pos += 1
                    ended = True
                else:
                    # CR LF
                    pos += 2
                    ended = True
        if error:
            # Skip through the next LF (or EOF), ignoring quotes.
            idx = data.find(b'\n', pos)
            pos = n if idx < 0 else idx + 1
            results.append(None)
        else:
            results.append(fields)
    return results


def bounded_int(text, lo, hi):
    """Convert a validated integer string; return None if out of range."""
    neg = text.startswith('-')
    digits = text[1:] if neg else text
    digits = digits.lstrip('0')
    if len(digits) > 12:
        return None
    value = int(digits) if digits else 0
    if neg:
        value = -value
    if lo <= value <= hi:
        return value
    return None


def evaluate(fields, seen):
    """Return ('OK', id, qty, label) or ('ERR', reason)."""
    if fields is None:
        return ('ERR', 'SYNTAX')
    try:
        texts = [f.decode('utf-8') for f in fields]
    except UnicodeDecodeError:
        return ('ERR', 'UTF8')
    if len(fields) != 3:
        return ('ERR', 'COUNT')
    if not DIGITS_RE.fullmatch(texts[0]):
        return ('ERR', 'ID')
    ident = bounded_int(texts[0], 1, INT_MAX)
    if ident is None:
        return ('ERR', 'ID')
    if not QTY_RE.fullmatch(texts[2]):
        return ('ERR', 'QTY')
    qty = bounded_int(texts[2], INT_MIN, INT_MAX)
    if qty is None:
        return ('ERR', 'QTY')
    if ident in seen:
        return ('ERR', 'DUP')
    seen.add(ident)
    label = (texts[1].replace('\\', '\\\\')
                     .replace('\r', '\\r')
                     .replace('\n', '\\n'))
    return ('OK', ident, qty, label)


def main():
    data = sys.stdin.buffer.read()
    if data.startswith(b'\xef\xbb\xbf'):
        data = data[3:]

    lines = []
    accepted = 0
    rejected = 0
    seen = set()
    for number, fields in enumerate(parse_records(data), 1):
        result = evaluate(fields, seen)
        if result[0] == 'OK':
            accepted += 1
            _, ident, qty, label = result
            lines.append(f'OK {number} {ident} {qty} {label}')
        else:
            rejected += 1
            lines.append(f'ERR {number} {result[1]}')
    lines.append(f'END {accepted} {rejected}')

    sys.stdout.buffer.write(('\n'.join(lines) + '\n').encode('utf-8'))
    sys.stdout.buffer.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main())
