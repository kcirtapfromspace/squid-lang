"""Compare squid-local test and affected after the same edit. Run from the repository root.
Pass an unchanged copy of tools/squid-local as the first argument.
"""
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time


def fixture(root):
    src = root / "src"
    src.mkdir()
    (root / "squid.toml").write_text('[package]\nname = "edit"\nversion = "0.1.0"\nentry = "src/main.sq"\n')
    (src / "main.sq").write_text('import "./quote"\nfn main() !io { print(quote.price()) }\n')
    (src / "quote.sq").write_text('import "./rate"\npub fn price() -> i64 { rate.rate() + 4 }\n')
    (src / "invoice.sq").write_text('import "./quote"\ntest "total" { assert(quote.price() > 4) }\n')
    for i in range(12):
        (src / f"ledger{i}.sq").write_text(f'''test "sum {i}" (x: i64) {{
    let n = x % 100
    let sum: i64 = 0
    for j in 0..10000 {{ sum += n + j }}
    assert(sum == 10000 * n + 49995000)
}}
''')
    return src / "rate.sq"


def measure(label, cmd, edit=None):
    start = time.perf_counter()
    if edit is not None:
        leaf.write_text(f"pub fn rate() -> i64 {{ {edit} }}\n")
    output = subprocess.check_output(cmd, cwd=root, env=env)
    samples.setdefault(label, []).append(round(1000 * (time.perf_counter() - start), 2))
    return output


cc = Path(os.environ.get("SQUIDC", "zig-out/bin/squidc-self")).resolve()
base = [Path(sys.argv[1]).resolve(), "--json", "--compiler", cc, "test", "."]
candidate = [Path("tools/squid-local").resolve(), "--json", "--compiler", cc, "affected", "."]
samples = {}
with tempfile.TemporaryDirectory(dir="tmp") as folder:
    root = Path(folder).resolve()
    leaf = fixture(root)
    env = dict(os.environ, SQUID_CACHE=str(root / "cache"))
    build = [cc, "build", ".", "-o", "app"]
    measure("cold build", build, 1)
    for i in range(5):
        measure("warm build", build)
    for i in range(5):
        measure("edited build", build, 20 + i)
    for kind, flags in [("full", []), ("selected", ["--filter", "invoice"])]:
        # Isolate test execution with standalone C binaries, outside the CLI timings.
        measure(kind + " emit", [cc, "test", ".", "--emit-c", "-o", "suite.c", *flags])
        measure(kind + " cc", ["cc", "suite.c", "-o", kind, "-lm", "-lpthread"])
        for i in range(5):
            lines = measure(kind + " execution", [root / kind, "--json"]).splitlines()
            assert len(lines) == (13 if not flags else 1)
    measure("baseline warmup", base, 2)
    measure("initial inventory", candidate, 2)
    measure("filtered warmup", candidate, 3)
    for i in range(9):
        pair = [("baseline", base), ("candidate", candidate)]
        for label, command in pair[::(-1 if i % 2 else 1)]:
            leaf.write_text("pub fn rate() -> i64 { 3 }\n")
            result = json.loads(measure(label, command, i + 4))
            if label == "candidate":
                assert result["filters"] == ["invoice"] and len(result["runs"]) == 1, result
                selected = result["runs"][0]["records"]
            else:
                assert len(result["records"]) == 13
                relevant = [row for row in result["records"] if row["test"] == "total"]
        assert relevant == selected
    for label, values in samples.items():
        print(label, statistics.median(values), "ms", values)
