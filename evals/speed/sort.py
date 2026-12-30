import sys

for a, b in sorted(tuple(map(int, line.split())) for line in sys.stdin):
    print(a, b)
