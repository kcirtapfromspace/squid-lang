#!/usr/bin/env python3
"""more.py N: writes a Squid file with N functions of some length that do nothing of use, so that a small program is built as a large one is."""
import sys
n = int(sys.argv[1])
for i in range(n):
    print(f'fn more_{i}(x: i64) !alloc -> i64 {{\n    let xs = [x, x + {i}]\n    let s = x')
    for j in range(6): print(f'    if s % {i + j + 3} == {j} {{ xs.push(s * {j + 2}) }} else {{ s = s + xs[{j} % xs.len()] % {i + 7} }}')
    print('    s % 1000003\n}\n')
print('/// Calls each of them once.\npub fn all(x: i64) !alloc -> i64 {\n    let s = x')
for i in range(n): print(f'    s = more_{i}(s)')
print('    s\n}')
