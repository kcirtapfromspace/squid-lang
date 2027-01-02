"""What the compiler keeps of what it has built: it is used again, and what nobody has used for a while goes once there is too much of it.

python3 tests/cache.py, with SQUIDC for another compiler. It works in a home of its own and touches no other cache."""
import fcntl
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
SLOW = float(os.environ.get("SQUID_SLOW", "1"))
HOUR = 3600
# What a program without any function of its own leaves: its runtime, its own part and the program.
SOURCE = 'fn main() !io {{ print("{}") }}\n'


class Home:
    def __init__(self, folder):
        self.folder = Path(folder)
        self.env = {k: v for k, v in os.environ.items() if k not in ("XDG_CACHE_HOME", "SQUID_CACHE_GB", "SQUID_CACHE")}
        self.env["HOME"] = str(folder)

    def build(self, word, **more):
        name = self.folder / f"p_{word}"
        name.with_suffix(".sq").write_text(SOURCE.format(word))
        made = subprocess.run([SQUIDC, "build", name.with_suffix(".sq"), "-o", name], env={**self.env, **more}, capture_output=True, text=True, timeout=120)
        assert made.returncode == 0, made.stdout + made.stderr
        assert subprocess.run([name], capture_output=True, text=True, timeout=20).stdout == word + "\n"

    @property
    def objects(self):
        if not hasattr(self, "_objects"):
            self._objects = next(p for p in self.folder.rglob("objects") if p.parent.name == "build")
        return self._objects

    def entries(self): return {p.name for p in self.objects.iterdir() if len(p.name) == 16 and p.is_dir() and not p.is_symlink()}

    def age(self, hours, names=None):
        """As if all of it had been used for the last time so many hours ago."""
        then = time.time() - hours * HOUR
        for name in names if names is not None else [p.name for p in self.objects.iterdir()]:
            p = self.objects / name
            for file in [*(p.iterdir() if p.is_dir() else []), p]: os.utime(file, (then, then))

    def look_again(self):
        """As if the last look at all of it had been long ago."""
        if (self.objects / "swept").exists(): os.utime(self.objects / "swept", (0, 0))


def is_used_again(home):
    home.build("one")
    first = home.entries()
    assert len(first) >= 2, first
    for name in first:
        files = {p.name for p in (home.objects / name).iterdir()}
        assert files in ({"lock", "size", "part.o"}, {"lock", "size", "program"}), files
    made = {name: [p.stat().st_ino for p in (home.objects / name).iterdir() if p.name in ("part.o", "program")] for name in first}
    home.age(5)
    home.build("one")
    assert home.entries() == first
    assert made == {name: [p.stat().st_ino for p in (home.objects / name).iterdir() if p.name in ("part.o", "program")] for name in first}
    # That it was used is known.
    for name in first: assert time.time() - (home.objects / name / "size").stat().st_mtime < HOUR, name
    print("ok   what was built is used again, and its source is not kept")


def goes_when_there_is_too_much(home):
    old = home.entries()
    home.age(5)
    home.look_again()
    home.build("two")
    assert old <= home.entries(), "there is room for all of it"
    both = home.entries()
    home.age(5, both)
    home.build("one", SQUID_CACHE_GB="0")
    assert both <= home.entries(), "it was looked at only just now"
    home.look_again()
    home.build("one", SQUID_CACHE_GB="0")
    shared = home.entries()
    assert shared == old, (shared, old)
    print("ok   what was not used for longest goes, and what was just used stays")


def keeps_what_is_not_its_own(home):
    o = home.objects
    other = home.folder / "other"
    other.mkdir()
    for name in ("size", "lock", "part.o"): (other / name).write_text("mine")
    (o / "00000000000000aa").symlink_to(other)
    own = ["notes.txt", "0123456789abcdef.html", "0123456789abcdef.h.txt", "0123456789abcdef.h.a.bcde", "0123456789abcde.h", "0123456789abcdef0", "00000000000000bb"]
    for name in own: (o / name).write_text("mine")
    # A folder whose name looks like ours, and one of ours in which somebody has put something.
    (o / "00000000000000cc").mkdir()
    (o / "00000000000000cc" / "size").write_text("mine")
    for name in ("dd", "ee"):
        (o / f"00000000000000{name}").mkdir()
        for file in ("lock", "size", "part.o", "part.c", "errors", "part.o-12345678.new.tmp"): (o / f"00000000000000{name}" / file).write_text("x")
    (o / "00000000000000dd" / "notes.txt").write_text("mine")
    (o / "00000000000000ff.h").write_text("a header")
    (o / "00000000000000ff.h.Ab12Cd").write_text("a header that was not finished")
    home.age(5, [*own, *[f"00000000000000{n}" for n in ("cc", "dd", "ee", "ff.h", "ff.h.Ab12Cd")]])
    for limit in ("much", "-1", "99999999999999999999", ""):
        home.look_again()
        home.build("three", SQUID_CACHE_GB=limit)
        assert (o / "00000000000000ee").exists(), limit
    with open(o / "00000000000000ee" / "lock") as lock, open(o / "00000000000000ff.h") as header:
        for file in (lock, header): fcntl.flock(file, fcntl.LOCK_SH)
        home.look_again()
        home.build("three", SQUID_CACHE_GB="0")
        assert (o / "00000000000000ee" / "part.o").exists() and (o / "00000000000000ff.h").exists(), "somebody uses them"
    home.look_again()
    home.build("three", SQUID_CACHE_GB="0")
    for name in ("ee", "ff.h", "ff.h.Ab12Cd"): assert not (o / f"00000000000000{name}").exists(), name
    for name in own: assert (o / name).read_text() == "mine", name
    assert {p.name for p in other.iterdir()} == {"size", "lock", "part.o"} and (o / "00000000000000cc" / "size").read_text() == "mine"
    assert [p.name for p in (o / "00000000000000dd").iterdir()] == ["notes.txt"]
    # The mark of the last look may be a link to something else, too.
    (o / "swept").unlink()
    (home.folder / "precious").write_text("mine")
    os.utime(home.folder / "precious", (5, 5))
    (o / "swept").symlink_to(home.folder / "precious")
    home.build("three", SQUID_CACHE_GB="0")
    assert (home.folder / "precious").read_text() == "mine" and (home.folder / "precious").stat().st_mtime == 5
    (o / "swept").unlink()
    print("ok   nothing else goes, and nothing that somebody uses")


def ends_with_an_error(home):
    """A link to nothing where an entry belongs: the build says so and does not try for ever."""
    with tempfile.TemporaryDirectory() as folder:
        own = Home(folder)
        own.build("one")
        name = next(n for n in own.entries() if (own.objects / n / "program").exists())
        for file in (own.objects / name).iterdir(): file.unlink()
        (own.objects / name).rmdir()
        (own.objects / name).symlink_to("nowhere")
        made = subprocess.run([SQUIDC, "build", own.folder / "p_one.sq", "-o", own.folder / "p_one"], env=own.env, capture_output=True, text=True, timeout=30)
        assert made.returncode != 0 and "cannot build in" in made.stdout + made.stderr, made
    print("ok   what cannot be built ends with an error")


# Different combinations of small pure-C modules give each `large(n)` a header of its own, so only some of the six
# headers are held at once while the others can be cleared away.
LARGE_MODULES = (
    ("std/rand", "!rand", "let _ = rand.bytes(0)"),
    ("std/time", "!time", "let _ = time.now()"),
    ("std/env", "!env", 'let _ = env.get("NONE")'),
)


# Long enough for several parts, which share a header.
def large(n):
    picked = [LARGE_MODULES[i] for i in range(len(LARGE_MODULES)) if n & (1 << i)]
    imports = "".join(f'import "{m}"\n' for m, _, _ in picked)
    caps = "".join(f" {cap}" for _, cap, _ in picked)
    calls = "".join(f"    {call}\n" for _, _, call in picked)
    return (imports
            + "".join(f"fn part{i}(a: i64) -> i64 {{\n    let x = a\n    for k in 0..{i + 2} {{ if x % 3 == 0 {{ x += k * {n + 1} }} else {{ x = x / 2 + {i} }} }}\n    x\n}}\n" for i in range(350))
            + f"fn main() !alloc !io{caps} {{\n{calls}    let s = 0\n"
            + "".join(f"    s += part{i}(s + {i}) % 1000\n" for i in range(350))
            + '    print("${s}")\n}\n')


def many_at_once(home):
    """Eight compilers at once, while all that none of them uses looks old and is cleared away."""
    for n in range(80): (home.folder / f"q{n}.sq").write_text(large(n) if n < 6 else SOURCE.format(f"q{n}"))
    start = time.monotonic()
    min_end = start + 15
    max_end = start + max(45.0, 15.0 * SLOW)
    stop = home.folder / "stop"
    code = ("import os,sys,subprocess,time,random\n"
            "home,squidc,k,left=sys.argv[1],sys.argv[2],int(sys.argv[3]),float(sys.argv[4])\n"
            "end=time.monotonic()+left; n=0\n"
            "while time.monotonic()<end and not os.path.exists(f'{home}/stop'):\n"
            "    p=f'{home}/q{random.randrange(6) if k<3 else random.randrange(6,80)}.sq'\n"
            "    r=subprocess.run([squidc,'build',p,'-o',f'{home}/out{k}'],capture_output=True,text=True)\n"
            "    if r.returncode: sys.exit(r.stdout+r.stderr)\n"
            "    n+=1\n"
            "    with open(f'{home}/done{k}','a') as f: f.write('x')\n"
            "print(n)\n")
    workers = [subprocess.Popen([sys.executable, "-c", code, str(home.folder), SQUIDC, str(k), str(max_end - time.monotonic())], env={**home.env, "SQUID_CACHE_GB": "0"}, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for k in range(8)]
    gone = heads = 0
    try:
        while time.monotonic() < max_end:
            if any(w.poll() not in (None, 0) for w in workers): break
            before = {p.name for p in home.objects.iterdir() if p.name != "swept"}
            for name in before:
                p = home.objects / name
                try:
                    if p.is_dir():
                        # A program is used once more when its build is over: it is copied. In truth there is an hour for that.
                        if (p / "program").exists() and time.time() - (p / "size").stat().st_mtime < 3: continue
                        p /= "size"
                    os.utime(p, (time.time() - 5 * HOUR,) * 2)
                except OSError: pass
            home.look_again()
            time.sleep(0.05)
            lost = before - {p.name for p in home.objects.iterdir()}
            gone += len(lost)
            heads += sum(n.endswith(".h") for n in lost)
            if time.monotonic() >= min_end and gone > 20 and heads > 0:
                done = []
                for k in range(8):
                    try: done.append((home.folder / f"done{k}").stat().st_size)
                    except OSError: done.append(0)
                if min(done) > 1: break
    finally:
        stop.write_text("stop")
    built = []
    for w in workers:
        out, err = w.communicate(timeout=max(120, int(60 * SLOW)))
        assert w.returncode == 0, err
        built.append(int(out))
    assert gone > 20 and heads > 0 and min(built) > 1, (gone, heads, built)
    print(f"ok   eight at once: {sum(built)} builds, while {gone} times something was cleared away, {heads} times a header")


def main():
    with tempfile.TemporaryDirectory() as folder:
        home = Home(folder)
        is_used_again(home)
        goes_when_there_is_too_much(home)
        keeps_what_is_not_its_own(home)
        ends_with_an_error(home)
        many_at_once(home)
    print("ok the cache")


if __name__ == "__main__": main()
