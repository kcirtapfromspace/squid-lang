#!/usr/bin/env python3
"""std/regex against Python's re: random patterns on random texts must give the same matches and groups.

    tests/regex.py [COUNT] [SEED]
    tests/regex.py 200000 1 --old tmp/old.sq
"""
import json, os, pathlib, random, re, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
PROGRAM = '''
import "std/io"
import "std/json"
import "std/regex"

struct Case { pattern: str, text: str, warm: bool = false }
struct Found { start: i64, end: i64, groups: Vec(Option(str)) }

fn main() !io !alloc !panic -> Result(unit) {
    for case in json.decode<Vec(Case)>(io.read_all())? {
        let re = match regex.compile(case.pattern) {
            .ok(re) => re
            .err(e) => {
                print("${e}")
                continue
            }
        }
        if case.warm { let _ = re.find(".".repeat(400)) }
        let all = re.find_all(case.text)
        assert_eq(re.find_all(case.text).len(), all.len())
        assert_eq(re.matches(case.text), !all.is_empty())
        assert_eq(re.replace(case.text, "!"), re.split(case.text).join("!"))
        print(json.encode(all.map(|m| Found { start: m.start, end: m.end, groups: m.groups })))
    }
    .ok
}
'''
ATOMS = ["a", "b", "ab", "é", ".", "[ab]", "[^a]", "[a-c]", "[^b\\s]", "\\w", "\\d", "\\s", "\\W", "\\D", "\\S", "[é-ü]", "1", "-", "\\.", "[\\w-]", "\\x62", "🦑"]
EDGES = ["^", "$", "\\b", "\\B"]


def pattern(r, depth):
    """A pattern, and whether it can match nothing. What can match nothing is not repeated: there backtracking
    and stepping side by side differ in which empty round a group remembers."""
    parts, empty = [], True
    for _ in range(r.randint(1, 4)):
        roll = r.random()
        if roll < 0.12:
            parts.append(r.choice(EDGES))
            continue
        if roll < 0.4 and depth:
            (a, x), (b, y) = pattern(r, depth - 1), pattern(r, depth - 1)
            two = r.random() < 0.5
            p, can = r.choice(["(", "(?:"]) + (a + "|" + b if two else a) + ")", x or (two and y)
        else:
            p, can = r.choice(ATOMS), False
        if not can and r.random() < 0.45:
            q = r.choice(["*", "+", "?", "{2}", "{1,}", "{0,2}", "{1,3}"])
            if len(p) > 1 and p[0] not in "([\\": p = f"(?:{p})"
            # Python forgets what a group held when it is repeated lazily (Perl does not).
            p += q + r.choice(["", "", "" if re.search(r"\((?!\?)", p) else "?"])
            can = q in ("*", "?", "{0,2}")
        parts.append(p)
        empty = empty and can
    return "".join(parts), empty


def expected(p, flags, text):
    """The same walk as find_all, with byte positions."""
    x = re.compile(p.replace("$", "$" if "m" in flags else "\\Z"), re.A | sum(getattr(re, f.upper()) for f in flags))
    at = lambda i: len(text[:i].encode())
    out, i = [], 0
    while i <= len(text) and (m := x.search(text, i)):
        out.append({"start": at(m.start()), "end": at(m.end()), "groups": [m.group(0), *m.groups()]})
        i = m.end() + (m.end() == m.start())
    return out


def compare_old(path, count, seed):
    """Compare every match (including absent groups) and the span-only operations."""
    program = PROGRAM[:PROGRAM.index("fn main")].replace('import "std/regex"', 'import "std/regex"\nimport "./old"') + '''
fn main() !io !alloc -> Result(unit) {
    for i, case in json.decode<Vec(Case)>(io.read_all())? {
        let a = old.compile(case.pattern)?
        let b = regex.compile(case.pattern)?
        let s = case.text
        let before = a.find_all(s).map(|m| Found { start: m.start, end: m.end, groups: m.groups })
        let after = b.find_all(s).map(|m| Found { start: m.start, end: m.end, groups: m.groups })
        if before != after || a.matches(s) != b.matches(s) || a.replace(s, "!") != b.replace(s, "!") || a.split(s) != b.split(s) {
            print("${i}")
        }
    }
    .ok
}
'''
    r = random.Random(seed)
    atoms = ["a", "b", "[ab]", "[a-c]", r"\d", r"\w", "c"]
    with tempfile.TemporaryDirectory() as d:
        folder = pathlib.Path(d)
        (folder / "old.sq").write_bytes(pathlib.Path(path).read_bytes())
        src, binary = folder / "compare.sq", folder / "compare"
        src.write_text(program)
        subprocess.run([SQUIDC, "fix", src], check=True)
        subprocess.run([SQUIDC, "build", "--release", src, "-o", binary], check=True)
        for base in range(0, count, 1000):
            cases = []
            for i in range(base, min(count, base + 1000)):
                flags = "".join(f for f in "ims" if r.random() < 0.2)
                if i % 4 == 0:
                    p = "|".join("".join(r.choices(atoms, k=r.randint(1, 10))) for _ in range(r.randint(1, 4)))
                elif i % 4 == 1:
                    p = r.choice([r"a[^b]*b|b", r"a[^a]+a", r"a.*\n|\n", r"[ab]+", r"\w+@\w+", r"[ab]+a", r"a[^b]+b", r"a[^a]+a|a"])
                else:
                    p, _ = pattern(r, 2)
                    if i % 7 == 0:
                        p = "(?<name>" + p + ")*?" + r.choice(["", "|", r"\u0061", r"\x{62}", r"\u{1F991}", r"\0", r"\t\r\f\v"])
                size = 4100 if i % 500 == 0 else r.randint(64, 110) if i % 4 < 2 else r.randint(0, 24)
                text = "".join(r.choices("aaabbbcABé🦑ü1 -.@\n\0", k=size))
                cases.append(dict(pattern=(f"(?{flags})" if flags else "") + p, text=text))
            output = subprocess.check_output([binary], input=json.dumps(cases), text=True)
            if output:
                sys.exit(f"mismatch at batch {base}: {cases[int(output.splitlines()[0])]}")
    print(f"{count} pairs equal to {path}")


if "--old" in sys.argv:
    compare_old(sys.argv[sys.argv.index("--old") + 1], int(sys.argv[1]), int(sys.argv[2]))
    sys.exit(0)


count, seed = int((sys.argv[1:] or [4000])[0]), int((sys.argv[2:] or [1])[0])
r = random.Random(seed)
cases, wants = [], []
for _ in range(count):
    flags = "".join(f for f in "ims" if r.random() < 0.15)
    p, _ = pattern(r, 3)
    # Before 3.14 Python's \B did not match in an empty text.
    text = "".join(r.choice("aaabbbcABé🦑ü1 -.\n") for _ in range(r.randint(1 if "\\B" in p else 0, 14)))
    # Exercise the multi-byte scan as well as the short-text VM.
    if len(cases) % 20 == 0:
        p = r.choice(["ab|a|bc", "a|ab|bc", "[a-c]+", "a[^b]*b|b", "a[^a]+a", "b[ac]a|c[ab]b"])
        text = (text + "abé🦑") * (350 if len(cases) % 500 == 0 else 8)
    cases.append({"pattern": (f"(?{flags})" if flags else "") + p, "text": text})
    wants.append(expected(p, flags, text))
# Warm the compiled regex even for tiny cases. Test every tail of a SIMD
# block and compare byte offsets, captures and preference on overlapping starts.
for p, flags, word in [
    ("a|b|c", "", "b"), ("ab|ba", "", "ab"), ("aba|bab", "", "aba"),
    ("(a[bc]aa)|baaa", "", "abaa"), ("a[ab]abaaa|ba[ab]aaaa", "", "ababaaa"),
    ("a[abc][abc]aaa", "", "abcaaa"), ("aa[ab]aba", "i", "aABaba"),
    ("aa.*z|aab", "", "aab"), ("a|aba", "", "aba"), ("aba|a", "", "aba"),
    (r"ab\b|ba$", "", "ba"), (r"^ab|ba$", "m", "ab"), ("a[éü]+", "", "aé"),
    ("a*|ab", "", "ab"), ("a[^b]*b|b", "", "aab"), ("ab|é", "", "é"),
]:
    for n in [*range(21), 400, 513, 1024]:
        alphabet = r.choice(["aab", "abc", "abéü🦑\n", "aAbBcC", "aaa"])
        text = "".join(r.choices(alphabet, k=n))
        if n >= 400:
            text = word + text + word
        cases.append({"pattern": (f"(?{flags})" if flags else "") + p, "text": text, "warm": True})
        wants.append(expected(p, flags, text))
count = len(cases)
with tempfile.TemporaryDirectory() as d:
    src = pathlib.Path(d) / "regex.sq"
    src.write_text(PROGRAM)
    p = subprocess.run([SQUIDC, "run", "--sanitize", str(src)], input=json.dumps(cases), capture_output=True, text=True)
lines = p.stdout.splitlines()
bad = 0
for case, want, got in zip(cases, wants, lines):
    if not got.startswith("[") or json.loads(got) != want:
        bad += 1
        if bad <= 5: print(f"{case}\n  python {json.dumps(want, ensure_ascii=False)}\n  squid  {got}")
if p.returncode or len(lines) != count:
    print(p.stderr[-2000:], f"exit {p.returncode}, {len(lines)} answers for {count} cases")
    bad += 1
print(f"{count} patterns, {bad} bad, {sum(map(bool, wants))} with a match")
sys.exit(bad > 0)
