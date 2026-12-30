"""table.py RESULT.json: the tables of the speed, compression and held-out pages, in Markdown."""
import json
import statistics as st
import sys

NAMES = {"squid": "Squid", "rust-checked": "Rust", "zig": "Zig", "blood": "Blood", "python": "Python", "c": "C", "reference": "Reference tool"}
FLATTER = ("sha256", "pidigits")  # a library's work, not the language's: see speed/README.md


def show(v):
    return "" if v is None else f"{v:.0f}" if v >= 100 else f"{v:.1f}"


def row(*cells):
    print("| " + " | ".join(cells) + " |")


def head(*cells):
    row(*cells)
    print("|---" * len(cells) + "|")


def speed(rows):
    took = {}
    for r in rows:
        if r.get("ns") and "error" not in r:
            took.setdefault(r["name"], {})[r["language"]] = st.median(r["ns"]) / 1e6
    order = [k for k in NAMES if any(k in t for t in took.values())]
    head("", *(NAMES[k] for k in order), "Squid / Rust")
    pairs = {k: t for k, t in took.items() if "squid" in t and "rust-checked" in t}
    for name, t in sorted(pairs.items(), key=lambda kv: -kv[1]["squid"] / kv[1]["rust-checked"]):
        row(name, *(show(t.get(k)) for k in order), f"{t['squid'] / t['rust-checked']:.2f}")
    print()
    head("Squid takes, as a mean over the programs with one thread", "all", "without " + " and ".join(FLATTER), "the other is faster in")
    for k in order[1:]:
        both = {n: t["squid"] / t[k] for n, t in took.items() if "squid" in t and k in t and "threaded" not in n}
        some = [v for n, v in both.items() if n not in FLATTER]
        if both:
            row("next to " + NAMES[k], f"{st.geometric_mean(both.values()):.2f}", f"{st.geometric_mean(some):.2f}", f"{sum(v > 1 for v in both.values())} of {len(both)}")


def compression(rows):
    names = {"reference": NAMES["reference"], "squid": "Squid", "rust": "Rust", **NAMES}
    total = {}
    for r in rows:
        if r.get("ns") and "error" not in r:
            codec, file, way = r["name"].split("/")
            t = total.setdefault((codec, r["language"], way), dict(ns=0, input=0, packed=0, files=0))
            t["ns"] += st.median(r["ns"])
            t["input"] += r["input_bytes"]
            t["packed"] += r.get("ratio", 0) * r["input_bytes"]
            t["files"] += 1
    head("", "", "packed to", "packs MB/s", "unpacks MB/s", "time to pack / reference", "time to unpack / reference")
    for codec in dict.fromkeys(k[0] for k in total):
        base = [total[codec, "reference", way]["ns"] for way in ("encode", "decode")]
        for lang in names:
            if (codec, lang, "encode") not in total:
                continue
            both = [total[codec, lang, way] for way in ("encode", "decode")]
            speeds = [f"{t['input'] * 1e3 / t['ns']:.0f}" for t in both]
            times = [f"{t['ns'] / b:.2f}" for t, b in zip(both, base)]
            row(codec, names[lang], f"{100 * both[0]['packed'] / both[0]['input']:.1f} %", *speeds, *times)
    print(f"\nFiles in each row: {', '.join(map(str, sorted({t['files'] for t in total.values()})))}")


def heldout(rows):
    head("", "Squid", "Rust", "Squid / Rust")
    for name, r in sorted(rows.items(), key=lambda kv: -kv[1]["ratio"]):
        row(name, show(r["squid"]["median_ms"]), show(r["rust"]["median_ms"]), f"{r['ratio']:.2f}")
    print(f"\nGeometric mean {st.geometric_mean(r['ratio'] for r in rows.values()):.2f}")


data = json.load(open(sys.argv[1]))
if "programs" in data:
    heldout(data["programs"])
for part, table in ("speed", speed), ("compression", compression):
    rows = [r for r in data.get("rows", []) if r["part"] == part]
    if rows:
        table(rows)
