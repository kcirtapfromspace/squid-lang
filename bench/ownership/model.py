"""Check the iterator snapshot against Python, including zero and one element."""
import os
from pathlib import Path
import sys
import tempfile

from run import instrument, run

PROGRAM = """fn main() !io !alloc {
    for n in 0..41 {
        let xs: Vec(i64) = []
        for i in 0..n { xs.push(i * 7) }
        for i, x in xs { xs[i] = if i % 2 == 0 { x + i } else { x - i } }
        let before = [xs]
        for i, x in xs { xs[i] = 3 * x - i }
        print(before[0])
        print(xs)
        for i, x in xs { xs[(i + 1) % n] = x }
        print(xs)
    }
}
"""


def expected():
    for n in range(41):
        xs = [i * (8 if i % 2 == 0 else 6) for i in range(n)]
        yield xs
        xs = [3 * x - i for i, x in enumerate(xs)]
        yield xs
        yield xs[-1:] + xs[:-1]


def main(zig, self):
    answer = ''.join(f'{row}\n' for row in expected()).encode()
    with tempfile.TemporaryDirectory(dir='tmp') as root:
        folder = Path(root)
        src = folder / 'each.sq'
        src.write_text(PROGRAM)
        env = dict(os.environ, SQUID_CACHE=str(folder.resolve() / 'cache'))
        c = folder / 'each.c'
        run(env, zig, 'build', '--emit-c', src, '-o', c)
        ref = c.read_bytes()
        run(env, self, 'build', '--emit-c', src, '-o', c)
        assert c.read_bytes() == ref
        assert run(env, zig, 'run', '--sanitize', src).stdout == answer
        assert run(dict(env, SQUID_NATIVE='only'), self, 'run', src).stdout == answer
        instrument(c)
        exe = folder / 'count'
        run(env, 'clang', '-std=gnu17', '-O2', '-fno-strict-aliasing', '-w', c, '-o', exe)
        p = run(env, exe)
        assert p.stdout == answer
        # A live container and a write to the next element each force one
        # copy per nonempty vector. The first loop should need none.
        assert list(map(int, p.stderr.split())) == [80, 2 * 8 * sum(range(41))], p.stderr
        print('41 lengths, 80 required copies, 13120 bytes')


if __name__ == '__main__':
    main(*sys.argv[1:])
