import re, time
for n in range(14, 31):
    start = time.perf_counter()
    re.search(r"^(a+)+$", "a" * n + "!")
    took = time.perf_counter() - start
    print(n, round(took * 1e9), flush=True)
    if took > 4:
        break
