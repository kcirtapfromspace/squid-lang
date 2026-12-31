#!/usr/bin/env python3
"""Run the promises saved by tools/keep.py."""
from concurrent.futures import ThreadPoolExecutor
import difflib, hashlib, json, os, re, shutil, subprocess, sys, tempfile, textwrap
from pathlib import Path
from prover import prover
from std import LIBRARY, TEST, tests, together
from trap_output import matches

ROOT = Path(__file__).resolve().parents[1]
KEPT = ROOT / "tests/kept"
SQUIDC = Path(os.environ.get("SQUIDC", ROOT / "zig-out/bin/squidc")).resolve()
JOBS = int(os.environ.get("SQUID_TEST_JOBS", 4))


def api(compiler, pool, modules, freezing=False):
    def doc(module):
        p = subprocess.run([compiler, "doc", module], capture_output=True, text=True)
        if p.returncode:
            missing = (f"squidc: there is no {module}", f"squidc: the standard library has no {module}")
            if not freezing and p.returncode in (1, 2) and p.stderr.strip() in missing: return ""
            sys.exit(f"{module} does not compile:\n{p.stderr}")
        return p.stdout

    if not modules: raise ValueError("no library modules")
    result = {}
    for module, page in zip(modules, pool.map(doc, modules)):
        for block in re.findall(r"^```squid\n(.*?)^```", page, re.M | re.S):
            for item in re.split(r"\n(?=fn |struct |enum |trait |const )", block.strip().replace("\n}", " }")):
                item = re.sub(r"\n    ///.*", "", item).replace("\n    proved", "").replace("\n    ", " | ")
                _, name = re.match(r"(fn|struct|trait|enum|const) ([\w.]+)", item).groups()
                key = module + "." + name
                if key in result: raise ValueError(key)
                result[key] = item
    return result


def compatible(old, new):
    if old == new: return True
    if not new: return False
    if old.startswith("struct "):
        # Whoever makes one need not know of a field that came later, if that has a default.
        before, now = old[:-2].split(" | "), new[:-2].split(" | ")
        return now[:len(before)] == before and all(" = " in field for field in now[len(before):])
    if not old.startswith("fn "): return False
    # A call may need fewer effects. Keep those of callbacks and results exact.
    depth = 0
    for i, c in enumerate(old):
        if c == "(": depth += 1
        if c != ")": continue
        depth -= 1
        if depth: continue
        if not new.startswith(old[:i+1]): return False
        before, _, result = old[i+1:].partition(" -> ")
        after, _, now = new[i+1:].partition(" -> ")
        return result == now and set(after.split()) <= set(before.split())
    return False


def outside(source):
    """The tests of a module that anybody could have written: those that use nothing which the module keeps to itself. And the imports they need."""
    found = [m[0] for m in tests(source)]
    body = TEST.sub("", source)
    free = set(re.findall(r"^(?:extern )?(?:fn|const|struct|enum|trait|type) (\w+)(?!\w*[.<])", body, re.M))
    methods = set(re.findall(r"^fn \w+(?:<[^>]*>)?\.(\w+)", body, re.M))

    def public(test):
        code = re.sub(r'"(?:\\.|[^"\\$])*"', '""', test)
        return not (free & set(re.findall(r"(?<![.\w])\w+\b(?!:)", code)) or methods & set(re.findall(r"\.(\w+)\(", code)) or re.search(r"(?<!\w)_\w", code))

    kept = [t for t in found if public(t)]
    imports = [line for line in re.findall(r"^import .*\n", body, re.M) if any(re.search(rf"(?<![.\w]){re.search(r'(\w+)"?\s*$', line)[1]}\.", t) for t in kept)]
    return "".join(imports) + "\n" + "\n".join(kept) if kept else ""


def library(folder, pool, tmp):
    """The tests that the modules had at a release, in the modules as they are now. What fails or does not run, by module and name."""
    now = {p.name: TEST.sub("", p.read_text()) for p in LIBRARY.glob("*.sq")}
    old = {p.name: p.read_text() for p in sorted((folder / "library").glob("*.sq"))}

    def tried(place, names):
        """Every test has to say that it ran, and that it is well."""
        changed, wanted = dict(now), {}
        for name in names:
            imports = [line for line in re.findall(r"^import .*\n", old[name], re.M) if line not in now[name]]
            changed[name] = "".join(imports) + now[name] + "\n" + "\n".join(m[0] for m in tests(old[name]))
            for m in tests(changed[name]): wanted[name, changed[name].count("\n", 0, m.start()) + 1] = m[0].split('"')[1]
        p = subprocess.run([SQUIDC, "test", "--json", together(tmp / place, changed)], capture_output=True, text=True, timeout=300)
        rows = [json.loads(line) for line in p.stdout.splitlines() if line.startswith('{"test"')]
        said = {(Path(file).name, int(line)): row for row in rows for file, line in [row["at"].rsplit(":", 1)]}
        if not rows and wanted: return {(name, "does not run"): p.stdout + p.stderr for name in names}
        return {(name, title): said.get((name, line), {}).get("message", "it did not run") for (name, line), title in wanted.items() if not said.get((name, line), {}).get("ok")}

    gone = {(name, "the module is gone"): "" for name in old if name not in now}
    here = [name for name in old if name in now]
    if tried("all", here):
        # Each module by itself says where. What is well by itself has to be well together, too.
        for found in pool.map(lambda name: tried(name[:-3], [name]), here): gone |= found
        for (name, title), why in tried("rest", [n for n in here if n not in {name for name, _ in gone}]).items(): gone[name, title + ", together with others"] = why
        if not gone: gone["all", "failed once and then no more"] = ""
    return {f"library/{name}: {title}": why for (name, title), why in gone.items()}


def inventory(folder):
    return "".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.relative_to(folder)}\n"
                   for p in sorted(folder.rglob("*")) if p.is_file() and p.relative_to(folder).as_posix() not in ("broken.md", "files.txt"))


def run(folder, path, proof):
    doc = path.parts[0] == "docs"
    example = path.parts[:2] != ("tests", "run") and not doc
    cwd, arg = (folder / path.parent, path.name) if doc else (folder, str(path))
    source = (folder / path).read_text() if doc else ""
    wrong = source.startswith("// error")
    trap = source.startswith("// trap")

    def call(command, compiler=SQUIDC):
        p = subprocess.run([compiler, command, arg], cwd=cwd, timeout=90, capture_output=True, text=True)
        return p.returncode, p.stdout + p.stderr

    code, said = call("check")
    if code == 1 and not wrong:
        call("fix")
        code, said = call("check")
    if code != int(wrong):
        return f"check exited {code}\n{said}"
    if example or (doc and not wrong):
        code, said = call("test")
        if code: return f"test exited {code}\n{said}"
    if example: return
    output = (folder / path).with_suffix(".out")
    if output.exists():
        want = output.read_text()
        if not wrong: code, said = call("run")
        if doc:
            fails = wrong or trap or re.search("^error: ", want, re.M)
            if (code != 0) != bool(fails) or code < 0 or (trap and code != 134):
                return f"unexpected exit {code}\n{said}"
            said, want = said.rstrip() + "\n", want.rstrip() + "\n"
        else:
            exit_line = re.search(r"^exit (\d+)\n\Z", want, re.M)
            expected = int(exit_line[1]) if exit_line else 0
            if code != expected: return f"expected exit {expected}, got {code}\n{said}"
            if exit_line: want = want[:exit_line.start()]
        if said != want and not (code == 134 and matches(said, want)):
            return "".join(difflib.unified_diff(want.splitlines(True), said.splitlines(True), "wanted", "got"))
    report = output.with_suffix(".prove")
    if report.exists():
        code, said = call("prove", proof)
        if code or ("$ squidc prove main.sq\n" + said).rstrip() != report.read_text().rstrip():
            return f"prove exited {code}\n{said}"


def programs(folder):
    yield from folder.glob("docs/**/main.sq")
    yield from folder.glob("tests/run/*.sq")
    packages = [p.parent for p in folder.rglob("squid.toml")]
    yield from packages
    for file in folder.glob("examples/**/*.sq"):
        if not any(p in file.parents for p in packages): yield file


def exceptions(folder):
    path = folder / "broken.md"
    reasons = {}
    if path.exists():
        for line in path.read_text().splitlines():
            if not line.strip() or line.startswith("#"): continue
            m = re.fullmatch(r"- `([^`]+)` (\S.*)", line)
            if not m or m[1] in reasons: sys.exit(f"{path}: invalid or duplicate exception: {line}")
            reasons[m[1]] = m[2]
    return reasons


def release(tag):
    tags = subprocess.check_output(["git", "tag", "--list"], cwd=ROOT, text=True)
    for previous in tags.splitlines():
        if previous == tag or not re.fullmatch(r"v\d+\.\d+\.\d+", previous): continue
        folder = KEPT / previous[1:]
        files = folder / "files.txt"
        if not files.exists() or not (folder / "api.txt").exists() or inventory(folder) != files.read_text():
            sys.exit(f"before releasing, run tools/keep.py {previous}")


def main():
    releases = sorted(p for p in KEPT.iterdir() if p.is_dir())
    if not releases: sys.exit("no kept releases")
    old = {}
    for folder in releases:
        if inventory(folder) != (folder / "files.txt").read_text(): sys.exit(f"{folder.name}: kept files changed")
        old[folder] = dict(line.split(" ", 1) for line in (folder / "api.txt").read_text().splitlines())
        if not old[folder]: sys.exit("empty api.txt")
    modules = sorted({key.split(".")[0] for entries in old.values() for key in entries})
    proof = prover() if next(KEPT.rglob("*.prove"), None) else None
    bad = False
    with ThreadPoolExecutor(JOBS) as pool:
        current = api(SQUIDC, pool, modules)
        for folder, entries in old.items():
            reasons = exceptions(folder)
            failures = {k: f"wanted {v}\ngot {current.get(k, 'nothing')}" for k, v in entries.items() if not compatible(v, current.get(k))}
            with tempfile.TemporaryDirectory() as tmp:
                root = shutil.copytree(folder, Path(tmp) / "release")
                paths = sorted(p.relative_to(root) for p in programs(root))
                if not paths: sys.exit("no kept programs")
                for path, why in zip(paths, pool.map(lambda p: run(root, p, proof), paths)):
                    if why: failures[str(path)] = why
                count = sum(len(tests(p.read_text())) for p in (folder / "library").glob("*.sq"))
                if not count: sys.exit("no kept tests of the library")
                failures |= library(folder, pool, Path(tmp) / "library")
            of = {"programs": len(paths), "signatures": len(entries), "tests of the library": count}
            bad_ones = {"signatures": len(failures.keys() & entries.keys()), "tests of the library": sum(k.startswith("library/") for k in failures)}
            bad_ones["programs"] = len(failures) - sum(bad_ones.values())
            print(f"{folder.name}: " + ", ".join(f"{n - bad_ones[k]} of {n} {k}" for k, n in of.items()) + f", {len(reasons)} exceptions")
            for key in sorted(failures.keys() ^ reasons.keys()):
                print(f"FAIL {key}\n" + textwrap.indent(str(failures.get(key, "remove unused entry in broken.md")), "  "))
                bad = True
    sys.exit(bad)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--release"]: release(sys.argv[2])
    else: main()
