from collections import Counter
import sys

seq = "".join(sys.stdin.read().split(">THREE")[1].splitlines()[1:]).upper()
for k in (1, 2):
    n = len(seq) - k + 1
    counts = Counter(seq[i : i + k] for i in range(n))
    for key in sorted(counts, key=lambda x: (-counts[x], x)):
        print(key, f"{100 * counts[key] / n:.3f}")
    print()
for key in ("GGT", "GGTA", "GGTATT", "GGTATTTTAATT", "GGTATTTTAATTTATAGT"):
    print(sum(seq.startswith(key, i) for i in range(len(seq))), key, sep="\t")
