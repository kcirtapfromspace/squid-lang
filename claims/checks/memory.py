"""The claim `memory`: a program that calls no C of its own cannot touch memory that is not its own.

Random programs of three makers (tests/fuzz.py, tests/flow.py, tests/shapes.py), each next to a model that copies every value. A program has to print
what its model prints and end as its model ends, under the sanitizers (`squidc run --sanitize`: addresses, undefined behaviour, leaks; with threads in
it also `--sanitize=thread`) and optimised (`squidc build`, where memory comes from the pool). Every second one also runs as `squidc run` runs it, and
every fourth one runs its tests: that is machine code of the compiler's own, where it makes any. Then the two suites that are not random programs:
tests/alias.py and tests/lengths.py.

The seeds are new on every run and stand in each line, so that a finding can be repeated:

    python3 claims/checks/memory.py                    the size for every change
    python3 claims/checks/memory.py --release          ten times as many programs
    python3 claims/checks/memory.py --seed N           the same programs again
    python3 claims/checks/memory.py shapes 123456      one program, which stays in tmp/memory/ next to what it should print

Only programs that run to their end count as cases: one that stops in a trap which the model foresees agrees with it, and has shown less.
Prints one line of JSON for each maker and for each finding."""
import concurrent.futures as cf, json, os, re, shutil, signal, subprocess, sys, tempfile, threading, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
if os.path.dirname(SQUIDC): SQUIDC = os.path.abspath(SQUIDC)
os.environ["SQUIDC"] = SQUIDC
sys.path.insert(0, str(ROOT / "tests"))
sys.setrecursionlimit(10_000)
import flow, fuzz, shapes

# How many programs of each maker for every change: what 200 of fuzz.py and 200 of flow.py cost in tests/all.py. A third of those of fuzz.py and
# half of those of flow.py end early in a trap, and those of shapes.py never do.
SIZE = {"shapes": 36, "fuzz": 16, "flow": 24}
# After so many findings the rest is not tried: the verdict is there, and a planted fault costs less time.
ENOUGH = 3
found, count = [], threading.Lock()
full = threading.Event()
# Whoever runs the check waits 900 seconds for it (claims.py). What is not tried by then is not counted, and too few cases are unclear.
LATEST = [time.monotonic() + 780]


def program(maker, seed):
    """The text, what it prints, the code that it ends with, and a word that its trap has to say; nothing if the model gives up."""
    if maker == "shapes":
        text, want = shapes.Gen(seed).program()
        return text, want, 0, ""
    if maker == "flow":
        g = flow.Gen(seed)
        try: text, want, code = g.program()
        except (flow.Slow, RecursionError): return None
        # An index that is not there, or a division by zero.
        return (text, want, code, g.trap) if len(want) < 200_000 else None
    g = fuzz.Gen(seed)
    text, *rest = g.program(seed % 3 + 1)
    fuzz.work.left = 300_000
    try: want, trap = g.model(*rest)
    except (fuzz.TooBig, RecursionError): return None
    # Every trap that fuzz.py foresees is an index that is not there.
    return (text, "".join(x + "\n" for x in want), 134 if trap else 0, "index") if sum(map(len, want)) < 1 << 20 else None


def ways(text, seed, name):
    """The ways to run it: what to call each, and the commands. The last one is the program; those before it make it."""
    out = [("run --sanitize", [[SQUIDC, "run", "--sanitize", name + ".sq"]])]
    if "task." in text: out.append(("run --sanitize=thread", [[SQUIDC, "run", "--sanitize=thread", name + ".sq"]]))
    out.append(("build", [[SQUIDC, "build", name + ".sq", "-o", name], ["./" + name]]))
    # As most people run a program. A compiler that makes machine code of its own does so here, and in the tests.
    if seed % 2 == 0: out.append(("run", [[SQUIDC, "run", name + ".sq"]]))
    if seed % 4 == 0: out.append(("test", [[SQUIDC, "test", name + ".sq"]]))
    return out


def trial(maker, seed, base, keep=False):
    """One program in every way. Gives the lines for what did not agree, and whether it ran to its end."""
    if full.is_set() or time.monotonic() > LATEST[0]: return [], None
    made = program(maker, seed)
    if made is None: return [], None
    text, want, code, word = made
    # All in one folder with one cache, so that the runtime is compiled once for each way and not for each program.
    folder, file = Path(base), f"{maker}{seed}"
    (folder / f"{file}.sq").write_text(text)
    (folder / f"{file}.txt").write_text(want)
    env = plain(folder)
    bad, late = [], False
    for name, commands in ways(text, seed, file):
        if late: break
        for cmd in commands:
            vague, left = False, LATEST[0] - time.monotonic()
            p, ended = run(cmd, folder, env, max(1, min(300, left)))
            out, err = p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")
            last, whole = cmd is commands[-1], out + err
            # What a sanitizer says counts however the command ends, and also if it never does.
            if finds(err): said = f"a sanitizer finds something: {err.strip()[:600]}"
            elif not ended:
                # Out of time is not a finding: this way was not tried, and the program is no case. What the ways before it found stays.
                # Only a built program that does not end is a finding; a command that also builds may have spent the five minutes on that.
                said, late, vague = ("it does not end within five minutes", False, not cmd[0].startswith("./")) if left >= 300 else ("", True, False)
            elif not last and p.returncode: said = f"it is not built: {err.strip()[-600:]}"
            elif not last: continue
            elif name == "test": said = "" if p.returncode == 0 else f"its tests fail: {whole.strip()[-600:]}"
            else:
                got, wanted = out.splitlines(), want.splitlines()
                at = next((i for i, (a, b) in enumerate(zip(got, wanted)) if a != b), min(len(got), len(wanted)))
                # Byte for byte, the last line end too. A trap that the model foresees says what it is.
                right = p.stdout == want.encode() and p.returncode == code and (code == 0 or "trap" in err and word in err)
                said = "" if right else f"line {at + 1} is {(got[at:at + 1] or ['missing'])[0][:120]!r} and not {(wanted[at:at + 1] or ['the end'])[0][:120]!r}; it ends with {p.returncode} and not {code}{' with a trap about: ' + word if code else ''}: {err.strip()[:600]}"
            break
        if said:
            # A program that was never built has shown nothing about memory: that is unclear. The compiler refused it, which is a fault of its maker
            # or of the compiler; or the C compiler refused what the compiler made of it, which is a fault of the compiler, since it took the first
            # program; or the C compiler is gone. Looked for in all that was said, before it is cut.
            refused = not finds(err) and (vague or re.search(rf"{file}\.sq:\d+:\d+: error: ", whole) is not None or TOOLS.search(whole) is not None)
            bad.append({"case": f"{maker} {seed}, squidc {name}", "outcome": "unclear" if refused else "broken", "said": f"{said} (again: python3 claims/checks/memory.py {maker} {seed})"})
    if any(x["outcome"] == "broken" for x in bad):
        with count:
            found.append(file)
            if len(found) >= ENOUGH: full.set()
    tidy(folder, file, keep)
    return bad, None if late else not bad and code == 0


def plain(base):
    """The environment of every command: nothing from outside tells a sanitizer to go on after a finding, or the C compiler to leave one out."""
    return {k: v for k, v in os.environ.items() if not k.endswith("SAN_OPTIONS") and k != "SQUID_CFLAGS"} | {"SQUID_CACHE": str(Path(base) / "cache")}


def run(cmd, folder, env, most):
    """What a command gave, and whether it ended by itself. One that takes too long is asked to end first, so that the compiler can end the C compilers
    that it started; then all of its group is ended, and what it said until then is kept."""
    # A program that the compiler said it built and that is not there ends with 127, as in a shell. A compiler that is not there is a tool that is missing.
    try: p = subprocess.Popen(cmd, cwd=folder, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, start_new_session=True)
    except OSError as wrong: return subprocess.CompletedProcess(cmd, 127, b"", (("" if cmd[0].startswith("./") else "the compiler is not there: ") + str(wrong)).encode()), True
    try:
        out, err = p.communicate(timeout=most)
        return subprocess.CompletedProcess(cmd, p.returncode, out, err), True
    except subprocess.TimeoutExpired: pass
    out = err = b""
    for sign, wait in ((signal.SIGTERM, 10), (signal.SIGKILL, 10)):
        try: os.killpg(p.pid, sign)
        except (ProcessLookupError, PermissionError): pass
        try:
            out, err = p.communicate(timeout=wait)
            break
        except subprocess.TimeoutExpired as t: out, err = t.stdout or out, t.stderr or err
    return subprocess.CompletedProcess(cmd, -1, out, err), False


# What a sanitizer says when it has found something, whatever the program ends with.
# A sanitizer that cannot start or cannot go on says so in a line of its own (`LAME`): that is a tool that is missing (`TOOLS`), and no finding.
FOUND = re.compile(r"(ERROR|WARNING): (Address|Thread|Leak|UndefinedBehavior)Sanitizer: |SUMMARY: \w+Sanitizer: |runtime error: ")
LAME = re.compile(r"FATAL: \w+Sanitizer|Sanitizer:? (CHECK failed|failed to |unexpected memory mapping)")


def finds(err):
    """Whether a sanitizer reports something about the program."""
    return any(FOUND.search(x) and not LAME.search(x) for x in err.splitlines())


def tidy(folder, file, keep):
    if keep: return
    # What the program was built into stays in the cache until the folder of the run goes: about two megabytes for each program.
    for f in (folder / f"{file}.sq", folder / f"{file}.txt", folder / file): f.unlink(missing_ok=True)


TOOLS = re.compile(r"cannot run the C compiler|the C compiler failed|the compiler is not there|" + LAME.pattern)
# The first program: it needs what the others need, and says in every way of running whether the machine can do it.
FIRST = 'import "std/json"\nimport "std/task"\n\nfn main() !io !alloc !thread {\n    let t = task.spawn(|| [1, 2])\n    print(json.encode(t.join()))\n}\n\ntest "ready" { assert(1 + 1 == 2) }\n'


def ready(base):
    """Nothing if the first program runs in every way. A tool that is missing makes the check unclear; a library that does not compile says nothing about memory."""
    (base / "ready.sq").write_text(FIRST)
    for name, commands in ways(FIRST, 0, "ready"):
        for cmd in commands:
            p, ended = run(cmd, base, plain(base), 300)
            out, err = p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")
            said = (out + err).strip()
            if finds(err): return {"case": f"the first program, squidc {name}", "outcome": "broken", "said": said[-300:]}
            # A program that was built and does not end is a finding. A command that also builds may only be slow.
            if not ended: return {"case": f"the first program, squidc {name}", "outcome": "broken" if cmd[0].startswith("./") else "unclear", "said": "five minutes for a program of nine lines"}
            if p.returncode == 0 and (cmd is not commands[-1] or name == "test" or out == "[1,2]\n"): continue
            # The compiler refuses the library: nothing was tried. A tool is missing: unclear. Anything else is the first program gone wrong, and a finding.
            if re.search(r"\.sq:\d+:\d+: error: ", said): return {"case": "the library compiles", "outcome": "broken", "said": f"squidc {name}: {said[-300:]}"}
            if TOOLS.search(said): return {"case": f"squidc {name} has its tools here", "outcome": "unclear", "said": said[-300:]}
            return {"case": f"the first program, squidc {name}", "outcome": "broken", "said": said[-300:]}
    tidy(base, "ready", False)


def suite(base, name, *args):
    """A suite of tests/ that is part of what we know: it holds or it does not. What it builds goes away with the folder of this run."""
    # After three findings the verdict is there.
    if full.is_set(): return None
    case = f"tests/{name} {' '.join(args)}".strip()
    p, ended = run([sys.executable, str(ROOT / "tests" / name), *args], ROOT, plain(base), max(60, LATEST[0] - time.monotonic()))
    if not ended: return {"case": case, "outcome": "unclear", "said": "it was not done in time"}
    said = (p.stdout + p.stderr).decode(errors="replace")
    if p.returncode == 0: return {"case": case, "outcome": "held", "count": 0}
    outcome = "unclear" if TOOLS.search(said) else "broken"
    if outcome == "broken": full.set()
    return {"case": case, "outcome": outcome, "said": said.strip()[-600:]}


def main():
    args = sys.argv[1:]
    times = 10 if "--release" in args or os.environ.get("SQUID_CLAIMS_SIZE") == "release" else 1
    seed = int(args[args.index("--seed") + 1]) if "--seed" in args else int.from_bytes(os.urandom(4), "big") % 1_000_000_000 + 1_000_000
    tmp = ROOT / "tmp/memory"
    if args and args[0] in SIZE:
        # One program again. It stays where it can be looked at.
        tmp.mkdir(parents=True, exist_ok=True)
        bad, ended = trial(args[0], int(args[1]), tmp, keep=True)
        for x in bad: print(json.dumps(x))
        if ended is None and not bad: sys.exit(f"{args[0]} {args[1]}: the model gives up on this one, so there is no program")
        print(f"{tmp / (args[0] + args[1])}.sq, with what it should print in .txt: {'agrees with its model' if not bad else 'does not agree'}{'' if ended or bad else ', and ends in the trap that it foresees'}", file=sys.stderr)
        sys.exit(bool(bad))
    if times > 1: LATEST[0] += 6300
    with tempfile.TemporaryDirectory(prefix="squid-memory-") as base: sys.exit(batch(Path(base), seed, times))


def batch(base, seed, times):
    wrong = ready(base)
    if wrong:
        print(json.dumps(wrong), flush=True)
        return 2 if wrong["outcome"] == "unclear" else 1
    worst = 0
    with cf.ThreadPoolExecutor(int(os.environ.get("SQUID_TEST_JOBS", 4))) as pool:
        # Start the deterministic suites alongside the first random programs so a finding there does not wait behind all 76 programs.
        others = [pool.submit(suite, base, "alias.py"), pool.submit(suite, base, "lengths.py", "20", str(seed))]
        # The makers take turns, so that a finding of one does not wait for all of another.
        jobs = sorted(((i / SIZE[m], m, seed + i) for m in SIZE for i in range(SIZE[m] * times)))
        futures = {pool.submit(trial, m, s, base): (m, s) for _, m, s in jobs}
        ended, traps, tried = dict.fromkeys(SIZE, 0), dict.fromkeys(SIZE, 0), dict.fromkeys(SIZE, 0)
        # As they end, so that a finding is said at once; and a program on which the check itself fails is unclear, and takes nothing from the others.
        for f in cf.as_completed(futures):
            m, s = futures[f]
            try: bad, end = f.result()
            except Exception as wrong: bad, end = [{"case": f"{m} {s}", "outcome": "unclear", "said": f"the check failed on it: {wrong!r}"[:300]}], None
            for x in bad:
                print(json.dumps(x), flush=True)
                worst = max(worst, 1)
            if end is not None: tried[m] += 1
            ended[m] += end is True
            traps[m] += end is False and not bad
        for m in SIZE:
            print(json.dumps({"case": f"{m}, {SIZE[m] * times} programs from seed {seed}", "outcome": "held", "count": ended[m], "seed": seed,
                              "said": f"{tried[m]} tried, {ended[m]} ran to their end and agree, {traps[m]} end in the trap that the model foresees"}), flush=True)
        for f in others:
            try: x = f.result()
            except Exception as wrong: x = {"case": "a suite of tests/", "outcome": "unclear", "said": f"the check failed on it: {wrong!r}"[:300]}
            if x is None: continue
            print(json.dumps(x), flush=True)
            worst = max(worst, x["outcome"] != "held")
    return worst


if __name__ == "__main__": main()
