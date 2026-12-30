#!/usr/bin/env python3
"""Every whole program in the documentation and every example has to compile, and its tests to pass.

What stands in a block marked `output` right after a program is what it must print, and in one marked `prove` what
`squidc prove` must say about it. `// trap` in the first line of the program says that it stops, `// error` that it
does not compile. `docs.py --write` puts what they really say into those blocks, and formats the programs:
look at the difference.
"""
import os, re, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from prover import prover
from trap_output import matches

ROOT = Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
PROGRAM = re.compile(r"^```squid\n(.*?)^```\n(?:\n```output\n(.*?)^```\n)?(?:\n```prove\n(.*?)^```\n)?", re.M | re.S)
docs = [ROOT / "README.md", *sorted((ROOT / "docs").glob("*.md")), *sorted((ROOT / "docs/book").glob("*.md"))]
docs = [(d, d.read_text()) for d in docs if d.name != "duck-log.md"]


def squidc(*args, exe=SQUIDC, cwd=None):
    r = subprocess.run([exe, *map(str, args)], capture_output=True, text=True, cwd=cwd)
    return r.returncode, r.stdout + r.stderr


def program(tmp, i, doc, at, m):
    """What is wrong, and the blocks as they should be."""
    folder = Path(tmp) / str(i)
    folder.mkdir()
    (folder / "main.sq").write_text(m[1])
    wrong, bad, blocks = m[1].startswith("// error"), "", [None, None]
    if m[2] is not None:
        code, blocks[0] = squidc("check" if wrong else "run", "main.sq", cwd=folder)
        fails = wrong or m[1].startswith("// trap") or re.search(r"^error: ", blocks[0], re.M)
        if m[1].startswith("// trap") and matches(blocks[0].rstrip() + "\n", m[2].rstrip() + "\n"):
            blocks[0] = m[2]  # --write keeps callers that happened to be inlined.
        if blocks[0].rstrip() != m[2].rstrip() or (code != 0) != bool(fails):
            bad += f"prints (exit {code})\n{blocks[0]}"
    if m[3] is not None:
        blocks[1] = "$ squidc prove main.sq\n" + squidc("prove", "main.sq", exe=PROVER, cwd=folder)[1]
        if blocks[1].rstrip() != m[3].rstrip():
            bad += blocks[1]
    for command in [] if wrong else [["check"], ["test"], ["fmt", "--check"]]:
        if "--write" in sys.argv and command[0] == "fmt": squidc("fmt", "main.sq", cwd=folder)
        code, said = squidc(*command, "main.sq", cwd=folder)
        if code or command == ["check"] and said:
            bad += f"squidc {' '.join(command)}\n{said}"
    return bad and f"{doc.name}:{at}: {bad}", [(folder / "main.sq").read_text(), *blocks]


def example(path):
    for command in ("check", "test"):
        code, said = squidc(command, path)
        if code or command == "check" and said:
            return f"{path}: squidc {command}\n{said}"


def comments():
    """The examples in the comments of the library: indented lines after an empty one. Some are the inside of a function."""
    for path in sorted((ROOT / "compiler/lib/std").glob("*.sq")):
        for m in re.finditer(r"^///\n((?:///     .*\n|///\n)*///     .*\n)", path.read_text(), re.M):
            code = re.sub(r"^///(?:     )?", "", m[1], flags=re.M)
            if not re.match(r"(import|fn|pub|struct|enum|test|trait)\b", code): code = "fn main() -> Result(unit) {\n" + re.sub("^", "    ", code, flags=re.M) + "}\n"
            yield path.name, code


def comment(tmp, i, name, code):
    path = Path(tmp) / f"comment{i}.sq"
    path.write_text(code)
    if code.startswith("fn main() -> Result(unit) {"): squidc("fix", path)
    code, said = squidc("check", path)
    if code or said: return f"{name}: {said}"


jobs = [(doc, text.count("\n", 0, m.start()) + 1, m) for doc, text in docs for m in PROGRAM.finditer(text) if re.search(r"^fn main\(", m[1], re.M)]
PROVER = prover() if any(m[3] is not None for _, _, m in jobs) else None
with tempfile.TemporaryDirectory() as tmp, ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as pool:
    done = list(pool.map(lambda x: program(tmp, x[0], *x[1]), enumerate(jobs)))
    examples = list(pool.map(example, [*sorted((ROOT / "examples").glob("*.sq")), ROOT / "examples/markdown", ROOT / "examples/web"]))
    notes = list(pool.map(lambda x: comment(tmp, x[0], *x[1]), enumerate(comments())))
if "--write" in sys.argv:
    for doc, text in docs:
        for (d, _, m), (_, blocks) in reversed(list(zip(jobs, done))):
            if d == doc:
                for group, said in reversed(list(enumerate(blocks, 1))):
                    if said is not None:
                        text = text[: m.start(group)] + said.rstrip() + "\n" * bool(said.strip()) + text[m.end(group):]
        doc.write_text(text)
bad = [b for b, _ in done if b] + [e for e in examples + notes if e]
print("\n".join(bad + [f"{len(done) + len(examples) + len(notes)} programs, {len(bad)} bad"]))
sys.exit(bool(bad) or not done or len(notes) < 50)
