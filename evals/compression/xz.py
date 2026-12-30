import lzma
import sys

data = sys.stdin.buffer.read()
sys.stdout.buffer.write(lzma.compress(data, preset=3) if sys.argv[1] == "c" else lzma.decompress(data))
