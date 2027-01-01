"""Exercise tools/squid-local without changing a project or a global pin."""
from pathlib import Path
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
