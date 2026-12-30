import sys

sys.set_int_max_str_digits(0)
n = int(sys.argv[1])
acc, den, num = 0, 1, 1
line, i, k = "", 0, 0
while i < n:
    k += 1
    odd = 2 * k + 1
    acc = (acc + 2 * num) * odd
    den *= odd
    num *= k
    if num > acc:
        continue
    three = num * 3 + acc
    digit = three // den
    if digit != (three + num) // den:
        continue
    line += str(digit)
    i += 1
    if i % 10 == 0 or i == n:
        print(f"{line:<10}\t:{i}")
        line = ""
    acc = (acc - den * digit) * 10
    num *= 10
