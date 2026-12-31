#!/usr/bin/env python3
"""What a call reads from a variable stays there while the same call changes that variable.

Every place that can hold a list, every way to get at it, and every way to take it away in the meantime, in one program,
under the sanitizer and in machine code of our own.
"""
import os, subprocess, sys, tempfile
from pathlib import Path

SQUIDC = os.environ.get("SQUIDC", "zig-out/bin/squidc")
LIST = "[n, n + 1, n + 2]"
# name: type, value, what `x?` works on (or nothing), what gives the list itself, or nothing
PLACES = {
    "option": ("Option(Vec(i64))", f".some({LIST})", "x", None),
    "field": ("Box", f"Box {{ v: .some({LIST}) }}", "x.v", None),
    "deep": ("Outer", f"Outer {{ b: Box {{ v: .some({LIST}) }} }}", "x.b.v", None),
    "list": ("Vec(Vec(i64))", f"[{LIST}]", "x.first()", "x[0]"),
    "options": ("Vec(Option(Vec(i64)))", f"[.some({LIST})]", "x[0]", None),
    "array": ("[Vec(i64); 2]", f"[{LIST}, []]", None, "x[0]"),
    "arrays": ("[Option(Vec(i64)); 2]", f"[.some({LIST}), .none]", "x[0]", None),
    "map": ("HashMap(str, Vec(i64))", f"keyed({LIST})", 'x.get("k")', 'x["k"]'),
    "plain": ("Vec(i64)", LIST, None, "x"),
}
# from `?` or from the list itself
READS = {
    "direct": "{}", "block": "{{ {} }}", "named": "{{ let q = {}\n        q }}", "through": "same({})",
    "branch": "if n > 0 {{ {} }} else {{ [] }}", "field": "hold({}).v",
    "again": "same(if n > 0 {{ same({}) }} else {{ [] }})",
}
OPTION = {
    "try": "{}?", "or": "({} ?? [])", "match": "match {} {{ .some(v) => v\n        .none => [] }}",
}
EMPTY = {"option": ".none", "field": "Box {}", "deep": "Outer {}", "list": "[]", "options": "[]", "array": "[[], []]",
         "arrays": "[.none, .none]", "map": "HashMap.new()", "plain": "[]"}
HEAD = """
struct Box { v: Option(Vec(i64)) = .none }
struct Outer { b: Box = Box {} }
struct Hold { v: Vec(i64) }
fn same(v: Vec(i64)) -> Vec(i64) { v }
fn keyed(v: Vec(i64)) !alloc -> HashMap(str, Vec(i64)) {
    let m: HashMap(str, Vec(i64)) = HashMap.new()
    m["k"] = v
    m
}
fn hold(v: Vec(i64)) -> Hold { Hold { v } }
fn seen(v: Vec(i64)) !alloc -> i64 {
    // Takes the memory that is free now, so that a mistake is seen without a sanitizer, too.
    let other: Vec(Vec(i64)) = []
    for i in 0..8 { other.push([i - 9, i - 9, i - 9]) }
    v[0] + v.len() + other.len() - 8
}
"""


def program():
    out, calls = [HEAD], []
    for place, (kind, value, option, plain) in PLACES.items():
        empty = EMPTY[place]
        out.append(f"fn take_{place}(mut x: {kind}, v: Vec(i64)) !alloc -> i64 {{\n    x = {empty}\n    seen(v)\n}}")
        out.append(f"fn last_{place}(v: Vec(i64), mut x: {kind}) !alloc -> i64 {{\n    x = {empty}\n    seen(v)\n}}")
        ways = [(k, w.format(option)) for k, w in OPTION.items()] if option else []
        ways += [("plain", plain)] if plain else []
        for way, get in ways:
            for read, form in READS.items():
                got = form.format(get)
                for change, call in ("first", f"take_{place}(mut x, {got})"), ("last", f"last_{place}({got}, mut x)"):
                    name = f"{place}_{way}_{read}_{change}"
                    out.append(f"fn {name}(n: i64) !alloc -> Option(i64) {{\n    let x: {kind} = {value}\n"
                               f"    let r = {call}\n    .some(r)\n}}")
                    calls.append(name)
    out.append("fn main() !io !alloc {")
    out += [f'    if {c}(40) != .some(43) {{ print("{c}: ${{{c}(40)}}") }}' for c in calls]
    out.append(f'    print("{len(calls)} ways")\n}}\n')
    return "\n".join(out), len(calls)


def main():
    text, count = program()
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp, "alias.sq")
        src.write_text(text)
        for how, args, env in (("sanitizer", ["--sanitize"], {"SQUID_NATIVE": "no"}), ("machine code", [], {"SQUID_NATIVE": "only"})):
            r = subprocess.run([SQUIDC, "run", *args, src], capture_output=True, text=True, env=dict(os.environ, **env))
            assert (r.returncode, r.stdout) == (0, f"{count} ways\n"), (how, r.returncode, r.stdout[:2000], r.stderr[:4000])
    print(f"{count} ways to read from what the same call changes")


if __name__ == "__main__":
    sys.exit(main())
