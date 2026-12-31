#!/usr/bin/env python3
"""Freeze the programs and library of a published Squid. Run from a trusted tag."""
from concurrent.futures import ThreadPoolExecutor
import re, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from kept import KEPT, JOBS, api, inventory, outside


def programs(src, out):
    # Let that edition choose its whole programs. Stop before it starts a compiler.
    script = src / "tests/docs.py"
    setup, marker, _ = script.read_text().partition("\nPROVER =")
    if not marker: raise ValueError("check the reader in tests/docs.py")
    scope = {"__file__": str(script)}
    exec(compile(setup, str(script), "exec"), scope)
    for doc, line, block in scope["jobs"]:
        if doc != src / "docs/guide.md" and doc.parent != src / "docs/book": continue
        dest = out / doc.relative_to(src).with_suffix("") / str(line)
        dest.mkdir(parents=True)
        for i, name in enumerate(("main.sq", "main.out", "main.prove"), 1):
            if block[i] is not None: (dest / name).write_text(block[i])
    for path in (src / "tests/run").glob("*.sq"):
        if not path.with_suffix(".out").exists(): continue
        (out / "tests/run").mkdir(parents=True, exist_ok=True)
        for file in path, path.with_suffix(".out"):
            shutil.copyfile(file, out / file.relative_to(src))
    shutil.copytree(src / "examples", out / "examples")
    for manifest in (src / "tests").rglob("squid.toml"):
        if "kept" not in manifest.relative_to(src).parts:
            shutil.copytree(manifest.parent, out / manifest.parent.relative_to(src), dirs_exist_ok=True)


def keep(tag):
    if not re.fullmatch(r"v\d+\.\d+\.\d+", tag): sys.exit("usage: tools/keep.py vX.Y.Z")
    cache = ROOT / ".cache"
    cache.mkdir(exist_ok=True)
    dest = KEPT / tag[1:]
    with tempfile.TemporaryDirectory(dir=cache) as tmp, ThreadPoolExecutor(JOBS) as pool:
        src, out = Path(tmp) / "src", Path(tmp) / "out"
        src.mkdir()
        tar = Path(tmp) / "source.tar"
        subprocess.run(["git", "archive", "-o", tar, "refs/tags/" + tag], cwd=ROOT, check=True)
        subprocess.run(["tar", "-xf", tar], cwd=src, check=True)
        programs(src, out)
        subprocess.run(["zig", "build"], cwd=src, check=True)
        # Nobody can import the ones with `_`, and `native` is there for squidc alone.
        modules = sorted("std/" + p.stem for p in (src / "compiler/lib/std").glob("*.sq") if p.stem[0] != "_" and p.stem != "native")
        entries = api(src / "zig-out/bin/squidc", pool, modules, freezing=True)
        (out / "api.txt").write_text("".join(f"{k} {v}\n" for k, v in sorted(entries.items())))
        (out / "library").mkdir()
        for path in sorted((src / "compiler/lib/std").glob("*.sq")):
            # Nobody can import those with `_`.
            if path.stem[0] != "_" and (text := outside(path.read_text())): (out / "library" / path.name).write_text(text)
        (out / "files.txt").write_text(inventory(out))
        if (dest / "broken.md").exists(): shutil.copyfile(dest / "broken.md", out / "broken.md")
        if dest.exists(): dest.rename(Path(tmp) / "previous")
        dest.parent.mkdir(exist_ok=True)
        out.rename(dest)


if __name__ == "__main__":
    keep(sys.argv[1] if len(sys.argv) == 2 else "")
