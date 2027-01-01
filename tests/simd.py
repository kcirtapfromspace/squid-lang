"""Run from repo root with baseline and candidate squidc-self paths."""
import os
import subprocess
import sys
import tempfile
from pathlib import Path


def run(path, cache, n, seed):
    p = subprocess.run([path, "run", "tests/simd.sq", "--", str(n), str(seed)],
                       env=dict(os.environ, SQUID_NATIVE="only", SQUID_CACHE=cache),
                       text=True, capture_output=True, timeout=60)
    return p.returncode, p.stdout, p.stderr


def scans(paths, root):
    def check(args, error=None):
        results = []
        for i, path in enumerate(paths):
            cache = str(Path(root, str(i)).resolve())
            p = subprocess.run([path, "run", "tests/simd_scan.sq", "--", *args],
                               env=dict(os.environ, SQUID_NATIVE="only", SQUID_CACHE=cache),
                               text=True, capture_output=True, timeout=60)
            results.append((p.returncode, p.stdout, p.stderr))
        assert results[0] == results[1], (args, results)
        code, out, err = results[1]
        if error:
            assert code and error in err, results
        else:
            assert not code and not err and out.strip() == "scans passed", results

    check([])
    for i in (0, 1, 15, 16, 17, 31, 32, 47, 48, 63, 64):
        check([str(i), "56"], "integer overflow")
        check([str(i), "255"], "index")
    print("82 scan lengths, all first-hit positions and 22 trap cases matched")


def main(base, candidate):
    with tempfile.TemporaryDirectory(dir="tmp") as root:
        scans((base, candidate), root)

        def check(n, seed, error=None):
            ref, got = [run(path, str(Path(root, str(i)).resolve()), n, seed)
                        for i, path in enumerate((base, candidate))]
            assert ref == got, (n, seed, ref, got)
            code, out, err = got
            if error:
                assert code and error in err, (n, seed, got)
            else:
                assert not code and not err, got
                assert int(out.splitlines()[-1]) == seed + sum(255-i % 256 for i in range(n))

        for n in [*range(36), 47, 48, 49, 63, 64, 65, 255, 256, 257, 4097]:
            check(n, -37)
        # Overflow on the first/last lane, after committed chunks, and in the tail.
        limit = 2**63 - 1
        for i in (0, 1, 7, 15, 16, 17, 31, 32, 33, 48):
            check(49, limit - sum(255-j for j in range(i)), "integer overflow")
        # An exact fit must reach the later, different trap.
        check(49, limit - sum(255-j for j in range(49)), "index")
        print("46 lengths and 11 trap cases matched forced native baseline")


if __name__ == "__main__":
    main(*sys.argv[1:])
