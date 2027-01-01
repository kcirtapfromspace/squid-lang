"""From root on macOS: python3 bench/ownership/run.py BASE_SELF NEW_SELF [SELF_SOURCE]"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
from statistics import median
import subprocess
import sys
import tempfile
import time


def run(env, *args):
    p = subprocess.run(args, env=env, capture_output=True)
    if p.returncode:
        raise RuntimeError((args, p.stderr[:2000], p.stdout[:1000]))
    return p


def digest(buf):
    return hashlib.sha256(buf).hexdigest()


def instrument(path):
    # Separate untimed build, count at the runtime's three COW note sites.
    code = path.read_text()
    pattern = r'sq_profile_note\(SQ_COPY, (.*?), 1 << 16\);'
    code, hits = re.subn(pattern, r'count_copy(\1);', code)
    assert hits == 3
    path.write_text('''#include <stdio.h>
static long long copies, bytes_copied;
static void count_copy(long long n) { ++copies; bytes_copied += n; }
__attribute__((destructor)) static void report_copies(void) {
    fprintf(stderr, "%lld %lld\\n", copies, bytes_copied);
}
''' + code)


def timed(label, cases, output, expected=None):
    if slot := os.getenv('TIMING_SLOT'):
        args = [(env['SQUID_CACHE'], list(map(str, cmd))) for env, cmd in cases]
        subprocess.run([sys.executable, slot, sys.executable, __file__, '--measure',
                        label, json.dumps(args), str(output or ''), expected or ''], check=True)
    else:
        measure(label, cases, output, expected)


def measure(label, cases, output, expected):
    data = [[], []]
    print(label, os.getloadavg(), flush=True)
    for pair in range(6):
        for side in ([0, 1] if pair % 2 else [1, 0]):
            env, cmd = cases[side]
            if output:
                output.unlink(missing_ok=True)
            start = time.perf_counter_ns()
            p = run(env, '/usr/bin/time', '-l', *cmd)
            ms = (time.perf_counter_ns() - start) / 1e6
            answer = digest(output.read_bytes() if output else p.stdout)
            if expected is None:
                expected = answer
            assert answer == expected, (answer, expected)
            def counter(name):
                return int(re.search(rb'(\d+)\s+' + name, p.stderr)[1])
            if pair:
                data[side].append([round(ms, 3), counter(b'maximum resident set size'), counter(b'instructions retired')])
    print('sha256', expected, 'ms RSS_bytes instructions')
    for samples in data:
        print(samples, 'median', list(map(median, zip(*samples))), flush=True)


def render(folder, compilers, long=False):
    for name in ('picture', 'pictures', 'space', 'squid', 'letters', 'pen'):
        shutil.copyfile(f'site/src/{name}.sq', folder / (name + '.sq'))
    source = folder / 'main.sq'
    hero = '''import "./pictures"
fn main() !alloc !io {
    for _ in 0..4 { print(pictures.hero("1", "2")) }
}
'''
    animation = '''import "./picture"
import "./squid"
import "./space"
fn main() !alloc !io {
    let water = squid.Water { home: space.V { x: 2.0, y: 0.72 }, angle: 2.4 }
    let times = [0.0, 0.25, 1.0, 10.0, 30.0, 60.0, 90.0]
    print(picture.moving(squid.swim(water, 4), squid.flee(water, times, 90.0), times, 90.0))
}
'''
    source.write_text(animation if long else hero)
    cases = []
    exact = []
    for side, (env, compiler) in enumerate(compilers):
        exe = folder / f'hero{side}'
        run(env, compiler, 'build', source, '-o', exe)
        cases.append((env, [exe]))
        c = folder / f'hero{side}.c'
        run(env, compiler, 'build', '--emit-c', source, '-o', c)
        instrument(c)
        counted = folder / f'count{side}'
        run(env, 'clang', '-std=gnu17', '-O2', '-fno-strict-aliasing', '-fno-finite-loops',
            '-ffp-contract=off', '-w', '-pthread', c, '-o', counted)
        p = run(env, counted)
        exact.append(list(map(int, p.stderr.split())))
        raw = run(env, compiler, 'profile', '--json', source).stdout
        assert raw.startswith(p.stdout) and p.stdout == run(env, exe).stdout
        if side == 0:
            expected = digest(p.stdout)
        assert digest(p.stdout) == expected
        profile = json.loads(raw[len(p.stdout):])
        print(compiler, 'exact copies, bytes', exact[-1], 'sampled', profile['copies'], flush=True)
    assert exact[0][1] > exact[1][1]
    timed('90-second animation' if long else 'four hero SVGs', cases, None, expected)


if __name__ == '__main__':
    if sys.argv[1] == '--measure':
        cases = [(dict(os.environ, SQUID_CACHE=cache, SQUID_NATIVE='no'), cmd)
                 for cache, cmd in json.loads(sys.argv[3])]
        measure(sys.argv[2], cases, Path(sys.argv[4]) if sys.argv[4] else None, sys.argv[5] or None)
        sys.exit()
    with tempfile.TemporaryDirectory(dir='tmp') as root:
        folder = Path(root).resolve()
        compilers = [(dict(os.environ, SQUID_CACHE=str(folder / f'cache{i}'), SQUID_NATIVE='no'), name)
                     for i, name in enumerate(sys.argv[1:3])]
        for _, name in compilers:
            print(name, digest(Path(name).read_bytes()))
        render(folder, compilers)
        render(folder, compilers, long=True)
        out = folder / 'app.c'
        src = sys.argv[3] if len(sys.argv) > 3 else 'self'
        timed('self emit C', [(env, [cc, 'build', '--emit-c', src, '-o', out])
                              for env, cc in compilers], out)
