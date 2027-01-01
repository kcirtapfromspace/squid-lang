"""macOS arm64: python3 bench/simd/disassemble.py path/to/squidc-self

Capture actual native run images through a forwarding runner in a disposable
cache. No compiler, runtime source, or existing cache is changed.
"""
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


FORWARD = """#!/usr/bin/env python3
import os, sys
fd = int(sys.argv[2])
with open(os.environ["SAVE_IMAGE"], "wb") as out:
    out.write(os.pread(fd, os.fstat(fd).st_size, 0))
os.execv(sys.argv[0] + ".real", sys.argv)
"""


def functions(b):
    # self/src/native_blob.sq, byte offsets relative to the code section.
    assert b[:8] == b"SQARM001"
    code, constants, data, imports, fixes, names, _, _ = struct.unpack_from("<8Q", b, 8)
    pos = 72 + code + constants + data
    for _ in range(imports):
        pos += 8 + struct.unpack_from("<Q", b, pos)[0]
    pos += 24 * fixes
    for _ in range(names):
        start, end, size = struct.unpack_from("<3Q", b, pos)
        pos += 24
        name = b[pos:pos+size].decode()
        pos += size
        yield name, start, end


def check_scan(name, code):
    upper = name in ("Distinct.load", "first_high", "high", "first_trap")
    lower = name in ("low", "below")
    if upper or lower or name == "rejected_scan":
        words = {word for word, in struct.iter_unpack("<I", code)}
        assert (0x6e30aa30 in words) == upper, name
        assert (0x6e31aa30 in words) == lower, name


def inspect(compiler, root, verify=False):
    image = root / "image"
    env = dict(os.environ, SQUID_NATIVE="only", SQUID_CACHE=str(root), SAVE_IMAGE=str(image))

    def run(source, *args):
        subprocess.run([compiler, "run", source, "--", *args], env=env, check=True,
                       stdout=subprocess.DEVNULL)

    run("bench/simd/brightness.sq", "1")
    runner, = (root / "build/objects").glob("*/program")
    runner.rename(runner.with_suffix(".real"))
    runner.write_text(FORWARD)
    runner.chmod(0o755)
    runner.with_name("size").write_bytes(struct.pack("<Q", runner.stat().st_size))
    for source, args, wanted in [
        ("bench/simd/sketch.sq", ["1"], {"Distinct.load"}),
        ("bench/simd/scan.sq", ["1", "65"], {"first_high"}),
        ("tests/simd_scan.sq", [], {"high", "low", "below", "first_trap", "rejected_scan"}),
        ("bench/simd/brightness.sq", ["10"], {"brightness"}),
        ("bench/simd/flags.sq", ["10"], {"flags"}),
        ("tests/simd.sq", ["33", "0"], {"masks", "sum", "rejected"}),
    ]:
        image.unlink(missing_ok=True)
        run(source, *args)
        for name, start, end in functions(image.read_bytes()):
            if name not in wanted:
                continue
            wanted.remove(name)
            if verify:
                check_scan(name, image.read_bytes()[72+start:72+end])
            print(source, name, start, end, flush=True)
            # .incbin keeps the code bytes intact. Labels start at function offset zero.
            (root / "code.s").write_text(f'.text\n.incbin "image",{72+start},{end-start}\n')
            subprocess.run(["cc", "-c", "code.s", "-o", "code.o"], cwd=root, check=True)
            subprocess.run(["xcrun", "llvm-objdump", "-d", "code.o"], cwd=root, check=True)
        assert not wanted, wanted


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        inspect(sys.argv[1], Path(folder).resolve(), "--verify" in sys.argv[2:])
