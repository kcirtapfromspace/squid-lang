#!/usr/bin/env python3
"""Runs the language's own tests with a built squidc.

tests/run/X.sq     must build and print X.out (`exit N` on the last line when it does not end with 0)
tests/errors/X.sq  must be refused with exactly the codes in its `//~ CODE` comments, each on its line
"""
from trap_output import matches
import concurrent.futures as cf, difflib, json, os, pathlib, re, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
ENV = dict(os.environ, ASAN_OPTIONS="detect_stack_use_after_return=1", SQUID_CACHE=os.environ.get("SQUID_CACHE", str(pathlib.Path(tempfile.gettempdir()) / "squid-test-cache")))


def run(cmd, timeout=120):
    p = subprocess.run(cmd, capture_output=True, timeout=timeout, env=ENV, cwd=HERE.parent)
    return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")


def runs(path):
    want = path.with_suffix(".out").read_text()
    # Without the sanitizers memory comes from elsewhere (`SqPool` in squid.h), so both ways count.
    for how in ["--sanitize"], []:
        code, out, err = run([SQUIDC, "run", *how, str(path.relative_to(HERE.parent))])
        got = out + err + (f"exit {code}\n" if code else "")
        if got != want and not (code == 134 and matches(got, want)):
            return "".join(difflib.unified_diff(want.splitlines(True), got.splitlines(True), "wanted", f"got {' '.join(how)}"))
    return None


def refused(path):
    want = sorted((i + 1, c) for i, l in enumerate(path.read_text().splitlines()) for c in re.findall(r"//~ ([A-Z_]+)", l))
    code, out, err = run([SQUIDC, "check", "--json", str(path.relative_to(HERE.parent))])
    try:
        got = sorted((d["span"]["line"], d["code"]) for d in map(json.loads, out.splitlines()))
    except ValueError:
        return out + err
    if got == want and code == 1:
        return None
    lines = [f"  missing {w}" for w in want if w not in got] + [f"  extra   {g}" for g in got if g not in want]
    return "\n".join(lines or [f"  exit code {code}, {err}"]) + "\n"


def main():
    only = sys.argv[1:]
    jobs = [(p, runs) for p in sorted((HERE / "run").glob("*.sq"))] + [(p, refused) for p in sorted((HERE / "errors").glob("*.sq"))]
    jobs = [j for j in jobs if not only or any(o in str(j[0]) for o in only)]
    bad = 0
    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as ex:
        for (path, _), why in zip(jobs, ex.map(lambda j: j[1](j[0]), jobs)):
            if why:
                bad += 1
                print(f"FAIL {path.relative_to(HERE)}\n{why}")
    print(f"{len(jobs) - bad} of {len(jobs)} passed")
    sys.exit(bad > 0 or not jobs)


main()
