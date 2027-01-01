"""From repo root: python3 bench/incremental.py BASE CANDIDATE PACKED_SELF [pairs].
PACKED_SELF is a copy of self after running the reference compiler on self/pack.sq.
"""
import collections
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import time


def medium(root):
    src = root / "src"
    src.mkdir(parents=True)
    (root / "squid.toml").write_text('[package]\nname = "ledger"\nversion = "0.1.0"\nentry = "src/main.sq"\n')
    (src / "rate.sq").write_text("""pub struct Rate { value: i64 }
pub fn adjust(x: i64) -> i64 { x + 7 }
""")
    main = "".join(f'import "./book{i}"\n' for i in range(12))
    main += 'fn main() !io !alloc {\n    let total = 0\n'
    for i in range(12):
        book = 'import "./rate"\nfn fee(x: i64) -> i64 { rate.adjust(x) + 3 }\n'
        for j in range(32):
            book += f"""pub fn account{j}(a: i64) -> i64 {{
    let r = rate.Rate {{ value: fee(a) }}
    let x = r.value
    for k in 0..{j + 2} {{ if x % 3 == 0 {{ x += k * {i + 1} }} else {{ x = x / 2 + {j} }} }}
    x
}}
"""
            main += f"    total += book{i}.account{j}(total + {j}) % 1000\n"
        (src / f"book{i}.sq").write_text(book)
    (src / "main.sq").write_text(main + '    print("${total}")\n}\n')


EDITS = {
    "medium": [("book3", "+ 3 }", "+ 9 }"), ("rate", "+ 7 }", "+ 8 }"),
               ("rate", "value: i64", "pad: i64 = 1, value: i64")],
    "self": [("main", "the guide has no topic", "the guide has no entry"),
             ("main", 'eprint("squidc: "', 'eprint("squidC: "'),
             ("diag", "pub struct Pos {", "pub struct Pos { pad: i64 = 1,")],
}


def edit(root, change):
    name, old, new = change
    path = root / "src" / (name + ".sq")
    text = path.read_text()
    assert old in text
    path.write_text(text.replace(old, new, 1))


def wrapper(root, before_exec=""):
    cc = root / "cc"
    cc.write_text("""#!/bin/sh
case " $* " in
  *" -c "*) kind=compile ;;
  *" -E "*) kind=probe ;;
  *) kind=link ;;
esac
echo "$kind" >> "$LOG"
""" + before_exec + """
exec cc "$@"
""")
    cc.chmod(0o755)
    return cc


def observe(app, project):
    cases = [()] if project == "medium" else [("version",), ("guide", "missing-topic"), ("check", "self")]
    results = []
    for args in cases:
        p = subprocess.run([app, *args], capture_output=True, timeout=30)
        assert p.returncode == (2 if args and args[0] == "guide" else 0), p
        results.append((p.returncode, p.stdout, p.stderr))
    return results


def measure(folder, project, packed, compilers, pairs):
    cc = wrapper(folder)
    log = folder / "calls"
    samples = collections.defaultdict(list)
    outputs = {}
    for i in range(pairs + 1):
        print(project, i, "load", os.getloadavg(), flush=True)
        source = folder / project
        if source.exists():
            shutil.rmtree(source)
        if project == "medium":
            medium(source)
        else:
            shutil.copytree(packed, source)
        units = {}
        for step, label in enumerate(["cold", "noop", "leaf", "shared", "type"]):
            if step >= 2:
                edit(source, EDITS[project][step - 2])
            if not i and label != "noop":
                paths = [folder / f"program{k}.c" for k in range(2)]
                for compiler, path in zip(compilers, paths):
                    subprocess.run([compiler, "build", source, "--emit-c", "-o", path], check=True)
                assert paths[0].read_bytes() == paths[1].read_bytes()
            for k in ([0, 1] if i % 2 == 0 else [1, 0]):
                cache = folder / f"cache{k}"
                if not step and cache.exists():
                    shutil.rmtree(cache)
                app = folder / f"app{k}"
                app.unlink(missing_ok=True)
                log.write_text("")
                env = dict(os.environ, SQUID_CACHE=str(cache), SQUID_CC=str(cc), LOG=str(log))
                start = time.perf_counter()
                subprocess.run([compilers[k], "build", source, "-o", app], env=env,
                               stdout=subprocess.DEVNULL, check=True, timeout=120)
                ms = round(1000 * (time.perf_counter() - start), 2)
                hits = collections.Counter(log.read_text().splitlines())
                if not step:
                    units[k] = hits["compile"]
                assert hits["link"] == (label != "noop"), hits
                if label == "noop":
                    assert hits["compile"] == 0, hits
                out = observe(app, project)
                assert outputs.setdefault(label, out) == out
                if label in ("leaf", "shared"):
                    assert out != outputs["noop" if label == "leaf" else "leaf"]
                print(project, i, label, k, ms, dict(hits), "reused", units[k] - hits["compile"], flush=True)
                if i:
                    samples[label, k].append(ms)
    for label, k in samples:
        if not k:
            a, b = samples[label, 0], samples[label, 1]
            x, y = map(statistics.median, (a, b))
            print(project, label, a, b, x, y, round(100 * (y / x - 1), 2), flush=True)


if __name__ == "__main__":
    Path("tmp").mkdir(exist_ok=True)
    for name in EDITS:
        with tempfile.TemporaryDirectory(dir="tmp") as d:
            measure(Path(d).resolve(), name, sys.argv[3], sys.argv[1:3], int(sys.argv[4]) if len(sys.argv) > 4 else 5)
