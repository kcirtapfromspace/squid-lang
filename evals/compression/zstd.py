import sys
from compression import zstd

data = sys.stdin.buffer.read()
sys.stdout.buffer.write(zstd.compress(data, 3) if sys.argv[1] == "c" else zstd.decompress(data))
