"""python3 tests/incremental.py [PACKED_SELF] from repo root. SQUIDC selects the driver."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from bench.incremental import EDITS, edit, medium, observe, wrapper

DRIVER = os.environ.get("SQUIDC", "zig-out/bin/squidc")


def check(folder, project, packed=None):
    source = folder / project
    if packed:
        shutil.copytree(packed, source)
    else:
        medium(source)
    cc = wrapper(folder, '''
if [ "$kind" = "$FAIL" ]; then echo "injected $kind failure" >&2; exit 1; fi
if [ "$kind" = link ]; then
    for arg in "$@"; do
        case "$arg" in */part.o) echo "$arg" >> "$LOG.objects";; esac
    done
fi
''')

    def build(name, cache="warm", flags="", fail=""):
        log = folder / name
        app = folder / (name + ".bin")
        env = dict(os.environ, SQUID_CC=str(cc), LOG=str(log), FAIL=fail,
                   SQUID_CACHE=str(folder / cache), SQUID_CFLAGS=flags)
        if name.startswith("race"):
            env["SQUID_JOBS"] = "1"
        p = subprocess.run([DRIVER, "build", source, "-o", app], env=env, capture_output=True, timeout=180)
        calls = log.read_text().splitlines()
        if fail:
            assert p.returncode and f"injected {fail} failure".encode() in p.stderr and not app.exists(), p
            return
        assert p.returncode == 0, p.stderr
        objects = []
        if "link" in calls:
            objects = [Path(s) for s in log.with_suffix(".objects").read_text().splitlines()]
        return observe(app, project), objects, calls.count("compile")

    def compare(name, warm, flags=""):
        out, objects, count = warm
        clean, expected, total = build("fresh-" + name, "clean-" + name, flags)
        assert out == clean and total == len(expected) > 2
        assert len(objects) == len(expected)
        for a, b in zip(objects, expected):
            assert a.parent.name == b.parent.name and a.read_bytes() == b.read_bytes(), (name, a, b)
        print(project, name, count, "compiled of", total, "ordered objects match clean build", flush=True)
        return total

    original, objects, total = build("initial")
    assert len(objects) == total > 2
    assert build("noop") == (original, [], 0)
    # A truncated executable cannot satisfy an exact-input hit. Relinking
    # should recover it without recompiling any of its valid objects.
    program, = objects[0].parents[1].glob("*/program")
    program.write_bytes(b"broken")
    assert build("relink") == (original, objects, 0)
    previous = original
    for name, change in zip(("leaf", "shared", "type"), EDITS[project]):
        edit(source, change)
        warm = build(name)
        assert total == compare(name, warm)
        if name == "leaf":
            assert 0 < warm[2] < total - (2 if packed else 1)
        if name == "shared" and packed:
            assert warm[2] == 1, warm[2]
        if name != "type":
            assert warm[0] != previous
        previous = warm[0]
    if packed:
        return

    # A public layout used by one book only, through a nested value.
    # Adding a leading field changes the offset used by the reader.
    edit(source, ("rate", "pub struct Rate", """pub struct Local { amount: i64 }
pub struct Envelope { item: Local }
pub struct Rate"""))
    edit(source, ("book3", "fn fee(x: i64) -> i64 { rate.adjust(x) + 9 }",
                  """fn read(e: rate.Envelope) -> i64 { e.item.amount }
fn fee(x: i64) -> i64 {
    let e = rate.Envelope { item: rate.Local { amount: rate.adjust(x) } }
    read(e) + 9
}"""))
    before = build("nested")
    assert before[0] == previous
    edit(source, ("rate", "Local { amount:", "Local { extra: i64 = 7, amount:"))
    after = build("layout")
    assert after[0] == previous
    assert 0 < after[2] < compare("layout", after) - 1

    flags = "-DINCREMENTAL_TEST=1"
    changed = build("flags", flags=flags)
    assert changed[2] == compare("flags", changed, flags)
    cc.write_text(cc.read_text() + "\n# changed compiler\n")
    changed = build("compiler")
    assert changed[2] == compare("compiler", changed)
    edit(source, ("book3", "read(e) + 9", "read(e) + 6"))
    build("bad-compile", fail="compile")
    build("bad-link", fail="link")
    recovered = build("recovered")
    assert recovered[2] == 0 and recovered[0] != previous
    compare("recovered", recovered)

    edit(source, ("rate", "+ 8 }", "+ 5 }"))
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(build, ("race1", "race2")))
    assert all(r[0] == results[0][0] != recovered[0] for r in results)
    linked = [r for r in results if r[1]]
    assert len(linked) == 1
    compare("concurrent", linked[0])

    # A cycle through two small helpers, then an edit reached only through fee.
    edit(source, ("book3", "read(e) + 6\n}", """read(e) + tick(4) }
fn tick(n: i64) -> i64 { if n == 0 { 1 } else { tock(n - 1) } }
fn tock(n: i64) -> i64 { if n == 0 { 2 } else { tick(n - 1) } }"""))
    cycle = build("cycle")
    compare("cycle", cycle)
    edit(source, ("book3", "== 0 { 1 }", "== 0 { 9 }"))
    transitive = build("transitive")
    assert transitive[0] != cycle[0]
    compare("transitive", transitive)


if __name__ == "__main__":
    Path("tmp").mkdir(exist_ok=True)
    for project in (["medium", "self"] if len(sys.argv) > 1 else ["medium"]):
        with tempfile.TemporaryDirectory(dir="tmp") as d:
            check(Path(d).resolve(), project, sys.argv[1] if project == "self" else None)
