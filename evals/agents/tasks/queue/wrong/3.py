import fcntl
import json
import os
import sys


def number(s, minimum=1):
    if not (s.isascii() and s.isdigit() and len(s) <= 10 and
            (len(s) == 1 or s[0] != '0') and minimum <= int(s) <= 1000000000):
        raise ValueError
    return int(s)


def worker(s):
    if not (s.isascii() and s.isalpha() and len(s) <= 20):
        raise ValueError
    return s


def available(job, now):
    return job[2] is None or now >= job[3]


def perform(state, args):
    op, *params = args
    jobs = state['jobs']
    if op == 'add':
        text, = params
        if not (1 <= len(text) <= 200 and text.isascii() and text.isprintable()):
            raise ValueError
        ident = max((job[0] for job in jobs), default=0) + 1
        state['next'] += 1
        jobs.append([ident, text, None, 0])
        return [str(ident)]
    if op == 'take':
        name, seconds, now = params
        name, seconds, now = worker(name), number(seconds), number(now, 0)
        for job in jobs:
            if available(job, now):
                job[2:] = [name, now + seconds]
                return [f'{job[0]} {job[1]}']
        return ['EMPTY']
    if op == 'done':
        ident, name, now = params
        ident, name, now = number(ident), worker(name), number(now, 0)
        for job in jobs:
            if job[0] == ident and job[2] == name and now < job[3]:
                jobs.remove(job)
                return ['OK']
    if op == 'list':
        now, = params
        now = number(now, 0)
        result = []
        for job in jobs:
            status = 'READY' if available(job, now) else f'{job[2]} {job[3]}'
            result.append(f'{job[0]} {status} {job[1]}')
        return result
    raise ValueError


def main():
    with open('lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            with open('state') as stream:
                state = json.load(stream)
        except FileNotFoundError:
            state = {'next': 1, 'jobs': []}
        try:
            output = perform(state, sys.argv[1:])
        except ValueError:
            output = ['ERR']
        else:
            if sys.argv[1] != 'list':
                with open('pending', 'w') as stream:
                    json.dump(state, stream)
                os.replace('pending', 'state')
    for line in output:
        print(line)


if __name__ == '__main__':
    main()
