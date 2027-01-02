#!/usr/bin/env python3
"""`squidc profile` finds the function and the line that a program spends its time in."""
import json, os, signal, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))

WORK = """
import "std/env"
import "std/proc"
import "std/rand"
import "std/task"
import "std/time"

extern fn fork() !ffi -> i32 from "c"
extern fn getpid() !ffi -> i32 from "c"
extern fn kill(id: i32, sig: i32) !ffi -> i32 from "c"

fn forty(i: i64) !alloc -> i64 { "${i}".repeat(40000 / "${i}".len()).len() }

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

// Nobody else has what this gives back, though it is only a part of what was made.
fn part() !alloc -> str { "a".repeat(3000000).slice(1, 3000000) }

// The three values stay alive across changes to their copies. Each pass copies
// 24 bytes of numbers, 8 UTF-8 bytes and a 16-byte map entry, even on a short run.
fn copies(n: i64) !alloc -> i64 {
    let numbers = [1, 2, 3]
    let text = "é".repeat(4)
    let ages: HashMap(i64, i64) = HashMap.new()
    ages[1] = 17
    let total = 0
    for i in 0..n {
        let v = numbers
        let t = text
        let m = ages
        v[0] = i
        t += "!"
        m[1] = i
        total += v[0] + t.len() + m[1]
    }
    total + numbers[0] + text.len() + ages[1]
}

fn main() !io !env !proc !alloc !thread !time !panic !ffi !rand -> i64 {
    match env.args() {
        ["copies"] => print(copies(17))
        ["copy-workers"] => {
            let ts: Vec(task.Task(i64)) = []
            for _ in 0..4 { ts.push(task.spawn(|| copies(10000))) }
            let total = 0
            for t in ts { total += t.join() }
            print(total)
        }
        ["unique"] => {
            let v: Vec(i64) = []
            let t = ""
            let m: HashMap(i64, i64) = HashMap.new()
            for i in 0..1000 {
                v.push(i)
                t += "!"
                m[i] = i
            }
            print(v.len() + t.len() + m.len())
        }
        ["small"] => {
            let v: Vec(i64) = []
            v.reserve(16)
            let a = v
            a.push(1)
            let t = "a".repeat(2).slice(1, 2)
            let e = t
            e += "?"
            print(v.len() + a.len() + t.len() + e.len())
        }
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
        ["bytes"] => {
            let all = rand.bytes(10000000)
            let text = part()
            text += "!"
            let both = text
            both += "?"
            print(all.len() + text.len() + both.len())
        }
        ["threads"] => for i in 0..200 { let _ = task.spawn(|| forty(i)).join() }
        // Whoever forks has two processes that write.
        ["fork"] => {
            print(heavy(100000000))
            if fork() == 0 {
                print(names(300000))
                return 0
            }
            time.sleep(0.2)
            let _ = kill(getpid(), 15)
        }
        ["soon"] => {
            print(heavy(1000000))
            let _ = kill(getpid(), 9)
        }
        ["exit"] => {
            print(heavy(10000000))
            proc.exit(5)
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
    r = subprocess.run([SQUIDC, "profile", *before, source, "--", *args], capture_output=True, text=True, timeout=120, env=ENV)
    assert r.returncode == code, r
    return r


ENV = dict(os.environ)


def main():
    # A shell lets what it starts with `&` ignore Ctrl-C, and so would the programs here.
    signal.signal(signal.SIGINT, signal.default_int_handler)
    with tempfile.TemporaryDirectory() as tmp:
        ENV["SQUID_CACHE"] = os.path.join(tmp, "cache")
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
        # The stacks have all of the time, also where the system takes fewer samples than it was asked for.
        cpu = float(r.stderr.split(" s of processor time")[0].split()[-1])
        assert abs(sum(map(int, stacks.values())) / 1e6 - cpu) < 0.006 + 0.001 * cpu, (cpu, stacks)

        # For tools.
        p = json.loads(profile(source, before=["--json"]).stdout.split("\n", 2)[2])
        f = {x["name"]: x for x in p["functions"]}
        assert 4 < f["heavy"]["self"] / f["light"]["self"] < 25, p
        # `heavy` does ten of eleven parts of the work.
        assert f["main"]["total"] > 0.95 * p["cpu_seconds"] > f["heavy"]["total"], p
        assert f["heavy"]["line"] == line("fn heavy")
        assert p["lines"][0]["line"] == line("x * 31"), p["lines"]
        assert abs(sum(x["self"] for x in p["functions"]) - p["cpu_seconds"]) < 0.2 * p["cpu_seconds"], p
        bytes_ = {x["line"]: x["bytes"] for x in p["allocations"]}
        assert max(bytes_, key=bytes_.get) == line("all.push"), p["allocations"]
        assert p["copies"][0]["line"] == line("copy.push") and p["copies"][0]["bytes"] > 5e6, p["copies"]
        assert p["copy_totals"]["sampled"] and p["lost_records"] == 0, p

        # Every detach contributes, even when the job takes less than one CPU sample.
        exact = ["--exact-copies", "--json"]
        for name, n in [("copies", 17), ("copy-workers", 40000)]:
            p = json.loads(profile(source, name, before=exact).stdout.split("\n", 1)[1])
            assert p["lost_records"] == 0, p
            assert p["copy_totals"] == dict(sampled=False, bytes=48 * n, count=3 * n), p
            expected = [(line(write), size * n, n) for write, size in [('v[0] = i', 24), ('m[1] = i', 16), ('t += "!"', 8)]]
            assert [(x["line"], x["bytes"], x["count"]) for x in p["copies"]] == expected, p["copies"]
            assert all(Path(x["file"]).name == source.name for x in p["copies"]), p["copies"]
        p = json.loads(profile(source, "unique", before=exact).stdout.split("\n", 1)[1])
        assert p["copy_totals"] == dict(sampled=False, bytes=0, count=0) and p["copies"] == [], p
        p = json.loads(profile(source, "bytes", before=exact).stdout.split("\n", 1)[1])
        assert p["copy_totals"] == dict(sampled=False, bytes=3000000, count=1), p
        assert p["copies"][0]["line"] == line('both += "?"'), p["copies"]
        r = profile(source, "copies", before=["--exact-copies", "--folded", folded])
        assert r.stdout == "451\n" and "816 bytes in 51 copies" in r.stderr, r
        assert any("v[0] = i" in s and "408 bytes in 17 copies" in s for s in r.stderr.splitlines()), r.stderr
        assert "bytes in" not in folded.read_text()
        # The reserved Vec shares storage but has no elements to copy.
        r = profile(source, "small", before=["--exact-copies"])
        assert "1 byte in 2 copies" in r.stderr and "1 byte in 1 copy" in r.stderr and "0 bytes in 1 copy" in r.stderr, r
        r = subprocess.run([SQUIDC, "check", "--exact-copies", source], capture_output=True, text=True, timeout=120, env=ENV)
        assert r.returncode == 2 and "--exact-copies requires" in r.stderr, r

        # Threads that wait use no time, but it is told what they wait for: 0.1 + 0.2 + 0.3 seconds.
        p = json.loads(profile(source, "wait", before=["--json"]).stdout)
        assert p["cpu_seconds"] < 0.2 and p["threads"] == 5, p
        assert 0.4 < p["waits"][0]["seconds"] < 1 and p["waits"][0]["line"] == line("m.with"), p

        # Memory that a function of the library asks for itself, and copies that somebody could avoid.
        p = json.loads(profile(source, "bytes", before=["--json"]).stdout.split("\n", 1)[1])
        assert p["allocations"][0]["line"] == line("rand.bytes(") and p["allocations"][0]["bytes"] >= 1e7, p["allocations"]
        assert [(x["line"], x["count"]) for x in p["copies"]] == [(line('both += "?"'), 1)], p["copies"]

        # A program that always lies at the same address.
        if sys.platform == "linux":
            r = subprocess.run([SQUIDC, "profile", "--json", source, "--", "exit"], capture_output=True, text=True,
                               env=dict(ENV, SQUID_CFLAGS="-no-pie"))
            p = json.loads(r.stdout.split("\n", 1)[1])
            assert r.returncode == 5 and p["functions"][0]["name"] == "heavy", r

        # However it ends.
        r = profile(source, "trap", code=134)
        assert "panic: on purpose" in r.stderr and "heavy" in r.stderr, r.stderr
        for sig in signal.SIGTERM, signal.SIGINT:
            # As from a script, where no terminal tells the program as well.
            with subprocess.Popen([SQUIDC, "profile", source, "--", "forever"], stderr=subprocess.PIPE, text=True, env=ENV, start_new_session=True) as p:
                time.sleep(1.5)
                p.send_signal(sig)
                text = p.stderr.read()
                assert p.wait(timeout=20) == 128 + sig and "heavy" in text, text
        def report(what, code):
            text = profile(source, what, before=["--json"], code=code).stdout
            return json.loads(text[text.index("{"):])

        p = report("soon", 137)
        assert not p["functions"] or p["seconds"] >= p["cpu_seconds"] * 0.99 > 0, p
        p = report("exit", 5)
        assert 0 < p["cpu_seconds"] <= p["seconds"] * 1.01, p
        # The other process does not write into the profile of this one.
        p = report("fork", 143)
        f = {x["name"]: x for x in p["functions"]}
        assert "names" not in f and f["heavy"]["total"] > 0.9 * p["cpu_seconds"] > 0.05, p
        # Threads that end soon count as well: 200 of them ask for 40 kB each.
        p = json.loads(profile(source, "threads", before=["--json"]).stdout)
        assert 5e6 < sum(x["bytes"] for x in p["allocations"] if x["line"] == line("fn forty")) < 11e6, p["allocations"]

        assert "there is no folder" in profile(source, "exit", before=["--folded", os.path.join(tmp, "no", "folder")], code=2).stderr
        left = [x for x in Path(ENV["SQUID_CACHE"]).rglob("program.[0-9]*")]
        assert not left, left
    print("the profiler finds what it should")


if __name__ == "__main__":
    main()
