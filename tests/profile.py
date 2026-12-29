#!/usr/bin/env python3
"""`squidc profile` finds the function and the line that a program spends its time in."""
import json, os, signal, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))

WORK = """
import "std/env"
import "std/task"
import "std/time"

fn heavy(n: i64) -> i64 {
    let x = 1
    for i in 0..n { x = (x * 31 + i) % 1000003 }
    x
}

fn light(n: i64) -> i64 {
    let x = 1
    for i in 0..n { x = (x * 17 + i) % 1000003 }
    x
}

fn names(n: i64) !alloc -> i64 {
    let all: Vec(str) = []
    for i in 0..n { all.push("a name that is number ${i}") }
    let copy = all
    copy.push("one more")
    all.len() + copy.len()
}

fn main() !io !proc !alloc !thread !time !panic -> i64 {
    match env.args() {
        ["trap"] => {
            print(heavy(100000000))
            panic("on purpose")
        }
        ["wait"] => {
            let m = task.Mutex.new(0)
            let ts: Vec(task.Task(unit)) = []
            for _ in 0..4 { ts.push(task.spawn(|| m.with(|mut x| { x += 1
                time.sleep(0.1) }))) }
            for t in ts { t.join() }
        }
        // The C compiler must not take it for a loop that ends.
        ["forever"] => while true { if heavy(1000000) == -1 { print(1) } }
        _ => {
            print(heavy(150000000) + light(15000000))
            print(names(300000))
        }
    }
    7
}
"""


def profile(source, *args, before=(), code=7):
    r = subprocess.run([SQUIDC, "profile", *before, source, "--", *args], capture_output=True, text=True, timeout=120)
    assert r.returncode == code, r
    return r


def main():
    with tempfile.TemporaryDirectory() as tmp:
        source, folded = Path(tmp, "work.sq"), Path(tmp, "folded")
        source.write_text(WORK)
        lines = WORK.split("\n")
        line = lambda text: next(i for i, l in enumerate(lines, 1) if text in l)

        # For people: on the error output, apart from what the program prints.
        r = profile(source, before=["--folded", folded])
        assert len(r.stdout.split("\n")) == 3 and "samples" not in r.stdout, r.stdout
        first = r.stderr.split("function\n")[1].split("\n")[0].split()
        assert first[2] == "heavy" and float(first[0][:-1]) > 50, r.stderr
        for text in ("memory asked for", "copied because", "x * 31", "copy.push"):
            assert text in r.stderr, r.stderr
        stacks = dict(l.rsplit(" ", 1) for l in folded.read_text().splitlines())
        assert any(k.startswith("main;heavy") for k in stacks), stacks

        # For tools.
        p = json.loads(profile(source, before=["--json"]).stdout.split("\n", 2)[2])
        f = {x["name"]: x for x in p["functions"]}
        assert 4 < f["heavy"]["self"] / f["light"]["self"] < 25, p
        assert f["main"]["total"] > 0.9 * p["cpu_seconds"] > f["heavy"]["total"], p
        assert f["heavy"]["line"] == line("fn heavy")
        assert p["lines"][0]["line"] == line("x * 31"), p["lines"]
        assert abs(sum(x["self"] for x in p["functions"]) - p["cpu_seconds"]) < 0.2 * p["cpu_seconds"], p
        bytes_ = {x["line"]: x["bytes"] for x in p["allocations"]}
        assert max(bytes_, key=bytes_.get) == line("all.push"), p["allocations"]
        assert p["copies"][0]["line"] == line("copy.push") and p["copies"][0]["bytes"] > 5e6, p["copies"]

        # Threads that wait use no time, but it is told what they wait for: 0.1 + 0.2 + 0.3 seconds.
        p = json.loads(profile(source, "wait", before=["--json"]).stdout)
        assert p["cpu_seconds"] < 0.2 and p["threads"] == 5, p
        assert 0.4 < p["waits"][0]["seconds"] < 1 and p["waits"][0]["line"] == line("m.with"), p

        # However it ends.
        r = profile(source, "trap", code=134)
        assert "panic: on purpose" in r.stderr and "heavy" in r.stderr, r.stderr
        with subprocess.Popen([SQUIDC, "profile", source, "--", "forever"], stderr=subprocess.PIPE, text=True) as p:
            time.sleep(2)
            p.send_signal(signal.SIGTERM)
            text = p.stderr.read()
            assert p.wait(timeout=20) == 128 + signal.SIGTERM and "heavy" in text, text
        left = [x for x in Path(os.environ.get("SQUID_CACHE", tmp)).rglob("program.[0-9]*")]
        assert not left, left
    print("the profiler finds what it should")


if __name__ == "__main__":
    main()
