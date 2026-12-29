#!/usr/bin/env python3
"""std/regex against Python's re: random patterns on random texts must give the same matches and groups.

    tests/regex.py [COUNT] [SEED]
"""
import json, os, pathlib, random, re, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
SQUIDC = os.environ.get("SQUIDC", str(HERE.parent / "zig-out/bin/squidc"))
PROGRAM = '''
import "std/io"
import "std/json"
import "std/regex"

struct Case { pattern: str, text: str }
struct Found { start: i64, end: i64, groups: Vec(Option(str)) }

fn main() !io !alloc -> Result(unit) {
    for case in json.decode<Vec(Case)>(io.read_all())? {
        let re = match regex.compile(case.pattern) {
            .ok(re) => re
            .err(e) => {
                print("${e}")
                continue
            }
        }
        print(json.encode(re.find_all(case.text).map(|m| Found { start: m.start, end: m.end, groups: m.groups })))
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


count, seed = int((sys.argv[1:] or [4000])[0]), int((sys.argv[2:] or [1])[0])
r = random.Random(seed)
cases, wants = [], []
for _ in range(count):
    flags = "".join(f for f in "ims" if r.random() < 0.15)
    p, _ = pattern(r, 3)
    # Before 3.14 Python's \B did not match in an empty text.
    text = "".join(r.choice("aaabbbcABé🦑ü1 -.\n") for _ in range(r.randint(1 if "\\B" in p else 0, 14)))
    cases.append({"pattern": (f"(?{flags})" if flags else "") + p, "text": text})
    wants.append(expected(p, flags, text))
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
