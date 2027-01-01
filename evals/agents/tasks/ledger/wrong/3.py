import sys

LIMIT = 9000000000000000


def require(condition):
    if not condition:
        raise ValueError


def integer(s):
    require(s.isdigit())
    significant = s.lstrip('0') or '0'
    require(len(significant) <= 16)
    return int(significant)


def cents(s):
    whole, dot, fraction = s.partition('.')
    require(dot and len(fraction) == 2)
    value = integer(whole) * 100 + integer(fraction)
    require(0 < value <= LIMIT)
    return value


def execute(accounts, line, batch):
    op, *args = line.split(' ')

    def validate(names):
        require(len(set(names)) == len(names))
        require(all(x in accounts for x in names))

    def change(name, delta):
        new = accounts[name] + delta
        require(0 <= new <= LIMIT)
        accounts[name] = new

    if op == 'open':
        a, = args
        require(a.isalpha() and len(a) <= 16 and a not in accounts)
        accounts[a] = 0
    elif op == 'balance' and not batch:
        a, = args
        validate([a])
        return f'{accounts[a] // 100}.{accounts[a] % 100:02}'
    elif op == 'deposit':
        a, amount = args
        validate([a])
        change(a, cents(amount))
    elif op == 'transfer':
        a, b, amount = args
        validate([a, b])
        value = cents(amount)
        change(a, -value)
        change(b, value)
    elif op == 'split':
        a, amount, count, *targets = args
        n = integer(count)
        require(1 <= n <= 100 and n == len(targets))
        validate([a] + targets)
        value = cents(amount)
        change(a, -value)
        share, extra = divmod(value, n)
        for i, name in enumerate(targets):
            change(name, share + (i < extra))
    elif op == 'fee':
        a, rate = args
        validate([a])
        bp = integer(rate)
        require(bp <= 10000)
        high, low = divmod(accounts[a], 10000)
        charge = high * bp + (low * bp + 5000) // 10000
        change(a, -charge)
    else:
        raise ValueError
    return 'OK'


def main():
    accounts = {}
    lines = (line.rstrip(b'\n').decode('ascii') for line in sys.stdin.buffer)
    for line in lines:
        batch = line == 'begin'
        commands = []
        if batch:
            for item in lines:
                if item == 'end':
                    break
                commands.append(item)
            else:
                print('ERR')
                break
        else:
            commands.append(line)
        trial = accounts if batch else accounts.copy()
        result = 'OK'
        try:
            for item in commands:
                result = execute(trial, item, batch)
        except ValueError:
            print('ERR')
        else:
            accounts = trial
            print(result)


if __name__ == '__main__':
    main()
