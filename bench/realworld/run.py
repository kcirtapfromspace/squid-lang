"""Compare two local self-hosted Squid compilers, alternating matched runs."""
import argparse
import http.client
import json
import os
from pathlib import Path
import platform
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time

from workloads import digest, isolate_spotter, loopback, render, replace_once, require

ROOT = Path(__file__).resolve().parents[2]
MARKDOWN = ROOT / "examples/markdown"


def fingerprint(path):
    if path.is_file():
        return digest(path.read_bytes())
    require(path.is_dir(), f"missing input {path}")
    files = [(str(p.relative_to(path)), digest(p.read_bytes()))
             for p in sorted(path.rglob("*")) if p.is_file()]
    require(files, f"empty input {path}")
    return digest(json.dumps(files).encode())


def metrics(ms, usage):
    return dict(ms=ms, peak_rss_bytes=usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024))


def execute(command, cwd, env, expected=0):
    # wait4 gives per-command RSS, unlike the process-wide RUSAGE_CHILDREN maximum.
    with tempfile.TemporaryFile(dir=cwd) as out, tempfile.TemporaryFile(dir=cwd) as err:
        start = time.perf_counter()
        proc = subprocess.Popen(command, cwd=cwd, env=env, stdout=out, stderr=err,
                                start_new_session=True)
        timer = threading.Timer(300, os.killpg, (proc.pid, signal.SIGKILL))
        timer.start()
        try:
            _, status, usage = os.wait4(proc.pid, 0)
            proc.returncode = os.waitstatus_to_exitcode(status)
        finally:
            timer.cancel()
        elapsed = (time.perf_counter() - start) * 1000
        out.seek(0)
        err.seek(0)
        data = out.read()
        if proc.returncode != expected:
            raise ValueError(f"{command} exited {proc.returncode}: {(err.read() + data)[-1600:]!r}")
        return data, metrics(elapsed, usage)


class Side:
    def __init__(self, root, compiler, answers):
        self.root = root
        root.mkdir()
        self.compiler = compiler
        self.answers = answers
        self.env = dict(os.environ, SQUID_CACHE=str(root / "cache"), SQUID_JOBS="2",
                        SQUID_TEST_JOBS="2", SQUIDC_SELF=str(compiler), TMPDIR=str(root))
        self.rows = {}
        self.identity = dict(path=str(compiler), sha256=fingerprint(compiler),
                             version=self.run("version", compiler, "version").decode().strip())
        shutil.copytree(MARKDOWN, root / "md")

    def run(self, key, *cmd, expected=0):
        data, self.rows[key] = execute(cmd, self.root, self.env, expected)
        return data

    def check(self, key, result):
        require(self.answers.setdefault(key, result) == result, f"output mismatch: {key}")

    def build(self, name, source, *flags):
        app = self.root / name
        app.unlink(missing_ok=True)
        self.run(name + ".build", self.compiler, "build", source, *flags, "-o", app)
        require(app.is_file(), f"missing build output {app}")
        return app

    def test(self, key, compiler, broken=None):
        data = self.run(key, compiler, "test", "md", "--json", "--filter", "inline",
                        expected=int(bool(broken)))
        row = json.loads(data)
        require(row["test"] == "inline" and row["ok"] is (not broken), f"unexpected test {row}")
        if broken:
            require("panic: not equal" in row["message"] and f"<{broken}>c</strong>" in row["message"],
                    f"wrong failure {row}")

    def document(self, copies, iteration):
        src = self.root / "md/src/markdown.sq"
        original = src.read_text()
        text = (MARKDOWN / "fixtures/full.md").read_bytes()
        html = (MARKDOWN / "fixtures/full.html").read_bytes()
        doc = self.root / "input.md"
        doc.write_bytes((text + b"\n") * copies)
        if not iteration:
            initial = self.build("initial", "md")
            require(self.run("initial.run", initial, doc) == html * copies, "initial HTML mismatch")
            self.test("initial.test", self.compiler)
        tag = f"wrong{iteration}"
        start = time.perf_counter()
        src.write_text(replace_once(original, 'html: "<strong>', f'html: "<{tag}>'))
        broken = self.build("broken", "md")
        self.test("broken.test", self.compiler, tag)
        src.write_text(original)
        fixed = self.build("fixed", "md")
        self.test("fixed.test", self.compiler)
        self.rows["edit.cycle"] = dict(
            ms=(time.perf_counter() - start) * 1000,
            peak_rss_bytes=max(self.rows[k]["peak_rss_bytes"] for k in
                               ("broken.build", "broken.test", "fixed.build", "fixed.test")))
        for name, app, expected in [("broken.run", broken, html.replace(b"<strong>", f"<{tag}>".encode())),
                                    ("markdown.run", fixed, html)]:
            if app == broken:
                # First launch of new code can depend on which side runs it first.
                first = self.run("broken.first", app, doc)
                require(first == expected * copies, "first launch HTML mismatch")
            output = self.run(name, app, doc)
            require(output == expected * copies, f"output mismatch: {name}")
            self.check(tag if app == broken else name, digest(output))

    def profile(self, copies):
        expected = (MARKDOWN / "fixtures/full.html").read_bytes() * copies
        data = self.run("profile", self.compiler, "profile", "--json", "md", "--", "input.md")
        require(data.startswith(expected), "profile program output mismatch")
        info = json.loads(data[len(expected):])
        return {k: dict(bytes=sum(item["bytes"] for item in info[k]), rows=info[k])
                if k in info else "unavailable" for k in ("allocations", "copies")}

    def sample(self, args, iteration):
        self.rows = {}
        if not args.skip_self:
            stage = self.build("self", ROOT / "self")
            self.test("self.test", stage)
        self.document(args.copies, iteration)
        if args.spotter:
            app = self.build("spotter", self.root.parent / "service")
            with tempfile.TemporaryDirectory(dir=self.root) as db:
                ms, usage, bodies = loopback(app, Path(db), self.env, args.rounds)
                self.rows["spotter.run"] = metrics(ms, usage)
                self.check("spotter", bodies)
        if args.svg:
            app = (self.build("renderer", args.renderer_source, "--unconfined")
                   if args.renderer_source else args.renderers[int(self.root.name)])
            if not iteration:
                render(self, app, args.svg, args.frames, True)
            render(self, app, args.svg, args.frames, False)
        return self.rows.copy()


def compare(args, report, folder):
    inputs = report["inputs"]
    inputs["markdown"] = fingerprint(MARKDOWN)
    if not args.skip_self:
        inputs["packed_library"] = fingerprint(ROOT / "self/src/library.sq")
        inputs["self"] = fingerprint(ROOT / "self")
    if args.spotter:
        inputs["spotter"] = fingerprint(args.spotter)
        project = folder / "service"
        shutil.copytree(args.spotter, project)
        isolate_spotter(project)
        inputs["loopback"] = fingerprint(project)
    if args.svg:
        inputs["svg"] = fingerprint(args.svg)
        if args.renderers:
            inputs["renderer_binaries"] = list(map(fingerprint, args.renderers))
        else:
            inputs["renderer_entry"] = fingerprint(args.renderer_source)
    sides = [Side(folder / str(i), cc, report["outputs"]) for i, cc in enumerate(args.compilers)]
    report["compilers"] = [s.identity for s in sides]
    for identity in report["compilers"]:
        print(identity["version"], identity["sha256"], identity["path"])
    for n in range(args.pairs + 1):
        order = [1, 0] if n and n % 2 == 0 else [0, 1]
        pair = dict(order=order, load=os.getloadavg(), rows=[None, None])
        if n:
            report["pairs"].append(pair)
        else:
            report["warmup"] = pair
        for i in order:
            print(f"{n}/{args.pairs} compiler {i} (0th pair warms caches)", flush=True)
            pair["rows"][i] = sides[i].sample(args, n)
    report["profiles"] = []
    for side in sides:
        profile = side.profile(args.copies) if not args.skip_profile else "skipped"
        report["profiles"].append(profile)
        if isinstance(profile, dict):
            print("Markdown profile bytes", {k: v["bytes"] if isinstance(v, dict) else v
                                             for k, v in profile.items()})
    for key, values in report["pairs"][0]["rows"][0].items():
        medians = [{metric: statistics.median(p["rows"][i][key][metric] for p in report["pairs"])
                    for metric in values} for i in range(2)]
        report["medians"][key] = medians
        a, b = [item["ms"] for item in medians]
        rss = " / ".join(f"{item['peak_rss_bytes']/1048576:.1f}" for item in medians)
        print(f"{key:18} {a:10.2f} -> {b:10.2f} ms  {100*(b/a-1):+6.1f}%  {rss} MiB")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("compilers", nargs=2, type=Path)
    cli.add_argument("--json", required=True, type=Path)
    cli.add_argument("--quick", action="store_true")
    cli.add_argument("--pairs", type=int)
    cli.add_argument("--skip-self", action="store_true")
    cli.add_argument("--skip-profile", action="store_true")
    cli.add_argument("--spotter", type=Path)
    cli.add_argument("--svg", type=Path)
    cli.add_argument("--frames", type=int)
    group = cli.add_mutually_exclusive_group()
    group.add_argument("--renderers", type=Path, nargs=2)
    group.add_argument("--renderer-source", type=Path)
    args = cli.parse_args()
    if bool(args.svg) != bool(args.renderers or args.renderer_source):
        cli.error("supply --svg together with --renderers or --renderer-source")
    if args.pairs is None:
        args.pairs = 1 if args.quick else 5
    if args.frames is None:
        args.frames = 3 if args.quick else 36
    if min(args.pairs, args.frames) < 1:
        cli.error("positive pairs and frames required")
    args.rounds = 4 if args.quick else 100
    args.copies = 32 if args.quick else 512
    for key, value in vars(args).items():
        if isinstance(value, Path):
            setattr(args, key, value.resolve())
        elif isinstance(value, list):
            setattr(args, key, [p.resolve() for p in value])
    mode = "prebuilt harness only" if args.renderers else "source" if args.renderer_source else "skipped"
    report = dict(schema=1, status="failed", options=vars(args), renderer=mode,
                  spotter="loopback" if args.spotter else "skipped", inputs={}, outputs={},
                  platform=platform.platform(), arch=platform.machine(), python=sys.version,
                  jobs=2, pairs=[], medians={}, cpu_count=os.cpu_count(),
                  flags={k: os.getenv(k) for k in ("CC", "SQUID_CC", "SQUID_CFLAGS", "SQUID_NATIVE")},
                  counters="Markdown profile only" if not args.skip_profile else "skipped",
                  self_build="skipped" if args.skip_self else "warm release",
                  selection="fixed inline filter, no dynamic selection")
    print("renderer", mode, "| Spotter", report["spotter"], flush=True)
    print(report["platform"], report["arch"], "| self", report["self_build"],
          "| counters", report["counters"])
    tmp = ROOT / "tmp"
    tmp.mkdir(exist_ok=True)
    try:
        with tempfile.TemporaryDirectory(dir=tmp) as folder:
            compare(args, report, Path(folder))
        report["status"] = "ok"
    except (OSError, ValueError, KeyError, http.client.HTTPException) as exc:
        report["error"] = str(exc)
        print(exc, file=sys.stderr)
        return 1
    finally:
        args.json.write_text(json.dumps(report, indent=2, default=str) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
