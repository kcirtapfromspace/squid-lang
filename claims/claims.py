#!/usr/bin/env python3
"""What Squid says about itself, tried. README.md has the rules.

    claims/claims.py try [NAME...]     the check of a claim, with $SQUIDC or the compiler in zig-out; without a name, every claim on the label
    claims/claims.py proof [NAME...]   the same check against compilers with planted faults: how many does it find?
    claims/claims.py plan              can every fault still be planted?
    claims/claims.py label             what the records say
    claims/claims.py guarantee DIST RECORDS      GUARANTEE.json for the files of a release: what was tried on them, and what is missing.
                                       It is refused when a claim does not hold for one of them. With --release, the proofs have to be there.

`--record` keeps what came out in records/. Leaves with 0 when all held, 1 when one broke, 2 when it cannot say.
The judge is not written in the language that it judges."""
import concurrent.futures as cf, datetime, hashlib, json, os, platform, re, shutil, signal, subprocess, sys, tarfile, tempfile, time, tomllib
from pathlib import Path
from planted import FAULTS, FIRST

HERE, ROOT = Path(__file__).resolve().parent, Path(__file__).resolve().parents[1]
SYSTEM = {"darwin": "macos"}.get(sys.platform, sys.platform)
CLAIMS = tomllib.loads((HERE / "claims.toml").read_text())
# A claim with a check can be tried and proved by its name. It is on the label, in every run and in the guarantee only when nothing `waits`.
CHECKED = {k: v for k, v in CLAIMS.items() if v.get("cases")}
TRIED = {k: v for k, v in CHECKED.items() if "waits" not in v}


def cases(name, root, squidc):
    """What each case of a check says: held, broken or unclear. A check that breaks off has said nothing about the rest."""
    env = dict(os.environ, SQUIDC=str(squidc), SQUID_TEST_JOBS="4")
    # A check that is asked for more cases than for every change, as before a release, may take its time.
    limit = 7200 if os.environ.get("SQUID_CLAIMS_SIZE") == "release" else 900
    cmd = [sys.executable, root / CLAIMS[name]["check"]]
    proc = subprocess.Popen(cmd, cwd=root, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
    try:
        out, err = proc.communicate(timeout=limit)
        p = subprocess.CompletedProcess(cmd, proc.returncode, out, err)
    except subprocess.TimeoutExpired:
        try: os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError: proc.kill()
        out, err = proc.communicate()
        # What it said until then counts, and the rest is unclear.
        p = subprocess.CompletedProcess(cmd, 124, out or "", (err or "") + "\nthe check was not done in time")
    if name == "kept":
        found = [{"case": f"{v}, {kind}", "outcome": "held", "count": int(n)} for v, a, b, c, _ in re.findall(r"^([\d.]+): (\d+) of \d+ programs, (\d+) of \d+ signatures, (-?\d+) of \d+ tests of the library, (\d+) exceptions", p.stdout, re.M) for kind, n in (("programs", a), ("signatures", b), ("tests of the library", c))]
        # Whoever writes an exception down has a reason. It is a break all the same.
        found += [{"case": f"{v}, exceptions", "outcome": "broken", "said": n} for v, n in re.findall(r"^([\d.]+): .* (\d+) exceptions", p.stdout, re.M) if int(n)]
        found += [{"case": x, "outcome": "broken"} for x in re.findall(r"^FAIL (.*)", p.stdout, re.M)]
        # A library that does not compile keeps nothing.
        if "does not compile" in p.stderr or "CalledProcessError" in p.stderr: found.append({"case": "the library compiles", "outcome": "broken", "said": p.stderr.strip()[-300:]})
    else:
        found, lines = [], [x for x in p.stdout.splitlines() if x.startswith("{")]
        for i, x in enumerate(lines):
            try: found.append(json.loads(x))
            except json.JSONDecodeError:
                # A check that was ended while it wrote leaves half a line at the end, with no line end. Any other line that cannot be read may have been a finding.
                half = p.returncode == 124 and i == len(lines) - 1 and not p.stdout.endswith("\n")
                if not half: found.append({"case": "a line of the check that cannot be read", "outcome": "unclear", "said": x[:200]})
    return found, p


def tried(name, root, squidc):
    found, p = cases(name, root, squidc)
    kinds = [c["outcome"] for c in found]
    count = sum(c.get("count", 1) for c in found if c["outcome"] == "held")
    # Fewer cases than the claim asks for say nothing, and neither does a check that fails without a case.
    verdict = "broken" if "broken" in kinds else "unclear" if p.returncode or "unclear" in kinds or count < CLAIMS[name]["cases"][SYSTEM] else "held"
    # A check with random cases says where they start, so that the same ones can be tried again. That is kept when all held, too.
    seeds = sorted({c["seed"] for c in found if "seed" in c})
    return {"verdict": verdict, "held": count, "asked": CLAIMS[name]["cases"][SYSTEM], "not": [c for c in found if c["outcome"] != "held"], "said": "" if verdict == "held" else (p.stdout + p.stderr).strip()[-600:], **({"seeds": seeds} if seeds else {})}


def find_squidc():
    given = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
    path = Path(shutil.which(given) or given).resolve()
    return path if path.exists() else sys.exit(f"there is no {given}")


def planted(fault, base):
    """A tree of its own with one fault in it, its compiler, and what the check says of that."""
    name, what, _, changes = fault
    tree = base / hashlib.sha256(what.encode()).hexdigest()[:12]
    for x in ("compiler", "docs", "tests", "self", "examples", "tools", "claims", "evals/safety"): shutil.copytree(ROOT / x, tree / x, ignore=shutil.ignore_patterns("__pycache__", "records"))
    shutil.copy(ROOT / "build.zig", tree)
    shutil.copy(ROOT / "evals/safety.py", tree / "evals")
    for file, old, new in changes:
        text = (tree / file).read_text()
        if text.count(old) != 1: return what, "not planted", f"{file} has it {text.count(old)} times"
        (tree / file).write_text(text.replace(old, new))
    env = dict(os.environ, ZIG_LOCAL_CACHE_DIR=str(tree / ".zig-cache"), SQUID_CACHE=str(tree / "cache"))
    p = subprocess.run(["zig", "build"], cwd=tree, env=env, capture_output=True, text=True)
    if p.returncode: return what, "not planted", p.stderr[-400:]
    os.environ["SQUID_CACHE"] = str(base / "cache")
    r = tried(name, tree, tree / "zig-out/bin/squidc")
    shutil.rmtree(tree)
    # Whoever changes the library sees that it does not compile. That is no fault that a check has to find.
    if any(x["case"] == "the library compiles" for x in r["not"]): return what, "not planted", r["not"][-1]["said"][-300:]
    return what, r["verdict"], (", ".join(x["case"] for x in r["not"])[:200] or r["said"][-200:]) + (f" (from seed {', '.join(map(str, r['seeds']))})" if r.get("seeds") else "")


def keep(name, kind, squidc, result, start):
    entry = CLAIMS[name]
    record = {"claim": name, "kind": kind, "says": entry["says"], "under": entry["under"], "started": start.isoformat(timespec="seconds"), "seconds": round((datetime.datetime.now(datetime.UTC) - start).total_seconds()),
              "commit": git("rev-parse", "HEAD"), "changed": bool(git("status", "--porcelain")),
              "squidc": hashlib.sha256(squidc.read_bytes()).hexdigest(), "version": subprocess.run([squidc, "version"], capture_output=True, text=True).stdout.strip(),
              "system": SYSTEM, "machine": f"{platform.machine()} {platform.release()}", "run": os.environ.get("GITHUB_RUN_ID", ""), **result}
    folder = HERE / "records" / name
    folder.mkdir(parents=True, exist_ok=True)
    (folder / f"{start:%Y-%m-%dT%H%M%S}-{SYSTEM}-{platform.machine()}-{kind}.json").write_text(json.dumps(record, indent=1, ensure_ascii=False) + "\n")


def label():
    print(f"{'claim':12}{'system':9}{'holds since':14}{'tried':>6}{'  last':20}{'proof':>8}{'blind':>8}   broke")
    for name in CLAIMS:
        records = [json.loads(p.read_text()) for p in sorted((HERE / "records" / name).glob("*.json"))]
        broke = len(CLAIMS[name].get("broke", []))
        # What still waits is not on the label, with or without records of a trial.
        if not records or "waits" in CLAIMS[name]: print(f"{name:12}{'not on the label: ' + CLAIMS[name]['waits'][:90] if 'waits' in CLAIMS[name] else 'not tried yet'}")
        for system in CLAIMS[name].get("on", []) if "waits" not in CLAIMS[name] else []:
            here = [r for r in records if r["system"] == system]
            tries, since = [r for r in here if r["kind"] == "try"], None
            # Another sentence, or other conditions, is another claim, and starts again.
            for r in tries: since = None if r["verdict"] != "held" or (r["says"], r["under"]) != (CLAIMS[name]["says"], CLAIMS[name]["under"]) else since or r["started"][:10]
            proof = [r for r in here if r["kind"] == "proof"]
            if here: print(f"{name:12}{system:9}{since or 'does not hold':14}{len(tries):>6}  {(tries or here)[-1]['started'][:16].replace('T', ' '):18}{proof[-1]['proof'] if proof else '-':>8}{blind(name):>8}   {broke or ''}")


def git(*args): return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True, check=True).stdout.strip()


def target(record):
    """The name that a released file has for the machine on which something was tried."""
    machine = record["machine"].split()[0]
    return f"squidc-{ {'arm64': 'aarch64', 'AMD64': 'x86_64'}.get(machine, machine)}-{record['system']}.tar.gz"


def guarantee(dist, folder, release):
    """Nothing in here is asserted without a record of this very commit and run, and for a check that was tried, of this very file."""
    sha = lambda data: hashlib.sha256(data).hexdigest()
    files, binaries, wrong = {}, {}, []
    for p in sorted(dist.iterdir()):
        if p.name == "GUARANTEE.json": continue
        files[p.name] = {"sha256": sha(p.read_bytes())}
        if p.name.startswith("squidc-") and p.name.endswith(".tar.gz"):
            with tarfile.open(p) as t: inner = sha(t.extractfile("squidc").read())
            files[p.name] |= {"squidc": inner}
            if inner in binaries: wrong.append(f"{p.name} and {binaries[inner]} are the same")
            binaries[inner] = p.name
    if not binaries: wrong.append(f"no compilers in {dist}")
    commit, run, claims = git("rev-parse", "HEAD"), os.environ.get("GITHUB_RUN_ID", ""), []
    records = [json.loads(p.read_text()) for p in sorted(folder.rglob("*.json"))]
    for r in records:
        entry, who = TRIED.get(r["claim"]), f"{r['claim']}, {r['kind']} on {r['machine']}"
        if not entry: wrong.append(f"{who}: there is no such claim")
        elif (r["says"], r["under"]) != (entry["says"], entry["under"]): wrong.append(f"{who}: a record of another sentence")
        if r["commit"] != commit or r["changed"]: wrong.append(f"{who}: a record of {r['commit'][:7]}{' with changes' if r['changed'] else ''}, and this is {commit[:7]}")
        if r["run"] != run: wrong.append(f"{who}: a record of the run {r['run'] or 'here'}, and this is {run or 'here'}")
    for name, entry in TRIED.items():
        tried_on, proofs = [], []
        for r in (r for r in records if r["claim"] == name and r["kind"] == "try"):
            file, least = binaries.get(r["squidc"]), entry["cases"][r["system"]]
            if not file: wrong.append(f"{name}: tried on a compiler that is not released, on {r['machine']}")
            elif file != target(r): wrong.append(f"{name}: {file} tried on {r['machine']}, which is {target(r)}")
            if r["verdict"] != "held" or r["held"] < least or r["not"]: wrong.append(f"{name}: {r['verdict']} in {r['held']} cases of at least {least} on {r['machine']}")
            tried_on.append({"file": file, "system": r["system"], "machine": r["machine"], "at": r["started"], "verdict": r["verdict"], "cases": r["held"], "asked": least})
        # Every file has to be tried, or there is a reason in claims.toml.
        left = {file: entry.get("except", {}).get(file) for file in sorted(set(binaries.values()) - {t["file"] for t in tried_on})}
        wrong += [f"{name}: not tried on {file}" for file, reason in left.items() if not reason]
        wrong += [f"{name}: not tried on {system}" for system in entry["on"] if not any(t["system"] == system for t in tried_on)]
        for r in (r for r in records if r["claim"] == name and r["kind"] == "proof"):
            # Every fault that is planned for this system, and each with an answer. The numbers are counted here.
            planned = sorted(what for claim, what, systems, _ in FAULTS if claim == name and r["system"] in systems)
            if sorted(f["fault"] for f in r["faults"]) != planned: wrong.append(f"{name}: the proof on {r['system']} has other faults than those planned")
            wrong += [f"{name}: {f['verdict']} on {r['system']}: {f['fault']}" for f in r["faults"] if f["verdict"] not in ("broken", "held")]
            count = lambda faults: f"{sum(f['verdict'] == 'broken' for f in faults)}/{len(faults)}"
            proofs.append({"system": r["system"], "at": r["started"], "found": count(r["faults"]), "blind": blind(name), "missed": [f["fault"] for f in r["faults"] if f["verdict"] == "held"]})
        if release: wrong += [f"{name}: no proof on {system}" for system in entry["on"] if not any(p["system"] == system for p in proofs)]
        if any(b[:10] > entry["since"] for b in entry.get("broke", [])): wrong.append(f"{name}: it broke after the day from which its age counts")
        claims.append({"claim": name, **{k: entry[k] for k in ("says", "under", "refuted", "way", "every", "since")}, "broke": entry.get("broke", []), "tried": tried_on, "proof": proofs, "not tried on": left})
    if wrong: sys.exit("no guarantee:\n  " + "\n  ".join(wrong))
    version = re.search(r'^pub const version = "(.*)"', (ROOT / "compiler/main.zig").read_text(), re.M)[1]
    print(json.dumps({"what": "These files passed these checks under these conditions, and here is what broke, what the checks miss and what is not checked. claims/README.md says what it means. The licence still says: no warranty.",
                      "proof": "`found` is how many of all planted faults the check finds today. `blind` is how many it found at the first meeting, of those by somebody who had not seen it.",
                      "since": "`since` is the day from which a claim counts its age. It is kept by hand in claims/claims.toml, and set back when a claim breaks.",
                      "version": version, "commit": commit, "run": run, "made": datetime.datetime.now(datetime.UTC).isoformat(timespec="seconds"), "files": files, "claims": claims,
                      "said elsewhere, and not guaranteed": [{"says": v["says"], "waits": v["waits"], "broke": v.get("broke", [])} for v in CLAIMS.values() if "waits" in v]}, indent=1, ensure_ascii=False))


def blind(name):
    """Of the faults by somebody who had not seen the check: how many it found the first time that it met them. What it learned from them does not count, so this number only moves with new ones."""
    met = [first for (claim, _), first in FIRST.items() if claim == name]
    return f"{met.count('found')}/{len(met)}"


def plan():
    """Can every fault still be planted? It takes no compiler, so that a change finds out at once, and not the day of a release."""
    gone = [f"{name}, {what}: {file} has it {n} times" for name, what, _, changes in FAULTS for file, old, _ in changes if (n := (ROOT / file).read_text().count(old)) != 1]
    sys.exit("\n".join(gone) or print(f"all {len(FAULTS)} faults can be planted"))


def main():
    what, args = (sys.argv[1:2] or [""])[0], [x for x in sys.argv[2:] if x not in ("--record", "--release")]
    if what == "label": return label()
    if what == "plan": return plan()
    if what == "guarantee" and len(args) == 2: return guarantee(Path(args[0]), Path(args[1]), "--release" in sys.argv)
    if what not in ("try", "proof") or any(x not in CHECKED for x in args): sys.exit(__doc__ + f"\nClaims with a check: {', '.join(CHECKED)}; without a name, those on the label: {', '.join(TRIED)}")
    squidc, worst = find_squidc(), 0
    for name in args or TRIED:
        start = datetime.datetime.now(datetime.UTC)
        if what == "try":
            r = tried(name, ROOT, squidc)
            print(f"{name}: {r['verdict']}, {r['held']} cases of at least {r['asked']}" + (f", from seed {', '.join(map(str, r['seeds']))}" if r.get("seeds") else "") + "".join(f"\n  {x['outcome']}: {x['case']} {x.get('said', '')[:200]}" for x in r["not"]) + (f"\n{r['said']}" if r["verdict"] == "unclear" else ""))
            worst = max(worst, {"held": 0, "unclear": 1, "broken": 2}[r["verdict"]])
        else:
            faults = [f for f in FAULTS if f[0] == name and SYSTEM in f[2]]
            with tempfile.TemporaryDirectory(prefix="planted-") as d, cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as pool:
                found = list(pool.map(lambda f: planted(f, Path(d).resolve()), faults))
            for w, verdict, why in found: print(f"  {'found   ' if verdict == 'broken' else 'MISSED  ' if verdict == 'held' else verdict.upper() + ' '} {w}: {why}")
            good = sum(v == "broken" for _, v, _ in found)
            real = sum(v != "not planted" for _, v, _ in found)
            r = {"proof": f"{good}/{real}", "faults": [{"fault": w, "verdict": v, "why": y} for w, v, y in found]}
            print(f"{name}: finds {good} of {real} planted faults" + (f"; {len(found) - real} could not be planted" if real < len(found) else ""))
            if any(v not in ("broken", "held") for _, v, _ in found): worst = max(worst, 1)
        if "--record" in sys.argv: keep(name, what, squidc, r, start)
    sys.exit({0: 0, 1: 2, 2: 1}[worst])


if __name__ == "__main__": main()
