import sys
from concurrent.futures import ThreadPoolExecutor

n = int(sys.argv[1])


def row(y):
    buf = bytearray(n // 8)
    for x in range(n):
        c = complex(2 * x / n - 1.5, 2 * y / n - 1)
        z = 0j
        for _ in range(50):
            z = z * z + c
            if z.real * z.real + z.imag * z.imag > 4:
                break
        else:
            buf[x // 8] |= 128 >> (x % 8)
    return buf


out = sys.stdout.buffer
out.write(f"P4\n{n} {n}\n".encode())
if len(sys.argv) > 2:
    with ThreadPoolExecutor(4) as pool:
        out.writelines(pool.map(row, range(n)))
else:
    out.writelines(map(row, range(n)))
