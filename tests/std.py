#!/usr/bin/env python3
"""Runs the tests inside the modules of the standard library: all of them once, in one program, with the sanitizers and the leak count, and
each module alone, without: a module must not need what only a neighbour brings along. `--alone`, or names of modules: each alone, with the
sanitizers. That runs most tests five times, as a module brings those of its neighbours along."""
import concurrent.futures as cf, os, pathlib, re, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
LIBRARY = ROOT / "compiler/lib/std"
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))


# `squidc fmt` puts the last brace of a test at the start of a line, or the whole test on one.
TEST = re.compile(r'^test "(?:.*\}|(?:.|\n)*?^\})\n', re.M)


def tests(source):
    found = list(TEST.finditer(source))
    assert len(found) == len(re.findall(r'^test "', source, re.M)), "a test that ends in no known way"
    return found


def together(tmp, changed={}):
    """A program that imports every module. The compiler knows its library by the folder, so this is one, with `changed` in place of what is there."""
    folder = pathlib.Path(tmp) / "compiler/lib/std"
    folder.mkdir(parents=True)
    names = sorted(p.name for p in LIBRARY.glob("*.sq"))
    for name in names:
        if name in changed: (folder / name).write_text(changed[name])
        else: (folder / name).symlink_to(LIBRARY / name)
    every = folder / "every_module.sq"
    every.write_text("".join(f'import "std/{n[:-3]}" as m{i}\n' for i, n in enumerate(names) if n[0] != "_" and n != "core.sq"))
    return every


def one(path, *flags, count=0):
    p = subprocess.run([SQUIDC, "test", *flags, str(path)], capture_output=True, text=True)
    lines = (p.stdout + p.stderr).strip().splitlines()
    said = f"{path.stem}{' with the sanitizers' if flags else ''}"
    wrong = p.returncode or count and f"{count} passed, 0 failed" not in lines[-1]
    if count: said += f", {count} tests"
    if wrong: print(f"FAIL std/{said}\n  " + "\n  ".join(lines if len(lines) < 60 else [l for l in lines if l[:5] != "ok   "][-60:]), flush=True)
    else: print(f"ok   std/{said}: {lines[-1] if lines else 'nothing to run'}", flush=True)
    return not wrong


def main():
    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as pool, tempfile.TemporaryDirectory() as tmp:
        modules = sorted(p for p in LIBRARY.glob("*.sq") if p.stem != "core")
        names = [x for x in sys.argv[1:] if x != "--alone"]
        if sys.argv[1:]: return all(list(pool.map(lambda p: one(p, "--sanitize"), [LIBRARY / f"{n}.sq" for n in names] or modules)))
        # A module that nobody can reach would be left out without a word, so they are counted.
        every = pool.submit(one, together(tmp), "--sanitize", count=sum(len(tests(p.read_text())) for p in modules))
        alone = list(pool.map(one, modules))
        return every.result() and all(alone)


if __name__ == "__main__":
    sys.exit(not main())
