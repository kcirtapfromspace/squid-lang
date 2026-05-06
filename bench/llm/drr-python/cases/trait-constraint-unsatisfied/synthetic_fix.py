class HashableBox:
    def __init__(self, v): self.v = v
    def hash(self): return self.v
def hash_one(x):
    return x.hash()
def main() -> int:
    return hash_one(HashableBox(1))
