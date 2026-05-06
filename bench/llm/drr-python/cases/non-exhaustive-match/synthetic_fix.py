from enum import Enum
class Light(Enum):
    RED=1; GREEN=2
def score(l: Light) -> int:
    if l is Light.RED: return 1
    if l is Light.GREEN: return 2
