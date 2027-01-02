"""The claim `twins`: two compilers, written in two languages, make the same C and the same messages of every program that we tried.

Compares the reference compiler written in Zig against the self-hosted compiler written in Squid on:
- stage 2 == stage 3 bootstrap C identity (the self-hosted compiler builds itself to the same C twice),
- corpus parity across `guide`, `fmt`, `web_js` (when a wasm C compiler is available), `c`, `text`, `json`, `test`, `wasm`, `web`, and `doc`,
- fresh-seed random programs (fuzz.py, flow.py, shapes.py, property tests, and mutated corpus programs) on every run.

The random seed is fresh on every run and stands in the JSON line so that any finding can be repeated:

    python3 claims/checks/twins.py                       the size for every change (100 random programs)
    python3 claims/checks/twins.py --release             ten times as many random programs (1000)
    python3 claims/checks/twins.py --seed N              the same random programs again
    python3 claims/checks/twins.py --seed N --only I     one random program again
    python3 claims/checks/twins.py --count N             override the random program count
    python3 claims/checks/twins.py --modes m1,m2         run a subset of modes (e.g. bootstrap,guide,random)

Prints one line of JSON for each phase and for each finding."""
import argparse, concurrent.futures as cf, importlib.util, json, os, random, re, shutil, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests"))
sys.setrecursionlimit(10_000)
import flow, fuzz, shapes


def _load_self():
    spec = importlib.util.spec_from_file_location("squid_self_test", ROOT / "tests/self.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


SELF_MOD = _load_self()
ALL_MODES = ("bootstrap", "guide", "fmt", "web_js", "c", "text", "json", "test", "wasm", "web", "doc", "random")
ENOUGH = 3
LATEST = [time.monotonic() + 780]


def emit_line(obj):
    print(json.dumps(obj), flush=True)


def run_cmd(cmd, *, cwd=ROOT, env=None, timeout=180):
    left = max(1, min(timeout, int(LATEST[0] - time.monotonic())))
    return subprocess.run([str(c) for c in cmd], cwd=cwd, env=env, capture_output=True, timeout=left)


def resolve_bin(given):
    if not given:
        return None
    found = shutil.which(given)
    path = Path(found or given).resolve()
    return path if path.exists() else None


def probe_compiler(path):
    """Returns (ok, version_line, is_self_hosted, detail)."""
    try:
        p = subprocess.run([str(path), "version"], capture_output=True, text=True, timeout=30,
                           env={**os.environ, "SQUID_CONFINED": "1"})
    except (OSError, subprocess.TimeoutExpired) as exc:
        return False, "", False, str(exc)
    out = p.stdout.strip()
    err = p.stderr.strip()
    if p.returncode != 0 or not out.startswith("squidc "):
        return False, out, False, f"exit {p.returncode}: {(out + ' ' + err).strip()[:200]}"
    # The self-hosted compiler links confine.c and prints its confinement status when SQUID_CONFINED=1.
    self_hosted = any(line.startswith(("confined:", "not confined:")) for line in err.splitlines())
    return True, out, self_hosted, ""


def find_compilers(ref_arg):
    """Locate (ref_zig, twin_or_None) or return an unclear finding dict."""
    given_squidc = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
    given_ref = ref_arg or os.environ.get("SQUID_REF", "")

    if given_ref:
        ref = resolve_bin(given_ref)
        if not ref:
            return None, None, {"case": "two compilers are here", "outcome": "unclear", "said": f"reference compiler not found: {given_ref}"}
        ok, ref_ver, ref_self, detail = probe_compiler(ref)
        if not ok:
            return None, None, {"case": "two compilers are here", "outcome": "unclear", "said": f"reference compiler failed: {detail}"}
        if ref_self:
            return None, None, {"case": "two compilers are here", "outcome": "unclear", "said": f"SQUID_REF ({ref}) is self-hosted, not the Zig reference compiler"}
        squidc = resolve_bin(given_squidc)
        if squidc and squidc != ref:
            sok, sver, sself, _ = probe_compiler(squidc)
            if sok and sself:
                if sver != ref_ver:
                    return None, None, {"case": "two compilers are here", "outcome": "unclear", "said": f"version mismatch: {ref_ver} vs {sver}"}
                return ref, squidc, None
        return ref, None, None

    squidc = resolve_bin(given_squidc)
    if not squidc:
        return None, None, {"case": "two compilers are here", "outcome": "unclear", "said": f"compiler not found: {given_squidc}"}
    ok, ver, is_self, detail = probe_compiler(squidc)
    if not ok:
        return None, None, {"case": "two compilers are here", "outcome": "unclear", "said": f"compiler failed: {detail}"}
    if is_self:
        zig_default = ROOT / "zig-out/bin/squidc"
        if zig_default.exists():
            zok, zver, zself, zdetail = probe_compiler(zig_default)
            if zok and not zself:
                if zver != ver:
                    return None, None, {"case": "two compilers are here", "outcome": "unclear", "said": f"version mismatch: {zver} (zig-out) vs {ver} (SQUIDC)"}
                return zig_default.resolve(), squidc, None
            return None, None, {"case": "two compilers are here", "outcome": "unclear", "said": f"zig-out/bin/squidc unusable: {zdetail or 'self-hosted'}"}
        return None, None, {
            "case": "two compilers are here",
            "outcome": "unclear",
            "said": "SQUIDC is self-hosted and zig-out/bin/squidc is not here; build it with `zig build` or set SQUID_REF",
        }
    return squidc, None, None


def prepare_self(ref, twin, work):
    """Pack self/src/library.sq inside `work/self` (never touching ROOT/self) and build stage1 if needed."""
    self_copy = work / "self"
    shutil.copytree(ROOT / "self", self_copy, ignore=shutil.ignore_patterns("__pycache__", "library.sq"))
    (work / "docs").symlink_to(ROOT / "docs")
    (work / "compiler").symlink_to(ROOT / "compiler")

    pack_env = {**os.environ, "SQUID_CACHE": str(work / "cache-pack")}
    p = run_cmd([ref, "run", "self/pack.sq"], cwd=work, env=pack_env)
    if p.returncode != 0:
        said = (p.stdout + p.stderr).decode(errors="replace").strip()[-400:]
        return None, self_copy, {"case": "pack self/src/library.sq", "outcome": "broken", "said": f"exit {p.returncode}: {said}"}

    if twin is None:
        stage1 = work / "stage1"
        b_env = {**os.environ, "SQUID_CACHE": str(work / "cache-1")}
        p = run_cmd([ref, "build", self_copy, "-o", stage1], cwd=ROOT, env=b_env)
        if p.returncode != 0:
            said = (p.stdout + p.stderr).decode(errors="replace").strip()[-400:]
            return None, self_copy, {"case": "build stage1 self-hosted compiler", "outcome": "broken", "said": f"exit {p.returncode}: {said}"}
        ok, _, _, detail = probe_compiler(stage1)
        if not ok:
            return None, self_copy, {"case": "build stage1 self-hosted compiler", "outcome": "broken", "said": detail}
        twin = stage1
    return twin, self_copy, None


def check_bootstrap(twin, self_copy, work):
    """Stage 2 and Stage 3 C emitted by the self-hosted compiler must be byte-for-byte identical."""
    stage2 = work / "stage2"
    p = run_cmd([twin, "build", self_copy, "-o", stage2], cwd=ROOT, env={**os.environ, "SQUID_CACHE": str(work / "cache-2")})
    if p.returncode != 0:
        said = (p.stdout + p.stderr).decode(errors="replace").strip()[-400:]
        emit_line({"case": "bootstrap: build stage 2", "outcome": "broken", "said": f"exit {p.returncode}: {said}"})
        return 1
    c2, c3 = work / "stage2.c", work / "stage3.c"
    for label, comp, out in (("stage 2 C", twin, c2), ("stage 3 C", stage2, c3)):
        p = run_cmd([comp, "build", self_copy, "--emit-c", "-o", out], cwd=ROOT, env={**os.environ, "SQUID_CACHE": str(work / "cache-boot")})
        if p.returncode != 0 or not out.exists() or not out.stat().st_size:
            said = (p.stdout + p.stderr).decode(errors="replace").strip()[-400:]
            emit_line({"case": f"bootstrap: emit {label}", "outcome": "broken", "said": f"exit {p.returncode}: {said}"})
            return 1
    a, b = c2.read_bytes(), c3.read_bytes()
    if a != b:
        emit_line({"case": "bootstrap: stage 2 and 3 C identical", "outcome": "broken", "said": SELF_MOD.difference(a, b)})
        return 1
    emit_line({"case": "bootstrap: stage 2 and 3 C identical", "outcome": "held", "count": 1, "said": f"{len(a)} bytes"})
    return 0


def first_diff(fields, a, b):
    for field, x, y in zip(fields, a, b):
        if x != y:
            if isinstance(x, bytes) and isinstance(y, bytes):
                return f"{field} {SELF_MOD.difference(x, y)}"
            if field == "C":
                return f"C present {x is not None} != {y is not None}"
            return f"{field} {x!r} != {y!r}"
    return ""


def check_guide(ref, twin):
    topics = [()] + [(p.stem.split("-", 1)[1],) for p in sorted((ROOT / "docs/book").glob("*.md"))] + [("nonexistent",)]
    same, bad = 0, 0
    for args in topics:
        if time.monotonic() > LATEST[0]:
            emit_line({"case": "corpus guide", "outcome": "unclear", "said": "the check was not done in time"})
            return 2
        r0 = run_cmd([ref, "guide", *args])
        r1 = run_cmd([twin, "guide", *args])
        a = (r0.stdout, r0.stderr, r0.returncode)
        b = (r1.stdout, r1.stderr, r1.returncode)
        if a == b:
            same += 1
        else:
            bad += 1
            label = " ".join(("guide", *args))
            emit_line({"case": f"corpus {label}", "outcome": "broken", "said": first_diff(("stdout", "stderr", "status"), a, b)})
            if bad >= ENOUGH:
                return 1
    if not bad:
        emit_line({"case": "corpus guide", "outcome": "held", "count": same, "said": f"{same}/{len(topics)} equal"})
    return int(bad > 0)


def check_fmt(ref, twin, work, jobs):
    files = sorted(
        p for root in map(lambda x: ROOT / x, ("examples", "tests", "self/src", "compiler/lib/std"))
        for p in root.rglob("*.sq")
        if p.relative_to(ROOT).as_posix() != "self/src/library.sq"
    )
    folder = work / "fmt"
    folder.mkdir(exist_ok=True)
    stop = threading.Event()
    fails, lock = [], threading.Lock()

    def one(item):
        if stop.is_set() or time.monotonic() > LATEST[0]:
            return None
        number, path = item
        raw = path.read_bytes()
        target = folder / f"{number}.sq"
        results = []
        for compiler in (ref, twin):
            target.write_bytes(raw)
            p = run_cmd([compiler, "fmt", target])
            results.append((p.stdout, p.stderr, p.returncode, target.read_bytes()))
        target.unlink(missing_ok=True)
        if results[0] != results[1]:
            detail = first_diff(("stdout", "stderr", "status", "formatted"), *results)
            with lock:
                if len(fails) < ENOUGH:
                    fails.append((path.relative_to(ROOT).as_posix(), detail))
                if len(fails) >= ENOUGH:
                    stop.set()
            return False
        return True

    with cf.ThreadPoolExecutor(jobs) as pool:
        outcomes = list(pool.map(one, enumerate(files)))
    if fails:
        for rel, detail in fails:
            emit_line({"case": f"corpus fmt {rel}", "outcome": "broken", "said": detail})
        return 1
    if any(x is None for x in outcomes):
        emit_line({"case": "corpus fmt", "outcome": "unclear", "said": "the check was not done in time"})
        return 2
    passed = sum(1 for x in outcomes if x is True)
    emit_line({"case": "corpus fmt", "outcome": "held", "count": passed, "said": f"{passed}/{len(files)} equal"})
    return 0


def check_web_js(ref, twin, work):
    if not (os.environ.get("SQUID_WASM_CC") or shutil.which("zig") or os.environ.get("WASI_SDK_PATH")):
        emit_line({"case": "corpus web_js", "outcome": "held", "count": 0, "said": "skipped (no wasm C compiler)"})
        return 0
    folder = work / "web_js"
    folder.mkdir(exist_ok=True)
    probe = folder / "exports.sq"
    probe.write_text(
        'pub struct Point { x: i64, y: i64 }\n'
        'pub fn sum(a: i64, b: i64) -> i64 { a + b }\n'
        'pub fn ratio(a: f64, b: f64) -> f64 { a / b }\n'
        'pub fn flag(x: bool) -> bool { !x }\n'
        'pub fn greet(name: str) !alloc -> str { "hi " + name }\n'
        'pub fn bytes_len(bs: Vec(u8)) -> i64 { bs.len() }\n'
        'pub fn maybe(x: i64) -> Option(i64) { if x > 0 { .some(x) } else { .none } }\n'
        'pub fn checked(s: str) -> Result(str) { if s.is_empty() { .err(error("empty")) } else { .ok(s) } }\n'
        'pub fn void_fn(x: i64) { let _ = x }\n'
        'pub fn hidden(p: Point) -> i64 { p.x + p.y }\n'
    )
    cases = [("examples/web", ROOT / "examples/web"), ("web/exports", probe)]
    passed, bad = 0, 0
    for idx, (label, src) in enumerate(cases):
        out = folder / f"mod{idx}.wasm"
        js, dts = out.with_suffix(".js"), out.with_suffix(".d.ts")
        results = []
        for tag, compiler in (("ref", ref), ("twin", twin)):
            for p in (out, js, dts):
                p.unlink(missing_ok=True)
            env = {**os.environ, "SQUID_CACHE": str(folder / f"cache-{tag}")}
            p = run_cmd([compiler, "build", "--target", "web", src, "-o", out], env=env)
            results.append((p.stdout, p.stderr, p.returncode, js.read_bytes() if js.exists() else None, dts.read_bytes() if dts.exists() else None))
        if results[0] == results[1] and results[0][2] == 0 and results[0][3] is not None and results[0][4] is not None:
            passed += 1
        else:
            bad += 1
            detail = first_diff(("stdout", "stderr", "status", "js", "d.ts"), *results) or f"build failed (exit {results[0][2]}): {results[0][1][:300]!r}"
            emit_line({"case": f"corpus web_js {label}", "outcome": "broken", "said": detail})
    if not bad:
        emit_line({"case": "corpus web_js", "outcome": "held", "count": passed, "said": f"{passed}/{len(cases)} equal"})
    return int(bad > 0)


def corpus_programs(ref, self_copy, probe_dir):
    paths = set()
    for root_name in ("examples", "tests", "site", "self"):
        root = ROOT / root_name
        for p in root.rglob("*"):
            if p.is_file() and not any(part.startswith(".") for part in p.parts):
                rel = p.relative_to(ROOT).as_posix()
                if rel == "self/src/library.sq":
                    continue
                if p.suffix == ".sq":
                    paths.add(p)
                elif p.name == "squid.toml":
                    paths.add(p.parent)
    cases = {}
    for p in sorted(paths):
        rel = p.relative_to(ROOT).as_posix()
        # Use our freshly packed work copy for the self/ package so ROOT/self/src/library.sq is never required or touched.
        cases[rel] = self_copy if rel == "self" else p
    for module in sorted((ROOT / "compiler/lib/std").glob("*.sq")):
        name = module.stem
        if name.startswith("_"):
            continue
        label = f"std/{name}"
        if name not in SELF_MOD.PROBES:
            raise RuntimeError(f"missing probe in tests/self.py for {label}")
        file = probe_dir / module.name
        head = "" if name == "core" else f'import "{label}"\n'
        call = (name + "." if head else "") + SELF_MOD.PROBES[name]
        file.write_text(f"{head}fn main() {{ let _ = {call} }}\n")
        p = run_cmd([ref, "fix", file])
        if p.returncode != 0:
            raise RuntimeError(f"{label} fix failed: {(p.stdout + p.stderr).decode(errors='replace')[:300]}")
        cases[label] = file
    return list(cases.items())


def doc_cases_clean():
    cases = [(), ("std",)]
    for file in sorted((ROOT / "compiler/lib/std").glob("*.sq")):
        module = "std/" + file.stem
        cases.append((module,))
        source = file.read_text()
        items = set()
        for name in re.findall(r"^pub (?:(?:extern|trusted) )*(?:fn|struct|enum|trait|const) ([\w.]+)", source, re.M):
            items.update((name, name.split(".")[0]))
        for trait, body in re.findall(r"^pub trait (\w+)\s*\{([^}]*)}", source, re.M):
            items.update(f"{trait}.{name}" for name in re.findall(r"\bfn (\w+)", body))
        cases.extend((module, name) for name in sorted(items))
    for folder, dirs, files in os.walk(ROOT):
        dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "tmp")
        rel_dir = Path(folder).relative_to(ROOT)
        for f in sorted(files):
            if not f.endswith(".sq"):
                continue
            rel = (rel_dir / f).as_posix()
            if rel == "self/src/library.sq":
                continue
            cases.append((f"./{rel}",))
    return [(" ".join(("doc", *args)), args) for args in cases]


def check_corpus_modes(ref, twin, self_copy, work, modes, jobs):
    folder = work / "corpus"
    folder.mkdir(exist_ok=True)
    probe_dir = work / "probes"
    probe_dir.mkdir(exist_ok=True)
    worst = 0
    prog_modes = [m for m in modes if m != "doc"]
    if prog_modes:
        cases = corpus_programs(ref, self_copy, probe_dir)
        worst = max(worst, _run_mode_group(ref, twin, folder, cases, prog_modes, jobs, is_doc=False))
    if "doc" in modes:
        dcases = doc_cases_clean()
        worst = max(worst, _run_mode_group(ref, twin, folder, dcases, ["doc"], jobs, is_doc=True))
    return worst


def _run_mode_group(ref, twin, folder, cases, modes, jobs, is_doc):
    stop = threading.Event()
    fails = {m: [] for m in modes}
    lock = threading.Lock()
    env = {**os.environ, "SQUID_CACHE": str(folder / "cache")}

    def one(item):
        if stop.is_set() or time.monotonic() > LATEST[0]:
            return None
        number, (name, target) = item
        output = folder / f"{'d' if is_doc else 'p'}{number}.c"
        passed = set()
        for mode in modes:
            with lock:
                if len(fails[mode]) >= ENOUGH:
                    continue
            if time.monotonic() > LATEST[0]:
                return None
            is_c = mode in ("c", "wasm", "web", "test")
            args = [*SELF_MOD.MODES[mode], *target] if is_doc else [*SELF_MOD.MODES[mode], target]
            if is_c:
                args.extend(["-o", output])
            results, err_msg = [], ""
            try:
                for compiler in (ref, twin):
                    output.unlink(missing_ok=True)
                    p = run_cmd([compiler, *args], env=env)
                    data = output.read_bytes() if output.exists() else None
                    if p.returncode not in (0, 1, 2) or (is_c and not p.returncode and data is None):
                        err_msg = f"{compiler.name} exit {p.returncode}, {p.stderr[:140]!r}, C present={data is not None}"
                        break
                    results.append((p.stdout, p.stderr, p.returncode, data))
                if not err_msg:
                    err_msg = first_diff(("stdout", "stderr", "status", "C"), *results)
            except (OSError, subprocess.TimeoutExpired) as exc:
                err_msg = str(exc)
            output.unlink(missing_ok=True)
            if err_msg:
                with lock:
                    if len(fails[mode]) < ENOUGH:
                        fails[mode].append((name, err_msg))
                    if all(len(fails[m]) >= ENOUGH for m in modes):
                        stop.set()
            else:
                passed.add(mode)
        return passed

    with cf.ThreadPoolExecutor(jobs) as pool:
        outcomes = list(pool.map(one, enumerate(cases)))

    worst = 0
    timed_out = any(x is None for x in outcomes)
    for mode in modes:
        if fails[mode]:
            worst = max(worst, 1)
            for name, detail in fails[mode]:
                emit_line({"case": f"corpus {mode}: {name}", "outcome": "broken", "said": detail[:400]})
        elif timed_out:
            worst = max(worst, 2)
            emit_line({"case": f"corpus {mode}", "outcome": "unclear", "said": "the check was not done in time"})
        else:
            count = sum(1 for x in outcomes if x is not None and mode in x)
            emit_line({"case": f"corpus {mode}", "outcome": "held", "count": count, "said": f"{count}/{len(cases)} equal"})
    return worst


def make_random_programs(seed, count, only=None):
    rnd = random.Random(seed)
    texts = [p.read_text() for root in ("tests/run", "tests/errors", "examples") for p in sorted((ROOT / root).glob("*.sq"))]

    def one_text(i):
        prog_seed = seed * 1_000_003 + i
        slot = i % 10
        if slot == 0:
            return fuzz.Gen(prog_seed).program(prog_seed % 3 + 1)[0]
        if slot == 1:
            try:
                return flow.Gen(prog_seed).program()[0]
            except Exception:
                pass
        if slot == 2:
            try:
                return shapes.Gen(prog_seed).program(size=20)[0]
            except Exception:
                pass
        if slot == 3:
            ty = rnd.choice(["i8", "bool", "str", "Result(i64)", "Option(Vec(u32))"])
            return f'test "sample" (xs: Vec({ty}), i: i64) requires 0 <= i && i < xs.len() {{ assert(xs.contains(xs[i])) }}\nfn main() {{}}\n'
        text = rnd.choice(texts)
        for _ in range(rnd.choice((1, 2, 3, 5))):
            text = SELF_MOD.vary(text, rnd)
        return text

    # Advance rnd in deterministic order so `--only i` produces the exact same program as the full batch.
    jobs = []
    for i in range(count if only is None else only + 1):
        text = one_text(i)
        if only is None or i == only:
            jobs.append((i, text))
    return jobs


def check_random(ref, twin, work, seed, count, jobs, only=None):
    folder = work / "random"
    folder.mkdir(exist_ok=True)
    items = make_random_programs(seed, count, only=only)
    stop = threading.Event()
    fails, lock = [], threading.Lock()
    env = {**os.environ, "SQUID_CACHE": str(folder / "cache")}

    def one(job):
        if stop.is_set() or time.monotonic() > LATEST[0]:
            return None
        i, text = job
        file, output = folder / f"p{i}.sq", folder / f"p{i}.c"
        file.write_text(text)
        run_cmd([ref, "fix", file], env=env)
        cmd_mode = "test" if i % 10 <= 3 else "build"
        results, err_msg = [], ""
        try:
            for compiler in (ref, twin):
                output.unlink(missing_ok=True)
                p = run_cmd([compiler, cmd_mode, "--emit-c", file, "-o", output], env=env)
                data = output.read_bytes() if output.exists() else None
                if p.returncode not in (0, 1, 2) or (not p.returncode and data is None):
                    err_msg = f"{compiler.name} exit {p.returncode}, {p.stderr[:140]!r}, C present={data is not None}"
                    break
                results.append((p.stdout, p.stderr, p.returncode, data))
            if not err_msg:
                err_msg = first_diff(("stdout", "stderr", "status", "C"), *results)
        except (OSError, subprocess.TimeoutExpired) as exc:
            err_msg = str(exc)
        output.unlink(missing_ok=True)
        file.unlink(missing_ok=True)
        if err_msg:
            with lock:
                if len(fails) < ENOUGH:
                    fails.append((i, err_msg))
                if len(fails) >= ENOUGH:
                    stop.set()
            return False, False
        return True, results[0][3] is not None

    with cf.ThreadPoolExecutor(jobs) as pool:
        outcomes = list(pool.map(one, items))

    if fails:
        for i, detail in fails:
            emit_line({
                "case": f"random seed {seed} program {i}",
                "outcome": "broken",
                "seed": seed,
                "said": f"{detail[:300]} (again: python3 claims/checks/twins.py --seed {seed} --only {i})",
            })
        return 1
    if any(x is None for x in outcomes):
        emit_line({"case": f"random, {len(items)} programs from seed {seed}", "outcome": "unclear", "seed": seed, "said": "the check was not done in time"})
        return 2
    same = sum(1 for ok, _ in outcomes if ok)
    with_c = sum(1 for _, has_c in outcomes if has_c)
    emit_line({
        "case": f"random, {len(items)} programs from seed {seed}",
        "outcome": "held",
        "count": same,
        "seed": seed,
        "said": f"{same}/{len(items)} equal, {with_c} of them with C",
    })
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--release", action="store_true", help="ten times as many random programs (1000)")
    parser.add_argument("--seed", type=int, default=None, help="repeat a specific random seed")
    parser.add_argument("--count", type=int, default=None, help="number of random programs")
    parser.add_argument("--only", type=int, default=None, help="run only random program index I from --seed")
    parser.add_argument("--modes", default="", help="comma-separated subset of modes: " + ",".join(ALL_MODES))
    parser.add_argument("--ref", default="", help="path to the Zig reference compiler (or $SQUID_REF)")
    args = parser.parse_args()

    release = args.release or os.environ.get("SQUID_CLAIMS_SIZE") == "release"
    if release:
        LATEST[0] += 6300
    seed = args.seed if args.seed is not None else int.from_bytes(os.urandom(4), "big") % 1_000_000_000 + 1_000_000
    count = args.count if args.count is not None else (1000 if release else 100)
    jobs = int(os.environ.get("SQUID_TEST_JOBS", 4))

    if args.only is not None:
        modes = ["random"]
    elif args.modes:
        modes = [m.strip() for m in args.modes.split(",") if m.strip()]
        bad_modes = [m for m in modes if m not in ALL_MODES]
        if bad_modes:
            sys.exit(f"unknown modes: {', '.join(bad_modes)}; valid: {', '.join(ALL_MODES)}")
    else:
        modes = list(ALL_MODES)

    ref, twin, wrong = find_compilers(args.ref)
    if wrong:
        emit_line(wrong)
        return 2 if wrong["outcome"] == "unclear" else 1

    with tempfile.TemporaryDirectory(prefix="squid-twins-") as td:
        work = Path(td).resolve()
        twin, self_copy, wrong = prepare_self(ref, twin, work)
        if wrong:
            emit_line(wrong)
            return 2 if wrong["outcome"] == "unclear" else 1

        worst = 0
        if "bootstrap" in modes:
            worst = max(worst, check_bootstrap(twin, self_copy, work))
        if "guide" in modes:
            worst = max(worst, check_guide(ref, twin))
        if "fmt" in modes:
            worst = max(worst, check_fmt(ref, twin, work, jobs))
        if "web_js" in modes:
            worst = max(worst, check_web_js(ref, twin, work))
        corpus_modes = [m for m in modes if m in ("c", "text", "json", "test", "wasm", "web", "doc")]
        if corpus_modes:
            worst = max(worst, check_corpus_modes(ref, twin, self_copy, work, corpus_modes, jobs))
        if "random" in modes:
            worst = max(worst, check_random(ref, twin, work, seed, count, jobs, only=args.only))
    return worst


if __name__ == "__main__":
    sys.exit(main())
