import sys


def records(data):
    i = 0
    while i < len(data):
        fields = []
        while True:
            field = bytearray()
            quoted = data[i:i+1] == b'"'
            bad = False
            if quoted:
                i += 1
                while i < len(data):
                    if data[i] == 34:
                        i += 1
                        if data[i:i+1] != b'"':
                            break
                    field.append(data[i])
                    i += 1
                else:
                    bad = True
            else:
                while i < len(data) and data[i] not in (10, 34, 44) and data[i:i+2] != b'\r\n':
                    field.append(data[i])
                    i += 1
            fields.append(bytes(field).replace(b'\r\n', b'\n'))
            if not bad:
                if i == len(data):
                    yield fields
                    break
                if data[i] == 44:
                    i += 1
                    continue
                if data[i] == 10 or data[i:i+2] == b'\r\n':
                    i += 1 if data[i] == 10 else 2
                    yield fields
                    break
            end = data.find(b'\n', i)
            i = len(data) if end < 0 else end + 1
            yield None
            break


def number(s, signed=False):
    negative = signed and s.startswith('-')
    digits = s[1:] if negative else s
    if not digits.isascii() or not digits.isdigit():
        return None
    digits = digits.lstrip('0') or '0'
    if len(digits) > 10:
        return None
    value = int(digits) * (-1 if negative else 1)
    if (-2147483648 if signed else 1) <= value <= 2147483647:
        return value


def main():
    data = sys.stdin.buffer.read()
    if data.startswith(b'\xef\xbb\xbf'):
        data = data[3:]
    seen = set()
    rejected = 0
    for n, raw in enumerate(records(data), 1):
        reason = 'SYNTAX'
        if raw is not None:
            try:
                fields = [f.decode('utf8') for f in raw]
            except UnicodeError:
                reason = 'UTF8'
            else:
                reason = 'COUNT'
                if len(fields) == 3:
                    key, label, qty = fields
                    ident = number(key)
                    value = number(qty, True)
                    if ident is None:
                        reason = 'ID'
                    elif value is None:
                        reason = 'QTY'
                    elif ident in seen:
                        reason = 'DUP'
                    else:
                        seen.add(ident)
                        label = label.replace('\\', '\\\\').replace('\r', '\\r').replace('\n', '\\n')
                        sys.stdout.buffer.write(f'OK {n} {ident} {value} {label}\n'.encode())
                        continue
        rejected += 1
        sys.stdout.buffer.write(f'ERR {n} {reason}\n'.encode())
    sys.stdout.buffer.write(f'END {len(seen)} {rejected}\n'.encode())


if __name__ == '__main__':
    main()
