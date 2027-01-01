import subprocess
import time

cases = [
    ("empty", b"", "END 0 0\n"),
    ("bom", '\ufeff"4",雪,2\r\n', "OK 1 4 2 雪\nEND 1 0\n"),
    ("embedded bom", "1,\ufeffx,0", "OK 1 1 0 \ufeffx\nEND 1 0\n"),
    ("quotes", '1,"a,""b""","3"', 'OK 1 1 3 a,"b"\nEND 1 0\n'),
    ("line endings", '1,"a\r\nb\nc",4\r\n2,x,1', "OK 1 1 4 a\\r\\nb\\nc\nOK 2 2 1 x\nEND 2 0\n"),
    ("escape", '1,\\n\r,0', 'OK 1 1 0 \\\\n\\r\nEND 1 0\n'),
    ("empty label", "1,,-0\n", "OK 1 1 0 \nEND 1 0\n"),
    ("arity", "\n1,x\n1,x,2,\n", "ERR 1 COUNT\nERR 2 COUNT\nERR 3 COUNT\nEND 0 3\n"),
    ("bad quote", '1,a"b,"x\n2,y,3', 'ERR 1 SYNTAX\nOK 2 2 3 y\nEND 1 1\n'),
    ("after quote", '1,"a" ,3\n', "ERR 1 SYNTAX\nEND 0 1\n"),
    ("unfinished", '1,"a\n2,b,0\n', "ERR 1 SYNTAX\nEND 0 1\n"),
    ("encoding", b'1,\xc0\xaf,2\n1,x,3', "ERR 1 UTF8\nOK 2 1 3 x\nEND 1 1\n"),
    ("priority", b'\xff"\n\xed\xa0\x80\nx,a,b', "ERR 1 SYNTAX\nERR 2 UTF8\nERR 3 ID\nEND 0 3\n"),
    ("id range", "0,x,1\n2147483648,x,1\n٢,x,3", "ERR 1 ID\nERR 2 ID\nERR 3 ID\nEND 0 3\n"),
    ("limits", "2147483647,x,-2147483648\n2,y,2147483647", "OK 1 2147483647 -2147483648 x\nOK 2 2 2147483647 y\nEND 2 0\n"),
    ("overflow", "1,x,-2147483649\n2,x,2147483648", "ERR 1 QTY\nERR 2 QTY\nEND 0 2\n"),
    ("numbers", "1,x,+2\n1,x, 2\n1,x,", "ERR 1 QTY\nERR 2 QTY\nERR 3 QTY\nEND 0 3\n"),
    ("duplicates", "01,x,02\n1,y,0\n01,z,x", "OK 1 1 2 x\nERR 2 DUP\nERR 3 QTY\nEND 1 2\n"),
]


def tests(run):
    deadline = time.monotonic() + 55
    for name, source, expected, *errors in cases:
        data = source if isinstance(source, bytes) else source.encode()
        want = (2 if errors else 0, expected.encode(), ''.join(errors).encode())
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            yield name, False, "suite timeout"
            continue
        try:
            p = run([], data, timeout=min(3, remaining))
            got = p.code, p.out, p.err
            yield name, got == want, "" if got == want else f"expected {want!r}, got {got!r}"[:500]
        except subprocess.TimeoutExpired:
            yield name, False, "timeout"
