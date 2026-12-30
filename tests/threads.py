"""Small native ThreadSanitizer runs, plus a stack overflow on a worker."""
import os
from pathlib import Path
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
    dive(x, n + 1) + x.x0.x0.x0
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
        for name, body in [("shared", SHARED), ("channel", CHANNEL), ("detached", DETACHED), ("stack", None)]:
            path = Path(tmp, name + ".sq")
            source = large_frame() if body is None else "fn main() !thread !alloc !panic {\n" + body + "}\n"
            path.write_text('import "std/task"\n' + source)
            flags = [] if body is None else ["--sanitize=thread"]
            p = subprocess.run([SQUIDC, "run", *flags, path], capture_output=True, text=True,
                               timeout=max(1, 30 - (time.monotonic() - start)))
            if body is None:
                assert p.returncode and "trap: stack overflow" in p.stderr, p.stderr
                depths, trace = p.stderr.split("trap: stack overflow", 1)
                print("stack depths:", depths.splitlines())
                for line in trace.splitlines()[1:]:
                    assert line.startswith(("  from dive", "  from closure in main", "  from closure in spawn")), p.stderr
            else:
                assert p.returncode == 0 and not p.stderr, (name, p.stderr)
    print(f"3 threaded programs and stack overflow passed in {time.monotonic() - start:.2f}s")


if __name__ == "__main__":
    main()
