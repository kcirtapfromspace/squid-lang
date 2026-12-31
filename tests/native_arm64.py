"""Forced native tests on Apple silicon. Run from the repository root."""
import os
import re
import struct
import subprocess
from pathlib import Path

tmp = Path(".cache/native").resolve()
tmp.mkdir(parents=True, exist_ok=True)
os.environ["SQUID_CACHE"] = str(tmp)
root = Path(__file__).resolve().parents[1]
worktrees = root.parent if root.parent.name == "wt" else root / ".tools/wt"
sc = worktrees / "self/zig-out/bin/squidc-self"
src = Path("self/src")


def run(*args):
    subprocess.run(args, check=True, timeout=120)


def encoder():
    source = (src / "native_arm64.sq").read_text()
    vectors = {"jump(-16)": "b .-16", "skip(6)": "b.vs .+8", "boolean(9, 11)": "cset x9,lt"}
    for name, asm in re.findall(r"^const (\w+) = 0x\w+ // (.*)", source, re.M):
        expr = dict(FCMP="tri(FCMP,0,13,23)", MSUB="tri(MSUB,9,13,23) | (12 << 10)",
                    ADD_SP="tri(ADD_SP,9,31,23)", LITERAL="LITERAL | 9").get(name)
        if not expr:
            if name in ("MOVK", "MOVZ"):
                expr = f"wide({name},9,32769,3)"
            elif "#7" in asm or "[x13" in asm:
                expr = f"imm({name},9,13,7)"
            elif "23" in asm:
                expr = f"tri({name},9,13,23)"
            elif "13" in asm:
                expr = f"rr({name},9,13)"
            else:
                expr = name
        vectors[expr] = asm
    assert len(vectors) >= 64
    (tmp / "check.s").write_text(".text\n" + "\n".join(vectors.values()) + "\n")
    run("cc", "-c", tmp / "check.s", "-o", tmp / "check.o")
    obj = (tmp / "check.o").read_bytes()
    pos = obj.index(b"__text\0")
    size, offset = struct.unpack_from("<QI", obj, pos + 40)
    (tmp / "native_ir.sq").write_bytes((src / "native_ir.sq").read_bytes())
    body = "\n".join(f"word(mut out, {expr})" for expr in vectors)
    (tmp / "check.sq").write_text('import "std/fs"\n' + source + f"""
fn main() !fs !alloc !panic {{
let out: Vec(u8) = []
{body}
fs.write("{tmp}/bytes",out).unwrap()
}}
""")
    run(sc, "run", tmp / "check.sq")
    actual = (tmp / "bytes").read_bytes()
    assert len(actual) == size
    for i, asm in enumerate(vectors.values()):
        assert actual[i*4:i*4+4] == obj[offset+i*4:offset+i*4+4], asm
    print(len(vectors), "assembler comparisons")


def execute():
    runner = tmp / "runner"
    tester = tmp / "tester"
    flags = ["cc", "-Wall", "-Wextra", "-Werror", "-O1", "-fno-omit-frame-pointer", "compiler/lib/runtime/runner.c"]
    run(*flags, "-o", runner)
    header = Path("self/tests/arm_abi.h").resolve()
    run(*flags, f'-DSQ_RUNNER_TEST="{header}"', "-o", tester)
    run(sc, "run", "self/tests/arm.sq")
    assert subprocess.check_output([runner, tmp / "plain.bin"], timeout=10) == b"42\n"
    for name in ("numbers", "abi", "pressure", "far"):
        run(tester, tmp / f"{name}.bin")

    def result(path, status, message):
        p = subprocess.run([runner, path], capture_output=True, timeout=10)
        assert p.returncode == status and message in p.stderr, p

    result(tmp / "trace.bin", 134, b"trap: deliberate\n  from inner\n  from main\n")
    result(tmp / "abi.bin", 126, b"unknown import")
    trace = (tmp / "trace.bin").read_bytes()
    code, ro, rw, imports, fixes = struct.unpack_from("<5Q", trace, 8)
    assert imports == 1 and fixes >= 2
    start = 72 + code + ro + rw + 8 + len("sq_trap")
    bad = tmp / "invalid.bin"
    for at, value, reason in [(start, code-4, b"fix location"),
                              (start+8, imports, b"fix import"),
                              (64, code, b"image header")]:
        buf = bytearray(trace)
        struct.pack_into("<Q", buf, at, value)
        bad.write_bytes(buf)
        result(bad, 126, reason)
    bad.write_bytes(trace[:-1])
    result(bad, 126, b"short image")
    print("native execution, trap frames and loader checks passed")


if __name__ == "__main__":
    encoder()
    execute()
