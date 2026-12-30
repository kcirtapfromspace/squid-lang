from collections import Counter
import sys

counts = Counter(sys.stdin.read().split())
for key in sorted(counts):
    print(key, counts[key])
