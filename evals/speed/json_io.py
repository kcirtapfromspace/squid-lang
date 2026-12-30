import json
import sys

print(json.dumps(json.load(sys.stdin), ensure_ascii=False, separators=(",", ":")))
