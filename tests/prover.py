"""The compiler that has `prove` and `debug`: the one written in Squid. Built here if SQUIDC is the other one."""
import os, pathlib, subprocess, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent


def prover():
    first = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
    with tempfile.TemporaryDirectory() as t:
        f = pathlib.Path(t) / "a.sq"
        f.write_text("fn main() {}\n")
        if subprocess.run([first, "prove", str(f)], capture_output=True).returncode == 0: return first
    subprocess.run([first, "run", "self/pack.sq"], check=True, cwd=ROOT)
    out = ROOT / "zig-out/bin/squidc-self"
    subprocess.run([first, "build", "self", "-o", str(out)], check=True, cwd=ROOT, stdout=subprocess.DEVNULL)
    return str(out)
