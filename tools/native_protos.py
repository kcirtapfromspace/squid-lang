#!/usr/bin/env python3
"""Writes what the native reader knows of the runtime: self/src/native_protos.sq, from the header and the modules.

A program calls `sq_` functions of squid.h and squid.c, and the `sqx_` ones that the library names with `extern`. The
reader refuses a name that it does not know, so run this after a change in the runtime.

    tools/native_protos.py [--check] [--runtime DIR]

`--check` only says whether the file is up to date. `--runtime` prints the list for another runtime.
"""
import re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "self/src/native_protos.sq"
# No program has to do with the insides of these.
OTHERS = {"runner", "trace", "profile", "confine", "gate", "dial", "squid"}
KNOWN = {"void", "bool", "char", "int", "double", "size_t", "const", "FILE", *(f"{u}int{n}_t" for u in ("", "u") for n in (8, 16, 32, 64)),
         *("Sq" + n for n in "Unit Hdr Str Vec Map Env Fn Handle Type Site Line Test Mutex Flag Frame".split())}


def expanded(paths):
    """The C with the project's own macros written out. What the system brings has no part in it."""
    text = "\n".join(p.read_text() for p in paths)
    text = re.sub(r"^\s*#\s*include .*", "", text, flags=re.M)
    c = subprocess.run(["cc", "-E", "-P", "-undef", "-DSQ_TLS", "-DSQ_DEBUG", "-x", "c", "-"], input=text, stdout=subprocess.PIPE, text=True, check=True).stdout
    return without(c, "__attribute__")


def without(c, word):
    """Without `word((...))`, whatever is in it."""
    while (at := c.find(word)) >= 0:
        end = closing(c, c.index("(", at))
        c = c[:at] + c[end:]
    return c


def closing(c, at):
    """Behind the bracket that ends the one at `at`."""
    deep = 0
    for i in range(at, len(c)):
        if c[i] in "\"'":
            raise SystemExit(f"a text in brackets: {c[at:at + 80]}")
        deep += (c[i] == "(") - (c[i] == ")")
        if deep == 0: return i + 1
    raise SystemExit(f"no end: {c[at:at + 80]}")


def outer(c):
    """What stands outside of every body: texts and braces are gone, each body is a `;`."""
    c = re.sub(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', "0", c)
    out, deep = [], 0
    for x in re.split(r"([{}])", c):
        if x == "{":
            deep += 1
        elif x == "}":
            deep -= 1
            if deep == 0: out.append(";")
        elif deep == 0: out.append(x)
    return "".join(out)


def declared(c, wanted):
    """Functions and variables by name, each as a prototype without `static` and `inline`."""
    found = {}
    for d in outer(c).split(";"):
        d = " ".join(d.split())
        if d.startswith("typedef"): continue
        m = re.match(r"((?:\w+\s+)+\**)\s*(sqx?_\w+)\s*(\(|=|$|\[)", d)
        if not m or not wanted(m[2]): continue
        kind = " ".join(w for w in m[1].split() if w not in ("static", "inline", "extern"))
        if m[3] == "(":
            end = closing(d, d.index("(", m.start(3)))
            if d[end:].strip(): raise SystemExit(f"what is this? {d}")
            text = f"{kind}{'' if kind.endswith('*') else ' '}{m[2]}{d[m.start(3):end]};"
        elif m[3] == "[": continue
        else: text = f"{kind}{'' if kind.endswith('*') else ' '}{m[2]};"
        text = re.sub(r"\s+(?=[,)])", "", re.sub(r"\b_Bool\b", "bool", re.sub(r"\bunsigned char\b", "uint8_t", text)))
        # A parameter without a type that the reader knows makes the function one that no program calls.
        names = re.sub(r"\w+(?=\s*[,)\[;(])", "", text)
        words = set(re.findall(r"[A-Za-z_]\w*", names)) | set(re.findall(r"\bSq\w+", text))
        if words - KNOWN - {"_Noreturn", "_Thread_local", m[2]}: continue
        old = found.get(m[2])
        if old and shape(old) != shape(text) : raise SystemExit(f"two of them:\n{old}\n{text}")
        found[m[2]] = old or text
    return found


def shape(text):
    """A prototype without the names of its parameters."""
    return re.sub(r"\s+", "", re.sub(r"(?<=[\s*])\w+(?=[,)])", lambda m: m[0] if m[0] in KNOWN else "", text)).replace("_Noreturn", "")


def protos(rt):
    header, core = rt / "squid.h", rt / "squid.c"
    modules = sorted(p for p in rt.glob("*.c") if p.stem not in OTHERS)
    # It is all one file in C, so a program calls `static` functions of squid.c too. Those of the modules are their own.
    core_names = set(re.findall(r"\bsq_\w+", expanded([header, core])))
    return declared(expanded([header, core, *modules]), lambda name: name.startswith("sqx_") or name in core_names)


def lacking(have):
    """What the library names with `extern` and nobody has: behind an `#ifdef`, or with a type that the reader does not know."""
    for p in sorted((ROOT / "compiler/lib/std").rglob("*.sq")):
        for name in re.findall(r"^\s*(?:pub )?extern fn ([\w.]+)", p.read_text(), re.M):
            c = "sqx_" + (name.replace(".", "_") if "." in name else name if p.stem == "core" else f"{p.stem}_{name}")
            # `sqx_Vec_push` is a macro. The reader has a rule for it.
            if c not in have and c != "sqx_Vec_push": yield f"{p.name}: {name}"


def main():
    args = sys.argv[1:]
    if "--runtime" in args: return print("\n".join(protos(Path(args[args.index("--runtime") + 1])).values()))
    have = protos(ROOT / "compiler/lib/runtime")
    if missing := list(lacking(have)): raise SystemExit("no declaration that the reader could use for " + ", ".join(missing))
    lines = have.values()
    text = "//! What a program may call and read in the runtime. Written by tools/native_protos.py.\n"
    text += 'pub const PROTOS = """\n' + "".join(f"    {l}\n" for l in lines) + '    """\n'
    if "--check" not in args: OUT.write_text(text)
    elif not OUT.exists() or OUT.read_text() != text: raise SystemExit(f"{OUT.relative_to(ROOT)} is out of date: run tools/native_protos.py")
    print(f"{len(lines)} declarations")


if __name__ == "__main__": main()
