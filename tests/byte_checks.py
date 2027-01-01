"""Check the guards and first-store decisions, in addition to tests/run's output checks."""
from pathlib import Path
import re
import subprocess
import tempfile


def emitted(compiler, source, out):
    subprocess.run([compiler, "build", source, "--emit-c", "-o", out], check=True)
    return out.read_text()


def groups(source):
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "words.c"
        c = emitted("zig-out/bin/squidc", source, out)
        assert c == emitted("zig-out/bin/squidc-self", source, out), source
    runs = []
    for part in c.split("if (sq_bytes_fit(")[1:]:
        fast, slow = part.split("} else {", 1)
        stores = re.findall(r"sq_bytes_set_u\d+_le\(.*?, (true|false)\);", fast)
        reads = re.findall(r"sq_bytes_u\d+_le\(", fast)
        if stores:
            assert stores == ["true"] + ["false"] * (len(stores) - 1), fast
        assert "sqx_bytes_" in slow, source
        runs.append((len(reads), len(stores)))
    return sorted(runs)


if __name__ == "__main__":
    # The binding of an alias must separate the two pairs of stores.
    assert groups("tests/run/bytes_adjacent.sq") == [(0, 2), (0, 2), (1, 2), (1, 3), (2, 0), (2, 0)]
    assert groups("bench/split_loops/look.sq") == [(4, 0), (4, 4)]
    print("both emitters agree on groups and ownership checks")
