"""Exercise tools/squid-local without changing a project or a global pin."""
from pathlib import Path
import hashlib
import json
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CC = Path(os.getenv("SQUIDC", ROOT / "zig-out/bin/squidc-self")).resolve()


def call(*args, code=0):
    r = subprocess.run([ROOT / "tools/squid-local", "--json", "--compiler", CC, *args],
                       cwd=folder, capture_output=True, text=True, timeout=90)
    assert r.returncode == code, (r.stdout, r.stderr)
    return json.loads(r.stdout)


with tempfile.TemporaryDirectory() as folder:
    f = Path(folder) / "work.sq"
    sample = '''fn main() !io !alloc !env {
    let a = "🦑".repeat(1000000)
    let b = a
    b += "!"
    print(a.len() + b.len())
}

test "ink" { assert(true) }
'''
    f.write_text(sample)
    assert call("pin")["pinned"]
    assert "already exists" in call("pin", code=2)["error"]
    check = call("check", f)
    assert check["pinned"] and check["edits"][0]["before"] == " !env" and f.read_text() == sample
    test, = [item for item in call("test", f, "--filter", "ink")["records"] if "test" in item]
    assert test["ok"] and test["test"] == "ink"
    report = call("profile", f)
    assert report["stdout"].splitlines()[-1] == "8000001", report
    assert report["profile"]["copies"][0]["possible_alias"]["statement"] == "let b = a", report
    lock = Path(folder) / ".squid-toolchain.json"
    pin = json.loads(lock.read_text())
    pin["sha256"] = "0" * 64
    lock.write_text(json.dumps(pin))
    mismatch = call("build", f, "-o", "never", code=2)
    assert mismatch["expected"] == pin and not (Path(folder) / "never").exists()
    lock.write_text("null")
    assert "invalid pin" in call("check", f, code=2)["error"]
print("pin, duplicate pin, mismatch, malformed lock, preview, filtered tests and copy profile passed")


def records(report):
    return [row for run in report["runs"] for row in run["records"] if "test" in row]


with tempfile.TemporaryDirectory(prefix="affected project ") as folder:
    root = Path(folder).resolve()
    src = root / "src"
    src.mkdir()
    (root / "tests").mkdir()
    manifest = root / "squid.toml"
    manifest.write_text('[package]\nname = "app"\n')
    (src / "main.sq").write_text('fn main() {}\ntest "other" { assert(true) }\n')
    leaf = src / "rate.sq"
    leaf.write_text('pub fn rate() -> i64 { 1 }\n')
    price = src / "price.sq"
    price.write_text('import "./rate" as r\npub fn total() -> i64 { r.rate() }\n'
                     'test "direct" { assert(total() > 0) }\n')
    (src / "tax.sq").write_text('import "./rate"\ntest "shared" { assert(rate.rate() >= 0) }\n')
    invoice = root / "tests/invoice.sq"
    invoice.write_text('import "../src/price.sq"\ntest "indirect" { assert(price.total() > 0) }\n')
    assert "squid.toml" in call("affected", leaf, code=2)["error"]
    os.environ["SQUID_CACHE"] = str(root / "cache")
    first = call("affected")
    assert "baseline" in first["reason"] and len(records(first)) == 4, first
    leaf.write_text('pub fn rate() -> i64 { 2 }\n')
    result = call("affected", ".")
    assert result["filters"] == ["price", "tax", "tests/invoice"], result
    assert [row["test"] for row in records(result)] == ["direct", "shared", "indirect"]
    assert result["cwd"] == str(root)
    for run in result["runs"]:
        again = subprocess.check_output(run["argv"], cwd=result["cwd"], text=True)
        assert [json.loads(line) for line in again.splitlines()] == run["records"]
    snapshot, = (root / "cache/local-v1").glob("*.json")
    data = json.loads(snapshot.read_text())
    data["state"]["compiler"]["sha256"] = "0" * 64
    data["digest"] = hashlib.sha256(json.dumps(data["state"], sort_keys=True).encode()).hexdigest()
    snapshot.write_text(json.dumps(data))
    leaf.write_text('pub fn rate() -> i64 { 5 }\n')
    assert "compiler" in call("affected")["reason"]
    snapshot.write_text("truncated")
    leaf.write_text('pub fn rate() -> i64 { 6 }\n')
    assert len(records(call("affected"))) == 4
    leaf.write_text('pub fn rate() -> i64 { 0 }\n')
    for _ in range(2):  # failures cannot advance the snapshot
        failed = call("affected", code=1)
        assert failed["filters"] == result["filters"]
        assert [r for r in records(failed) if not r["ok"]] == [r for r in call("test", ".", code=1)["records"] if not r["ok"]]
    leaf.write_text('pub fn rate() -> i64 { 3 }\n')
    manifest.write_text(manifest.read_text() + "# configuration change\n")
    assert "squid.toml" in call("affected")["reason"]
    invoice.write_text(invoice.read_text().replace("indirect", "price check"))
    human = subprocess.check_output([ROOT / "tools/squid-local", "--compiler", CC, "affected"],
                                    cwd=root, text=True)
    assert "--filter tests/invoice" in human and "Full rerun" in human and str(root) in human, human
    leaf.write_text('pub fn rate() -> i64 { 4 }\n')
    ambiguous = call("affected")
    assert "tests/invoice.sq:2" in ambiguous["reason"] and len(records(ambiguous)) == 4
    invoice.unlink()
    assert "deleted" in call("affected")["reason"]
    price.write_text(price.read_text() + 'import "std/fs"\n')
    unsupported = call("affected", code=1)
    assert "src/price.sq:4" in unsupported["reason"]
    assert unsupported["runs"][0]["records"][0]["code"] == "IMP_UNUSED_IMPORT"
    price.write_text(price.read_text().split('import "std/fs"')[0])
    leaf.unlink()
    assert "src/price.sq:1" in call("affected", code=1)["reason"]
print("affected tests, exact reruns, failures, configuration, collisions and missing inputs passed")
