#!/usr/bin/env python3
"""Every whole program in the documentation and every example has to compile, and its tests to pass."""
import os, re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
bad = count = 0
with tempfile.TemporaryDirectory() as tmp:
    for doc in [ROOT / "README.md", ROOT / "docs/guide.md"]:
        text = doc.read_text()
        for m in re.finditer(r"^```squid\n(.*?)^```", text, re.M | re.S):
            if not re.search(r"^fn main\(", m[1], re.M):
                continue
            count += 1
            at = text[: m.start()].count("\n") + 1
            f = Path(tmp) / f"doc{count}.sq"
            f.write_text(m[1])
            for command in ("check", "test", "fmt"):
                r = subprocess.run([SQUIDC, command, *(["--check"] if command == "fmt" else []), f], capture_output=True, text=True)
                if r.returncode or command == "check" and r.stdout + r.stderr:
                    bad += 1
                    print(f"{doc.name}:{at}: squidc {command}\n{r.stdout}{r.stderr}")
                    break
for example in [*sorted((ROOT / "examples").glob("*.sq")), ROOT / "examples/markdown", ROOT / "examples/web"]:
    count += 1
    for command in ("check", "test"):
        r = subprocess.run([SQUIDC, command, example], capture_output=True, text=True)
        if r.returncode or command == "check" and r.stdout + r.stderr:
            bad += 1
            print(f"{example}: squidc {command}\n{r.stdout}{r.stderr}")
print(f"{count} programs, {bad} bad")
sys.exit(bad > 0 or not count)
