#!/usr/bin/env python3
"""Every whole program in the documentation and every example has to compile, and its tests to pass.

What stands in a block marked `output` right after a program is what it must print. `trap` in the first line of
the program (`// trap`) says that it stops, `// error` that it does not compile.
"""
import os, re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
bad = count = 0
with tempfile.TemporaryDirectory() as tmp:
    for doc in [ROOT / "README.md", *sorted((ROOT / "docs").glob("*.md")), *sorted((ROOT / "docs/book").glob("*.md"))]:
        if doc.name == "duck-log.md": continue
        text = doc.read_text()
        for m in re.finditer(r"^```squid\n(.*?)^```\n(?:\n```output\n(.*?)^```)?", text, re.M | re.S):
            if not re.search(r"^fn main\(", m[1], re.M):
                continue
            count += 1
            at = text[: m.start()].count("\n") + 1
            f = Path(tmp) / f"doc{count}.sq"
            f.write_text(m[1])
            wrong, stops = m[1].startswith("// error"), m[1].startswith("// trap") or "\nerror: " in "\n" + (m[2] or "")
            if m[2] is not None:
                r = subprocess.run([SQUIDC, "check" if wrong else "run", f.name], capture_output=True, text=True, cwd=tmp)
                got = re.sub(rf"doc{count}\.sq", "main.sq", r.stdout + r.stderr)
                if got.rstrip() != m[2].rstrip() or (r.returncode != 0) != (wrong or stops):
                    bad += 1
                    print(f"{doc.name}:{at}: prints\n{got}")
                    continue
            if wrong: continue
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
