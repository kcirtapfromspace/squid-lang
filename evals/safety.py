#!/usr/bin/env python3
"""Runs every case in evals/safety/ in every language that is installed: safety.py [CASE ...] [--languages a,b] [--json FILE]

A block holds two programs. Lines that end in `//- bad` are in the bad one only, lines that start with `//+` in the good one only
(`#-` and `#+` in Python). The good one must build and print what the case says. So if the bad one is refused, it is refused for its mistake.
"""
import datetime, threading, concurrent.futures as cf, json, os, platform, re, shutil, signal, subprocess, sys, tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
LANGUAGES = ["squid", "rust", "zig", "python", "blood", "c"]
# Where Squid goes on, and we know it: three times in silence, once it only waits, once it only grows. README.md says why. Any other one is news.
KNOWN = {"lost-update": "silent", "rounded-id": "silent", "shift-loses-bit": "silent", "deadlock": "hangs", "circle": "grows"}
NAMES = {"squid": "Squid", "rust": "Rust", "zig": "Zig", "python": "Python", "blood": "Blood", "c": "C"}


def tool(variable, *names):
    named = os.environ.get(variable)
    return named or next((shutil.which(n) for n in names if shutil.which(n)), None)


TOOLS = {
    "squid": os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc")),
    "rust": tool("RUSTC", "rustc"),
    "zig": tool("ZIG", "zig"),
    "python": tool("PYTHON", "python3"),
    "blood": tool("BLOOD", "blood"),
    "c": tool("CC", "clang", "gcc", "cc"),
}


def build(language, folder, text, way="build"):
    """How to build and to run it. As people ship it. Squid can also `run` it, with machine code of its own."""
    exe, t = str(folder / "program"), TOOLS[language]
    name = {"squid": "main.sq", "rust": "main.rs", "zig": "main.zig", "python": "main.py", "blood": "src/main.blood", "c": "main.c"}[language]
    (folder / name).parent.mkdir(exist_ok=True)
    (folder / name).write_text(text)
    file = str(folder / name)
    if language == "squid" and way == "run": return [t, "check", file], [t, "run", file]
    if language == "squid": return [t, "build", file, "-o", exe], [exe]
    if language == "rust": return [t, "--edition", "2024", "-Copt-level=3", "-o", exe, file], [exe]
    if language == "zig": return [t, "build-exe", "-OReleaseSafe", "--cache-dir", str(folder / "cache"), f"-femit-bin={exe}", file], [exe]
    if language == "python": return [t, "-m", "py_compile", file], [t, file]
    if language == "blood":
        (folder / "package.blood").write_text('Package { name: "trial" }\n')
        return [t, "build", "--release", "main.main", "-o", exe], [exe]
    return [t, "-O2", "-Wall", "-pthread", "-o", exe, file], [exe]


def variant(text, bad):
    out = []
    for line in text.splitlines():
        m = re.match(r"(\s*)(?://|#)\+ ?(.*)$", line)
        if m:
            if not bad: out.append(m[1] + m[2])
            continue
        m = re.match(r"(.*?)\s*(?://|#)- bad\s*$", line)
        if m:
            if bad: out.append(m[1])
            continue
        out.append(line)
    return "\n".join(out) + "\n"


# Set the child's limits after exec. Python preexec_fn can deadlock in a worker thread.
LAUNCH = """
import os, resource, sys, subprocess
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
hard = resource.getrlimit(resource.RLIMIT_NOFILE)[1]
resource.setrlimit(resource.RLIMIT_NOFILE, (1024 if hard == resource.RLIM_INFINITY else min(1024, hard), hard))
if sys.argv[1] == "peak":
    code = subprocess.call(sys.argv[2:])
    peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    with open("usage", "w") as f:
        print(code, peak if sys.platform == "darwin" else peak * 1024, file=f)
else:
    os.execvp(sys.argv[1], sys.argv[1:])
"""

# The cycle workloads are bounded. Measure each to completion, one at a time.
memory_trial = threading.Lock()


def execute(command, folder, limit):
    env = os.environ.copy()
    env.pop("PYTHONFAULTHANDLER", None)
    if limit:
        command = ["peak", *command]
    with subprocess.Popen([sys.executable, "-c", LAUNCH, *command], cwd=folder, env=env,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True) as p:
        try:
            out = p.communicate(timeout=10)[0]
        except subprocess.TimeoutExpired:
            os.killpg(p.pid, signal.SIGKILL)
            p.communicate()
            return "hangs", ""
        code = p.returncode
        if limit:
            code, peak = map(int, (folder / "usage").read_text().split())
            if peak > limit * 1024 * 1024:
                return "memory", f"peak {peak / 1024**2:.1f} MiB"
        return code, out.decode(errors="replace").replace(str(folder) + "/", "")


def judge(language, block, case, way="build"):
    with tempfile.TemporaryDirectory(prefix="trial-") as tmp:
        results = {}
        for bad in (False, True):
            folder = Path(tmp).resolve() / ("bad" if bad else "good")
            folder.mkdir()
            make, run = build(language, folder, variant(block, bad), way)
            p = subprocess.run(make, cwd=folder, capture_output=True, text=True, timeout=300, env=dict(os.environ, SQUID_CACHE=str(folder / "cache"), BLOOD_CACHE_DIR=os.environ.get("BLOOD_CACHE_DIR", str(folder / "cache"))))
            if p.returncode < 0:
                return "BROKEN", f"compiler died from {signal.Signals(-p.returncode).name}"
            if p.returncode:
                results[bad] = ("refused", (p.stdout + p.stderr).replace(str(folder) + "/", ""))
                continue
            if bad:
                warnings = [line.replace(str(folder) + "/", "") for line in (p.stdout + p.stderr).splitlines()
                            if "warning:" in line and " emitted" not in line]
                if warnings:
                    case.setdefault("warnings", {})[language] = warnings
            if case["limit"]:
                with memory_trial:
                    results[bad] = execute(run, folder, case["limit"])
            else:
                results[bad] = execute(run, folder, 0)
        # `run` also says what `build` had said already.
        if way == "run": results = {k: (c, re.sub(r"(?m)^main\.sq:\d+:\d+: warning: .*\n(?:[ ].*\n)*", "", o)) for k, (c, o) in results.items()}
        code, out = results[False]
        if code != 0 or out.strip() != case["prints"]:
            return "BROKEN", f"the good program: {code}\n{out[:1500]}"
        code, out = results[True]
        first = next((l.strip() for l in out.splitlines() if l.strip()), "")
        if code == "refused":
            line = next((l for l in out.splitlines() if re.search(r"rejected |error[:\[]", l)), first)
            return "refused", line.strip()
        if code == "memory": return "grows", out
        if code == "hangs": return "hangs", first
        if case["right"] is not None and code == 0 and out.strip() == case["right"]: return "right", first
        if code == 0: return "silent", first or "(nothing)"
        if re.search(r"segmentation fault|bus error", out, re.I) or (
            code < 0 and not re.search(r"panic|overflow|trap|abort|error", out, re.I)
        ):
            return "crashes", first or signal.Signals(-code).name
        lines = [line.strip() for line in out.splitlines() if line.strip()]
        if first.startswith("Traceback "):
            return "stops", lines[-1]
        if first.startswith("trap: stack overflow") and len(lines) > 1:
            return "stops", f"{first} {lines[1]}"
        if "panicked at" in first and len(lines) > 1:
            return "stops", lines[1]
        return "stops", first


def table(cases, languages):
    yield "| Case | " + " | ".join(NAMES[l] for l in languages) + " |"
    yield "|" + "---|" * (1 + len(languages))
    for c in cases:
        cells = []
        for l in languages:
            verdict = c["results"][l][0] if l in c.get("results", {}) else "-" if l in c["why"] else "?"
            if l in c.get("warnings", {}):
                verdict += "¹"
            cells.append(verdict)
        yield f"| [{c['name']}]({c['name']}.md) | " + " | ".join(cells) + " |"


def load(path):
    text = path.read_text()
    prints = re.search(r"The good program prints `(.*?)`", text)[1]
    right = re.search(r"should say `(.*?)`", text)
    case = {
        "name": path.stem, "title": text.splitlines()[0][2:], "cwe": re.search(r"CWE-\d+", text)[0], "prints": prints,
        "right": right[1] if right else prints if "So should the bad one" in text else None,
        "limit": int(m[1]) if (m := re.search(r"in (\d+) MB", text)) else 0,
        "blocks": {m[1]: m[2] for m in re.finditer(r"```(\w+)\n(.*?)```", text, re.S)},
        "why": {m[1].lower(): m[2] for m in re.finditer(r"^(\w+): (cannot be written|left out)", text, re.M)},
    }
    return case


def main():
    args, languages, out = sys.argv[1:], LANGUAGES, None
    if "--table" in args:
        data = json.loads(Path(args[args.index("--table") + 1]).read_text())
        print(*table(data["cases"], data["versions"]), sep="\n")
        return
    if "--languages" in args: i = args.index("--languages"); languages = args[i + 1].split(","); del args[i:i + 2]
    if "--json" in args: i = args.index("--json"); out = args[i + 1]; del args[i:i + 2]
    missing = [l for l in languages if not shutil.which(TOOLS[l] or "")]
    if missing: print("not installed, left out:", ", ".join(missing))
    if "squid" in missing: sys.exit("squidc is not there, so nothing is said about Squid")
    languages = [l for l in languages if l not in missing]
    cases = [load(p) for p in sorted((HERE / "safety").glob("*.md")) if p.stem != "README" and (not args or p.stem in args)]
    if args and (unknown := set(args) - {c["name"] for c in cases}):
        sys.exit(f"Unknown cases: {sorted(unknown)}")
    jobs = [(c, l) for c in cases for l in languages if l in c["blocks"]]
    with cf.ThreadPoolExecutor(max_workers=4) as pool:
        for (c, l), r in zip(jobs, pool.map(lambda j: judge(j[1], j[0]["blocks"][j[1]], j[0]), jobs)):
            c.setdefault("results", {})[l] = r
    print(f"{'':28}" + "".join(f"{NAMES[l]:10}" for l in languages))
    broken = 0
    for c in cases:
        cells = [c.get("results", {}).get(l, (c["why"].get(l, "?").replace("cannot be written", "-").replace("left out", "."), ""))[0] for l in languages]
        broken += cells.count("BROKEN") + cells.count("?")
        print(f"{c['name']:28}" + "".join(f"{x:10}" for x in cells))
    if args or broken:
        for c in cases:
            for l in languages:
                r = c.get("results", {}).get(l)
                if r and (args or r[0] == "BROKEN"): print(f"\n{c['name']} {NAMES[l]}: {r[0]}\n  {r[1]}")
    if out:
        versions = {l: subprocess.run([TOOLS[l], "version" if l in ("squid", "zig") else "--version"], capture_output=True, text=True).stdout.splitlines()[0] for l in languages}
        flags = {"squid": "build", "rust": "--edition 2024 -Copt-level=3", "zig": "build-exe -OReleaseSafe",
                 "python": "-m py_compile then script", "blood": "build --release main.main", "c": "-O2 -Wall -pthread"}
        data = {"machine": platform.platform(), "date": datetime.date.today().isoformat(), "versions": versions,
                "flags": {l: flags[l] for l in languages},
                "cases": [{k: c[k] for k in ("name", "title", "cwe", "results", "why", "warnings") if k in c} for c in cases]}
        Path(out).parent.mkdir(parents=True, exist_ok=True)
        Path(out).write_text(json.dumps(data, indent=1) + "\n")
    # The others are as they are. Of Squid we say that nothing else goes on.
    news = [f"{c['name']}: {r[0]}, {r[1]}" for c in cases if (r := c.get("results", {}).get("squid")) and r[0] not in ("refused", "stops", "right", KNOWN.get(c["name"]))]
    if news: print("\nThis is new, and refutes what we say:", *news, sep="\n  ")
    sys.exit(broken > 0 or bool(news))


if __name__ == "__main__": main()
