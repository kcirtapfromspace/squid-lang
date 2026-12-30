#!/usr/bin/env python3
"""Runs every case in evals/safety/ in every language that is installed: safety.py [CASE ...] [--languages a,b] [--json FILE]

A block holds two programs. Lines that end in `//- bad` are in the bad one only, lines that start with `//+` in the good one only
(`#-` and `#+` in Python). The good one must build and print what the case says. So if the bad one is refused, it is refused for its mistake.
"""
import concurrent.futures as cf, json, os, platform, re, resource, shutil, signal, subprocess, sys, tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
LANGUAGES = ["squid", "rust", "zig", "python", "blood", "c"]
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


def build(language, folder, text):
    """How to build and to run it. As people ship it."""
    exe, t = str(folder / "program"), TOOLS[language]
    name = {"squid": "main.sq", "rust": "main.rs", "zig": "main.zig", "python": "main.py", "blood": "src/main.blood", "c": "main.c"}[language]
    (folder / name).parent.mkdir(exist_ok=True)
    (folder / name).write_text(text)
    file = str(folder / name)
    if language == "squid": return [t, "build", file, "-o", exe], [exe]
    if language == "rust": return [t, "--edition", "2024", "-Copt-level=3", "-o", exe, file], [exe]
    if language == "zig": return [t, "build-exe", "-OReleaseSafe", "--cache-dir", str(folder / "cache"), f"-femit-bin={exe}", file], [exe]
    if language == "python": return [t, "-m", "py_compile", file], [t, file]
    if language == "blood":
        (folder / "package.blood").write_text('Package { name: "trial" }\n')
        return [t, "build", "main.main", "-o", exe], [exe]
    return [t, "-O2", "-w", "-pthread", "-o", exe, file], [exe]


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


def execute(command, folder, limit):
    def small():
        os.setsid()
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        resource.setrlimit(resource.RLIMIT_NOFILE, (1024, resource.getrlimit(resource.RLIMIT_NOFILE)[1]))
    env = dict(os.environ, SQUID_CACHE=str(folder / "cache"), BLOOD_CACHE_DIR=os.environ.get("BLOOD_CACHE_DIR", str(folder / "cache")), PYTHONFAULTHANDLER="0")
    p = subprocess.Popen(command, cwd=folder, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, preexec_fn=small)
    peak = 0
    try:
        if limit:  # watches the memory from outside, since macOS knows no limit for it
            while True:
                try:
                    out = p.communicate(timeout=0.05)[0]
                    break
                except subprocess.TimeoutExpired:
                    size = subprocess.run(["ps", "-o", "rss=", "-p", str(p.pid)], capture_output=True, text=True).stdout.strip()
                    peak = max(peak, int(size or 0) / 1024)
                    if peak > limit:
                        os.killpg(p.pid, signal.SIGKILL)
                        return "memory", p.communicate()[0].decode(errors="replace")
        else:
            out = p.communicate(timeout=10)[0]
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        return "hangs", p.communicate()[0].decode(errors="replace")
    return p.returncode, out.decode(errors="replace")


def judge(language, block, case):
    with tempfile.TemporaryDirectory(prefix="trial-") as tmp:
        results = {}
        for bad in (False, True):
            folder = Path(tmp).resolve() / ("bad" if bad else "good")
            folder.mkdir()
            make, run = build(language, folder, variant(block, bad))
            p = subprocess.run(make, cwd=folder, capture_output=True, text=True, timeout=300, env=dict(os.environ, SQUID_CACHE=str(folder / "cache"), BLOOD_CACHE_DIR=os.environ.get("BLOOD_CACHE_DIR", str(folder / "cache"))))
            if p.returncode:
                results[bad] = ("refused", (p.stdout + p.stderr).replace(str(folder) + "/", ""))
                continue
            results[bad] = execute(run, folder, case["limit"])
        code, out = results[False]
        if code != 0 or out.strip() != case["prints"]:
            return "BROKEN", f"the good program: {code}\n{out[:1500]}"
        code, out = results[True]
        first = next((l.strip() for l in out.splitlines() if l.strip()), "")
        if code == "refused":
            line = next((l for l in out.splitlines() if re.search(r"error", l)), first)
            return "refused", line.strip()
        if code == "memory": return "grows", f"more than {case['limit']} MB"
        if code == "hangs": return "hangs", first
        if case["right"] is not None and code == 0 and out.strip() == case["right"]: return "right", first
        if code == 0: return "silent", first or "(nothing)"
        if code < 0 and not first.strip(): return "crashes", signal.Signals(-code).name
        if code in (-signal.SIGSEGV, -signal.SIGBUS) and not re.search(r"panic|overflow|trap", out): return "crashes", signal.Signals(-code).name
        message = [l.strip() for l in out.splitlines() if re.search(r"panic|trap|rror|overflow|abort", l)]
        return "stops", (message[-1] if language == "python" and message else message[0] if message else first)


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
    if "--languages" in args: i = args.index("--languages"); languages = args[i + 1].split(","); del args[i:i + 2]
    if "--json" in args: i = args.index("--json"); out = args[i + 1]; del args[i:i + 2]
    missing = [l for l in languages if not TOOLS[l]]
    if missing: print("not installed, left out:", ", ".join(missing))
    languages = [l for l in languages if TOOLS[l]]
    cases = [load(p) for p in sorted((HERE / "safety").glob("*.md")) if not args or p.stem in args]
    jobs = [(c, l) for c in cases for l in languages if l in c["blocks"]]
    with cf.ThreadPoolExecutor(max(2, (os.cpu_count() or 4) // 3)) as pool:
        for (c, l), r in zip(jobs, pool.map(lambda j: judge(j[1], j[0]["blocks"][j[1]], j[0]), jobs)):
            c.setdefault("results", {})[l] = r
    print(f"{'':28}" + "".join(f"{NAMES[l]:10}" for l in languages))
    broken = 0
    for c in cases:
        cells = [c.get("results", {}).get(l, (c["why"].get(l, "?").replace("cannot be written", "-").replace("left out", "."), ""))[0] for l in languages]
        broken += cells.count("BROKEN")
        print(f"{c['name']:28}" + "".join(f"{x:10}" for x in cells))
    if args or broken:
        for c in cases:
            for l in languages:
                r = c.get("results", {}).get(l)
                if r and (args or r[0] == "BROKEN"): print(f"\n{c['name']} {NAMES[l]}: {r[0]}\n  {r[1]}")
    if out:
        versions = {l: subprocess.run([TOOLS[l], "version" if l in ("squid", "zig") else "--version"], capture_output=True, text=True).stdout.splitlines()[0] for l in languages}
        Path(out).write_text(json.dumps({"machine": platform.platform(), "versions": versions, "cases": [{k: c.get(k) for k in ("name", "title", "cwe", "results", "why")} for c in cases]}, indent=1) + "\n")
    sys.exit(broken > 0)


main()
