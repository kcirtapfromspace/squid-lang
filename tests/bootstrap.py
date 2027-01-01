#!/usr/bin/env python3
"""The compiler can be built without Zig, from itself as one C file: tools/bootstrap.sh. Run from the repository root.

python3 tests/bootstrap.py                     the C file is made here, by $SQUIDC or zig-out/bin/squidc
SQUID_SEED=FILE python3 tests/bootstrap.py     begins with FILE: squidc.c (or .gz, .xz) of an earlier commit, or a squidc

What has to hold: nothing on the way starts zig; the compiler at the end writes for self/ the very C that the compiler
we have writes; and it is the same file as the one that compiler builds. With SQUID_SEED, a start that cannot compile
today's source fails here, which is the rule that a saved start asks of the compiler's own source.

Before that, the script's own stops are tried with a shell script in the place of the compiler: they are for compilers
that never come to rest, which we do not have.

It works on a copy of the source in tmp/, so that it writes no self/src/library.sq under the feet of another suite."""
import os, shutil, subprocess, sys, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REF = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
REF = str(Path(shutil.which(REF) or REF).resolve())
WORK = ROOT / "tmp" / "bootstrap-test"
# The same paths as in the repository, which are in the C: self/src/main.sq and so on.
TREE = WORK / "src"
# One C compiler for both ways, chosen as squidc chooses. A path to it holds in the copy of the source too.
CC = os.environ.get("SQUID_CC") or os.environ.get("CC") or "cc"
if os.sep in CC: CC = str(Path(CC).absolute())

# Stands in for squidc. Generation n writes a number for its "C" and "builds" another generation of itself. Whatever it
# does, it marks the cache that it is given, and takes none that another generation has marked.
STAND_IN = """#!/bin/sh
n=0
case "$1${2:+ $2}" in
version) echo "squidc stand-in $n"; exit ;;
"run self/pack.sq" | "build self") ;;
*) exit 2 ;;
esac
mkdir -p "${SQUID_CACHE:?}"
[ ! -e "$SQUID_CACHE/used" ] || [ "$(cat "$SQUID_CACHE/used")" = $n ] || { echo "generation $n was given the cache of another" >&2; exit 3; }
echo $n > "$SQUID_CACHE/used"
case $3 in
"") ;;
--emit-c) echo $((WRITES)) > "$5" ;;
*) sed "s/^n=.*/n=$((BUILDS))/" "$0" > "$4" && chmod +x "$4" ;;
esac
"""
# What generation n writes, which generation it builds, how tools/bootstrap.sh has to end with such a compiler, and the
# generation and the C that it has to leave.
STOPS = [
    ("n < 2 ? n : 2", "n < 3 ? n + 1 : 3", 0, "stage 3 writes the C that it was built from", 3, "2"),
    ("7", "n < 2 ? n + 1 : 2", 0, "stage 1 writes the C that it was built from", 2, "7"),
    ("n", "n + 1", 1, "four compilers in a row", None, None),
    ("7", "n + 1", 1, "builds another file each time", None, None),
    ("n < 2 ? 7 : 8", "n + 1", 1, "writes another C than the one it was built from", None, None),
]


def run(*args, env):
    return subprocess.run([str(a) for a in args], cwd=TREE, env=env, capture_output=True, text=True, timeout=3000)


def fail(what, p=None):
    print(f"FAIL {what}")
    if p is not None:
        said = (p.stdout + p.stderr).strip()
        # The end of what was said, from the start of a line.
        print(said if len(said) <= 3000 else said[-3000:].partition("\n")[2])
    sys.exit(1)


def c_compiler():
    """What the C compiler calls itself. The one that the installer brings is `zig cc` under another name, and a `zig` on
    the path would never see it start."""
    path = shutil.which(CC)
    if not path: fail(f"there is no C compiler `{CC}`")
    real = Path(path).resolve()
    text = real.read_bytes()
    if real.name == "zig" or text.startswith(b"#!") and b"zig" in text:
        fail(f"`{CC}` is {real}, which is Zig by another name; name another C compiler with SQUID_CC")
    said = subprocess.run([path, "--version"], capture_output=True, text=True).stdout.strip().splitlines()
    return said[0] if said else CC


def stops(env):
    """The script ends as it should with compilers that settle late, never, or only in their C, and leaves a folder alone
    that has something in it."""
    for at, (writes, builds, code, words, generation, c) in enumerate(STOPS):
        stand_in, out = WORK / "stops" / f"squidc-{at}", WORK / "stops" / str(at)
        stand_in.parent.mkdir(exist_ok=True)
        stand_in.write_text(STAND_IN.replace("WRITES", writes).replace("BUILDS", builds))
        stand_in.chmod(0o755)
        p = run("sh", "tools/bootstrap.sh", stand_in, out, env=env)
        what = f"a compiler that writes {writes} and builds {builds}"
        if p.returncode != code or words not in p.stdout + p.stderr:
            fail(f'{what}: the script has to end with {code} and say "{words}", not with {p.returncode}', p)
        left = sorted(f.name for f in out.iterdir())
        if code == 0 and (left != ["squidc", "squidc.c"] or f"\nn={generation}\n" not in (out / "squidc").read_text() or (out / "squidc.c").read_text() != c + "\n"):
            fail(f"{what}: generation {generation} and its C, {c}, have to be left and nothing else, not {left}", p)
        # Four compilers, no fewer and no more, before it gives up.
        if writes == "n" and [(f, (out / f).read_text()) for f in left if f.endswith(".c")] != [(f"c{i + 1}.c", f"{i}\n") for i in range(4)]:
            fail(f"{what}: four files of C have to be left, each another, not {left}", p)
    full = WORK / "stops" / "full"
    for name in ("stage0/mine", "cache-0/mine", "squidc.c"):
        (full / name).parent.mkdir(parents=True, exist_ok=True)
        (full / name).write_text("not the script's\n")
    before = sorted((str(f), f.is_file() and f.read_bytes()) for f in full.rglob("*"))
    # Named as it is, and by a way round.
    for way in (str(full), f"{WORK / 'stops' / 'absent'}/../full"):
        p = run("sh", "tools/bootstrap.sh", WORK / "stops" / "squidc-0", way, env=env)
        if p.returncode != 2 or sorted((str(f), f.is_file() and f.read_bytes()) for f in full.rglob("*")) != before:
            fail(f"a folder with something in it is not left alone: {way}", p)
    # The way round is refused for its `..`, before anything is made.
    if (WORK / "stops" / "absent").exists(): fail("a folder was made on the way to one that is named with `..`")

def main():
    start = time.monotonic()
    compiler = c_compiler()
    shutil.rmtree(WORK, ignore_errors=True)
    for part in ("self", "compiler/lib", "docs/book"): shutil.copytree(ROOT / part, TREE / part)
    shutil.copy(ROOT / "docs/guide.md", TREE / "docs")
    (TREE / "tools").mkdir()
    shutil.copy(ROOT / "tools/bootstrap.sh", TREE / "tools")
    packed = TREE / "self/src/library.sq"
    packed.unlink(missing_ok=True)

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
    # The chain has to pack the library itself.
    packed.unlink()

    # A `zig` that says so when anybody starts it, in front of every other.
    trap = WORK / "no-zig"
    trap.mkdir()
    called = WORK / "zig-was-called"
    (trap / "zig").write_text(f'#!/bin/sh\necho "$0 $*" >> "{called}"\necho "zig is not to be used here" >&2\nexit 1\n')
    (trap / "zig").chmod(0o755)
    env = {k: v for k, v in os.environ.items() if k not in ("SQUIDC", "SQUID_CACHE")}
    env.update(PATH=f"{trap}{os.pathsep}{os.environ['PATH']}", SQUID_CC=CC, CC=CC)
    stops(env)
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
    # Asked here, and not taken from the script's word: the compiler at the end writes that C.
    p = run(WORK / "chain" / "squidc", "build", "self", "--emit-c", "-o", WORK / "again.c", env=env)
    if p.returncode or (WORK / "again.c").read_bytes() != ours_c: fail("the compiler at the end writes another C for itself", p)
    # And it is a compiler: it finds a mistake.
    wrong = WORK / "wrong.sq"
    wrong.write_text('fn main() !io { print(1 + "one") }\n')
    p = run(WORK / "chain" / "squidc", "check", wrong, env=env)
    if p.returncode != 1 or "error" not in p.stdout + p.stderr: fail("the compiler at the end does not refuse a wrong program", p)
    for line in stages: print(line)
    print(f"from {seed.name} with {CC} ({compiler}) and no zig, after {rounds} round{'s' * (rounds != 1)}: the same C ({len(theirs)} bytes) and the same program as {Path(REF).name} builds, in {time.monotonic() - start:.0f} s")


if __name__ == "__main__":
    main()
