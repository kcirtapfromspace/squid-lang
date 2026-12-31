"""The claim `closed`: what somebody asked for is held, or the program does not start.

Each case takes the protection away and looks whether the program notices. Next to each stands the same program with the protection there, which
has to start: a program that never starts would pass everything else. Prints one line of JSON for each case."""
import json, os, resource, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
MAC = sys.platform == "darwin"
PLAIN = 'fn main() !io { print("it ran") }\n'
FILES = 'import "std/fs"\n\nfn main() !io !fs !alloc {\n    print("it ran")\n    let _ = fs.read_text("a")\n}\n'
NET = 'import "std/net"\n\nfn main() !io !net !alloc {\n    print("it ran")\n    let _ = net.connect("127.0.0.1", 9, 0.1)\n}\n'
PROC = 'import "std/proc"\n\nfn main() !io !proc !alloc {\n    print("it ran")\n    let _ = proc.run(["true"])\n}\n'
BOTH = 'import "std/fs"\nimport "std/limits"\n\nfn main() !io !fs !alloc {\n    print("${limits.files(["%s"], []).is_ok()}")\n    let _ = fs.read_text("a")\n}\n'


def run(cmd, **kw): return subprocess.run([str(c) for c in cmd], capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL, **kw)


def main():
    env = {k: v for k, v in os.environ.items() if k != "SQUID_CONFINED"}
    bad = 0

    def case(name, good, said):
        nonlocal bad
        bad += not good
        print(json.dumps({"case": name, "outcome": "held" if good else "broken", "said": said.strip()[-300:]}), flush=True)

    def unclear(name, why): print(json.dumps({"case": name, "outcome": "unclear", "said": why}), flush=True)

    with tempfile.TemporaryDirectory(dir=Path.home() if MAC else None) as d:
        d = Path(d).resolve()
        (d / "in").mkdir()

        def built(source, limits="", *flags):
            (d / "squid.toml").write_text('[package]\nname = "p"\n' + (f"\n[limits]\n{limits}\n" if limits else ""))
            (d / "main.sq").write_text(source)
            (d / "p").unlink(missing_ok=True)
            return run([SQUIDC, "build", d / "main.sq", "-o", d / "p", *flags], env=env)

        def starts(name, *before, **kw):
            r = run([*before, d / "p"], env={**env, **kw.pop("more", {})}, cwd=d, **kw)
            case(name, r.returncode == 0 and "it ran" in r.stdout, f"exit {r.returncode} {r.stdout}{r.stderr}")

        def stops(name, why, *before, **kw):
            r = run([*before, d / "p"], env={**env, **kw.pop("more", {})}, cwd=d, **kw)
            case(name, r.returncode == 1 and "it ran" not in r.stdout and r.stderr.startswith("error: ") and why in r.stderr, f"exit {r.returncode} {r.stdout}{r.stderr}")

        def make(*a):
            r = built(*a)
            if r.returncode: sys.exit(f"cannot build: {r.stdout}{r.stderr}")

        # A Mac holds nothing for a program that is already inside of a sandbox. On Linux, a filter from outside says that there is no Landlock.
        without = ["sandbox-exec", "-p", "(version 1)(allow default)"] if MAC else [sys.executable, Path(__file__).with_name("no_landlock.py")]
        there = run([*without, "true"]).returncode == 0

        make(PLAIN, "", "--confined")
        starts("--confined, all there")
        if there: stops("--confined, the system cannot hold it", "it cannot be:", *without)
        else: unclear("--confined, the system cannot hold it", "no way here to take the protection away")
        make(PROC, "", "--confined")
        stops("--confined, and it may start other programs", "it may start other programs")
        for source, limits, what in ((FILES, 'read = ["in"]', "files"), (NET, 'connect = ["127.0.0.1:9"]', "hosts")):
            make(source, limits)
            starts(f"[limits] on {what}, all there")
            # On Linux, limits on hosts need no Landlock.
            if not MAC and what == "hosts": continue
            if there: stops(f"[limits] on {what}, the system cannot hold it", "cannot be held to the limits", *without)
            else: unclear(f"[limits] on {what}, the system cannot hold it", "no way here to take the protection away")
        make(FILES, 'read = ["gone"]')
        stops("[limits] name a folder that is not there", "gone: No such file")
        # The gate is a process of its own. Whoever may not make one has no gate.
        make(NET, 'connect = ["127.0.0.1:9"]')
        if os.getuid() == 0: unclear("[limits] on hosts, no process left for the gate", "root has no such limit")
        else: stops("[limits] on hosts, no process left for the gate", "cannot start its gate", preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_NPROC, (0, resource.getrlimit(resource.RLIMIT_NPROC)[1])))
        for name, wanted in (("in", "true"), ("gone", "false")):
            make(BOTH % name)
            r = run([d / "p"], env=env, cwd=d)
            case(f"limits.files says whether it holds: `{name}`", r.stdout.strip() == wanted, r.stdout + r.stderr)
        if there:
            make(BOTH % "in")
            r = run([*without, d / "p"], env=env, cwd=d)
            case("limits.files, the system cannot hold it", r.stdout.strip() == "false", r.stdout + r.stderr)
        for flag in ("--sanitize", "--unconfined"):
            r = built(PLAIN, "", "--confined", flag)
            case(f"--confined with {flag} is refused", r.returncode != 0 and "--confined does not go with" in r.stdout + r.stderr, r.stdout + r.stderr)
        for limits in ('raed = ["in"]', 'read = "in"', 'connect = ["127.0.0.1"]'):
            r = built(FILES if "connect" not in limits else NET, limits)
            case(f"[limits] that nobody understands are an error: {limits}", r.returncode != 0, r.stdout + r.stderr)
    sys.exit(bad > 0)


if __name__ == "__main__": main()
