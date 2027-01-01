#!/usr/bin/env python3
"""The C that reads what strangers send, tried with inputs that a fuzzer picks by the code they reach.

    cfuzz.py [NAME...]              replays the saved inputs, on any machine: tests/cfuzz/corpus and tests/cfuzz/found
    cfuzz.py SECONDS [NAME...]      then lets libFuzzer look for new ones, for so long with each harness
        --keep                      puts what was worth keeping into tests/cfuzz/corpus, as few inputs as reach the same code
        --lines                     says how many lines of the C file that a harness aims at its inputs reach (needs llvm-cov)
        --go-on                     goes on after a finding, with the time that is left, and says at the end what was found
        --must                      a harness that is left out, because a tool or a library is missing, counts as failed
        --at-once N                 so many harnesses side by side (1)

A harness is a Squid program in tests/cfuzz and driver.c, compiled together as `squidc build --sanitize` would compile the
program: the runtime is in it as it is in every program, with the address and undefined-behaviour sanitizers.

    http        a server of std/http, and a stranger who sends the input          http.c
    http_client a request of std/http, and a server that answers with the input   http.c, behind libcurl
    h2          as http, after the first words of HTTP/2                          _h2.c (and std/_h2.sq, std/_hpack.sq)
    ws          as http, after the request for a WebSocket                        ws.c (and std/ws.sq)
    ws_client   a client of std/ws, and a server that answers with the input      ws.c
    postgres    std/postgres, and a server that answers with the input            postgres.c, behind libpq
    sql         std/postgres is given the input as the text of a statement        postgres.c, what looks through that text
    json        std/json reads the input as a tree and as four types              json.c
    net         a connection of std/net reads the input as lines and as bytes     net.c
    gzip        std/gzip unpacks the input                                        gzip.c, before zlib

Each search runs on one processor of its own (on a shared machine a server and its client are otherwise moved about, at a third
of the speed), and stops at the first failure unless `--go-on` is given.

An input that makes a harness fail is kept in tmp/cfuzz/NAME. After the repair it belongs into tests/cfuzz/found/NAME.txt, with a
line that says what it showed; from then on every run replays it."""
import ast, concurrent.futures, hashlib, os, pathlib, platform, re, shutil, subprocess, sys, threading, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
HERE = ROOT / "tests" / "cfuzz"
RUNTIME = ROOT / "compiler" / "lib" / "runtime"
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
# A bare name is looked for as the shell would, so that what is run is also what is compared with what was built before.
if os.sep not in SQUIDC and not shutil.which(SQUIDC): raise SystemExit(f"cfuzz: there is no `{SQUIDC}` on PATH")
SQUIDC = str(pathlib.Path(SQUIDC if os.sep in SQUIDC else shutil.which(SQUIDC)).resolve())
# Clang where there is one: the search and the count of lines are its own. A replay is content with the system's compiler.
CC = os.environ.get("SQUID_CC") or os.environ.get("CC") or ("clang" if shutil.which("clang") else "cc")
if not shutil.which(CC): raise SystemExit(f"cfuzz: there is no C compiler `{CC}`; SQUID_CC names another one")
WORK = pathlib.Path(os.environ.get("CFUZZ_WORK", ROOT / "tmp" / "cfuzz")).resolve()
SLOW = float(os.environ.get("SQUID_SLOW", "1"))
sys.path.insert(0, str(HERE))
import seeds

# name: the program, what driver.c says first (CFUZZ_SPEAKS), the files of the runtime that it aims at, the longest input that libFuzzer makes.
# The seeds that are longer (a head of 64 KiB, a message of 64 KiB) are replayed whole; a search among inputs of that size does a tenth of the work in the same time.
HARNESSES = {
    "http": ("server", "", ["http.c"], 8192),
    "http_client": ("http_client", "", ["http.c"], 8192),
    "h2": ("server", "h2", ["_h2.c", "http.c"], 20000),
    "ws": ("server", "ws", ["ws.c"], 8192),
    "ws_client": ("ws_client", "", ["ws.c"], 8192),
    "postgres": ("postgres", "", ["postgres.c"], 8192),
    "sql": ("sql", "", ["postgres.c"], 2048),
    "json": ("json", "", ["json.c"], 4096),
    "net": ("net", "", ["net.c"], 8192),
    "gzip": ("gzip", "", ["gzip.c"], 4096),
}
# As `compile` in compiler/main.zig has them for `--sanitize`.
FLAGS = ["-std=gnu17", "-O1", "-fno-strict-aliasing", "-fno-finite-loops", "-ffp-contract=off", "-w", "-pthread", "-fno-omit-frame-pointer", "-DSQ_DEV",
         "-fno-optimize-sibling-calls", "-g1", "-DSQ_LEAKS", "-DSQ_UNCONFINED"]
# These two only where the compiler knows them, which squidc finds out in the same way.
WANTED = ["-Xclang", "-fno-split-cold-code"] if sys.platform == "darwin" else ["-fstack-clash-protection"]
if subprocess.run([CC, *WANTED, "-E", "-x", "c", os.devnull], capture_output=True).returncode == 0: FLAGS += WANTED
SANITIZE = ["-fsanitize=address,undefined", "-fno-sanitize-recover=all"]


BUILDING, BUILDS = threading.Lock(), {}
# Each search gets a processor to itself, where the system can do that (Linux). The two ends of a connection then take turns without
# waiting for another processor to wake up, which makes a harness with a server three times as fast, and side by side they do not disturb each other.
PROCESSORS = sorted(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else []


class Processor:
    """What goes before a command to bind it to a processor of its own (`taskset`), or nothing."""
    def __enter__(self):
        with BUILDING: self.mine = PROCESSORS.pop() if PROCESSORS and shutil.which("taskset") else None
        return ["taskset", "-c", str(self.mine)] if self.mine is not None else []

    def __exit__(self, *_):
        with BUILDING:
            if self.mine is not None: PROCESSORS.append(self.mine)


# A replay may run beside every other suite, on a machine that is slow today. It waits longer before it calls something stuck.
PATIENT = {k: os.environ.get(k, v) for k, v in {"CFUZZ_PATIENCE": str(10 * SLOW), "CFUZZ_SECONDS": str(60 * SLOW), "CFUZZ_SILENCE": str(int(100 * SLOW))}.items()}


class LeftOut(Exception): pass


# What a program under test prints may hold any bytes: a notice of the false database is the input's own.
def said(args, **more): return subprocess.run(args, capture_output=True, text=True, errors="replace", **more)


def fuzzer_library():
    """libFuzzer without a `main` of its own, or why there is none."""
    there = said([CC, "--print-runtime-dir"])
    if there.returncode: raise LeftOut(f"`{CC}` is not Clang, and libFuzzer comes with Clang")
    where = pathlib.Path(there.stdout.strip())
    # One folder for each kind of machine (the file has no kind in its name), or one folder for all of them (it has).
    names = {"arm64": ["aarch64", "arm64"], "aarch64": ["aarch64", "arm64"], "x86_64": ["x86_64"], "AMD64": ["x86_64"]}.get(platform.machine(), [platform.machine()])
    found = sorted(where.glob("libclang_rt.fuzzer_no_main.a"))
    found += [f for d in (where, *where.parent.glob("*")) for f in sorted(d.glob("libclang_rt.fuzzer_no_main*.a")) if any(n in f.name for n in names)]
    if not found: raise LeftOut(f"`{CC}` has no libFuzzer (Apple's Clang comes without it; on Linux it is in libclang-rt-dev)")
    return str(found[0])


def tool(name):
    """llvm-cov and llvm-profdata, which Ubuntu names with a number and Xcode keeps in its own folder."""
    version = re.search(r"version (\d+)", said([CC, "--version"]).stdout)
    # Those of the compiler's own version first: an older llvm-profdata does not read what a newer Clang writes.
    for x in [f"{name}-{version.group(1)}" if version else name, name]:
        if shutil.which(x): return [x]
    if sys.platform == "darwin" and said(["xcrun", "-f", name]).returncode == 0: return ["xcrun", name]
    raise LeftOut(f"{name} is not there")


def within(f):
    """A file of the runtime as it stands in the C of a program: what follows its first lines."""
    return f.read_text().split('#include "squid.h"\n', 1)[-1]


def newer(out, *sources):
    # A source that is gone has to be missed by the build, and not passed over here. A file that is gone from a folder has changed the folder.
    if not out.exists() or not all(s.exists() for s in sources): return False
    at = out.stat().st_mtime
    return all(p.stat().st_mtime <= at for s in sources for p in ([s] if s.is_file() else [s, *s.rglob("*")]))


def build(program, kind):
    """`kind`: replay (the files that are named), fuzz (libFuzzer chooses), lines (a replay that counts the lines it reaches)."""
    # Two harnesses with the same program (http, h2 and ws have one server) must not build it at the same time; different programs may.
    with BUILDING: mine = BUILDS.setdefault(program, threading.Lock())
    with mine: return build_alone(program, kind)


def emitted(program):
    """The C of a harness as squidc writes it, in WORK, and the libraries that it wants."""
    c = WORK / f"{program}.c"
    r = said([SQUIDC, "build", str(HERE / f"{program}.sq"), "--emit-c", "-o", str(c)])
    if r.returncode: raise SystemExit(f"cfuzz: {program}.sq does not compile\n{r.stdout}{r.stderr}")
    text = c.read_text()
    # The compiler carries the runtime inside. One that was built before the runtime changed would have us test what is no longer there.
    for f in {f for p, _, files, _ in HARNESSES.values() if p == program for f in files}:
        if within(RUNTIME / f) not in text: raise SystemExit(f"cfuzz: {SQUIDC} was built before compiler/lib/runtime/{f} changed: `zig build`")
    if (RUNTIME / "squid.h").read_text() not in text: raise SystemExit(f"cfuzz: {SQUIDC} was built before compiler/lib/runtime/squid.h changed: `zig build`")
    # So for the files that the harness does not aim at and the program has all the same (a server reads with net.c). Whether one is in
    # the program at all, its long lines say: half of a sample of them are there only if the file is, as it is now or as it was.
    for f in sorted(RUNTIME.glob("*.c")):
        part = within(f)
        if part in text: continue
        long = [line for line in dict.fromkeys(part.splitlines()) if len(line.strip()) >= 40]
        sample = long[::max(len(long) // 40, 1)]
        if sample and 2 * sum(1 for line in sample if line in text) >= len(sample): raise SystemExit(f"cfuzz: {SQUIDC} was built before compiler/lib/runtime/{f.name} changed: `zig build`")
    return text, sorted({lib for f in RUNTIME.glob("*.c") if within(f) in text for lib in re.findall(r"\A// link: (.*)", f.read_text())[:1] for lib in lib.split()})


def build_alone(program, kind):
    WORK.mkdir(parents=True, exist_ok=True)
    c, out = WORK / f"{program}.c", WORK / f"{program}-{kind}"
    sources = [HERE / f"{program}.sq", HERE / "driver.c", ROOT / "compiler" / "lib", pathlib.Path(SQUIDC), pathlib.Path(__file__)]
    # What was built is kept, for as long as nothing that went into it is newer, and the same two compilers are asked for.
    how, made = f"{SQUIDC}\n{shutil.which(CC)}\n", WORK / f"{program}-{kind}.how"
    if newer(out, *sources) and made.exists() and made.read_text() == how: return out
    text, libs = emitted(program)
    one = re.findall(r"^SQ_DEF SQ_MINE void (f\d+_one)\(SqVec \* \w+, int64_t \w+\) \{$", text, re.M)
    # The server is spoken to, and has none. Every other program without it would be driven and never run.
    if len(one) != (program != "server"): raise SystemExit(f"cfuzz: the C of {program}.sq has {len(one)} functions `one`, as this looks for them")
    both = WORK / f"{program}-{kind}.c"
    # A trap ends a program with `_exit`. driver.c makes of it an end that libFuzzer sees, and that writes down the lines reached.
    both.write_text(f'#define _exit cfuzz_exit\n#include "{c}"\n' + (f"#define CFUZZ_ONE {one[0]}\n" if one else "") + f'#include "{HERE / "driver.c"}"\n')
    link = ["-lm"]
    for lib in libs:
        if lib == "pq":
            where = said(["pg_config", "--libdir"]).stdout.strip() if shutil.which("pg_config") else ""
            for d in [where, "/opt/homebrew/opt/libpq/lib", "/usr/local/opt/libpq/lib"]:
                if d and pathlib.Path(d).is_dir():
                    link += [f"-L{d}"] + ([] if sys.platform == "darwin" else [f"-Wl,-rpath,{d}"])
                    break
        link.append(f"-l{lib}")
    args = [CC, *FLAGS, *SANITIZE]
    if kind == "lines": args += ["-DCFUZZ_LINES", "-fprofile-instr-generate", "-fcoverage-mapping"]
    if kind == "fuzz":
        args += ["-DCFUZZ_LIBFUZZER", "-fsanitize=fuzzer-no-link"]
        link += [fuzzer_library(), "-lstdc++"]
    r = said([*args, str(both), "-o", str(out), *link])
    if r.returncode:
        # Left out is only what lacks a library: its header is not found, or the linker does not find it. Every other error is ours.
        for lib in libs:
            header = {"pq": "libpq-fe.h", "curl": "curl/curl.h", "z": "zlib.h", "ssl": "openssl/ssl.h", "crypto": "openssl/", "sqlite3": "sqlite3.h"}.get(lib, f"{lib}.h")
            if re.search(rf"fatal error: '{re.escape(header)}[^']*' file not found|fatal error: {re.escape(header)}\S*: No such file or directory|library not found for -l{lib}\b|library '{lib}' not found|cannot find -l{lib}\b|unable to find library -l{lib}\b", r.stderr):
                raise LeftOut(f"lib{lib} is not there")
        raise SystemExit(f"cfuzz: {both} does not compile\n{r.stderr[-4000:]}")
    made.write_text(how)
    return out


def saved(folder, name):
    """The inputs of a file in tests/cfuzz: on each line one, as Python writes bytes. `#` begins a line about the next one."""
    path = HERE / folder / f"{name}.txt"
    if not path.exists(): return []
    return [ast.literal_eval(line) for line in path.read_text().splitlines() if line.startswith("b")]


def lay_out(folder, inputs):
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    for data in inputs: (folder / hashlib.sha1(data).hexdigest()).write_bytes(data)
    return folder


def environment(name):
    env = dict(os.environ, CFUZZ_SPEAKS=HARNESSES[name][1], UBSAN_OPTIONS="print_stacktrace=1")
    # The clients of the harnesses speak to a server of their own process. A proxy of this machine, or an address that libpq is
    # told of in passing, would have them speak to somebody else, fail, and pass for it.
    for k in list(env):
        if k.lower() in ("http_proxy", "https_proxy", "all_proxy") or k.startswith("PG"): del env[k]
    env["NO_PROXY"] = env["no_proxy"] = "127.0.0.1,localhost"
    # Leaks are counted by the runtime itself (SQ_LEAKS), as in every build with `--sanitize`. The other kind of look would stop
    # the server's threads after each input.
    env.setdefault("ASAN_OPTIONS", "detect_leaks=0" if sys.platform != "darwin" else "")
    return env


def replay(name):
    """Every saved input once. Gives how many and the folders they are in, or raises with what went wrong."""
    program = HARNESSES[name][0]
    exe = build(program, "replay")
    inputs, seen = {"seeds": seeds.SEEDS[name](), "corpus": saved("corpus", name), "found": saved("found", name)}, set()
    for k, v in inputs.items():
        inputs[k] = [data for data in dict.fromkeys(v) if data not in seen]
        seen.update(inputs[k])
    shutil.rmtree(WORK / name / "replay", ignore_errors=True)
    folders = [lay_out(WORK / name / "replay" / k, v) for k, v in inputs.items() if v]
    # Last, what a stranger says who then neither goes on nor hangs up, and one who does not read the answers either. Only here: a
    # search would spend a second on each.
    more = 0
    for manner, all in (("quiet", seeds.QUIET), ("deaf", seeds.DEAF)):
        inputs = list(dict.fromkeys(all[name]())) if name in all else []
        if inputs: folders += [f"--{manner}", lay_out(WORK / name / "replay" / manner, inputs)]
        more += len(inputs)
    r = said([str(exe), *map(str, folders)], env=dict(environment(name), **PATIENT), timeout=900 * SLOW)
    try: return replayed(r, len(seen) + more), folders
    except AssertionError as e: raise AssertionError(f"the replay of the saved inputs{aside(name, r)}: {e}")


def replayed(r, expected=None):
    """How many inputs a replay says it has got through; it raises unless it ended well, and with as many as were given to it."""
    told = re.search(r"^cfuzz: (\d+) inputs replayed$", r.stderr, re.M)
    if r.returncode or not told: raise AssertionError(f"exit {r.returncode}\n{r.stderr[-6000:]}")
    if expected is not None and int(told.group(1)) != expected: raise AssertionError(f"{told.group(1)} inputs were replayed, of {expected}")
    return int(told.group(1))


def aside(name, r):
    """The input that a failed replay names goes to where findings are, with what the replay said: the folder it was in is made
    anew by the next run, and on another machine (CI) only what is in tmp/cfuzz/NAME/crash-* and *log is kept."""
    home = WORK / name
    (home / "replay-log").write_text(r.stderr[-200000:])
    named = re.search(r"^cfuzz: the input was (.+)$", r.stderr, re.M)
    if not named or not pathlib.Path(named.group(1)).is_file(): return ""
    shutil.copy(named.group(1), home / f"crash-{pathlib.Path(named.group(1)).name}")
    return f" (its input is now {home}/crash-{pathlib.Path(named.group(1)).name})"


def lines(name, folders):
    """For each file of the runtime that the harness aims at: lines with code, and how many of them these inputs reach."""
    program, _, files, _ = HARNESSES[name]
    if "clang" not in said([CC, "--version"]).stdout: raise LeftOut(f"`{CC}` is not Clang, and it is Clang that counts lines this way")
    cov, profdata = tool("llvm-cov"), tool("llvm-profdata")
    exe = build(program, "lines")
    raw = WORK / name / "lines.profraw"
    raw.unlink(missing_ok=True)
    r = said([str(exe), *map(str, folders)], env=dict(environment(name), LLVM_PROFILE_FILE=str(raw), **PATIENT), timeout=1800 * SLOW)
    try: replayed(r, sum(1 for d in folders if not str(d).startswith("--") for _ in pathlib.Path(d).iterdir()))
    except AssertionError as e: raise AssertionError(f"the replay that counts lines{aside(name, r)}: {e}")
    if not raw.exists(): raise AssertionError("the replay wrote no count of lines")
    merged = WORK / name / "lines.profdata"
    for args in ([*profdata, "merge", "-o", str(merged), str(raw)], [*cov, "export", "-format=lcov", f"-instr-profile={merged}", str(exe)]):
        r = said(args)
        if r.returncode: raise AssertionError(f"{args[0]} ends with exit {r.returncode}\n{r.stderr[-3000:]}")
    out = r.stdout
    c = WORK / f"{program}.c"
    reached, inside = {}, False
    for line in out.splitlines():
        if line.startswith("SF:"): inside = pathlib.Path(line[3:]).name == c.name
        elif inside and line.startswith("DA:"):
            at, count = line[3:].split(",")[:2]
            reached[int(at)] = reached.get(int(at), 0) + int(count)
    whole, result = c.read_text().splitlines(), []
    for f in files:
        part = within(RUNTIME / f).splitlines()
        starts = [i for i in range(len(whole) - len(part) + 1) if whole[i] == part[0] and whole[i:i + len(part)] == part]
        if len(starts) != 1: raise AssertionError(f"{f} is not in {c} as it is in the runtime")
        first = starts[0] + 1
        mine = [reached[i] for i in range(first, first + len(part)) if i in reached]
        if not mine: raise AssertionError(f"llvm-cov knows no line of {f}")
        result.append((f, sum(1 for n in mine if n), len(mine)))
        # The lines that were not reached, with their numbers in the file of the runtime, for whoever wants to know what is missing.
        before = len((RUNTIME / f).read_text().splitlines()) - len(part)
        (WORK / name / f"unreached-{f}.txt").write_text("".join(f"{i - first + 1 + before:5} {part[i - first]}\n" for i in range(first, first + len(part)) if reached.get(i) == 0))
    return result


def minimise(name, corpus):
    """Of the inputs in `corpus`, as few as reach the same code go to tests/cfuzz/corpus. Says how many."""
    program, _, _, longest = HARNESSES[name]
    small = WORK / name / "small"
    shutil.rmtree(small, ignore_errors=True)
    small.mkdir()
    # For the repository: an input stays if it reaches code that no shorter one reaches (and not for reaching the same code more often), and of
    # each the first 1024 bytes. A search keeps ten times as much; the next one has it again within a minute.
    with Processor() as pin:
        r = said([*pin, str(build(program, "fuzz")), "-merge=1", "-use_counters=0", f"-max_len={min(longest, 1024)}", "-timeout=20", "-detect_leaks=0", f"-artifact_prefix={WORK / name}/",
                  str(small), str(corpus)], env=environment(name), timeout=7200)
    if r.returncode: raise AssertionError(f"could not minimise the corpus, exit {r.returncode}\n{r.stderr[-3000:]}")
    # libFuzzer goes on when an input fails here, without it, and ends well. An input cut to 1024 bytes is another input, and what it
    # shows is a finding like any other.
    if len(re.findall(r"^MERGE-OUTER: attempt \d+", r.stderr, re.M)) != 1:
        raise AssertionError(f"an input failed while the inputs were made fewer; what libFuzzer wrote is in {WORK / name}\n{r.stderr[-5000:]}")
    known = set(seeds.SEEDS[name]()) | set(saved("found", name))
    kept = sorted({p.read_bytes() for p in small.iterdir()} - known, key=lambda b: (len(b), b))
    (HERE / "corpus").mkdir(exist_ok=True)
    (HERE / "corpus" / f"{name}.txt").write_text("".join(repr(b) + "\n" for b in kept))
    return f"{len(kept)} of them, {sum(map(len, kept))} bytes, now in tests/cfuzz/corpus/{name}.txt"


def fuzz(name, seconds, keep, go_on):
    """Gives a line about the run, or raises with what libFuzzer found."""
    program, _, _, longest = HARNESSES[name]
    exe = build(program, "fuzz")
    home = WORK / name
    for old in home.glob("*-*"):
        if re.match(r"(crash|timeout|oom|leak|slow-unit)-", old.name): old.unlink()
    corpus = lay_out(home / "corpus", seeds.SEEDS[name]() + saved("corpus", name) + saved("found", name))
    words = home / "words"
    words.write_text("".join('"' + "".join(f"\\x{b:02x}" for b in w) + '"\n' for w in seeds.WORDS[name]))
    log, start, done, own, missed, runs, found, last, code = home / "log", time.time(), 0, 0, 0, 0, [], ("?", "?", "?"), 0
    # A run that was stopped may not have said how many inputs it ran, and does not say how many missed their server: the sums are then the least there were.
    least = ""
    while True:
        left = int(start + seconds - time.time())
        if left < 5 and runs: break
        args = [str(exe), str(corpus), f"-max_total_time={max(left, 5)}", f"-max_len={longest}", "-timeout=20", "-rss_limit_mb=2000", "-malloc_limit_mb=1000", f"-dict={words}",
                f"-artifact_prefix={home}/", "-print_final_stats=1", "-detect_leaks=0", "-use_value_profile=1", "-report_slow_units=2"]
        # One log for all the runs of a search; the numbers of each run are read from what that run wrote.
        before = log.stat().st_size if runs else 0
        with open(log, "a" if runs else "w") as f, Processor() as pin:
            # Memory that was given back is kept aside for a while, so that a use of it is seen. A quarter of the usual is enough for one input at a time.
            env = dict(environment(name), CFUZZ_WORDS=str(words))
            env["ASAN_OPTIONS"] += ":quarantine_size_mb=64"
            code = subprocess.run([*pin, *args], env=env, stdout=f, stderr=subprocess.STDOUT, timeout=left + 900).returncode
        text = log.read_bytes()[before:].decode(errors="replace")
        ran = re.findall(r"stat::number_of_executed_units:\s+(\d+)", text)
        ran = int(ran[-1]) if ran else int((re.findall(r"^#(\d+)\s", text, re.M) or ["0"])[-1])
        # libFuzzer runs the inputs that it is given first, and says INITED when it is through with them. What it ran after that is its own.
        # driver.c says at the end how many inputs never got to what the harness is there for, and which was the last that did: one of
        # libFuzzer's own, or the search has tried nothing.
        through = re.search(r"^#(\d+)\s+INITED ", text, re.M)
        said_so = re.findall(r"^cfuzz: (\d+) inputs missed their server, the last that did not was input (\d+)$", text, re.M)
        if "stat::number_of_executed_units" not in text or not said_so: least = "at least "
        misses, last_there = map(int, (said_so or [("0", "0")])[-1])
        if through and last_there > int(through.group(1)): own += ran - int(through.group(1))
        done, missed, runs = done + ran, missed + misses, runs + 1
        last = (re.findall(r"^#\d+\s+\w+\s+cov: (\d+) ft: (\d+) corp: (\d+)/", text, re.M) or [("?", "?", "?")])[-1]
        new = sorted(p.name for p in home.iterdir() if re.match(r"(crash|timeout|oom|leak)-", p.name) and p.name not in found)
        found += new
        if not code and not new:
            if not own: raise AssertionError(f"the search has tried no input of its own that got to what the harness is there for: {done} inputs were run, the saved ones among them, and {missed} never reached their server\n{text[-3000:]}")
            break
        # With --go-on the search continues. What stopped it is not among the inputs that are kept, so the next start does not meet it at
        # once; it may find the same fault by another input, and after twenty findings the search ends.
        if not go_on or len(found) >= 20 or not new: break
        (home / f"log-{len(found)}").write_text(text)
    took = time.time() - start
    rate = [] if least else [f"{done / max(took, 1):.0f} a second"]
    told = f"{took:.0f} s, {least}{done} inputs ({', '.join(rate + ([f'{least}{missed} of them never got to the program'] if missed else [])) or 'a run was stopped before it said how many'}), {last[0]} edges and {last[1]} features of the program reached{' by the last of its runs' if runs > 1 else ''}, {last[2]} inputs worth keeping"
    if code or found:
        raise AssertionError(f"{told}\nlibFuzzer stopped with exit {code}; what it found is in {home}: {' '.join(found) or 'nothing written'}\n" + log.read_text(errors="replace")[-5000:])
    # Once more without libFuzzer, all that was kept: what fails only now and then shows, and so do blocks that the program still holds at its end.
    r = said([str(build(program, "replay")), str(corpus)], env=dict(environment(name), **PATIENT), timeout=3600)
    try: replayed(r, sum(1 for _ in corpus.iterdir()))
    except AssertionError as e: raise AssertionError(f"{told}\nbut the replay of what was kept{aside(name, r)}: {e}")
    if keep: told += "; " + minimise(name, corpus)
    return told, corpus


def one(name, seconds, keep, count_lines, go_on):
    """True: all that was asked for is done. None: a part was left out. False: it failed. And how far it came: 1 the saved inputs
    were replayed, 2 the search ran as well."""
    did, part = 0, ""
    try:
        n, folders = replay(name)
        did = 1
        print(f"ok   {name}: {n} saved inputs replayed", flush=True)
        if seconds:
            part = ", the search"
            told, corpus = fuzz(name, seconds, keep, go_on)
            did = 2
            print(f"ran  {name}: {told}", flush=True)
            # The lines are counted over what the search kept, and over what only a replay has: the clients that go quiet or do not read.
            folders = [corpus] + folders[min((i for i, f in enumerate(folders) if str(f).startswith("--")), default=len(folders)):]
        if count_lines:
            part = ", the count of lines"
            print(f"     {name}: " + ", ".join(f"{f}: {hit} of {of} lines ({100 * hit // max(of, 1)}%)" for f, hit, of in lines(name, folders)), flush=True)
        return True, did
    except LeftOut as why:
        print(f"LEFT OUT {name}{part}: {why}", flush=True)
        return None, did
    except (AssertionError, subprocess.TimeoutExpired) as e:
        print(f"FAIL {name}{part}: {e}", flush=True)
        return False, did


def main():
    args, at_once = sys.argv[1:], 1
    keep, count_lines, go_on, must = ("--" + flag in args for flag in ("keep", "lines", "go-on", "must"))
    args = [a for a in args if a not in ("--keep", "--lines", "--go-on", "--must")]
    if "--at-once" in args:
        i = args.index("--at-once")
        at_once = int(args[i + 1])
        del args[i:i + 2]
    seconds = int(args.pop(0)) if args and args[0].isdigit() else 0
    # libFuzzer gets five seconds at least, and the last line says what was asked for: the two must be the same.
    if 0 < seconds < 5: raise SystemExit("cfuzz: a search takes 5 seconds at least (0 seconds, or none, is a replay only)")
    names = args or list(HARNESSES)
    for n in names:
        if n not in HARNESSES: raise SystemExit(f"cfuzz: no harness `{n}`; there are {', '.join(HARNESSES)}")
        # Each harness has one folder for its work, and two runs of it side by side would take it from each other.
        if names.count(n) > 1: raise SystemExit(f"cfuzz: `{n}` is named more than once")
    start = time.time()
    with concurrent.futures.ThreadPoolExecutor(at_once) as pool: done = list(pool.map(lambda n: one(n, seconds, keep, count_lines, go_on), names))
    # What the last line counts is what was asked for: the replay, or the search. A harness whose lines could not be counted has
    # still done that, and is said apart.
    asked = 2 if seconds else 1
    ran = sum(1 for _, did in done if did >= asked)
    left = sum(1 for g, did in done if g is None and did < asked)
    uncounted = sum(1 for g, did in done if g is None and did >= asked)
    miscounted = sum(1 for g, did in done if g is False and did >= asked)
    what = f"fuzzed for {seconds} s each" if seconds else "replayed"
    notes = [f" ({left} left out)" if left else "", f" (the lines of {uncounted} not counted)" if uncounted else "", f" (the count of lines failed for {miscounted})" if miscounted else ""]
    print(f"{ran} of {len(done) - left} harnesses {what}{''.join(notes)} in {time.time() - start:.0f} s")
    # Where not one harness could even replay its inputs, nothing was tested, and that is not a success.
    sys.exit(any(g is False for g, _ in done) or not any(did for _, did in done) or (must and left + uncounted > 0))


if __name__ == "__main__": main()
