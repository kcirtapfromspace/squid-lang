"""Small native ThreadSanitizer runs, plus a stack overflow on a worker."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))

SHARED = """
let names = ["user", "number"].map(|s| s + "!")
let words = task.Mutex.new(names)
let start = task.Event.new()
let jobs = [1, 2, 3, 4].map(|n| task.spawn(|| {
    assert(start.wait(5.0))
    for i in 0..100 {
        let word = names[i % 2] + "${n}"
        words.with(|mut xs| xs.push(word))
    }
}))
start.set()
for job in jobs { job.join() }
let xs = words.get()
assert_eq(xs.len(), 402)
assert_eq(task.map(xs, |s| names[0] + s), xs.map(|s| names[0] + s))
"""

CHANNEL = """
let ch: task.Channel(str) = task.Channel.new(2)
let readers = [1, 2, 3].map(|_| task.spawn(|| {
    let got: Vec(str) = []
    while let .some(x) = ch.receive() { got.push(x) }
    got
}))
let writers = [1, 2, 3].map(|n| task.spawn(|| {
    for i in 0..100 { assert(ch.send("${n}:${i}")) }
}))
for writer in writers { writer.join() }
ch.close()
let all: HashSet(str) = HashSet.new()
for reader in readers {
    for x in reader.join() { all.insert(x) }
}
assert_eq(all.len(), 300)
assert(!ch.send("late"))
"""

DETACHED = """
let started = task.Event.new()
let stop = task.Event.new()
let _ = task.spawn(|| {
    started.set()
    let _ = stop.wait(60.0)
})
assert(started.wait(5.0))
"""


GROUPS = """
import "std/task"
import "std/time"
import "std/proc"
import "std/retry"
import "std/schedule"

fn fail() -> Result(i64, str) { .err("missing") }

fn main() !alloc !thread !time !proc !panic !rand {
    let ended = task.Mutex.new(0)
    let ready: task.Channel(i64) = task.Channel.new(2)
    let start = time.monotonic()
    let answer: Result(i64, str) = task.group(|mut g| {
        for i in 0..2 {
            let _ = g.spawn(|| {
                defer ended.with(|mut n| n += 1)
                assert(ready.send(i))
                time.sleep(60.0)
            })
        }
        let bad = g.spawn(|| fail())
        for _ in 0..2 { assert(ready.receive().is_some()) }
        let x = bad.join()?
        time.sleep(60.0)
        .ok(x)
    })
    assert_eq(answer, .err("missing"))
    assert_eq(ended.get(), 2)
    assert(time.monotonic() - start < 5.0) // 0.01 on a quiet computer. They would have slept for a minute.

    let e = task.Event.new()
    let before = time.monotonic()
    let escaped = task.group_within(0.025, |mut g| {
        let t = g.spawn(|| {
            while !task.stopping() {}
            42
        })
        assert(!e.wait(60.0))
        assert(task.stopping())
        return t
    })
    let elapsed = time.monotonic() - before
    assert(elapsed >= 0.02 && elapsed < 0.5)
    assert_eq(escaped.join(), 42)
    assert_eq(escaped.join(), 42)
    assert(!task.stopping())

    task.group(|mut outer| {
        task.group(|mut inner| inner.stop())
        assert(!task.stopping())
        let t = outer.spawn(|| task.group(|mut inner| {
            let child = inner.spawn(|| {
                e.set()
                time.sleep(60.0)
                task.stopping()
            })
            child.join()
        }))
        assert(e.wait(2.0))
        outer.stop()
        assert(t.join())
    })

    let empty: task.Channel(i64) = task.Channel.new(1)
    let full: task.Channel(i64) = task.Channel.new(1)
    assert(full.send(1))
    let waiting: task.Channel(i64) = task.Channel.new(32)
    let count = task.Mutex.new(0)
    task.group(|mut g| {
        for i in 0..32 {
            let _ = g.spawn(|| {
                assert(waiting.send(i))
                assert_eq(empty.receive_within(60.0), .none)
                count.with(|mut n| n += 1)
            })
        }
        for _ in 0..32 { assert(waiting.receive().is_some()) }
        g.stop()
    })
    assert_eq(count.get(), 32)
    count.set(0)
    // Race stop with entering a wait, including children born during join.
    for _ in 0..50 {
        task.group(|mut g| {
            for _ in 0..10 {
                let _ = g.spawn(|| {
                    let _ = task.spawn(|| {
                        assert_eq(empty.receive_within(60.0), .none)
                        assert(!full.send(2))
                        count.with(|mut n| n += 1)
                    })
                    assert_eq(empty.receive(), .none)
                    count.with(|mut n| n += 1)
                })
            }
        })
    }
    assert_eq(count.get(), 1000)
    assert_eq(full.receive(), .some(1))

    count.set(0)
    task.group(|mut g| {
        for _ in 0..1000 {
            let _ = g.spawn(|| count.with(|mut n| n += 1))
        }
    })
    assert_eq(count.get(), 1000)

    task.group(|mut g| {
        let _ = schedule.start(schedule.every(60000).unwrap(), schedule.Options {}, || {}).unwrap()
        g.stop()
        let result = retry.run(retry.Options {}, |_| fail(), |_| true)
        match result {
            .err(err) => assert_eq(err.attempts, 1)
            .ok(_) => assert(false)
        }
    })

    let then = time.monotonic()
    task.group_within(0.03, |mut g| {
        let child = g.spawn(|| proc.Command { program: "/bin/sleep", args: ["60"], timeout: .some(60.0) }.run())
        assert(!proc.wait_stop(60.0))
        match child.join() {
            .err(err) => assert(err.timed_out)
            .ok(_) => assert(false)
        }
    })
    assert(time.monotonic() - then < 1.0)
}
"""


# Nobody waits for these, and the group goes on. A server lives like that for months.
MANY = """
import "std/io"
import "std/task"

fn main() !io !alloc !thread {
    task.group(|mut g| {
        let last = g.spawn(|| 0)
        for i in 0..3000 { last = g.spawn(|| i) }
        eprint(last.join()) // At once, unlike `print` into a pipe.
        let _ = io.read_line()
    })
}
"""


# Each thread keeps some freed blocks for the next of their size. A text that grows must take from there as well as give.
GROWING = """
import "std/io"
import "std/task"

fn main() !io !alloc !panic !thread {
    let go = task.Event.new()
    let ready: task.Channel(i64) = task.Channel.new(64)
    let jobs = [0; 48].to_vec().map(|_| task.spawn(|| {
        let n = 0
        for i in 0..20000 {
            let s = "${i}"
            for _ in 0..8 { s += "abcdefghij" }
            n += s.len()
        }
        assert(ready.send(n))
        assert(go.wait(60.0))
    }))
    let sum = 0
    for _ in jobs { sum += ready.receive() ?? 0 }
    eprint(sum)
    let _ = io.read_line()
    go.set()
    for job in jobs { job.join() }
}
"""


def memory(pid):
    """What a process holds, in MB."""
    if Path("/proc/self/status").exists(): kb = re.search(r"VmRSS:\s+(\d+)", Path(f"/proc/{pid}/status").read_text())[1]
    else: kb = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)])
    return int(kb) / 1024


# 40 lists of 12 MB, one after the other, each grown from nothing. What `realloc` of macOS leaves behind when it moves a large block stays for ever.
LARGE = """
import "std/io"

fn main() !alloc !io {
    let sum = 0
    for k in 0..40 {
        let xs: Vec(u32) = []
        for i in 0..3 << 20 { xs.push((k + i).wrap_u32()) }
        sum += xs[k].to_i64()
    }
    eprint("${sum}")
    let _ = io.read_all()
}
"""


# The same for what the runtime itself lets grow: 16 times two million pieces of JSON. The last block stays with macOS for the next one; before, each time left one behind, 1.3 GB in all.
PIECES = """
import "std/io"
import "std/json"

fn main() !alloc !io !panic {
    let text = "[" + "1,".repeat(2 << 20) + "1]"
    let sum = 0
    for _ in 0..16 {
        let xs = json.decode<Vec(u8)>(text).unwrap()
        sum += xs.len()
    }
    eprint("${sum}")
    let _ = io.read_all()
}
"""

# Room that nobody has used yet costs nothing, also when it grows.
ROOM = """
import "std/io"

fn main() !alloc !io {
    let xs: Vec(u8) = [7]
    xs.reserve(64 << 20)
    xs.reserve(256 << 20)
    eprint("${xs[0]}")
    let _ = io.read_all()
    xs.push(1)
}
"""


def held_by(tmp, code, says, most, what):
    source, program = Path(tmp, "held.sq"), Path(tmp, "held")
    source.write_text(code)
    subprocess.run([SQUIDC, "build", source, "-o", program], check=True, stdout=subprocess.DEVNULL)
    # On Ubuntu 26.04 for ARM, glibc gives each thread a page of 2 MB unless this is set. What it does is not measured here.
    env = dict(os.environ, GLIBC_TUNABLES="glibc.malloc.hugetlb=0")
    with subprocess.Popen([program], stdin=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env) as p:
        assert p.stderr.readline() == says
        held = memory(p.pid)
        p.stdin.close()
    assert p.returncode == 0 and held < most, f"{what} hold {held:.0f} MB"
    print(f"{what} hold {held:.1f} MB")


def large_frame():
    # 2^15 eight-byte leaves. Use the argument after returning from recursion.
    types = []
    values = []
    for i in range(3):
        field = f"S{i}" if i else "i64"
        value = f"v{i}" if i else "1"
        fields = ", ".join(f"x{k}: {field}" for k in range(32))
        args = ", ".join(f"x{k}: {value}" for k in range(32))
        types.append(f"struct S{i+1} {{ {fields} }}")
        values.append(f"let v{i+1} = S{i+1} {{ {args} }}")
    return "\n".join(types) + """
fn dive(x: S3, n: i64) !io !alloc -> i64 {
    eprint("${n}")
    if n == 1000 { return 0 }
    // A value of its own in each call: what is only handed on goes by its address.
    let y = x
    y.x0.x0.x0 += n
    dive(y, n + 1) + y.x0.x0.x0
}
fn main() !alloc !thread !io {
    print(task.spawn(|| {
""" + "\n".join(values) + """
        dive(v3, 0)
    }).join())
}
"""


def main():
    start = time.monotonic()
    with tempfile.TemporaryDirectory() as tmp:
        groups = Path(tmp, "groups.sq")
        groups.write_text(GROUPS)
        for flag in ["--sanitize", "--sanitize=thread"]:
            subprocess.run([SQUIDC, "build", flag, groups, "-o", groups.with_suffix(".out")], check=True)
            subprocess.run([groups.with_suffix(".out")], check=True, timeout=30)
        held_by(tmp, MANY, "2999\n", 15, "3,000 tasks that have ended")
        held_by(tmp, GROWING, "81066720\n", 8, "48 threads whose texts have grown and gone")
        held_by(tmp, LARGE, "1560\n", 60, "40 large lists that have grown and gone")
        held_by(tmp, PIECES, f"{16 * ((2 << 20) + 1)}\n", 300, "16 large JSON texts that were read")
        held_by(tmp, ROOM, "7\n", 30, "a list with room for 256 MB and one byte in it")
        for name, body in [("shared", SHARED), ("channel", CHANNEL), ("detached", DETACHED), ("stack", None)]:
            path = Path(tmp, name + ".sq")
            source = large_frame() if body is None else "fn main() !thread !alloc !panic {\n" + body + "}\n"
            path.write_text('import "std/task"\n' + source)
            flags = [] if body is None else ["--sanitize=thread"]
            p = subprocess.run([SQUIDC, "run", *flags, path], capture_output=True, text=True,
                               timeout=max(1, 60 - (time.monotonic() - start)))
            if body is None:
                assert p.returncode and "trap: stack overflow" in p.stderr, p.stderr
                depths, trace = p.stderr.split("trap: stack overflow", 1)
                print("stack depths:", depths.splitlines())
                for line in trace.splitlines()[1:]:
                    assert line.startswith(("  from dive", "  from closure in main", "  from closure in spawn")), p.stderr
            else:
                assert p.returncode == 0 and not p.stderr, (name, p.stderr)
    print(f"5 threaded programs and stack overflow passed in {time.monotonic() - start:.2f}s")


if __name__ == "__main__":
    main()
