#!/usr/bin/env python3
"""The compiler can be built without Zig, from itself as one C file: tools/bootstrap.sh. Run from the repository root.

python3 tests/bootstrap.py                     the C file is made here, by $SQUIDC or zig-out/bin/squidc
SQUID_SEED=FILE python3 tests/bootstrap.py     begins with FILE: squidc.c (or .gz, .xz) of an earlier commit, or a squidc

What has to hold: nothing on the way starts zig; the compiler at the end writes for self/ the very C that the compiler
we have writes; and it is the same file as the one that compiler builds. With SQUID_SEED, a start that cannot compile
today's source fails here, which is the rule that a saved start asks of the compiler's own source."""
import os, shutil, subprocess, sys, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REF = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
REF = str(Path(shutil.which(REF) or REF).resolve())
WORK = ROOT / "tmp" / "bootstrap-test"
# One C compiler for both ways, the one that the tests are told to use.
CC = os.environ.get("CC") or os.environ.get("SQUID_CC") or "cc"


def run(*args, env, **more):
    return subprocess.run([str(a) for a in args], cwd=ROOT, env=env, capture_output=True, text=True, timeout=3000, **more)


def fail(what, p=None):
    print(f"FAIL {what}")
    # The end of what was said, from the start of a line.
    if p is not None: print((p.stdout + p.stderr).strip()[-3000:].partition("\n")[2])
    sys.exit(1)


def main():
    start = time.monotonic()
    shutil.rmtree(WORK, ignore_errors=True)
    WORK.mkdir(parents=True)
    # What the compiler that we have writes and builds, with the C compiler that the chain will have.
    ours = dict(os.environ, SQUID_CC=CC, SQUID_CACHE=str(WORK / "cache"))
    p = run(REF, "run", "self/pack.sq", env=ours)
    if p.returncode: fail("packing the library", p)
    # `self`, as tools/release.sh says it: a longer path would be in the C.
    p = run(REF, "build", "self", "--emit-c", "-o", WORK / "ours.c", env=ours)
    if p.returncode: fail("the compiler as C", p)
    p = run(REF, "build", "self", "-o", WORK / "ours", env=ours)
    if p.returncode: fail("the compiler, built by the one we have", p)
    seed = Path(os.environ.get("SQUID_SEED") or WORK / "ours.c").resolve()

    # A `zig` that says so when anybody starts it, in front of every other.
    trap = WORK / "no-zig"
    trap.mkdir()
    called = WORK / "zig-was-called"
    (trap / "zig").write_text(f'#!/bin/sh\necho "$0 $*" >> "{called}"\necho "zig is not to be used here" >&2\nexit 1\n')
    (trap / "zig").chmod(0o755)
    env = {k: v for k, v in os.environ.items() if k not in ("SQUIDC", "SQUID_CACHE", "SQUID_CC")}
    env.update(PATH=f"{trap}{os.pathsep}{os.environ['PATH']}", CC=CC)
    p = run("sh", "tools/bootstrap.sh", seed, WORK / "chain", env=env)
    if called.exists(): fail(f"zig was started: {called.read_text().strip()}", p)
    if p.returncode: fail(f"tools/bootstrap.sh {seed.name}, exit {p.returncode}", p)
    stages = [l for l in p.stdout.splitlines() if l.startswith("stage ")]
    rounds = sum("built by" in l for l in stages)

    theirs, ours_c = (WORK / "chain" / "squidc.c").read_bytes(), (WORK / "ours.c").read_bytes()
    if theirs != ours_c:
        at = next((i for i, (a, b) in enumerate(zip(theirs, ours_c)) if a != b), min(len(theirs), len(ours_c)))
        line = theirs.count(b"\n", 0, at) + 1
        fail(f"the C of the compiler differs at byte {at}, line {line}: {theirs[at:at + 70]!r} and {ours_c[at:at + 70]!r}")
    if (WORK / "chain" / "squidc").read_bytes() != (WORK / "ours").read_bytes():
        fail(f"the same C, but another program: {WORK / 'chain' / 'squidc'} and {WORK / 'ours'}")
    # And it is a compiler: it says what it is, and finds a mistake.
    wrong = WORK / "wrong.sq"
    wrong.write_text('fn main() !io { print(1 + "one") }\n')
    p = run(WORK / "chain" / "squidc", "check", wrong, env=env)
    if p.returncode != 1 or "error" not in p.stdout + p.stderr: fail("the compiler at the end does not refuse a wrong program", p)
    for line in stages: print(line)
    print(f"from {seed.name} with {CC} and no zig, after {rounds} round{'s' * (rounds != 1)}: the same C ({len(theirs)} bytes) and the same program as {Path(REF).name} builds, in {time.monotonic() - start:.0f} s")


if __name__ == "__main__":
    main()
