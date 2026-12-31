#!/usr/bin/env python3
"""Builds what `squidc run` and `test` need for our own machine code into .cache/native: the encoder, the runners, a compiler that uses them."""
import os, platform, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

root = Path(__file__).resolve().parent.parent
os.chdir(root)
out = Path(".cache/native")
folder = out / "encoder"
folder.mkdir(parents=True, exist_ok=True)
squidc = os.environ.get("SQUIDC_SELF", str(root / "zig-out/bin/squidc-self"))
mac, intel = platform.system() == "Darwin", platform.machine() in ("x86_64", "AMD64")


def write(path, text):
    if not path.exists() or path.read_text() != text: path.write_text(text)


def run(*args): subprocess.run([str(a) for a in args], check=True)


for source in Path("self/src").glob("native_*.sq"): write(folder / source.name, source.read_text())
write(folder / "main.sq", Path("tools/native_emit.sq").read_text())
names = sorted(set(re.findall(r"\bsqx?_\w+", Path("compiler/lib/runtime/native_symbols.inc").read_text())) | set(re.findall(r"ENTRY\((\w+)\)", Path("compiler/lib/runtime/native_symbols.inc").read_text())))
write(folder / "host.sq", f"pub const APPLE = {str(mac).lower()}\npub const X64 = {str(intel).lower()}\npub const IMPORTS = [" + ", ".join(f'"{n}"' for n in names) + "]\n")
flags = ["cc", "-O2", "-fno-omit-frame-pointer", "-Wno-unused-function", "-Wno-string-plus-int", "compiler/lib/runtime/runner.c"] + ([] if mac else ["-pthread", "-lm"])
jobs = [(*flags, "-o", out / "runner"), (*flags, "-DSQ_LEAKS", "-o", out / "test-runner"), ("cc", "-O2", "tools/native_launch.c", "-o", out / "launch"),
        (squidc, "build", folder / "main.sq", "-o", out / "emit"), (squidc, "build", "self", "-o", out / "driver")]
with ThreadPoolExecutor(5) as ex: list(ex.map(lambda j: run(*j), jobs))
