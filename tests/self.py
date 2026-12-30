#!/usr/bin/env python3
"""Run from the repository root after zig build.

python3 tests/self.py                         # pack, compare, bootstrap, run suites
python3 tests/self.py stage1                  # build tmp/self/stage1 only
python3 tests/self.py compare --mode json --match tests/errors
python3 tests/self.py compare --mode doc      # module index, standard items and .sq files
python3 tests/self.py compare --mode lsp      # every reply of a session with the language server
python3 tests/self.py random --count 4000 --seed 7   # programs nobody wrote
python3 tests/self.py proof                   # compare stage 2 and 3 C
python3 tests/self.py suites --suite run      # build stage 2 and use it

For a manual build, run squidc run self/pack.sq then squidc build self.
Generated self/src/library.sq is local to this checkout. Never commit it.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import random
import re
import subprocess
import sys
import tempfile
import types

ROOT = Path(__file__).resolve().parents[1]
WORK = Path("tmp/self")
SELF = Path("self")
MODES = {
    "doc": ["doc"],
    "lsp": ["lsp"],
    "json": ["check", "--json"],
    "text": ["check"],
    "test": ["test", "--emit-c"],
    "c": ["build", "--emit-c"],
    "wasm": ["build", "--emit-c", "--target", "wasm"],
    "web": ["build", "--emit-c", "--target", "web"],
}
SUITES = ("run", "std", "cli", "docs", "regex", "fuzz", "flow", "threads", "libs", "audit", "prove", "prove_fuzz", "http_stress", "ws", "tls", "postgres")


class Failure(Exception):
    pass


def run(*args, timeout=180, **kwargs):
    return subprocess.run(args, capture_output=True, timeout=timeout, **kwargs)


def require(result, label):
    if result.returncode:
        detail = (result.stdout + result.stderr).decode(errors="replace")
        raise Failure(f"{label} failed (exit {result.returncode})\n{detail[:2000]}")


def build(compiler, stage):
    target = (WORK / f"stage{stage}").resolve()
    args = [compiler, "build", SELF, "-o", target]
    # Never satisfy a bootstrap build from another stage's cached executable.
    cache = (WORK / f"cache-{stage}").resolve()
    result = run(*args, env=dict(os.environ, SQUID_CACHE=str(cache)))
    require(result, f"stage {stage} build")
    version = run(target, "version")
    if version.returncode or not version.stdout.startswith(b"squidc "):
        raise Failure(f"stage {stage} did not identify itself as squidc. Check for unfinished compiler modules.")
    print(f"stage {stage} built at {target.relative_to(ROOT)}", flush=True)
    return target


# Each probe calls the module from a program with a main. Core is implicit.
PROBES = {
    "explore": 'explore(0, |s| [explore.Step { name: "stay", to: s }], |_| true, 1)',
    "audio": 'fft([],false)',
    "bytes": "hex([])", "cli": 'Parser { usage: "" }', "core": 'error("")',
    "color": 'parse("")',
    "csv": 'parse("")', "env": "args()", "fs": 'open("")', "gzip": "compress([])",
    "font": 'read([])',
    "hash": "sha256([])", "html": 'escape("")', "http": 'get("")', "io": "read_line()",
    "image": 'read([])',
    "jpeg": 'read([])',
    "json": 'parse("")', "log": 'info("")', "math": "hypot(1.0, 2.0)",
    "net": 'connect("", 0, 0.0)', "path": 'name("")', "postgres": 'open("")',
    "noise": 'ease(.linear,0.0)',
    "proc": 'run(["true"])', "proto": "Writer.new()", "rand": "bytes(1)",
    "regex": 'compile("")', "sqlite": "memory()", "task": "cores()", "time": "now()",
    "redis": 'connect(redis.Options {})',
    "markdown": 'render("")',
    "jwt": 'verify("", [], jwt.Options { now: 0 })',
    "uuid": 'v4()',
    "semver": 'parse("1.0.0")',
    "decimal": 'parse("0")',
    "diagram": 'render("")',
    "diff": 'lines("", "")',
    "pdf": 'read([])',
    "png": 'read([])',
    "svg": 'parse("")',
    "syntax": 'tokens("", .squid)',
    "term": 'width("")',
    "metrics": 'counter("hits_total")',
    "lru": 'new<str>(lru.Options {})',
    "zip": 'read([])',
    "tar": 'read([])',
    "cbor": 'decode_value([])',
    "msgpack": 'decode_value([])',
    "yaml": 'parse("")',
    "xml": 'parse("")',
    "mail": 'compose(mail.Message { from: "", to: [] })',
    "cron": 'parse("@daily")',
    "glob": 'compile("*")',
    "base": 'base32([])',
    "bigint": 'parse("0")',
    "bits": 'new()',
    "fuzzy": 'levenshtein("", "")',
    "graph": 'new(1, true)',
    "heap": 'smallest([1], 1)',
    "linear": 'identity(3)',
    "ordered": 'set<i64>()',
    "rational": 'parse("1/2")',
    "sketch": 'Bloom.new(100, 0.01)',
    "stats": 'mean([1.0])',
    "trie": 'new<i64>()',

    "config": 'load([], config.Options {})',
    "jsonrpc": 'missing()',
    "kv": 'Change { key: "x" }',
    "mcp": 'Server {}',
    "mime": 'by_name("page.html")',
    "otel": 'parse("")',
    "pool": 'new<i64>(pool.Options {})',
    "ratelimit": 'new(ratelimit.Options {})',
    "retry": 'transient(503)',
    "schedule": 'every(1000)',
    "schema": 'Issue { path: "", reason: "" }',
    "sql": 'quote("name")',
    "sse": 'encode(sse.Event {data:"hi"})',
    "totp": 'parse("")',
    "toml": 'parse("")',
    "tui": 'screen(1,1)',
    "unicode": 'width("")',
    "url": 'encode("")',
    "wav": 'read([])',
    "ws": 'connect("")',
}


def programs(ref, folder, match):
    paths = set()
    for root in map(Path, ("examples", "tests", "site", "self")):
        for p in root.rglob("*"):
            if p.is_file() and not any(part.startswith(".") for part in p.parts):
                if p.suffix == ".sq":
                    paths.add(p)
                elif p.name == "squid.toml":
                    paths.add(p.parent)
    cases = {str(p): p for p in sorted(paths)}
    for module in sorted(Path("compiler/lib/std").glob("*.sq")):
        name = module.stem
        label = f"std/{name}"
        if match and match not in label:
            continue
        if name not in PROBES:
            raise Failure(f"add a probe for {label}")
        file = folder / module.name
        head = "" if name == "core" else f'import "{label}"\n'
        call = (name + "." if head else "") + PROBES[name]
        file.write_text(f"{head}fn main() {{ let _ = {call} }}\n")
        require(run(ref, "fix", file), label)
        cases[label] = file
    return [(label, p) for label, p in cases.items() if match in label]


def difference(a, b):
    i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    line = a.count(b"\n", 0, i) + 1
    return f"byte {i}, line {line}: {a[i:i+70]!r} != {b[i:i+70]!r}"


def doc_cases(match):
    cases = [(), ("std",)]
    for file in sorted(Path("compiler/lib/std").glob("*.sq")):
        module = "std/" + file.stem
        cases.append((module,))
        source = file.read_text()
        items = set()
        for name in re.findall(r"^pub (?:(?:extern|trusted) )*(?:fn|struct|enum|trait|const) ([\w.]+)", source, re.M):
            items.update((name, name.split(".")[0]))
        for trait, body in re.findall(r"^pub trait (\w+)\s*\{([^}]*)}", source, re.M):
            items.update(f"{trait}.{name}" for name in re.findall(r"\bfn (\w+)", body))
        cases.extend((module, name) for name in sorted(items))
    for root, dirs, files in os.walk("."):
        dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "tmp")
        cases.extend((os.path.join(root, f),) for f in sorted(files) if f.endswith(".sq"))
    return [(" ".join(("doc", *args)), args) for args in cases if match in " ".join(("doc", *args))]


def compare(ref, stage, options):
    modes = options.mode or list(MODES)
    ok = "lsp" not in modes or compare_lsp(ref, stage)
    if "doc" in modes:
        ok &= compare_modes(ref, stage, options, ["doc"])
    other = [mode for mode in modes if mode not in ("doc", "lsp")]
    return (not other or compare_modes(ref, stage, options, other)) and ok


def compare_lsp(ref, stage):
    logs = []
    for name, compiler in (("ref", ref), ("stage1", stage)):
        log = WORK / f"lsp-{name}.txt"
        log.unlink(missing_ok=True)
        env = dict(os.environ, SQUIDC=str(compiler), SQUID_LSP_LOG=str(log))
        require(run(sys.executable, "tests/lsp.py", env=env), f"tests/lsp.py with {compiler}")
        logs.append(log.read_bytes().split(b"\nContent-Length"))
    for i, (a, b) in enumerate(zip(*logs)):
        if a != b:
            print(f"FAIL lsp: reply {i}: {difference(a, b)}")
            break
    same = sum(a == b for a, b in zip(*logs))
    print(f"lsp: {same}/{max(map(len, logs))} replies equal", flush=True)
    return logs[0] == logs[1]


OPERATORS = (("+", "-", "*", "/", "%", "&", "|", "^"), ("<", "<=", ">", ">=", "==", "!="), ("&&", "||"), ("+=", "-=", "*="))


def vary(text, rnd):
    """Another program, which is good more often than not."""
    kind = rnd.random()
    if kind < 0.4:
        group = rnd.choice(OPERATORS)
        spots = list(re.finditer("(?<= )(?:" + "|".join(map(re.escape, group)) + ")(?= )", text))
        new = rnd.choice(group)
    elif kind < 0.5:
        spots, new = list(re.finditer(r"\b(?:true|false)\b", text)), rnd.choice(("true", "false"))
    elif kind < 0.65:
        spots, new = list(re.finditer(r"\b\d+\b", text)), rnd.choice(("0", "1", "2", "7", "255", "300", "9223372036854775807"))
    elif kind < 0.7:  # A bad one.
        spots, new = list(re.finditer(r"\w+|[^\w\s]", text)), rnd.choice(("", "x", "(", "str", ".none", "match"))
    else:
        lines = text.split("\n")
        whole = [i for i, l in enumerate(lines) if l.startswith("    ") and l.strip() and l.count("{") == l.count("}")]
        if whole:
            i = rnd.choice(whole)
            if kind < 0.8: del lines[i]
            elif kind < 0.87: lines.insert(i, lines[i])
            elif kind < 0.94: lines[i:i + 2] = reversed(lines[i:i + 2])
            else: lines[i] = re.sub("^( +)", r"\1defer ", lines[i])
        return "\n".join(lines)
    if not spots:
        return text
    m = rnd.choice(spots)
    return text[:m.start()] + new + text[m.end():]


def written(name):
    """What makes the programs of tests/fuzz.py or tests/flow.py; they run when they are imported."""
    source = Path(f"tests/{name}.py").read_text()
    module = types.ModuleType(name)
    module.__file__ = str(ROOT / f"tests/{name}.py")
    sys.modules[name] = module
    exec(compile(source[:source.rindex("\nif __name__" if name == "flow" else "\ndef main")], name, "exec"), module.__dict__)
    return module.Gen


def compare_random(ref, stage, options):
    rnd = random.Random(options.seed)
    texts = [p.read_text() for root in ("tests/run", "tests/errors", "examples") for p in sorted(Path(root).glob("*.sq"))]
    fuzz, flow = written("fuzz"), written("flow")

    def program(i):
        seed = options.seed * 1_000_003 + i
        if i % 10 == 0:
            return fuzz(seed).program(seed % 3 + 1)[0]
        if i % 10 == 1:
            try:
                return flow(seed).program()[0]
            except Exception:
                pass  # It would run for too long.
        if i % 10 == 2:
            ty = rnd.choice(["i8", "bool", "str", "Result(i64)", "Option(Vec(u32))"])
            return f'test "sample" (xs: Vec({ty}), i: i64) requires 0 <= i && i < xs.len() {{ assert(xs.contains(xs[i])) }}\nfn main() {{}}\n'
        text = rnd.choice(texts)
        for _ in range(rnd.choice((1, 2, 3, 5))):
            text = vary(text, rnd)
        return text

    with tempfile.TemporaryDirectory(dir=WORK) as temp:
        jobs = [(i, program(i)) for i in range(options.count)]

        def one(job):
            i, text = job
            file, output = Path(temp) / f"p{i}.sq", Path(temp) / f"p{i}.c"
            file.write_text(text)
            run(ref, "fix", file)
            results = []
            for compiler in (ref, stage):
                output.unlink(missing_ok=True)
                p = run(compiler, "test" if i % 10 <= 2 else "build", "--emit-c", file, "-o", output)
                results.append((p.stdout, p.stderr, p.returncode, output.read_bytes() if output.exists() else None))
            output.unlink(missing_ok=True)
            if results[0] != results[1]:
                kept = WORK / f"differs-{options.seed}-{i}.sq"
                kept.write_text(file.read_text())
                print(f"FAIL {kept}: exit {results[0][2]} and {results[1][2]}", flush=True)
            file.unlink()
            return results[0] == results[1], results[0][3] is not None

        with ThreadPoolExecutor(options.jobs) as pool:
            results = list(pool.map(one, jobs))
    same = sum(s for s, _ in results)
    print(f"random: {same}/{len(results)} equal, {sum(c for _, c in results)} of them with C", flush=True)
    return same == len(results)


def compare_modes(ref, stage, options, modes):
    with tempfile.TemporaryDirectory(dir=WORK) as temp:
        folder = Path(temp)
        cases = doc_cases(options.match) if "doc" in modes else programs(ref, folder, options.match)
        if not cases:
            raise Failure("no programs matched")

        def one(item):
            number, (name, file) = item
            output = folder / f"{number}.c"
            failed = set()
            emitted = set()
            for mode in modes:
                is_c = mode in ("c", "wasm", "web", "test")
                args = [*MODES[mode], *file] if mode == "doc" else [*MODES[mode], file]
                if is_c:
                    args.extend(["-o", output])
                results = []
                try:
                    for compiler in (ref, stage):
                        output.unlink(missing_ok=True)
                        p = run(compiler, *args)
                        data = output.read_bytes() if output.exists() else None
                        if is_c and compiler == ref and data is not None:
                            emitted.add(mode)
                        if p.returncode not in (0, 1, 2) or (is_c and not p.returncode and data is None):
                            raise Failure(f"{compiler} exit {p.returncode}, {p.stderr[:140]!r}, C present={data is not None}")
                        results.append((p.stdout, p.stderr, p.returncode, data))
                    for field, a, b in zip(("stdout", "stderr", "status", "C"), *results):
                        if a != b:
                            if isinstance(a, bytes) and isinstance(b, bytes):
                                detail = difference(a, b)
                            elif field == "C":
                                detail = f"present {a is not None} != {b is not None}"
                            else:
                                detail = f"{a} != {b}"
                            raise Failure(f"{field} {detail}")
                except (Failure, OSError, subprocess.TimeoutExpired) as e:
                    print(f"FAIL {name} {mode}: {e}", flush=True)
                    failed.add(mode)
            return failed, emitted

        with ThreadPoolExecutor(options.jobs) as pool:
            results, emitted = zip(*pool.map(one, enumerate(cases)))
        total = len(cases)
        for mode in modes:
            print(f"{mode}: {sum(mode not in r for r in results)}/{total} equal")
        for mode in ("c", "wasm", "web", "test"):
            if mode in modes:
                n = sum(mode in e for e in emitted)
                same = sum(mode in e and mode not in r for r, e in zip(results, emitted))
                label = "C files" if mode == "c" else f"{mode} C files"
                print(f"{label}: {same}/{n} equal among programs emitting C in the referee")
        passed = results.count(set())
        if "doc" not in modes:
            print(f"{passed}/{total} programs equal on all selected commands", flush=True)
        return passed == total


def emit(compiler, stage):
    path = WORK / f"stage{stage}.c"
    path.unlink(missing_ok=True)
    require(run(compiler, "build", SELF, "--emit-c", "-o", path), f"stage {stage} C")
    if not path.exists() or not path.stat().st_size:
        raise Failure(f"missing stage {stage} C")
    return path.read_bytes()


def suites(compiler, options):
    good = True
    # Existing suites choose their own worker counts. Bound their thread pools
    # here without modifying the suites in the other authors' checkouts.
    runner = """
import concurrent.futures as cf, runpy, sys
pool = cf.ThreadPoolExecutor
limit = int(sys.argv.pop(1))
cf.ThreadPoolExecutor = lambda max_workers=None, **kw: pool(min(limit, max_workers or limit), **kw)
sys.argv.pop(0)
sys.path.insert(0, "tests")
runpy.run_path(sys.argv[0], run_name="__main__")
"""
    for name in options.suite or SUITES:
        if name in os.environ.get("SQUID_SKIP", "").split():
            print(f"stage 2: LEFT OUT tests/{name}.py", flush=True)
            continue
        print(f"stage 2: tests/{name}.py", flush=True)
        result = subprocess.run([sys.executable, "-c", runner, str(options.jobs), f"tests/{name}.py"],
                                env=dict(os.environ, SQUIDC=str(compiler)))
        good &= result.returncode == 0
    return good


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("part", nargs="?", choices=["all", "stage1", "compare", "random", "proof", "suites"], default="all")
    parser.add_argument("--match", default="", help="substring of the program path or std/NAME")
    parser.add_argument("--mode", action="append", choices=MODES)
    parser.add_argument("--suite", action="append", choices=SUITES)
    parser.add_argument("--count", type=int, default=1000)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("-j", "--jobs", type=int, choices=range(1, 5), default=4)
    parser.add_argument("--ref", default=os.environ.get("SQUIDC", "zig-out/bin/squidc"))
    options = parser.parse_args()
    os.chdir(ROOT)
    WORK.mkdir(parents=True, exist_ok=True)
    os.environ.update(TMPDIR=str(WORK.resolve()), SQUID_CACHE=str(WORK.resolve() / "cache"))
    ref = options.ref
    require(run(ref, "run", "self/pack.sq"), "packing the library")
    first = build(ref, 1)
    ok = True
    if options.part in ("all", "compare"):
        ok = compare(ref, first, options)
    if options.part in ("all", "random"):
        ok &= compare_random(ref, first, options)
    if options.part in ("all", "proof", "suites"):
        second = build(first, 2)
        if options.part != "suites":
            a = emit(first, 2)
            b = emit(second, 3)
            if a != b:
                raise Failure("stage 2 and 3 C differ at " + difference(a, b))
            build(second, 3)
            print(f"stage 2 and 3 C identical ({len(a)} bytes)")
        if options.part != "proof":
            ok &= suites(second, options)
    return int(not ok)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (Failure, OSError, subprocess.TimeoutExpired) as exc:
        sys.exit(f"self: {exc}")
