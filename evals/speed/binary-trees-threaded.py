import sys
from concurrent.futures import ThreadPoolExecutor


def build(d):
    return (build(d - 1), build(d - 1)) if d else tuple([None, None])


def count(t):
    return 1 + count(t[0]) + count(t[1]) if t[0] else 1


def check(d):
    times = 1 << (n + 4 - d)
    total = sum(count(build(d)) for _ in range(times))
    return f"{times}\t trees of depth {d}\t check: {total}"


n = int(sys.argv[1])
print(f"stretch tree of depth {n+1}\t check: {count(build(n+1))}")
tree = build(n)
with ThreadPoolExecutor(4) as pool:
    for line in pool.map(check, range(4, n + 1, 2)):
        print(line)
print(f"long lived tree of depth {n}\t check: {count(tree)}")
