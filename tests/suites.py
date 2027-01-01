"""Runs suites: those that only compute side by side, those that measure time or load by themselves.

SQUID_SKIP names suites to leave out. SQUID_TEST_JOBS tells each suite how many workers it may have."""
from concurrent.futures import ThreadPoolExecutor
import contextlib
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
# These wait more than they work, so they may wait together.
WAITING = ("ws", "tls", "https", "http2", "http3", "postgres")
ALONE = ("http_stress", "profile", "threads")
# No suite takes that long, even on the slowest machine, so one that does is stuck.
MOST = 3600


def alone(args, env, live, stopped):
    """Runs a suite, and ends what it has left behind: a server that outlives it must not hold everybody up."""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        p = subprocess.Popen(args, cwd=ROOT, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=err, start_new_session=True)
        live.add(p.pid)
        try:
            code = None if stopped.is_set() else p.wait(MOST)
        except subprocess.TimeoutExpired:
            code = f"none after {MOST} s"
            end(p.pid, all=True)
        except BaseException:
            end(p.pid, all=True)
            raise
        finally:
            end(p.pid)
            p.wait()
            live.discard(p.pid)
        for f in (out, err): f.seek(0)
        return code, *(f.read().decode(errors="replace").strip().splitlines() for f in (out, err))


def end(group, all=False):
    """Ends what is left of a suite. With `all`, it runs still, and may have started others in groups of their own."""
    groups = {group}
    if all:
        told = subprocess.run(["ps", "-axo", "pid=,ppid="], capture_output=True, text=True).stdout.split()
        parents = dict(zip(map(int, told[::2]), map(int, told[1::2])))
        for p in parents:
            q = p
            while q > 1 and q != group: q = parents.get(q, 0)
            with contextlib.suppress(ProcessLookupError):
                if q == group: groups.add(os.getpgid(p))
    for g in groups:
        with contextlib.suppress(ProcessLookupError, PermissionError): os.killpg(g, signal.SIGKILL)


def interrupt(*_): raise KeyboardInterrupt


def suites(names, jobs=None, compiler=None, random_args=()):
    """What each suite says, True or False, without those that SQUID_SKIP names."""
    jobs = jobs or os.cpu_count() or 4
    live, stopped = set(), threading.Event()

    def run(name, workers):
        start = time.monotonic()
        # One C compiler for each worker.
        env = dict(os.environ, SQUID_TEST_JOBS=str(workers), SQUID_JOBS="1")
        env.setdefault("SQUID_CACHE", str(ROOT / "tmp" / "tests-cache"))
        if compiler:
            env["SQUIDC"] = str(compiler)
        args = random_args if name in ("fuzz", "flow", "views", "shapes") else ()
        code, out, err = alone([sys.executable, f"tests/{name}.py", *args], env, live, stopped)
        label = f"{name} ({time.monotonic() - start:.0f} s)"
        if code:
            print(f"FAIL {label}, exit {code}", *[l for l in out + err if not l.startswith("ok")], sep="\n", flush=True)
        else:
            print(f"ok   {label}: {(out or [''])[-1]}", flush=True)
        return code == 0

    left_out = os.environ.get("SQUID_SKIP", "").split()
    for name in names:
        if name in left_out:
            print(f"LEFT OUT {name}", flush=True)
    names = [name for name in names if name not in left_out]
    good = []
    # They have groups of their own, so neither the key nor `kill` reaches them.
    signal.signal(signal.SIGTERM, interrupt)
    with ThreadPoolExecutor(min(4, jobs)) as pool:
        try:
            good += pool.map(lambda name: run(name, max(1, jobs // 2)), [n for n in names if n not in WAITING + ALONE])
            good += pool.map(lambda name: run(name, jobs), [n for n in names if n in WAITING])
        except KeyboardInterrupt:
            stopped.set()
            pool.shutdown(wait=False, cancel_futures=True)
            for p in list(live): end(p, all=True)
            raise
    return good + [run(name, jobs) for name in names if name in ALONE]
