import subprocess
import time


def case(name, commands, answers):
    return name, commands.replace('|', '\n'), ''.join(x + '\n' for x in answers.split())


base = 'begin|open A|open B|open C|deposit A 1.01|end|'
full = 'open A|deposit A 90000000000000.00|'
cases = [
    case('open', 'open A|deposit A 1.00|open A|balance A', 'OK OK ERR 1.00'),
    case('names', 'open a|open A|open A2|open abcdefghijklmnop|open abcdefghijklmnopq', 'OK OK ERR OK ERR'),
    case('spacing', ' open A|open  A|open A |open\tA||OPEN A|end', 'ERR ERR ERR ERR ERR ERR ERR'),
    case('format', 'open A|deposit A 1|deposit A .02|deposit A +1.00|deposit A 1.0|deposit A 0.001|balance A', 'OK ERR ERR ERR ERR ERR 0.00'),
    case('positive', 'open A|deposit A 0.00|deposit A 00001.02|balance A\n', 'OK ERR OK 1.02'),
    case('limit', full+'deposit A 0.01|balance A', 'OK OK ERR 90000000000000.00'),
    case('precision', 'open A|deposit A 89999999999999.99|balance A', 'OK OK 89999999999999.99'),
    case('transfer', base+'transfer A B 1.01|balance A|balance B', 'OK OK 0.00 1.01'),
    case('overdraft', base+'transfer A B 1.02|balance B|balance A', 'OK ERR 0.00 1.01'),
    case('distinct', base+'transfer A A 0.01|split A 0.02 2 B B|split A 0.01 1 A', 'OK ERR ERR ERR'),
    case('remainder', base+'split A 1.01 2 C B|balance B|balance C|balance A', 'OK OK 0.50 0.51 0.00'),
    case('small split', base+'split A 0.01 02 B C|balance B|balance C', 'OK OK 0.01 0.00'),
    case('count', base+'split A 1.00 0|split A 1.00 2 B|split A 1.00 1 B C', 'OK ERR ERR ERR'),
    case('credit limit', base+'deposit C 90000000000000.00|split A 1.00 2 B C|balance A|balance B', 'OK OK ERR 1.01 0.00'),
    case('tie', base+'fee A 5000|balance A', 'OK OK 0.50'),
    case('nearest', base+'fee A 49|balance A|fee A 50|balance A', 'OK OK 1.01 OK 1.00'),
    case('large fee', full+'fee A 9999|balance A', 'OK OK OK 9000000000.00'),
    case('rates', base+'fee A -1|fee A 10001|fee A 0|fee A 10000|balance A', 'OK ERR ERR OK OK 0.00'),
    case('rollback', base+'begin|open D|transfer A D 0.01|transfer A B 1.01|end|balance A|balance D', 'OK ERR 1.01 ERR'),
    case('batch syntax', 'begin|end|begin|open A|balance A|end|open A', 'OK ERR OK'),
    case('consume batch', 'begin|begin|open A|end|balance A|begin|open B', 'ERR ERR ERR'),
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
