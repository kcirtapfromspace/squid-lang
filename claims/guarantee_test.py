#!/usr/bin/env python3
"""Does `claims.py guarantee` refuse what it has to? On a clone with made-up files and records: one that is complete, and then one thing wrong at a time."""
import hashlib, io, json, os, shutil, subprocess, sys, tarfile, tempfile, tomllib
from pathlib import Path
from planted import FAULTS

ROOT = Path(__file__).resolve().parents[1]
C = {k: v for k, v in tomllib.loads((ROOT / "claims/claims.toml").read_text()).items() if "cases" in v and "waits" not in v}
TARGETS = {"squidc-aarch64-macos": ("macos", "arm64 27"), "squidc-x86_64-macos": ("macos", "x86_64 24"), "squidc-aarch64-linux": ("linux", "aarch64 6"), "squidc-x86_64-linux": ("linux", "x86_64 6")}
bad = []


def case(name, change, release=True, ok=False):
    d = base / "t"; shutil.rmtree(d, ignore_errors=True); (d / "dist").mkdir(parents=True); (d / "rec").mkdir()
    data = {t: t.encode() for t in TARGETS}
    recs = []
    for claim in C:
        common = dict(claim=claim, says=C[claim]["says"], under=C[claim]["under"], started="2027-01-01T00:00:00", commit=commit, changed=False, run="7")
        for t, (s, m) in TARGETS.items():
            if (claim, t) != ("kept", "squidc-x86_64-macos"): recs.append(dict(common, kind="try", squidc=hashlib.sha256(data[t]).hexdigest(), system=s, machine=m, verdict="held", held=C[claim]["cases"][s], asked=1, **{"not": []}))
        for s, m in (("macos", "arm64 27"), ("linux", "x86_64 6")):
            recs.append(dict(common, kind="proof", squidc="x", system=s, machine=m, proof="99/99", faults=[dict(fault=w, verdict="broken", why="") for c, w, on, _ in FAULTS if c == claim and s in on]))
    change(recs, data)
    for t, b in data.items():
        with tarfile.open(d / "dist" / (t + ".tar.gz"), "w:gz") as f: i = tarfile.TarInfo("squidc"); i.size = len(b); f.addfile(i, io.BytesIO(b))
    for i, r in enumerate(recs): (d / "rec" / f"{i}.json").write_text(json.dumps(r))
    p = subprocess.run([sys.executable, base / "c/claims/claims.py", "guarantee", d / "dist", d / "rec", *(["--release"] if release else [])], capture_output=True, text=True, env=dict(os.environ, GITHUB_RUN_ID="7"))
    good = (p.returncode == 0) == ok
    bad.append(name) if not good else None
    print("ok  " if good else "FAIL", name, "" if ok else "| " + p.stderr.strip().replace("no guarantee:\n  ", "").replace("\n  ", " | ")[:150], flush=True)
    return p


def drop(f): return lambda r, d: r.__setitem__(slice(None), [x for x in r if not f(x)])


def each(f, **new): return lambda r, d: [x.update(new) for x in r if f(x)]


T = lambda c, m="": lambda x: x["kind"] == "try" and x["claim"] == c and x["machine"].startswith(m)
P = lambda c: lambda x: x["kind"] == "proof" and x["claim"] == c
with tempfile.TemporaryDirectory() as folder:
    base = Path(folder).resolve()
    subprocess.run(["git", "clone", "-q", ROOT, base / "c"], check=True)
    for f in ("claims.py", "claims.toml", "planted.py", "planted.json"): shutil.copy(ROOT / "claims" / f, base / "c/claims" / f)
    subprocess.run(["git", "-C", base / "c", "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qam", "as it is", "--allow-empty"], check=True)
    commit = subprocess.run(["git", "-C", base / "c", "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    case("all there", lambda r, d: None, ok=True)
    case("no proofs, no release", drop(lambda x: x["kind"] == "proof"), release=False, ok=True)
    case("no ARM records", drop(lambda x: x["machine"][:3] in ("arm", "aar") and x["kind"] == "try"))
    case("one file not tried", drop(T("closed", "x86_64 24")))
    case("two files with the same compiler", lambda r, d: d.update({"squidc-x86_64-linux": d["squidc-aarch64-linux"]}))
    case("tried on another machine", each(T("closed", "aarch64"), machine="x86_64 6"))
    case("one case only", each(T("kept", "aarch64"), held=1))
    case("another sentence in one", each(T("kept", "aarch64"), says="other"))
    case("another run", each(T("kept", "aarch64"), run="6"))
    case("another commit", each(T("kept", "aarch64"), commit="0" * 40))
    case("with changes", each(P("kept"), changed=True))
    case("no proof on one system", drop(lambda x: P("kept")(x) and x["system"] == "macos"))
    case("empty proof", each(P("kept"), faults=[], proof="0/0"))
    case("one fault fewer", lambda r, d: [x["faults"].pop() for x in r if P("closed")(x)])
    case("a fault not planted", lambda r, d: [x["faults"][0].update(verdict="not planted") for x in r if P("closed")(x)])
    case("a fault unclear", lambda r, d: [x["faults"][0].update(verdict="unclear") for x in r if P("closed")(x)])
    case("a broken claim", each(T("closed", "x86_64 6"), verdict="broken"))
    case("an unknown compiler", each(T("closed", "x86_64 6"), squidc="y"))
    case("no records", drop(lambda x: True), release=False)
sys.exit(f"failed: {', '.join(bad)}" if bad else print("the guarantee refuses what it has to"))
