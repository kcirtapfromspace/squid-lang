import sys
import zlib

data = sys.stdin.buffer.read()
if sys.argv[1] == "c":
    encoder = zlib.compressobj(wbits=31)
    result = encoder.compress(data) + encoder.flush()
else:
    result = zlib.decompress(data, 31)
sys.stdout.buffer.write(result)
