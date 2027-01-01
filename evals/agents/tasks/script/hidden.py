import subprocess
import time


def case(name, program, output='', error=None):
    result = name, program.replace('|', '\n'), output
    return result if not error else result + (f'ERROR {error}\n',)


cases = [
    case('strings', 'let x "a  b"|print ( x + " c" )|print ""', 'a  b c\n\n'),
    case('comparison', 'print ( "x" == "x" )|print ( 3 < 3 )|print ( -2 < 0 )', '1\n0\n1\n'),
    case('division', 'print ( -7 / 3 )|print ( 7 / -3 )|print ( 9223372036854775807 / 3 )', '-2\n-2\n3074457345618258602\n'),
    case('add overflow', 'print 8||  print ( 9223372036854775807 + 1 )|print 9', '8\n', 3),
    case('subtract overflow', 'print ( -9223372036854775808 - 1 )', '', 1),
    case('multiply overflow', 'print ( 4294967296 * 4294967296 )', '', 1),
    case('divide overflow', 'print ( -9223372036854775808 / -1 )', '', 1),
    case('zero divisor', 'let x 0|print ( 9 / x )', '', 2),
    case('mixed addition', 'print ( "3" + 4 )', '', 1),
    case('mixed equality', 'print ( 1 == "1" )', '', 1),
    case('condition', 'if ""|print 1|end', '', 1),
    case('branch', 'if 0|print missing|else|if -1|print 2|else|print 3|end|end', '2\n'),
    case('shadow', 'let x 3|if 1|let x ( x + 1 )|set x 8|print x|end|print x', '8\n3\n'),
    case('iteration', 'let x 0|while ( x < 3 )|let y x|set x ( y + 1 )|end|print x|print y', '3\n', 7),
    case('redeclaration', 'let x 1|let x 2', '', 2),
    case('undefined set', 'set x 2', '', 1),
    case('recursion', 'fn fact n|if n|return ( n * ( call fact ( n - 1 ) ) )|end|return 1|end|print ( call fact 6 )', '720\n'),
    case('lexical scope', 'fn read|return x|end|fn outer x|return ( call read )|end|let x 4|print ( call outer 7 )', '4\n'),
    case('global write', 'fn bump|set x ( x + 1 )|return x|end|let x 1|print ( call bump )|print x', '2\n2\n'),
    case('parameter', 'fn f a|let a 2|return a|end|print ( call f 1 )', '', 2),
    case('fallthrough', 'fn f|print 1|end|print ( call f )', '1\n', 3),
    case('arity', 'fn f x|return x|end|print ( call f )', '', 4),
    case('order', 'fn echo x|print x|return x|end|print ( call absent ( call echo 1 ) ( call echo 2 ) )', '1\n2\n', 5),
    case('callee error', 'fn f|print "ok"|return ( 1 / 0 )|end|print ( call f )', 'ok\n', 3),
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
