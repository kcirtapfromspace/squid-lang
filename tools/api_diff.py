#!/usr/bin/env python3
"""Which public functions, types and constants of the library came, went or changed since the last release (not what they require or do): tools/api_diff.py [COMPILER] [vX.Y.Z, the release being made]"""
from concurrent.futures import ThreadPoolExecutor
import re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from kept import KEPT, JOBS, SQUIDC, api, compatible


def previous(tag):
    """The changelog knows the order. The numbers do not: 0.0.3 came after 0.2.1."""
    dated = re.findall(r"^## (\d+\.\d+\.\d+) \(", (ROOT / "CHANGELOG.md").read_text(), re.M)
    return next(version for version in dated if "v" + version != tag)


def show(old, new):
    gone, come = sorted(old.keys() - new.keys()), sorted(new.keys() - old.keys())
    other = sorted(k for k in old.keys() & new.keys() if old[k] != new[k])
    breaks = [k for k in other if not compatible(old[k], new[k])]
    fine = [k for k in other if k not in breaks]
    out = [f"{len(gone)} removed, {len(breaks)} changed, {len(fine)} changed so that old calls still compile, {len(come)} added", ""]
    module = lambda k: k.split(".")[0] + ": "
    for title, keys in ("Removed", gone), ("Changed", breaks), ("Changed, and old calls still compile", fine), ("Added", come):
        if not keys: continue
        out += [f"## {title} ({len(keys)})", ""]
        for k in keys:
            if k in old: out.append("- " + module(k) + old[k])
            if k in new: out.append("+ " + module(k) + new[k])
        out.append("")
    return "\n".join(out)


if __name__ == "__main__":
    # Without a tag it is the version that the compiler has. With `-dev`, that is not in the changelog yet.
    made = re.search(r'^pub const version = "(.*)"', (ROOT / "compiler/main.zig").read_text(), re.M)[1]
    tag = next((x for x in sys.argv[1:] if re.fullmatch(r"v\d+\.\d+\.\d+", x)), "v" + made)
    compiler = next((Path(x).resolve() for x in sys.argv[1:] if x and x != tag), SQUIDC)
    last = previous(tag)
    old = dict(line.split(" ", 1) for line in (KEPT / last / "api.txt").read_text().splitlines())
    modules = sorted("std/" + p.stem for p in (ROOT / "compiler/lib/std").glob("*.sq") if p.stem[0] != "_" and p.stem != "native")
    with ThreadPoolExecutor(JOBS) as pool:
        print(f"# The library of Squid {tag[1:]}, compared with {last}\n\n" + show(old, api(compiler, pool, modules, freezing=True)), end="")
