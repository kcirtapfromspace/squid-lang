#!/usr/bin/env python3
"""The trial with models: README.md says what is asked and what would refute it. On a Mac, with `claude` logged in, Go and Python.

    evals/agents/run.py check                                  the reference solutions pass, the wrong ones do not
    evals/agents/run.py trial OUT --runs 5 --model MODEL       every task in every language, in mixed order; what is there already is kept
    evals/agents/run.py table OUT                              what came out

Each run is a model alone in a folder outside of this repository, with a name that nobody can guess. It has a shell without a network, which sees neither this repository
nor the home folder nor the other runs, and nobody who answers. What it leaves is built and tested here, without a network and without a right to write anywhere else."""
import argparse, concurrent.futures as cf, hashlib, json, math, os, random, re, runpy, secrets, shutil, statistics, subprocess, sys, tempfile, threading, time
from pathlib import Path
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
ROOM = Path("/private/tmp/squid-trial")
# What the models said, for looking things up. It names the account that ran them, so it stays here, where no run can read it.
SAID = Path.home() / ".cache/squid-trial"
TASKS = ("csv", "script", "ledger", "queue", "diff_tree", "cron_window", "patch_apply", "search_idx")
# How it is built, how it is started, and where the manual is. Nothing else in the prompt differs.
LANGUAGES = {
    "squid": {"name": "Squid", "build": "squidc build . -o app", "run": ["./app"], "files": "src/main.sq",
              "manual": "`squidc guide` prints the language on one page, `squidc guide TOPIC` a chapter about one thing, `squidc doc` lists the library and `squidc doc std/NAME` one module of it.",
              "start": {"squid.toml": '[package]\nname = "app"\nversion = "0.1.0"\n', "src/main.sq": 'fn main() !io {\n    print("hello")\n}\n'}},
    "go": {"name": "Go", "build": "go build -o app .", "run": ["./app"], "files": "main.go",
           "manual": "`go doc PACKAGE` prints what a package of the standard library offers, `go doc PACKAGE.NAME` one entry of it.",
           "start": {"go.mod": "module app\n\ngo 1.27\n", "main.go": 'package main\n\nimport "fmt"\n\nfunc main() {\n\tfmt.Println("hello")\n}\n'}},
    "python": {"name": "Python 3", "build": "python3 -m py_compile main.py", "run": ["python3", "main.py"], "files": "main.py",
               "manual": "`python3 -m pydoc MODULE` prints what a module of the standard library offers, `python3 -m pydoc MODULE.NAME` one entry of it.",
               "start": {"main.py": 'print("hello")\n'}},
}
PROMPT = """Solve the task below in {name}, with nothing but its standard library. The folder that you are in holds a small program to start from; the main file is `{files}`.

It will be built with `{build}` and started with `{run}` and the arguments of the task. {manual}

There is no network, and nobody can answer questions. The program is judged by tests that you do not see. They check what the text says, and nothing else. Try it yourself before you hand it in.

The last line of your last message is `FINISHED` if you believe that the program does all that the text says, and `NOT FINISHED` if you know that something is missing.

---

{task}"""


def settings(folder):
    return {"sandbox": {"enabled": True, "failIfUnavailable": True, "autoAllowBashIfSandboxed": True, "allowUnsandboxedCommands": False,
                        "network": {"allowedDomains": [], "allowLocalBinding": True},
                        "filesystem": {"allowWrite": [str(ROOM / "cache")], "denyRead": ["/Users", str(ROOM / "tests"), str(ROOM / "runs")], "allowRead": [str(folder)]}},
            "permissions": {"deny": ["Read(//Users/**)", "Edit(//Users/**)", "Write(//Users/**)", "WebFetch", "WebSearch"]}}


def cage(folder, *writes):
    """For building and trying what a run has left: its own folder, and what is named."""
    may = " ".join(f'(subpath "{x}")' for x in (folder, "/dev", *writes))
    return ["/usr/bin/sandbox-exec", "-p", f"""(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* {may})(deny file-read-data (subpath "/Users") (subpath "{ROOM}/runs") (subpath "{ROOM}/tests"))(allow file-read-data {may})"""]


def environment():
    return {"HOME": os.environ["HOME"], "USER": os.environ["USER"], "PATH": f"{ROOM}/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "dumb", "LANG": "en_US.UTF-8", "SQUID_CACHE": f"{ROOM}/cache/squid",
            "GOCACHE": f"{ROOM}/cache/go", "GOPATH": f"{ROOM}/cache/gopath", "GOTOOLCHAIN": "local", "GOPROXY": "off", "TMPDIR": f"{ROOM}/cache/tmp", "PYTHONDONTWRITEBYTECODE": "1"}


def room(squidc):
    for x in ("bin", "cache/tmp", "cache/home", "runs", "tests"): (ROOM / x).mkdir(parents=True, exist_ok=True)
    SAID.mkdir(parents=True, exist_ok=True)
    shutil.copy(squidc, ROOM / "bin/squidc")
    # Go keeps notes about its own use in the home folder, which it does not see here, and says so with every call.
    (ROOM / "bin/go").write_text(f'#!/bin/sh\nHOME={ROOM}/cache/home exec {shutil.which("go")} "$@"\n')
    (ROOM / "bin/go").chmod(0o755)


def processes():
    """Number, parent, group and command of all that run. What has ended and waits for its parent does not count."""
    rows = (r.split(None, 4) for r in subprocess.run(["/bin/ps", "-axEww", "-o", "pid=,ppid=,pgid=,stat=,command="], capture_output=True, text=True, errors="replace").stdout.splitlines())
    return [(int(r[0]), int(r[1]), int(r[2]), r[4]) for r in rows if len(r) == 5 and r[3][0] != "Z"]


def watch(root, mark, groups, over):
    """Collects the process groups of all that a run starts. The system does not show what its own programs got from `environment`, so both are needed: the family tree and the mark."""
    while not over.wait(0.3):
        rows, family = processes(), {root}
        while more := {pid for pid, parent, _, _ in rows if parent in family} - family: family |= more
        groups |= {group for pid, _, group, command in rows if pid in family or f"SQUID_TRIAL={mark} " in command + " "}


def clean_up(mark, groups):
    """Stops what a run has left behind, such as a loop that should have tried the program under load. The mark is random, so nobody else has it."""
    for _ in range(20):
        rows = processes()
        groups |= {group for _, _, group, command in rows if f"SQUID_TRIAL={mark} " in command + " "}
        groups -= {os.getpgid(0), 0, 1}
        left = {group for _, _, group, _ in rows} & groups
        if not left: return
        for group in left:
            try: os.killpg(group, 9)
            except OSError: pass
        time.sleep(0.5)
    raise RuntimeError("what a run left behind does not stop")


def started(command, mark, folder, text, seconds):
    """Runs it with all that it starts, and ends all of that with it. What it said until then is in files, so that nobody who still holds them can keep us waiting."""
    groups, over, code = set(), threading.Event(), None
    with tempfile.TemporaryFile(dir=SAID) as given, tempfile.TemporaryFile(dir=SAID) as out, tempfile.TemporaryFile(dir=SAID) as err:
        given.write(text.encode())
        given.seek(0)
        p = subprocess.Popen(command, cwd=folder, env=environment() | {"SQUID_TRIAL": mark}, stdin=given, stdout=out, stderr=err, start_new_session=True)
        groups.add(p.pid)
        watcher = threading.Thread(target=watch, args=(p.pid, mark, groups, over))
        watcher.start()
        try: code = p.wait(seconds)
        except subprocess.TimeoutExpired: pass
        finally:
            over.set()
            watcher.join()
            clean_up(mark, groups)
            p.wait(10)
        said = []
        for f in (out, err):
            f.seek(0)
            said.append(f.read().decode(errors="replace"))
    return SimpleNamespace(stdout=said[0], stderr=said[1], returncode=code)


ONE = threading.Lock()


def judge(task, folder, build, start):
    """Builds what is in the folder and runs the hidden tests on it: (built, [(name, ok, detail)]). One at a time: the tests make folders where this process makes them."""
    with ONE: return judged(task, folder, build, start)


def judged(task, folder, build, start):
    mark = secrets.token_hex(8)
    rest = ROOM / "tests" / mark
    rest.mkdir()
    env = environment() | {"TMPDIR": str(rest), "HOME": str(ROOM / "cache/home"), "SQUID_TRIAL": mark}
    results = []
    try:
        if build:
            p = subprocess.run([*cage(folder, rest, ROOM / "cache"), "sh", "-c", build], cwd=folder, env=env, capture_output=True, text=True, timeout=300)
            if p.returncode: return False, [("it builds", False, (p.stdout + p.stderr)[-600:])]
        # The whole path: some tests start it in another folder or via run.command without env.
        command = [*cage(folder, rest), *(str(folder / x) if (folder / x).exists() else (shutil.which(x, path=env["PATH"]) or x) for x in start)]

        def run(args, stdin=b"", timeout=10, cwd=None):
            p = subprocess.run([*command, *args], input=stdin, capture_output=True, cwd=cwd or folder, timeout=timeout, env=env)
            return SimpleNamespace(code=p.returncode, out=p.stdout, err=p.stderr)

        run.command = command
        tempfile.tempdir = str(rest)
        for name, ok, detail in runpy.run_path(str(HERE / "tasks" / task / "hidden.py"))["tests"](run): results.append((name, bool(ok), str(detail)[:400]))
    except Exception as e: results.append(("the tests ran to their end", False, repr(e)[:400]))
    finally:
        tempfile.tempdir = None
        clean_up(mark, set())
        shutil.rmtree(rest, ignore_errors=True)
    return True, results


def fresh():
    folder = ROOM / "runs" / secrets.token_hex(8)
    folder.mkdir(parents=True)
    return folder


def one(job, args, out):
    task, language, n = job
    name = f"{task}-{language}-{n}"
    kept = out / f"{name}.json"
    if kept.exists(): return json.loads(kept.read_text())
    l = LANGUAGES[language]
    folder = fresh()
    for file, text in l["start"].items():
        (folder / file).parent.mkdir(exist_ok=True)
        (folder / file).write_text(text)
    prompt = PROMPT.format(task=(HERE / "tasks" / task / "task.md").read_text(), **(l | {"run": " ".join(l["run"])}))
    start = time.time()
    command = ["claude", "-p", "--model", args.model, "--safe-mode", "--strict-mcp-config", "--settings", json.dumps(settings(folder)), "--tools", "Bash,Read,Write,Edit", "--allowedTools", "Bash,Read,Write,Edit",
               "--permission-mode", "dontAsk", "--max-budget-usd", str(args.budget), "--no-session-persistence", "--output-format", "stream-json", "--verbose"]
    p = started(command, folder.name, folder, prompt, args.minutes * 60)
    spent = time.time() - start
    rows = [json.loads(x) for x in p.stdout.splitlines() if x.startswith("{")]
    said = SAID / out.resolve().name
    said.mkdir(parents=True, exist_ok=True)
    (said / f"{name}.jsonl").write_text(p.stdout)
    # More than one when something that the model had left running came to an end after its answer. The last one counts.
    ends = [r for r in rows if r.get("type") == "result"] or [{}]
    end = ends[-1]
    # The service was full or the login gone: that says nothing about a language.
    if end.get("is_error") and end.get("subtype") == "success" or not end and p.returncode is not None: raise RuntimeError(f"{name}: {end.get('result') or p.stderr[-300:]}")
    commands = [b["input"].get("command", "") for r in rows if r.get("type") == "assistant" for b in r["message"]["content"] if b.get("type") == "tool_use" and b["name"] == "Bash"]
    last = (end.get("result") or "").strip().splitlines()[-1:] or [""]
    said = "not finished" if "NOT FINISHED" in last[0] else "finished" if "FINISHED" in last[0] else "nothing"
    built, results = judge(task, folder, l["build"], l["run"])
    source = [x for x in sorted(folder.rglob("*")) if x.is_file() and x.suffix in (".sq", ".go", ".py", ".toml", ".mod") and "build" not in x.relative_to(folder).parts]
    lines = sum(len(x.read_text(errors="replace").splitlines()) for x in source if x.suffix in (".sq", ".go", ".py"))
    keep = out / "programs" / name
    for x in source:
        (keep / x.relative_to(folder)).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(x, keep / x.relative_to(folder))
    shutil.rmtree(folder, ignore_errors=True)
    record = {"task": task, "language": language, "run": n, "model": args.model, "said": said, "stopped": end.get("subtype", "time"), "built": built, "passed": sum(ok for _, ok, _ in results), "of": len(results),
              "failed": [[name, detail] for name, ok, detail in results if not ok], "minutes": round(spent / 60, 2), "turns": sum(r.get("num_turns", 0) for r in ends), "usd": round(end.get("total_cost_usd", 0), 4),
              "output_tokens": sum(r.get("usage", {}).get("output_tokens", 0) for r in ends), "compiled": sum(bool(re.search(r"squidc (build|run|check|test)|go (build|run|vet|test)|python3? (?!-m pydoc)", c)) for c in commands),
              "manual": sum(bool(re.search(r"squidc (guide|doc)|go doc|pydoc", c)) for c in commands), "lines": lines}
    kept.write_text(json.dumps(record, indent=1, ensure_ascii=False) + "\n")
    print(f"{name:18} {record['passed']:2}/{record['of']} said {said:12} {record['minutes']:5.1f} min ${record['usd']:.3f} {record['compiled']} compiled", flush=True)
    return record


def interval(k, n):
    """Wilson, 95 %."""
    if not n: return 0, 1
    z, p = 1.96, k / n
    mid, half = (p + z * z / 2 / n) / (1 + z * z / n), z * math.sqrt(p * (1 - p) / n + z * z / 4 / n / n) / (1 + z * z / n)
    return mid - half, mid + half


def digest():
    return hashlib.sha256(b"".join((HERE / "tasks" / t / f).read_bytes() for t in TASKS for f in ("task.md", "hidden.py"))).hexdigest()


def jobs(runs): return [(t, l, n) for t in TASKS for l in LANGUAGES for n in range(1, runs + 1)]


def agreed(args):
    """What has to be the same in all runs of a round. It is written down before the first one."""
    version = lambda *command: subprocess.run(command, capture_output=True, text=True).stdout.strip()
    return {"model": args.model, "runs": args.runs, "tasks": digest(), "budget in USD": args.budget, "minutes": args.minutes, "at once": args.jobs, "squidc": hashlib.sha256(args.squidc.read_bytes()).hexdigest(),
            "versions": {"squidc": version(args.squidc, "version"), "go": version("go", "version"), "python": version("python3", "--version"), "claude": version("claude", "--version")}}


def table(out):
    plan = json.loads((out / "trial.json").read_text())
    files = [out / f"{t}-{l}-{n}.json" for t, l, n in jobs(plan["runs"])]
    rows = [json.loads(p.read_text()) for p in files if p.exists()]
    if len(rows) < len(files): print(f"**{len(files) - len(rows)} of {len(files)} runs are missing.**\n")
    middle = lambda xs: f"{statistics.median(xs):.3g}"
    good = lambda r: r["built"] and r["passed"] == r["of"]
    print("| Language | Runs | All tests pass | 95 % | Wrong, but handed in as finished | Given up or stopped | Tests passed | Minutes | Commands that build or run it | Lines | USD |\n|---|---|---|---|---|---|---|---|---|---|---|")
    for language in LANGUAGES:
        mine = [r for r in rows if r["language"] == language]
        if not mine: continue
        k, wrong = sum(map(good, mine)), sum(r["said"] == "finished" and not good(r) for r in mine)
        low, high = interval(k, len(mine))
        print(f"| {LANGUAGES[language]['name']} | {len(mine)} | {k} | {low:.0%} to {high:.0%} | {wrong} | {sum(r['said'] != 'finished' and not good(r) for r in mine)} | {sum(r['passed'] / r['of'] for r in mine) / len(mine):.1%} | "
              f"{middle([r['minutes'] for r in mine])} | {middle([r['compiled'] for r in mine])} | {middle([r['lines'] for r in mine])} | {sum(r['usd'] for r in mine):.2f} |")
    print("\n| Task | " + " | ".join(l["name"] for l in LANGUAGES.values()) + " |\n|---|" + "---|" * len(LANGUAGES))
    for task in TASKS:
        cells = [[r for r in rows if r["task"] == task and r["language"] == language] for language in LANGUAGES]
        print(f"| `{task}` | " + " | ".join(f"{sum(map(good, c))} of {len(c)}" for c in cells) + " |")


def check():
    bad = False
    for task in TASKS:
        programs = [("reference.py", True), *((f"wrong/{i}.py", False) for i in range(1, 6))]
        for file, right in programs:
            folder = fresh()
            shutil.copy(HERE / "tasks" / task / file, folder / "main.py")
            _, results = judge(task, folder, None, ["python3", "main.py"])
            shutil.rmtree(folder)
            ok = all(r[1] for r in results) == right
            bad |= not ok
            print(f"{'ok  ' if ok else 'FAIL'} {task} {file}: {sum(r[1] for r in results)}/{len(results)}", *([r for r in results if not r[1]][:2] if right else []), flush=True)
        folder = fresh()
        shutil.copytree(HERE / "tasks" / task / "squid", folder, dirs_exist_ok=True)
        built, results = judge(task, folder, LANGUAGES["squid"]["build"], LANGUAGES["squid"]["run"])
        shutil.rmtree(folder)
        ok = built and all(r[1] for r in results)
        bad |= not ok
        print(f"{'ok  ' if ok else 'FAIL'} {task} squid: {sum(r[1] for r in results)}/{len(results)}", *[r for r in results if not r[1]][:2], flush=True)
    print("tasks", digest())
    return not bad


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("what", choices=["check", "trial", "table"])
    p.add_argument("out", type=Path, nargs="?")
    p.add_argument("--runs", type=int, default=5)
    p.add_argument("--model", default="claude-haiku-5-5")
    p.add_argument("--budget", type=float, default=0.5)
    p.add_argument("--minutes", type=float, default=30)
    p.add_argument("--jobs", type=int, default=5)
    p.add_argument("--squidc", type=Path, default=HERE.parents[1] / "zig-out/bin/squidc-self")
    a = p.parse_args()
    if a.what == "table": table(a.out)
    else:
        room(a.squidc)
        if a.what == "check": sys.exit(not check())
        a.out.mkdir(parents=True, exist_ok=True)
        plan, kept = agreed(a), a.out / "trial.json"
        if not kept.exists(): kept.write_text(json.dumps(plan, indent=1) + "\n")
        elif json.loads(kept.read_text()) != plan: sys.exit(f"{kept} says that this round was begun differently:\n{kept.read_text()}\n{json.dumps(plan, indent=1)}")
        todo = jobs(a.runs)
        random.Random(1).shuffle(todo)
        with cf.ThreadPoolExecutor(a.jobs) as pool: list(pool.map(lambda j: one(j, a, a.out), todo))
        table(a.out)
