import os
import select
import subprocess
import tempfile
import time


def scenarios():
    add = ('add x', '1')
    take = ('take A 5 10', '1 x')
    leased = [add, take]
    yield 'empty', [('list 0', None), ('take A 1 0', 'EMPTY')]
    yield 'text', [(['add', ' a  "b" '], '1'), ('list 0', '1 READY  a  "b" ')]
    yield 'order', [add, ('add y', '2'), take, ('take A 2 11', '2 y'),
                    ('list 12', '1 A 15 x\n2 A 13 y')]
    yield 'skip leased', leased + [('add y', '2'), ('take B 2 11', '2 y'),
                                  ('done 2 B 12', 'OK'), ('list 12', '1 A 15 x')]
    yield 'duplicate text', [add, ('add x', '2'), take, ('take A 5 10', '2 x')]
    yield 'exclusive', leased + [('take B 1 14', 'EMPTY')]
    yield 'expiry', leased + [('take B 1 15', '1 x'), ('list 15', '1 B 16 x')]
    yield 'oldest', leased + [('add y', '2'), ('take B 2 17', '1 x')]
    yield 'owner', leased + [('done 1 a 11', 'ERR'), ('list 11', '1 A 15 x')]
    yield 'late', leased + [('done 1 A 15', 'ERR'), ('list 15', '1 READY x')]
    yield 'replacement', leased + [('take B 5 16', '1 x'), ('done 1 A 17', 'ERR'),
                                    ('done 1 B 17', 'OK')]
    yield 'no reuse', leased + [('done 1 A 12', 'OK'), ('list 12', None), ('add z', '2')]
    yield 'unleased', [add, ('done 1 A 0', 'ERR'), ('done 9 A 0', 'ERR')]
    yield 'read only', leased + [('list 20', '1 READY x'), ('list 12', '1 A 15 x')]
    yield 'bounds', [add, ('take Bob 1000000000 1000000000', '1 x'),
                     ('list 1000000000', '1 Bob 2000000000 x')]
    yield 'numbers', [add, ('take A 0 1', 'ERR'), ('take A 1 01', 'ERR'),
                      ('take A 1 -1', 'ERR'), ('list 0', '1 READY x')]
    yield 'syntax', [('add a b', 'ERR'), (['add', ''], 'ERR'), ('list', 'ERR'),
                     ('take A1 1 0', 'ERR'), ('pop', 'ERR'), add]


def check(condition, detail):
    if not condition:
        raise AssertionError(str(detail)[:400])


def output(p):
    check(p.code == 0 and not p.err, (p.code, p.err))
    return p.out


def concurrent(command, args, cwd, budget):
    processes = []
    try:
        for call in args:
            processes.append(subprocess.Popen(command + call.split(), cwd=cwd,
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE))
        results = []
        for p in processes:
            out, err = p.communicate(timeout=budget())
            check(p.returncode == 0 and not err, (p.returncode, err))
            results.append(out)
        return results
    finally:
        for p in processes:
            if p.poll() is None:
                p.kill()
            p.wait()


def race(name, command, cwd, call, budget):
    workers = 'ABCDEFGH'
    if name == 'parallel add':
        ids = concurrent(command, ['add ' + w for w in workers], cwd, budget)
        check(sorted(ids) == [f'{i}\n'.encode() for i in range(1, 9)], ids)
        rows = sorted((int(i), w) for i, w in zip(ids, workers))
        call('list 0', '\n'.join(f'{i} READY {w}' for i, w in rows))
    elif name == 'parallel take':
        call('add x', '1')
        results = concurrent(command, [f'take {w} 9 0' for w in workers], cwd, budget)
        check(sorted(results) == [b'1 x\n'] + [b'EMPTY\n'] * 7, results)
        call('list 0', '1 ' + workers[results.index(b'1 x\n')] + ' 9 x')
    else:
        call('add x', '1')
        call('take A 5 0', '1 x')
        results = concurrent(command, ['done 1 A 2'] * 6, cwd, budget)
        check(sorted(results) == [b'ERR\n'] * 5 + [b'OK\n'], results)
        call('list 2', None)


def crash(name, command, cwd, call, budget):
    start = time.monotonic()
    call('add x', '1')
    duration = time.monotonic() - start
    acknowledged = name != 'interrupt add'
    action = ['add', 'y']
    expected = b'2'
    if name == 'kill after take':
        action = ['take', 'A', '5', '0']
        expected = b'1'
    elif name == 'kill after done':
        call('take A 5 0', '1 x')
        action = ['done', '1', 'A', '1']
        expected = b'O'
    attempts = [0] if acknowledged else [0, .5, .85, 1]
    for fraction in attempts:
        p = subprocess.Popen(command + action, cwd=cwd, stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            if acknowledged:
                check(select.select([p.stdout], [], [], budget())[0], 'no output')
                first = os.read(p.stdout.fileno(), 1)
                check(first == expected, first)
            else:
                time.sleep(min(duration * fraction, .25))
        finally:
            p.kill()
            out, err = p.communicate(timeout=1)
        if name == 'kill after take':
            call('list 1', '1 A 5 x')
            call('done 1 A 2', 'OK')
            return
        if name == 'kill after done':
            call('list 1', None)
            call('add z', '2')
            return
        rows = call('list 0')
        original = b'1 READY x\n'
        both = original + b'2 READY y\n'
        check(rows == both or (not acknowledged and not out and rows == original), rows)
        if rows == both:
            call('add z', '3')
            return
    call('add z', '2')


def tests(run):
    deadline = time.monotonic() + 53

    def budget():
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError('suite timeout')
        return min(3, left)

    def call(args, expected=...):
        argv = args.split() if isinstance(args, str) else args
        got = output(run(argv, cwd=cwd, timeout=budget()))
        if expected is not ...:
            want = b'' if expected is None else (expected + '\n').encode()
            check(got == want, (argv, want, got))
        return got

    extra = ['parallel add', 'parallel take', 'parallel done',
             'kill after output', 'kill after take', 'kill after done', 'interrupt add']
    for name, steps in list(scenarios()) + [(x, None) for x in extra]:
        try:
            budget()
            with tempfile.TemporaryDirectory() as cwd:
                if steps:
                    for args, expected in steps:
                        call(args, expected)
                elif name.startswith('parallel'):
                    race(name, run.command, cwd, call, budget)
                else:
                    crash(name, run.command, cwd, call, budget)
        except (AssertionError, OSError, subprocess.TimeoutExpired, ValueError) as exc:
            yield name, False, str(exc)
        else:
            yield name, True, ''
