import re
import sys

data = sys.stdin.read()
seq = re.sub(">.*\n|\n", "", data)
clean = len(seq)
for pattern in """agggtaaa|tttaccct [cgt]gggtaaa|tttaccc[acg] a[act]ggtaaa|tttacc[agt]t
ag[act]gtaaa|tttac[agt]ct agg[act]taaa|ttta[agt]cct aggg[acg]aaa|ttt[cgt]ccct
agggt[cgt]aa|tt[acg]accct agggta[cgt]a|t[acg]taccct agggtaa[cgt]|[acg]ttaccct""".split():
    print(pattern, len(re.findall(pattern, seq)))
for pattern, value in [
    ("tHa[Nt]", "<4>"),
    ("aND|caN|Ha[DS]|WaS", "<3>"),
    ("a[NSt]|BY", "<2>"),
    ("<[^>]*>", "|"),
    ("[|][^|]+[|]", "-"),
]:
    seq = re.sub(pattern, value, seq)
print("", len(data), clean, len(seq), sep="\n")
