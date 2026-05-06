# Not directly comparable: Squid exposes closure allocation in signatures
def main() -> int:
    base = 40
    add = lambda x: x + base
    return add(2)
