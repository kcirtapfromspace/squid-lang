#!/usr/bin/env python3
"""Run from anywhere. Use fetch.py first and inspect the pinned programs."""
import argparse
import datetime
import hashlib
import json
import os
import platform
import re
import shutil
import statistics
import subprocess as sp
import sys
import tempfile
import time
import zlib
from pathlib import Path

from ports import port_c, port_zig
from fetch import ROOT, CACHE, PINS, verified, corpus

TMP = ROOT.parent / "tmp"
TOOLS = dict(
    squid="squidc", rust="cargo", zig="zig", python="python3", blood="blood", c="clang"
)
EXT = dict(squid="sq", rust="rs", zig="zig", python="py", blood="blood", c="c")
SIZES = {
    "nbody": (10000, 500000),
    "binary-trees": (8, 16),
    "mandelbrot": (128, 2048),
    "spectral-norm": (50, 500),
    "fannkuch-redux": (7, 10),
    "fasta": (3000, 500000),
}
DNA = ["reverse-complement", "k-nucleotide", "regex-redux"]
JSON = ["twitter", "citm_catalog", "canada"]
CODECS = {
    "gzip": (["gzip", "-6c"], ["gzip", "-dc"]),
    "zstd": (["zstd", "-3qc", "--single-thread"], ["zstd", "-dqc"]),
    "lz4": (
        ["lz4", "-1qc", "--single-thread"],
        ["lz4", "-dqc", "--single-thread"],
    ),
    "brotli": (["brotli", "-q", "5", "-c"], ["brotli", "-dc"]),
    "xz": (["xz", "-3c", "-T1"], ["xz", "-dc", "-T1"]),
}
DEPS = {
    "gzip": 'flate2 = "=1.1.11"',
    "zstd": 'zstd = "=0.14.6"',
    "lz4": 'lz4_flex = "=1.0.1"',
    "brotli": 'brotli = "=9.1.6"',
    "xz": 'liblzma = "=0.4.9"',
    "sha256": 'sha2 = "=0.10.9"',
    "json": 'serde_json = { version = "=1.0.157", features = ["float_roundtrip"] }',
    "regex-redux": 'regex = "=1.13.2"',
    "pidigits": 'num-bigint = "=0.5.1"',
}


def command(cmd, **kwargs):
    proc = sp.run(cmd, stdout=sp.PIPE, stderr=sp.STDOUT, text=True, **kwargs)
    if proc.returncode:
        raise ValueError(proc.stdout[:1300])
    return proc.stdout.strip()


def build(part, name, lang, tool, work, row, check=False):
    base = lang.split("-")[0]
    ext = EXT[base]
    stem = name.removesuffix("-threaded")
    local = ROOT / part
    src = local / (name + "." + ext)
    if not src.exists():
        src = local / (stem + "." + ext)
    if stem == "json" and base == "python":
        src = local / "json_io.py"
    key = stem + ("/main.blood" if base == "blood" else "." + ext)
    row["source"] = "ours"
    if not src.exists():
        if name != stem:
            key = name + "." + ext
        if key not in PINS:
            raise ValueError("no implementation")
        src = verified(key)
        row["source"] = PINS[key][1]
        if base in ("zig", "c"):
            row["adapter"] = "ports.py"
    row["sha256"] = hashlib.sha256(src.read_bytes()).hexdigest()
    if base == "python":
        row["flags"] = [tool, str(src)]
        return [tool, src]
    folder = work / (name + "-" + lang)
    folder.mkdir()
    out = folder / "trial"
    env = os.environ.copy()
    env.update(TMPDIR=str(folder), SQUID_CACHE=str(folder / "sq-cache"))
    if base == "rust":
        (folder / "src").mkdir()
        shutil.copy(src, folder / "src/main.rs")
        (folder / "Cargo.toml").write_text(
            '[package]\nname="trial"\nversion="0.1.0"\nedition="2021"\n[dependencies]\n'
            + DEPS.get(stem, "")
            + "\n"
        )
        env.update(
            CARGO_TARGET_DIR=str(folder / "target"),
            CARGO_NET_OFFLINE="true",
            CARGO_BUILD_JOBS="2",
            CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS=str(
                lang.endswith("-checked")
            ).lower(),
        )
        row["overflow_checks"] = lang.endswith("-checked")
        cmd = [tool, "build", "--release"]
        out = folder / "target/release/trial"
    elif base == "zig":
        if src.parent == CACHE:
            (folder / "main.zig").write_text(port_zig(src.read_text()))
            src = folder / "main.zig"
        cmd = [
            tool,
            "build-exe",
            src,
            "-O",
            "ReleaseFast" if lang.endswith("-fast") else "ReleaseSafe",
            "-lc",
            "-j2",
            "-femit-bin=" + str(out),
        ]
        if stem == "regex-redux":
            cmd.extend(["-L/opt/homebrew/lib", "-lpcre2-8"])
        env.update(
            ZIG_LOCAL_CACHE_DIR=str(folder / "local"),
            ZIG_GLOBAL_CACHE_DIR=str(TMP / "zig-check" if check else folder / "global"),
        )
    elif base == "blood":
        if src.parent.parent == CACHE:
            shutil.copy(verified(stem + "/package.blood"), folder)
        else:
            (folder / "package.blood").write_text(
                'Package { name: "trial", src: ".", entry: "trial.main", deps: [] }'
            )
        shutil.copy(src, folder / "main.blood")
        # Blood requires its cache outside the source checkout.
        command(["git", "init", "-q"], cwd=folder)
        env.update(
            BLOOD_CACHE_DIR=str(TMP / "blood" if check else work / (name + "-cache")),
            BLOOD_JOBS="1",
        )
        cmd = [tool, "build", "--offline", "--release", "-o", out]
        if name == "regex-redux":
            checkout = Path(os.environ.get("BLOOD_SRC", "")) / "pkg/regex"
            if not (checkout / "package.blood").exists():
                raise ValueError("set BLOOD_SRC to a local Blood tree with pkg/regex")
            row["regex_revision"] = command(["git", "rev-parse", "HEAD"], cwd=checkout)
            shutil.copytree(checkout, folder / "regex")
            (folder / "driver").mkdir()
            (folder / "main.blood").rename(folder / "driver/main.blood")
            (folder / "package.blood").unlink()
            (folder / "driver/package.blood").write_text(
                'Package { name: "trial", src: ".", entry: "trial.main", deps: [Dep { name: "regex" }] }'
            )
            (folder / "workspace.blood").write_text(
                'Workspace { members: ["driver","regex"] }'
            )
            cmd.append("trial.main")
    elif base == "c":
        source = src.read_text()
        (folder / "main.c").write_text(
            port_c(source) if src.parent == CACHE else source
        )
        cmd = [
            tool,
            "-O3",
            "-include",
            "stdlib.h",
            "-include",
            "string.h",
            folder / "main.c",
            "-lm",
            "-o",
            out,
        ]
        lib = {"json": "json-c", "sha256": "crypto", "regex-redux": "pcre2-8"}.get(stem)
        if lib:
            cmd.extend(["-I/opt/homebrew/include", "-L/opt/homebrew/lib", "-l" + lib])
    else:
        cmd = [tool, "build", src, "-o", out]
    row["flags"] = list(map(str, cmd))
    start = time.perf_counter()
    command(cmd, cwd=folder, env=env)
    if not check:
        row["build_s"] = time.perf_counter() - start
    if base == "rust":
        row["cargo_lock"] = (folder / "Cargo.lock").read_text()
    stripped = folder / "stripped"
    shutil.copy(out, stripped)
    command(["strip", stripped])
    row["bytes"] = stripped.stat().st_size
    return [out]


def execute(cmd, source, target):
    with source.open("rb") as inp, target.open("wb") as out, tempfile.TemporaryFile(
        dir=TMP
    ) as err:
        start = time.perf_counter_ns()
        with sp.Popen(cmd, stdin=inp, stdout=out, stderr=err) as p:
            _, status, usage = os.wait4(p.pid, 0)
            elapsed = time.perf_counter_ns() - start
            p.returncode = os.waitstatus_to_exitcode(status)
            if p.returncode:
                err.seek(0)
                raise ValueError(
                    f"exit {p.returncode}: " + err.read(500).decode(errors="replace")
                )
    return elapsed, usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)


def busy(load):
    return load > (os.cpu_count() or 1) * 0.5


def measure(jobs, work, opts):
    """Alternate the complete order, including both directions of a codec."""

    for turn in range(opts.rounds):
        for row, cmd, source in jobs[:: 1 if turn % 2 == 0 else -1]:
            if "error" in row:
                continue
            since = time.monotonic()
            while not opts.force and busy(os.getloadavg()[0]):
                if time.monotonic() - since > 900:
                    raise SystemExit("busy for 15 minutes, refusing to measure")
                time.sleep(5)
            try:
                ns, rss = execute(cmd, source, work / "output")
                row.setdefault("ns", []).append(ns)
                row.setdefault("rss", []).append(rss)
            except (OSError, ValueError) as exc:
                row["error"] = str(exc)


def inputs(name, work, quick):
    stem = name.removesuffix("-threaded")
    if stem in SIZES:
        yield name, Path(os.devnull), [str(SIZES[stem][not quick])] + (
            ["threads"] if stem != name else []
        )
    elif name == "pidigits":
        yield name, Path(os.devnull), ["100" if quick else "10000"]
    elif name == "json":
        for file in JSON:
            yield "json/" + file, verified(file + ".json"), []
    else:
        path = work / "input"
        if name in DNA:
            execute(
                [sys.executable, verified("fasta.py"), "1500" if quick else "200000"],
                Path(os.devnull),
                path,
            )
        elif name == "sort":
            with path.open("w") as f:
                for i in range(2000 if quick else 500000):
                    print(i * 7919 % 251, i * 104729 % 1000003, file=f)
        else:
            data = re.findall(rb"[a-zA-Z]+", verified("twitter.json").read_bytes())
            path.write_bytes((b" ".join(data) + b"\n") * (1 if quick else 100))
        yield name, path, []


def json_value(data):
    def unique(items):
        obj = dict(items)
        if len(obj) != len(items):
            raise ValueError("duplicate JSON key")
        return obj

    # Keep true distinct from 1, but accept 1.0 for 1. Preserve large integers.
    def number(s):
        return ("number", float(s) if "." in s or "e" in s.lower() else int(s))

    return json.loads(
        data, object_pairs_hook=unique, parse_int=number, parse_float=number
    )


def speed(name, programs, work, opts, rows):
    for label, path, args in inputs(name, work, opts.quick):
        if opts.only in JSON and label != "json/" + opts.only:
            continue
        jobs = []
        expected = json.loads((ROOT / "expected.json").read_text()).get(
            name.removesuffix("-threaded")
        )
        for info, cmd in programs:
            row = dict(info, name=label, args=args, input_bytes=path.stat().st_size)
            rows.append(row)
            if not cmd:
                continue
            target = work / row["language"]
            try:
                execute(cmd + args, path, target)
                data = target.read_bytes()
                row["output"] = hashlib.sha256(data).hexdigest()
                if name == "json":
                    if json_value(data) != json_value(path.read_bytes()):
                        raise ValueError("JSON changed")
                else:
                    digest = row["output"]
                    # The full fixture has exactly 301375 T bases out of 1000000.
                    # At three decimals 30.1375 is a tie. Retain the raw hash.
                    if (
                        name == "k-nucleotide"
                        and not opts.quick
                        and b"\nT 30.138\n" in data
                    ):
                        row["rounding"] = "30.1375 printed as 30.138"
                        digest = hashlib.sha256(
                            data.replace(b"\nT 30.138\n", b"\nT 30.137\n")
                        ).hexdigest()
                    if not expected or digest != expected[not opts.quick]:
                        raise ValueError("differs from pinned Python output")
                row["verified"] = True
                jobs.append((row, cmd + args, path))
            except (OSError, ValueError) as exc:
                row["error"] = str(exc)
        measure(jobs, work, opts)


def compression(name, programs, work, opts, rows):
    enc, dec = CODECS[name]
    for path in corpus():
        ref = work / "reference"
        execute(enc, path, ref)
        jobs = []
        for info, cmd in programs + [
            ({"language": "reference", "flags": [enc, dec], "part": "compression"}, [])
        ]:
            common = dict(info, input_bytes=path.stat().st_size)
            title = name + "/" + path.name
            c = dict(common, name=title + "/encode")
            d = dict(common, name=title + "/decode")
            rows.extend([c, d])
            if cmd is None:
                continue
            pack, unpack = (cmd + ["c"], cmd + ["d"]) if cmd else (enc, dec)
            packed = work / "packed"
            raw = work / "raw"
            check = "encode"
            try:
                execute(pack, path, packed)
                c["ratio"] = packed.stat().st_size / path.stat().st_size
                for check, reader, file in [
                    ("roundtrip", unpack, packed),
                    ("ref_reads", dec, packed),
                    ("reads_ref", unpack, ref),
                ]:
                    execute(reader, file, raw)
                    c[check] = d[check] = raw.read_bytes() == path.read_bytes()
                    if not c[check]:
                        raise ValueError(check + " differs")
                jobs.extend([(c, pack, path), (d, unpack, ref)])
            except (ValueError, OSError) as exc:
                c["error"] = d["error"] = check + ": " + str(exc)
        measure(jobs, work, opts)


def iqr(ns):
    if len(ns) < 2:
        return 0
    quartiles = statistics.quantiles(ns, method="inclusive")
    return quartiles[2] - quartiles[0]


def report(result):
    rows = result["rows"]
    med = statistics.median
    times = {
        (r["name"], r["language"]): med(r["ns"])
        for r in rows
        if "ns" in r and "error" not in r
    }
    spreads = {
        (r["name"], r["language"]): iqr(r["ns"])
        for r in rows
        if "ns" in r and "error" not in r
    }

    def loss(r):
        name = r["name"]
        ref = times.get((name, "reference"), times.get((name, "rust-checked")))
        if ref and (name, "squid") in times:
            return times[name, "squid"] / ref
        return 0

    def same(r):
        case = r["name"]
        ref = (
            (case, "reference")
            if (case, "reference") in times
            else (case, "rust-checked")
        )
        squid = (case, "squid")
        return bool(
            loss(r)
            and abs(times[squid] - times[ref]) < max(spreads[squid], spreads[ref])
        )

    print("# Squid trials", result["date"], result["machine"])
    print(
        "Diagnostic run" if result["diagnostic"] else "Full inputs",
        result["rounds"],
        "rounds\n",
    )
    print(" · ".join(result["versions"].values()), "\n")
    if result.get("missing"):
        print("Unavailable tools", ", ".join(result["missing"]), "\n")
    print(
        "Speed baseline is checked Rust. Compression baseline is the reference CLI. Ratio is packed bytes divided by input bytes.\n"
    )
    paired = {
        r["name"]: loss(r)
        for r in rows
        if r["language"] == "squid"
        and r["name"].split("/")[0] not in CODECS
        and not r["name"].endswith("-threaded")
        and loss(r)
    }
    if paired:
        print(
            f"Paired speed geometric mean {statistics.geometric_mean(paired.values()):.3f}× over {len(paired)} single-threaded inputs. Missing pairs are excluded.\n"
        )
    print(
        "|Case|Language|Median ms|IQR ms|Peak MiB|Stripped B|Build s|Ratio|MiB/s|Squid / baseline|Status|"
    )
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|")
    for r in sorted(
        rows,
        key=lambda r: (0 if loss(r) > 1 and not same(r) else 1, -loss(r), r["name"]),
    ):
        ns = r.get("ns", [])
        cells = [""] * 3
        rate = ""
        if ns and "error" not in r:
            cells = [
                f"{med(ns)/1e6:.3f}",
                f"{iqr(ns)/1e6:.3f}",
                f'{max(r["rss"])/2**20:.2f}',
            ]
            if r["name"].split("/")[0] in CODECS:
                rate = round(r["input_bytes"] * 1e9 / med(ns) / 2**20, 2)
        label = r["language"] + (
            " (ours)" if r.get("source") == "ours" and "flags" in r else ""
        )
        print(
            "",
            r["name"],
            label,
            *cells,
            r.get("bytes", ""),
            round(r.get("build_s", 0), 3) or "",
            round(r.get("ratio", 0), 4) or "",
            rate,
            ("same" if same(r) else round(loss(r), 3) or "")
            if r["language"] == "squid"
            else "",
            r.get("error", r.get("rounding", "verified" if not ns else "ok"))
            .replace("|", "/")
            .replace("\n", " ")[:110],
            "",
            sep="|",
        )


def plain(text):
    """A result without the folders of the machine that made it."""
    text = text.replace(str(ROOT.parent), ".").replace(str(Path.home()), "~")
    text = re.sub(r"\./tmp/tmp\w+/", "tmp/", text)
    tools = "|".join((*TOOLS.values(), "brotli", "gzip", "lz4", "xz", "zstd"))
    return re.sub(rf'"[/~.][^"]*/({tools})"', r'"\1"', text)


def main():
    if sys.argv[1:2] == ["report"]:
        if len(sys.argv) != 3:
            raise SystemExit("usage: run.py report FILE")
        return report(json.loads(Path(sys.argv[2]).read_text()))
    p = argparse.ArgumentParser()
    p.add_argument("parts", nargs="*", default=["speed", "compression"])
    p.add_argument("--only")
    p.add_argument("--quick", action="store_true")
    p.add_argument("--check", action="store_true", help="validate outputs only")
    p.add_argument("--force", action="store_true")
    p.add_argument("--languages", default=",".join(TOOLS))
    p.add_argument("--rounds", type=int)
    opts = p.parse_args()
    if opts.rounds is None:
        opts.rounds = 2 if opts.quick else 10
    if opts.rounds < (1 if opts.quick else 10):
        p.error("use --quick for fewer than ten rounds")
    if opts.check:
        opts.rounds = 0
    load = os.getloadavg()[0]
    if busy(load) and not (opts.force or opts.check):
        p.error(f"busy (load {load:.2f}), use --force for diagnostics")
    TMP.mkdir(exist_ok=True)
    os.environ["BLOOD_CACHE_DIR"] = str(TMP / "blood")
    tools = {}
    versions = {}
    missing = []
    for lang in opts.languages.split(","):
        base = lang.split("-")[0]
        if lang not in (*TOOLS, "zig-fast", "rust-checked"):
            p.error(lang)
        variable = "CC" if base == "c" else base.upper()
        tool = shutil.which(os.getenv(variable, TOOLS[base]))
        if not tool or (base == "rust" and not shutil.which("rustc")):
            missing.append(lang)
            print("missing", lang, file=sys.stderr)
            continue
        tool = os.path.abspath(tool)
        versions[base] = command(
            [tool, "version" if base == "zig" else "--version"]
        ).splitlines()[0]
        if base == "rust":
            versions["rustc"] = command(["rustc", "--version"])
        tools[lang] = tool
        if lang == "rust":
            tools["rust-checked"] = tool
    cases = dict(
        speed=[
            *SIZES,
            *DNA,
            "pidigits",
            "words",
            "sort",
            "sha256",
            "json",
            "mandelbrot-threaded",
            "binary-trees-threaded",
        ],
        compression=list(CODECS),
    )
    if "compression" in opts.parts:
        versions["zlib"] = zlib.ZLIB_RUNTIME_VERSION
        for codec, (encoder, _) in CODECS.items():
            if shutil.which(encoder[0]):
                versions[codec] = command([encoder[0], "--version"]).splitlines()[0]
            else:
                print("missing reference", codec, file=sys.stderr)
                cases["compression"].remove(codec)
    rows = []
    now = datetime.datetime.now().astimezone()
    result = dict(
        date=now.isoformat(),
        machine=platform.platform(),
        cpus=os.cpu_count(),
        options=vars(opts),
        pins=PINS,
        missing=missing,
        versions=versions,
        load=load,
        rounds=opts.rounds,
        diagnostic=opts.quick or opts.force or opts.check,
        rows=rows,
    )
    for part in opts.parts:
        if part not in cases:
            p.error("unknown part " + part)
        for name in cases[part]:
            if (
                opts.only
                and opts.only != name
                and not (name == "json" and opts.only in JSON)
            ):
                continue
            print("checking", name, file=sys.stderr, flush=True)
            with tempfile.TemporaryDirectory(dir=TMP) as temp:
                work = Path(temp)
                programs = []
                for lang, tool in tools.items():
                    if part == "compression" and lang in ("c", "rust-checked"):
                        continue
                    row = dict(
                        language=lang,
                        part=part,
                        comparison="best safe candidate"
                        if part == "speed"
                        else "codec",
                    )
                    try:
                        cmd = build(part, name, lang, tool, work, row, opts.check)
                    except (ValueError, OSError) as exc:
                        row["error"] = str(exc)
                        cmd = None
                    programs.append((row, cmd))
                (speed if part == "speed" else compression)(
                    name, programs, work, opts, rows
                )
    if not rows:
        p.error("no matching cases")
    path = ROOT / "results" / f"{now:%Y%m%dT%H%M%S%f}.json"
    path.parent.mkdir(exist_ok=True)
    path.write_text(plain(json.dumps(result, indent=2)) + "\n")
    print(path, file=sys.stderr)
    report(result)
    failures = [
        r
        for r in rows
        if "error" in r and r["error"] != "no implementation"
    ]
    if failures:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
