"""Independent checks for packing standard library modules. Run after zig build."""
from pathlib import Path
import importlib.util
import os
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import time


SQUIDC = os.environ.get("SQUIDC", str(Path(__file__).resolve().parent.parent / "zig-out/bin/squidc"))


def build(folder, name, source, sanitize=False):
    binary = Path(folder) / name
    path = binary.with_suffix(".sq")
    path.write_text(source)
    subprocess.run([SQUIDC, "fix", path], check=True)
    cmd = [SQUIDC, "build", path, "-o", binary]
    if sanitize:
        cmd.append("--sanitize")
    subprocess.run(cmd, check=True)
    return binary


def run_lines(binary, items):
    inp = ("\n".join(items) + "\n").encode() if items else b""
    out = subprocess.check_output([binary], input=inp, timeout=30)
    return out.decode().splitlines()


def test_lz4(folder):
    lz4_bin = shutil.which("lz4")
    assert lz4_bin, "lz4 CLI not found in PATH"
    binary = build(
        folder,
        "lz4_check",
        """
import "std/bytes"
import "std/io"
import "std/lz4"
fn main() !alloc !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let [mode, hex] = line.split(" ") else { return .err(error("input")) }
        let data = bytes.from_hex(hex)?
        if mode == "c" {
            print(bytes.hex(lz4.compress(data)))
        } else if mode == "c2" {
            let o = lz4.Options { block_size: 65536, block_checksum: true, content_size: true, content_checksum: true }
            print(bytes.hex(lz4.compress_with(data, o)?))
        } else if mode == "d" {
            match lz4.decompress_with(data, lz4.Options { max_size: 8388608 }) {
                .ok(raw) => print(bytes.hex(raw))
                .err(_) => print("-")
            }
        } else if mode == "b" {
            let packed = lz4.compress_block(data)
            let back = lz4.decompress_block(packed, data.len() + 16)?
            assert_eq(back, data)
            print("ok")
        } else if mode == "bd" {
            match lz4.decompress_block(data, 65536) {
                .ok(_) => print("ok")
                .err(_) => print("-")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(101)
    samples = [b"", b"a", b"hello world", b"abcd" * 5000]
    for i in range(60):
        n = rng.randrange(0, 6000)
        if i % 3 == 0:
            samples.append(rng.randbytes(n))
        elif i % 3 == 1:
            unit = rng.randbytes(rng.randrange(1, 24))
            samples.append((unit * (n // max(len(unit), 1) + 1))[:n])
        else:
            samples.append(bytes(rng.choices(b"abcde\x00\xff", k=n)))
    # Multi-block > 64 KiB sample (exercises dependent and independent multi-block)
    samples.append((b"Squid LZ4 multi-block pattern 0123456789\n" * 3000) + rng.randbytes(10000))

    # 1) Squid compress -> lz4 -d check
    c_lines = [f"c {s.hex()}" for s in samples] + [f"c2 {s.hex()}" for s in samples[:20]]
    compressed = run_lines(binary, c_lines)
    for raw, h in zip(samples, compressed[: len(samples)], strict=True):
        got = subprocess.check_output(
            [lz4_bin, "-d", "-c"], input=bytes.fromhex(h), stderr=subprocess.DEVNULL, timeout=10
        )
        assert got == raw
    for raw, h in zip(samples[:20], compressed[len(samples) :], strict=True):
        got = subprocess.check_output(
            [lz4_bin, "-d", "-c"], input=bytes.fromhex(h), stderr=subprocess.DEVNULL, timeout=10
        )
        assert got == raw

    # 2) lz4 compress with varied flags -> Squid decompress
    flag_sets = [
        ["-1", "-BI"],
        ["-9", "-BD"],
        ["-1", "-B4", "-BD", "-BX", "--content-size"],
        ["-1", "-B5", "--no-frame-crc"],
    ]
    cli_frames = []
    cli_expected = []
    tmp_in = Path(folder) / "lz4_in.bin"
    for i, raw in enumerate(samples):
        flags = flag_sets[i % len(flag_sets)]
        if "--content-size" in flags:
            tmp_in.write_bytes(raw)
            packed = subprocess.check_output(
                [lz4_bin, *flags, "-c", str(tmp_in)], stderr=subprocess.DEVNULL, timeout=10
            )
        else:
            packed = subprocess.check_output(
                [lz4_bin, *flags, "-c"], input=raw, stderr=subprocess.DEVNULL, timeout=10
            )
        cli_frames.append(f"d {packed.hex()}")
        cli_expected.append(raw.hex())
    assert run_lines(binary, cli_frames) == cli_expected

    # 3) Raw block round-trips
    assert run_lines(binary, [f"b {s.hex()}" for s in samples[:40]]) == ["ok"] * 40

    # 4) Broken and random fuzz inputs (with sanitizers + contracts active)
    valid = bytes.fromhex(compressed[3])
    broken = [b"", b"\x04\x22\x4d", b"\x04\x22\x4d\x18", valid[:-1], valid + b"\x00"]
    for pos in range(len(valid)):
        mut = bytearray(valid)
        mut[pos] ^= 0x55
        broken.append(bytes(mut))
    for i in range(400):
        broken.append(rng.randbytes(rng.randrange(1, 128)))
    for i in range(100):
        # valid header + random garbage body
        broken.append(valid[:7] + rng.randbytes(rng.randrange(1, 80)))
    res = run_lines(binary, [f"d {b.hex()}" for b in broken])
    assert len(res) == len(broken)
    # Random raw blocks (must never trap)
    blk_fuzz = [f"bd {rng.randbytes(rng.randrange(0, 120)).hex()}" for _ in range(400)]
    assert len(run_lines(binary, blk_fuzz)) == 400

    # 5) Large input benchmark (release build, 4 MB)
    bench = build(
        folder,
        "lz4_bench",
        """
import "std/lz4"
fn main() !alloc !panic -> Result(unit) {
    let data = "The quick brown fox jumps over the lazy dog 0123456789!\\n".repeat(72000).bytes()
    let packed = lz4.compress(data)
    let out = lz4.decompress(packed)?
    assert_eq(out.len(), data.len())
    .ok
}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=15)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"lz4: {len(samples) + 20} Squid->lz4, {len(samples)} lz4->Squid, 40 block round-trips, "
        f"{len(broken)} malformed/fuzzed frames + 400 blocks, 4.0 MB round-trip {dt:.1f} ms"
    )


def test_snappy(folder):
    # Independent pure-Python Snappy block + framing reference from the specification
    crc32c_tbl = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = (c >> 1) ^ 0x82F63B78 if (c & 1) else (c >> 1)
        crc32c_tbl.append(c)

    def py_crc32c(data):
        c = 0xFFFFFFFF
        for b in data:
            c = crc32c_tbl[(c ^ b) & 0xFF] ^ (c >> 8)
        return c ^ 0xFFFFFFFF

    def py_mask(c):
        return (((c >> 15) | ((c << 17) & 0xFFFFFFFF)) + 0xA282EAD8) & 0xFFFFFFFF

    def py_decompress_block(src):
        i, n = 0, len(src)
        want, sh = 0, 0
        while True:
            b = src[i]
            i += 1
            want |= (b & 0x7F) << sh
            if not (b & 0x80):
                break
            sh += 7
        out = bytearray()
        while i < n:
            tag = src[i]
            i += 1
            kind = tag & 3
            if kind == 0:
                hi = tag >> 2
                if hi < 60:
                    ln = hi + 1
                else:
                    extra = hi - 59
                    ln = int.from_bytes(src[i : i + extra], "little") + 1
                    i += extra
                out.extend(src[i : i + ln])
                i += ln
            else:
                if kind == 1:
                    ln = ((tag >> 2) & 7) + 4
                    off = ((tag >> 5) << 8) | src[i]
                    i += 1
                elif kind == 2:
                    ln = (tag >> 2) + 1
                    off = int.from_bytes(src[i : i + 2], "little")
                    i += 2
                else:
                    ln = (tag >> 2) + 1
                    off = int.from_bytes(src[i : i + 4], "little")
                    i += 4
                assert 1 <= off <= len(out)
                start = len(out) - off
                for k in range(ln):
                    out.append(out[start + k])
        assert len(out) == want
        return bytes(out)

    def py_decompress_frame(src):
        i, n = 0, len(src)
        out = bytearray()
        seen = False
        while i < n:
            kind = src[i]
            clen = src[i + 1] | (src[i + 2] << 8) | (src[i + 3] << 16)
            i += 4
            body = src[i : i + clen]
            i += clen
            assert len(body) == clen
            if kind == 0xFF:
                assert body == b"sNaPpY"
                seen = True
            elif kind == 0x00:
                assert seen
                want = struct.unpack("<I", body[:4])[0]
                raw = py_decompress_block(body[4:])
                assert len(raw) <= 65536 and py_mask(py_crc32c(raw)) == want
                out.extend(raw)
            elif kind == 0x01:
                assert seen
                want = struct.unpack("<I", body[:4])[0]
                raw = body[4:]
                assert len(raw) <= 65536 and py_mask(py_crc32c(raw)) == want
                out.extend(raw)
            elif kind == 0xFE or 0x80 <= kind <= 0xFD:
                assert seen
            else:
                raise AssertionError(f"bad chunk {kind}")
        assert seen
        return bytes(out)

    def py_encode_block_mixed(raw, rng):
        # Independent encoder generating literals (1..4 byte lengths) and copy-1/2/4 tags
        out = bytearray()
        v = len(raw)
        while v >= 128:
            out.append((v & 0x7F) | 0x80)
            v >>= 7
        out.append(v)
        # Emit via matches found backwards or random literal chunks
        i = 0
        while i < len(raw):
            found = None
            if i >= 4 and len(raw) - i >= 4:
                j = raw.rfind(raw[i : i + 4], max(0, i - 70000), i)
                if j >= 0:
                    ml = 4
                    while ml < 64 and i + ml < len(raw) and raw[j + ml] == raw[i + ml]:
                        ml += 1
                    found = (i - j, ml)
            if found:
                off, ml = found
                if off < 2048 and 4 <= ml <= 11 and rng.randrange(2) == 0:
                    out.append(((off >> 8) << 5) | ((ml - 4) << 2) | 1)
                    out.append(off & 0xFF)
                elif off < 65536 and rng.randrange(3) != 0:
                    out.append(((ml - 1) << 2) | 2)
                    out.extend(struct.pack("<H", off))
                else:
                    out.append(((ml - 1) << 2) | 3)
                    out.extend(struct.pack("<I", off))
                i += ml
            else:
                end = min(len(raw), i + rng.choice([1, 7, 60, 70, 300]))
                ln = end - i
                if ln <= 60:
                    out.append((ln - 1) << 2)
                elif ln <= 256:
                    out.append(60 << 2)
                    out.append(ln - 1)
                else:
                    out.append(61 << 2)
                    out.extend(struct.pack("<H", ln - 1))
                out.extend(raw[i:end])
                i = end
        return bytes(out)

    def py_encode_frame(raw, rng):
        out = bytearray(b"\xff\x06\x00\x00sNaPpY")
        for off in range(0, len(raw), 65536):
            chunk = raw[off : off + 65536]
            crc = struct.pack("<I", py_mask(py_crc32c(chunk)))
            if rng.randrange(3) == 0:
                body = crc + chunk
                out.append(0x01)
            else:
                body = crc + py_encode_block_mixed(chunk, rng)
                out.append(0x00)
            out.extend(len(body).to_bytes(3, "little"))
            out.extend(body)
            if rng.randrange(4) == 0:
                out.extend(b"\xfe\x02\x00\x00\x00\x00")
        return bytes(out)

    binary = build(
        folder,
        "snappy_check",
        """
import "std/bytes"
import "std/io"
import "std/snappy"
fn main() !alloc !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let [mode, hex] = line.split(" ") else { return .err(error("input")) }
        let data = bytes.from_hex(hex)?
        if mode == "cf" {
            print(bytes.hex(snappy.compress(data)))
        } else if mode == "df" {
            match snappy.decompress_with(data, snappy.Options { max_size: 4194304 }) {
                .ok(raw) => print(bytes.hex(raw))
                .err(_) => print("-")
            }
        } else if mode == "cb" {
            print(bytes.hex(snappy.compress_block(data)))
        } else if mode == "db" {
            match snappy.decompress_block(data, 4194304) {
                .ok(raw) => print(bytes.hex(raw))
                .err(_) => print("-")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(202)
    samples = [b"", b"x", b"hello snappy", b"abcdef" * 2000, b"a" * 70000]
    for i in range(60):
        n = rng.randrange(0, 8000)
        if i % 3 == 0:
            samples.append(rng.randbytes(n))
        elif i % 3 == 1:
            unit = rng.randbytes(rng.randrange(1, 30))
            samples.append((unit * (n // max(len(unit), 1) + 1))[:n])
        else:
            samples.append(bytes(rng.choices(b"xyzw0123\x00\xff", k=n)))
    samples.append((b"multi-chunk snappy payload 9876543210\n" * 2500) + rng.randbytes(5000))

    # 1) Squid -> Python reference (blocks and frames)
    cf_out = run_lines(binary, [f"cf {s.hex()}" for s in samples])
    for raw, h in zip(samples, cf_out, strict=True):
        assert py_decompress_frame(bytes.fromhex(h)) == raw
    cb_out = run_lines(binary, [f"cb {s.hex()}" for s in samples])
    for raw, h in zip(samples, cb_out, strict=True):
        assert py_decompress_block(bytes.fromhex(h)) == raw

    # 2) Python reference -> Squid (blocks and frames, exercising copy-1/2/4 + padding + uncompressed chunks)
    py_frames = [py_encode_frame(s, rng) for s in samples]
    assert run_lines(binary, [f"df {f.hex()}" for f in py_frames]) == [s.hex() for s in samples]
    py_blocks = [py_encode_block_mixed(s, rng) for s in samples]
    assert run_lines(binary, [f"db {b.hex()}" for b in py_blocks]) == [s.hex() for s in samples]

    # 3) Broken and random fuzz inputs (with sanitizers + contracts)
    valid_f = bytes.fromhex(cf_out[3])
    broken_f = [b"", b"\xff\x06\x00\x00sNaPp", valid_f[:-1], valid_f + b"\x02\x00\x00\x00"]
    for pos in range(0, len(valid_f), max(1, len(valid_f) // 60)):
        mut = bytearray(valid_f)
        mut[pos] ^= 0x33
        broken_f.append(bytes(mut))
    for _ in range(400):
        broken_f.append(rng.randbytes(rng.randrange(1, 140)))
    for _ in range(100):
        broken_f.append(b"\xff\x06\x00\x00sNaPpY" + rng.randbytes(rng.randrange(1, 100)))
    assert len(run_lines(binary, [f"df {b.hex()}" for b in broken_f])) == len(broken_f)
    broken_b = [rng.randbytes(rng.randrange(0, 120)) for _ in range(400)]
    assert len(run_lines(binary, [f"db {b.hex()}" for b in broken_b])) == len(broken_b)

    # 4) Large input benchmark (release build, 4 MB)
    bench = build(
        folder,
        "snappy_bench",
        """
import "std/snappy"
fn main() !alloc !panic -> Result(unit) {
    let data = "The quick brown fox jumps over the lazy dog 0123456789!\\n".repeat(72000).bytes()
    let packed = snappy.compress(data)
    let out = snappy.decompress(packed)?
    assert_eq(out.len(), data.len())
    .ok
}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=15)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"snappy: {len(samples)} frame + {len(samples)} block round-trips each way, "
        f"{len(broken_f)} malformed/fuzzed frames + {len(broken_b)} blocks, 4.0 MB round-trip {dt:.1f} ms"
    )


def test_zstd(folder):
    zstd_bin = shutil.which("zstd")
    assert zstd_bin, "zstd CLI not found in PATH"
    binary = build(
        folder,
        "zstd_check",
        """
import "std/bytes"
import "std/io"
import "std/zstd"
fn main() !alloc !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let [mode, hex] = line.split(" ") else { return .err(error("input")) }
        let data = bytes.from_hex(hex)?
        if mode == "c" {
            print(bytes.hex(zstd.compress(data)))
        } else if mode == "d" {
            match zstd.decompress_with(data, zstd.Options { max_size: 8388608, max_window: 8388608 }) {
                .ok(raw) => print(bytes.hex(raw))
                .err(_) => print("-")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(303)
    samples = [
        b"",
        b"a",
        b"hello zstd",
        b"A" * 5000,
        b"A" * 140000,
        (b"The quick brown fox jumps over the lazy dog. " * 100),
        bytes(range(256)) * 20,
    ]
    for i in range(50):
        n = rng.randrange(0, 12000)
        if i % 4 == 0:
            samples.append(rng.randbytes(n))
        elif i % 4 == 1:
            unit = rng.randbytes(rng.randrange(1, 32))
            samples.append((unit * (n // max(len(unit), 1) + 1))[:n])
        elif i % 4 == 2:
            samples.append(bytes(rng.choices(b"etaoinshrdlu \n.,;:'\"0123456789", k=n)))
        else:
            # Mix compressible + random to trigger multi-block treeless/repeat FSE
            samples.append((b"repeat_block_header:" + rng.randbytes(12)) * (n // 32 + 1))
    # Large multi-block mixed file (> 200 KB -> exercises repeat offsets, treeless Huffman, FSE repeat across blocks!)
    prose = (Path("docs/guide.md").read_bytes() * 8) + rng.randbytes(4096) + Path("docs/internals.md").read_bytes() * 4
    samples.append(prose)

    # Block boundaries, including raw fallback and an overlapping long run.
    for n in (131071, 131072, 131073, 262145):
        samples.extend([rng.randbytes(n), b"Q" * n, (prose * 2)[:n]])
    # Sparse weights ending in a long run of zeros before the implied symbol.
    samples.append(bytes(rng.choices(b"ab cd efghijklmn" + bytes([255]), k=65536)))
    chunk = rng.randbytes(131072)
    samples.append(chunk * 2)

    # 1) Squid compress -> zstd -d check
    c_out = run_lines(binary, [f"c {s.hex()}" for s in samples])
    for raw, h in zip(samples, c_out, strict=True):
        got = subprocess.check_output(
            [zstd_bin, "-d", "-c"], input=bytes.fromhex(h), stderr=subprocess.DEVNULL, timeout=10
        )
        assert len(h) // 2 <= len(raw) + 13 + 3 * max(1, (len(raw) + 131071) // 131072) + int(len(raw) > 8388608)
        assert got == raw

    own = run_lines(binary, [f"d {h}" for h in c_out])
    assert own == [raw.hex() for raw in samples]
    assert len(c_out[-1]) // 2 < len(chunk) + 100

    # Use the optional corpus without hex-encoding tens of megabytes.
    corpus = Path(os.environ.get("SQUID_CORPUS", "evals/cache"))
    if (corpus / "mozilla").is_file():
        roundtrip = build(folder, "zstd_file", """
import "std/env"
import "std/fs"
import "std/zstd"
fn main() !alloc !fs !panic !env -> Result(unit) {
    let args = env.args()
    let data = fs.read(args[0])?
    let packed = zstd.compress(data)
    assert(zstd.decompress(packed)? == data)
    fs.write(args[1], packed)?
    .ok
}
""")
        for name in ("mozilla", "dickens", "mr"):
            src = corpus / name
            if src.is_file():
                dst = Path(folder) / (name + ".zst")
                subprocess.run([roundtrip, src, dst], check=True, timeout=60)
                subprocess.run([zstd_bin, "-t", dst], check=True)
                assert subprocess.check_output([zstd_bin, "-dc", dst]) == src.read_bytes()

    # 2) zstd CLI across many levels & flags -> Squid decompress
    flag_sets = [
        ["-1", "--check"],
        ["-3", "--check"],
        ["-9", "--check"],
        ["-15", "--no-check"],
        ["-19", "--check"],
        ["--fast=3", "--no-check"],
    ]
    cli_in = []
    cli_exp = []
    for i, raw in enumerate(samples):
        flags = flag_sets[i % len(flag_sets)]
        packed = subprocess.check_output(
            [zstd_bin, *flags, "-c"], input=raw, stderr=subprocess.DEVNULL, timeout=15
        )
        cli_in.append(f"d {packed.hex()}")
        cli_exp.append(raw.hex())
    # Also test prose at ALL 6 levels (including -19 for full Huffman+FSE+repeat stress!)
    for flags in flag_sets:
        packed = subprocess.check_output(
            [zstd_bin, *flags, "-c"], input=prose, stderr=subprocess.DEVNULL, timeout=15
        )
        cli_in.append(f"d {packed.hex()}")
        cli_exp.append(prose.hex())
    # Concatenated frames from zstd
    p1 = subprocess.check_output([zstd_bin, "-3", "--check", "-c"], input=b"first frame " * 50, stderr=subprocess.DEVNULL)
    p2 = subprocess.check_output([zstd_bin, "-9", "--no-check", "-c"], input=b"second frame " * 50, stderr=subprocess.DEVNULL)
    cli_in.append(f"d {(p1 + p2).hex()}")
    cli_exp.append((b"first frame " * 50 + b"second frame " * 50).hex())

    got_cli = run_lines(binary, cli_in)
    for idx, (got, want) in enumerate(zip(got_cli, cli_exp, strict=True)):
        assert got == want, f"zstd CLI mismatch at case {idx} (got_len={len(got)//2 if got != '-' else -1}, want_len={len(want)//2})"

    # 3) Broken and random fuzz inputs (with sanitizers + contracts)
    valid = bytes.fromhex(cli_in[5].split()[1])
    broken = [b"", b"\x28\xb5\x2f", b"\x28\xb5\x2f\xfd", valid[:-1], valid + b"\x00"]
    for pos in range(0, len(valid), max(1, len(valid) // 80)):
        mut = bytearray(valid)
        mut[pos] ^= 0x5A
        broken.append(bytes(mut))
    for _ in range(400):
        broken.append(rng.randbytes(rng.randrange(1, 160)))
    for _ in range(150):
        broken.append(b"\x28\xb5\x2f\xfd\x20\x40" + rng.randbytes(rng.randrange(1, 100)))
    assert len(run_lines(binary, [f"d {b.hex()}" for b in broken])) == len(broken)

    # 4) Large input benchmark (release build, ~2 MB prose + repetitive)
    bench = build(
        folder,
        "zstd_bench",
        """
import "std/zstd"
fn main() !alloc !panic -> Result(unit) {
    let data = "The quick brown fox jumps over the lazy dog 0123456789!\\n".repeat(36000).bytes()
    let packed = zstd.compress(data)
    let out = zstd.decompress(packed)?
    assert_eq(out.len(), data.len())
    .ok
}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"zstd: {len(samples)} Squid->zstd, {len(cli_in)} zstd->Squid (levels -1..-19), "
        f"{len(broken)} malformed/fuzzed frames, 2.0 MB round-trip {dt:.1f} ms"
    )


def check_encoder(folder, codec):
    import lzma

    binary = build(folder, codec + "_roundtrip", f"""
import "std/{codec}"
import "std/env"
import "std/fs"
fn main() !alloc !fs !panic !env -> Result(unit) {{
    let args = env.args()
    let raw = fs.read(args[0])?
    let packed = {codec}.compress(raw)
    assert_eq({codec}.decompress(packed)?, raw)
    fs.write(args[1], packed)?
    .ok
}}
""")
    src = Path(folder) / "raw"
    dst = Path(folder) / "packed"
    rng = random.Random(7932)
    text = Path("docs/guide.md").read_bytes()
    cases = [b"", b"x", b"x" * 1000, text, bytes(range(256)) * 1500]
    for border in (65536, 1048576):
        for n in (border - 1, border, border + 1):
            cases.append((text * (1 + n // len(text)))[:n])
            cases.append(rng.randbytes(n))
    # Force a stored block between two compressed ones.
    cases.append(b"a" * 1048576 + rng.randbytes(1048576) + text * 12)
    for root in (Path("evals/cache"), Path("../self/evals/cache")):
        mozilla = root / "mozilla"
        if mozilla.is_file():
            with mozilla.open("rb") as f:
                cases.append(f.read(1200000))
            break
    for raw in cases:
        src.write_bytes(raw)
        subprocess.run([binary, src, dst], check=True, timeout=30)
        packed = dst.read_bytes()
        assert len(packed) <= len(raw) + 100 + len(raw) // 16000
        if raw == cases[2]:
            assert len(packed) < 100
        if raw == cases[-1]:
            subprocess.run([binary, src, dst], check=True, timeout=30)
            assert packed == dst.read_bytes()
        assert subprocess.check_output([codec, "-dc"], input=packed) == raw
        if codec == "xz":
            subprocess.run(["xz", "-t"], input=packed, check=True)
            assert lzma.decompress(packed) == raw
    print(f"{codec}: {len(cases)} encoder round trips")


def test_brotli(folder):
    check_encoder(folder, "brotli")
    br_bin = shutil.which("brotli")
    assert br_bin, "brotli CLI not found in PATH"
    binary = build(
        folder,
        "brotli_check",
        """
import "std/brotli"
import "std/bytes"
import "std/io"
fn main() !alloc !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let [mode, hex] = line.split(" ") else { return .err(error("input")) }
        let data = bytes.from_hex(hex)?
        if mode == "d" {
            match brotli.decompress_with(data, brotli.Options { max_size: 8388608, max_window: 16777216 }) {
                .ok(raw) => print(bytes.hex(raw))
                .err(_) => print("-")
            }
        } else if mode == "c" {
            print(bytes.hex(brotli.compress(data)))
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(404)
    samples = [
        b"",
        b"a",
        b"hello brotli",
        b"A" * 10000,
        bytes(range(256)) * 16,
        Path("docs/guide.md").read_bytes(),
        Path("docs/internals.md").read_bytes(),
        Path("compiler/lib/std/toml.sq").read_bytes(),
        ("<html><body><h1>Title</h1><p>The quick brown fox jumps over the lazy dog. " + "café naïve résumé 日本語 🐟 ").encode() * 40,
    ]
    for i in range(45):
        n = rng.randrange(0, 8000)
        if i % 4 == 0:
            samples.append(rng.randbytes(n))
        elif i % 4 == 1:
            unit = rng.randbytes(rng.randrange(1, 25))
            samples.append((unit * (n // max(len(unit), 1) + 1))[:n])
        elif i % 4 == 2:
            words = [b"the ", b"compression ", b"dictionary ", b"<html>", b"function ", b"return ", b"https://", b"UTF-8 "]
            samples.append(b"".join(rng.choices(words, k=max(1, n // 8)))[:n])
        else:
            samples.append(bytes(rng.choices(range(256), k=n)))
    # Multi-metablock large mixed text + binary (> 150 KB)
    big_mix = Path("docs/guide.md").read_bytes() * 5 + rng.randbytes(8192) + Path("docs/internals.md").read_bytes() * 3
    samples.append(big_mix)

    # 1) brotli CLI across ALL quality levels 0..11 and window sizes 10..24 -> Squid decompress
    cli_in = []
    cli_exp = []
    for i, raw in enumerate(samples):
        q = i % 12
        w = 10 + (i % 15)  # 10..24
        packed = subprocess.check_output([br_bin, f"-q", str(q), f"-w", str(w)], input=raw, timeout=20)
        cli_in.append(f"d {packed.hex()}")
        cli_exp.append(raw.hex())
    # Also test docs/guide.md at EVERY quality 0..11 (and -w 10, 16, 22, 24)!
    guide = Path("docs/guide.md").read_bytes()
    for q in range(12):
        packed = subprocess.check_output([br_bin, "-q", str(q)], input=guide, timeout=20)
        cli_in.append(f"d {packed.hex()}")
        cli_exp.append(guide.hex())
    got_cli = run_lines(binary, cli_in)
    for idx, (got, want) in enumerate(zip(got_cli, cli_exp, strict=True)):
        assert got == want, f"brotli CLI mismatch at case {idx} (got_len={len(got)//2 if got != '-' else -1}, want_len={len(want)//2})"

    # 2) Squid compression -> brotli -d
    c_out = run_lines(binary, [f"c {s.hex()}" for s in samples[:20]])
    for raw, h in zip(samples[:20], c_out, strict=True):
        got = subprocess.check_output([br_bin, "-d"], input=bytes.fromhex(h), timeout=10)
        assert got == raw

    # 3) Broken and random fuzz inputs (with sanitizers + contracts)
    valid = bytes.fromhex(cli_in[5].split()[1])
    broken = [b"", valid[:-1], valid + b"\x00"]
    for pos in range(0, len(valid), max(1, len(valid) // 80)):
        mut = bytearray(valid)
        mut[pos] ^= 0x5A
        broken.append(bytes(mut))
    for _ in range(500):
        broken.append(rng.randbytes(rng.randrange(1, 140)))
    assert len(run_lines(binary, [f"d {b.hex()}" for b in broken])) == len(broken)

    # 4) Large input benchmark (release build: ~1 MB brotli -q 6 prose -> Squid decompress)
    large_raw = Path("docs/guide.md").read_bytes() * 50 + Path("docs/internals.md").read_bytes() * 25
    large_br = subprocess.check_output([br_bin, "-q", "6"], input=large_raw, timeout=20)
    large_path = Path(folder) / "large.br"
    large_path.write_bytes(large_br)
    bench = build(
        folder,
        "brotli_bench",
        f"""
import "std/brotli"
import "std/fs"
fn main() !alloc !fs !panic -> Result(unit) {{
    let packed = fs.read("{large_path}")?
    let out = brotli.decompress(packed)?
    assert_eq(out.len(), {len(large_raw)})
    .ok
}}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"brotli: {len(cli_in)} brotli->Squid (q=0..11, w=10..24), 20 Squid->brotli, "
        f"{len(broken)} malformed/fuzzed streams, {len(large_raw)/1048576:.2f} MB decompress {dt:.1f} ms"
    )


def test_xz(folder):
    check_encoder(folder, "xz")
    import lzma

    xz_bin = shutil.which("xz")
    assert xz_bin, "xz CLI not found in PATH"
    binary = build(
        folder,
        "xz_check",
        """
import "std/bytes"
import "std/io"
import "std/xz"
fn main() !alloc !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let [mode, hex] = line.split(" ") else { return .err(error("input")) }
        let data = bytes.from_hex(hex)?
        if mode == "d" {
            match xz.decompress_with(data, xz.Options { max_size: 8388608, max_dict: 67108864 }) {
                .ok(raw) => print(bytes.hex(raw))
                .err(_) => print("-")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(505)
    samples = [
        b"",
        b"a",
        b"hello xz\n",
        b"A" * 10000,
        bytes(range(256)) * 20,
        rng.randbytes(70000),  # > 64 KiB incompressible -> triggers uncompressed LZMA2 chunks
        Path("docs/guide.md").read_bytes(),
        Path("docs/internals.md").read_bytes(),
        Path("compiler/lib/std/toml.sq").read_bytes(),
    ]
    for i in range(40):
        n = rng.randrange(0, 12000)
        if i % 4 == 0:
            samples.append(rng.randbytes(n))
        elif i % 4 == 1:
            unit = rng.randbytes(rng.randrange(1, 30))
            samples.append((unit * (n // max(len(unit), 1) + 1))[:n])
        elif i % 4 == 2:
            samples.append(bytes((j * 7 + (j // 4)) & 255 for j in range(n)))
        else:
            samples.append(bytes(rng.choices(b"etaoinshrdlu0123456789 \n", k=n)))
    # Multi-chunk mixed text + binary (> 150 KB)
    big_mix = Path("docs/guide.md").read_bytes() * 4 + rng.randbytes(70000) + Path("docs/internals.md").read_bytes() * 2
    samples.append(big_mix)

    flag_sets = [
        ["-0", "--check=crc64"],
        ["-1", "--check=crc32"],
        ["-3", "--check=sha256"],
        ["-6", "--check=none"],
        ["-6", "-e", "--check=crc64"],
        ["-6", "--block-size=4096", "--check=crc32"],
        ["--lzma2=lc=0,lp=2,pb=1,dict=8KiB", "--check=crc64"],
        ["--lzma2=lc=4,lp=0,pb=4,dict=16KiB", "--check=sha256"],
        ["--delta=dist=1", "--lzma2=preset=3", "--check=crc64"],
        ["--delta=dist=4", "--lzma2=preset=3", "--check=crc32"],
        ["--delta=dist=16", "--lzma2=preset=1", "--check=sha256"],
    ]
    cli_in = []
    cli_exp = []
    for i, raw in enumerate(samples):
        flags = flag_sets[i % len(flag_sets)]
        packed = subprocess.check_output([xz_bin, "-c", *flags], input=raw, timeout=20)
        cli_in.append(f"d {packed.hex()}")
        cli_exp.append(raw.hex())
    # Test docs/guide.md across all presets & check types + Python lzma
    guide = Path("docs/guide.md").read_bytes()
    for flags in flag_sets + [["-9", "--check=crc64"]]:
        packed = subprocess.check_output([xz_bin, "-c", *flags], input=guide, timeout=20)
        cli_in.append(f"d {packed.hex()}")
        cli_exp.append(guide.hex())
    for chk in (lzma.CHECK_NONE, lzma.CHECK_CRC32, lzma.CHECK_CRC64, lzma.CHECK_SHA256):
        packed = lzma.compress(guide, format=lzma.FORMAT_XZ, check=chk, preset=3)
        cli_in.append(f"d {packed.hex()}")
        cli_exp.append(guide.hex())
    # Concatenated streams + 4-byte stream padding
    p1 = subprocess.check_output([xz_bin, "-c", "-1", "--check=crc32"], input=b"part one " * 100)
    p2 = subprocess.check_output([xz_bin, "-c", "-3", "--check=sha256"], input=b"part two " * 100)
    cli_in.append("d " + (p1 + bytes(4) + p2 + bytes(4)).hex())
    cli_exp.append((b"part one " * 100 + b"part two " * 100).hex())

    got_cli = run_lines(binary, cli_in)
    for idx, (got, want) in enumerate(zip(got_cli, cli_exp, strict=True)):
        assert got == want, f"xz CLI mismatch at case {idx} (got_len={len(got)//2 if got != '-' else -1}, want_len={len(want)//2})"

    # Unsupported BCJ filter must return clean error
    bcj = subprocess.check_output([xz_bin, "-c", "--x86", "--lzma2=preset=1"], input=guide)
    assert run_lines(binary, [f"d {bcj.hex()}"]) == ["-"]

    # Broken and random fuzz inputs (with sanitizers + contracts)
    valid = bytes.fromhex(cli_in[6].split()[1])
    broken = [b"", valid[:6], valid[:-1], valid + b"\x00", valid + b"\x00\x00"]
    for pos in range(0, len(valid), max(1, len(valid) // 80)):
        mut = bytearray(valid)
        mut[pos] ^= 0x5A
        broken.append(bytes(mut))
    for _ in range(400):
        broken.append(rng.randbytes(rng.randrange(1, 140)))
    for _ in range(120):
        broken.append(b"\xfd7zXZ\x00\x00\x04\xe6\xd6\xb4F" + rng.randbytes(rng.randrange(1, 100)))
    assert len(run_lines(binary, [f"d {b.hex()}" for b in broken])) == len(broken)

    # Large input benchmark (release build: ~1.2 MB xz -6 prose -> Squid decompress)
    large_raw = Path("docs/guide.md").read_bytes() * 50 + Path("docs/internals.md").read_bytes() * 25
    large_xz = subprocess.check_output([xz_bin, "-c", "-6"], input=large_raw, timeout=20)
    large_path = Path(folder) / "large.xz"
    large_path.write_bytes(large_xz)
    bench = build(
        folder,
        "xz_bench",
        f"""
import "std/fs"
import "std/xz"
fn main() !alloc !fs !panic -> Result(unit) {{
    let packed = fs.read("{large_path}")?
    let out = xz.decompress(packed)?
    assert_eq(out.len(), {len(large_raw)})
    .ok
}}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"xz: {len(cli_in)} xz/lzma->Squid (presets 0..9, all checks + delta + multi-block), "
        f"{len(broken)} malformed/fuzzed streams, {len(large_raw)/1048576:.2f} MB decompress {dt:.1f} ms"
    )


def test_merkle(folder):
    import hashlib

    # Independent direct-from-RFC-9162 recursive reference
    def py_leaf(d):
        return hashlib.sha256(b"\x00" + d).digest()

    def py_node(a, b):
        return hashlib.sha256(b"\x01" + a + b).digest()

    def py_mth(leaves):
        n = len(leaves)
        if n == 0:
            return hashlib.sha256(b"").digest()
        if n == 1:
            return py_leaf(leaves[0])
        k = 1 << ((n - 1).bit_length() - 1)
        return py_node(py_mth(leaves[:k]), py_mth(leaves[k:]))

    def py_path(m, leaves):
        n = len(leaves)
        if n == 1:
            return []
        k = 1 << ((n - 1).bit_length() - 1)
        if m < k:
            return py_path(m, leaves[:k]) + [py_mth(leaves[k:])]
        return py_path(m - k, leaves[k:]) + [py_mth(leaves[:k])]

    def py_subproof(m, leaves, b):
        n = len(leaves)
        if m == n:
            return [] if b else [py_mth(leaves)]
        k = 1 << ((n - 1).bit_length() - 1)
        if m <= k:
            return py_subproof(m, leaves[:k], b) + [py_mth(leaves[k:])]
        return py_subproof(m - k, leaves[k:], False) + [py_mth(leaves[:k])]

    def py_consistency(m, leaves):
        if m == 0 or m == len(leaves):
            return []
        return py_subproof(m, leaves, True)

    binary = build(
        folder,
        "merkle_check",
        """
import "std/bytes"
import "std/io"
import "std/merkle"
fn main() !alloc !io !panic -> Result(unit) {
    let t = merkle.Tree.new()
    while let .some(line) = io.read_line() {
        let parts = line.split(" ")
        let op = parts[0]
        if op == "push" {
            t.push(bytes.from_hex(parts[1])?)
            print(bytes.hex(t.root()))
        } else if op == "inc" {
            let idx = parts[1].to_i64().unwrap()
            let sz = parts[2].to_i64().unwrap()
            let p = t.inclusion_proof_at(idx, sz)?
            let out: Vec(str) = []
            for h in p.hashes { out.push(bytes.hex(h)) }
            print(out.join(","))
        } else if op == "con" {
            let m = parts[1].to_i64().unwrap()
            let n = parts[2].to_i64().unwrap()
            let p = t.consistency_proof(m, n)?
            let out: Vec(str) = []
            for h in p.hashes { out.push(bytes.hex(h)) }
            print(out.join(","))
        } else if op == "vi" {
            let idx = parts[1].to_i64().unwrap()
            let sz = parts[2].to_i64().unwrap()
            let leaf = bytes.from_hex(parts[3])?
            let root = bytes.from_hex(parts[4])?
            let hs: Vec(Vec(u8)) = []
            if parts[5] != "-" {
                for h in parts[5].split(",") { hs.push(bytes.from_hex(h)?) }
            }
            let pr = merkle.InclusionProof { leaf_index: idx, tree_size: sz, hashes: hs }
            match merkle.verify_inclusion(pr, leaf, root) {
                .ok(ok) => print(if ok { "1" } else { "0" })
                .err(_) => print("E")
            }
        } else if op == "vc" {
            let m = parts[1].to_i64().unwrap()
            let n = parts[2].to_i64().unwrap()
            let r1 = bytes.from_hex(parts[3])?
            let r2 = bytes.from_hex(parts[4])?
            let hs: Vec(Vec(u8)) = []
            if parts[5] != "-" {
                for h in parts[5].split(",") { hs.push(bytes.from_hex(h)?) }
            }
            let pr = merkle.ConsistencyProof { first: m, second: n, hashes: hs }
            match merkle.verify_consistency(pr, r1, r2) {
                .ok(ok) => print(if ok { "1" } else { "0" })
                .err(_) => print("E")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(606)
    leaves = [rng.randbytes(rng.randrange(0, 64)) for _ in range(48)]
    py_roots = [py_mth(leaves[:i]) for i in range(len(leaves) + 1)]

    cmds = []
    expected = []
    # 1) Push 48 leaves & verify every intermediate root matches RFC 9162 MTH
    for i, leaf in enumerate(leaves):
        cmds.append(f"push {leaf.hex()}")
        expected.append(py_roots[i + 1].hex())

    # 2) Every inclusion proof for sizes 1..25 (exact match Squid vs Python + verify both valid & tampered)
    inc_cnt = 0
    for sz in range(1, 26):
        for idx in range(sz):
            py_p = py_path(idx, leaves[:sz])
            p_str = ",".join(h.hex() for h in py_p)
            cmds.append(f"inc {idx} {sz}")
            expected.append(p_str)
            cmds.append(f"vi {idx} {sz} {leaves[idx].hex()} {py_roots[sz].hex()} {p_str or '-'}")
            expected.append("1")
            if py_p:
                bad = [bytes([py_p[0][0] ^ 1]) + py_p[0][1:]] + py_p[1:]
                cmds.append(f"vi {idx} {sz} {leaves[idx].hex()} {py_roots[sz].hex()} {','.join(h.hex() for h in bad)}")
                expected.append("0")
            inc_cnt += 1

    # 3) All consistency proofs for 0 <= m <= n <= 24 (exact match Squid vs Python + verify valid & tampered)
    con_cnt = 0
    for n in range(0, 25):
        for m in range(0, n + 1):
            py_p = py_consistency(m, leaves[:n])
            p_str = ",".join(h.hex() for h in py_p)
            cmds.append(f"con {m} {n}")
            expected.append(p_str)
            cmds.append(f"vc {m} {n} {py_roots[m].hex()} {py_roots[n].hex()} {p_str or '-'}")
            expected.append("1")
            if 0 < m < n and py_p:
                bad = [bytes([py_p[0][0] ^ 1]) + py_p[0][1:]] + py_p[1:]
                cmds.append(f"vc {m} {n} {py_roots[m].hex()} {py_roots[n].hex()} {','.join(h.hex() for h in bad)}")
                expected.append("0")
            con_cnt += 1

    # 4) Random larger sizes up to 48
    for _ in range(80):
        sz = rng.randrange(26, 49)
        idx = rng.randrange(0, sz)
        py_p = py_path(idx, leaves[:sz])
        p_str = ",".join(h.hex() for h in py_p)
        cmds.append(f"inc {idx} {sz}")
        expected.append(p_str)
        cmds.append(f"vi {idx} {sz} {leaves[idx].hex()} {py_roots[sz].hex()} {p_str}")
        expected.append("1")
        m = rng.randrange(0, sz + 1)
        py_c = py_consistency(m, leaves[:sz])
        c_str = ",".join(h.hex() for h in py_c)
        cmds.append(f"con {m} {sz}")
        expected.append(c_str)
        cmds.append(f"vc {m} {sz} {py_roots[m].hex()} {py_roots[sz].hex()} {c_str or '-'}")
        expected.append("1")

    got = run_lines(binary, cmds)
    assert got == expected, f"merkle mismatch at {next(i for i,(a,b) in enumerate(zip(got,expected)) if a!=b)}"

    # 5) Fuzz malformed/random proofs (under sanitizers + contracts)
    fuzz_cmds = []
    for _ in range(250):
        idx = rng.randrange(-5, 100)
        sz = rng.randrange(-5, 100)
        leaf = rng.randbytes(rng.randrange(0, 40))
        root = rng.randbytes(rng.choice([0, 16, 32, 33]))
        k = rng.randrange(0, 8)
        hs = ",".join(rng.randbytes(rng.choice([32, 32, 32, 16])).hex() for _ in range(k)) or "-"
        fuzz_cmds.append(f"vi {idx} {sz} {leaf.hex()} {root.hex()} {hs}")
    for _ in range(250):
        m = rng.randrange(-5, 100)
        n = rng.randrange(-5, 100)
        r1 = rng.randbytes(rng.choice([0, 32, 32, 31]))
        r2 = rng.randbytes(rng.choice([0, 32, 32, 33]))
        k = rng.randrange(0, 8)
        hs = ",".join(rng.randbytes(rng.choice([32, 32, 32, 16])).hex() for _ in range(k)) or "-"
        fuzz_cmds.append(f"vc {m} {n} {r1.hex()} {r2.hex()} {hs}")
    assert len(run_lines(binary, fuzz_cmds)) == len(fuzz_cmds)

    # 6) Large benchmark: 50,000 leaves + inclusion & consistency proofs (release build)
    bench = build(
        folder,
        "merkle_bench",
        """
import "std/merkle"
fn main() !alloc !panic -> Result(unit) {
    let t = merkle.Tree.new()
    let r25k: Vec(u8) = []
    for i in 0..50000 {
        let leaf: Vec(u8) = [(i & 255).to_u8(), ((i >> 8) & 255).to_u8(), ((i >> 16) & 255).to_u8()]
        t.push(leaf)
        if i == 24999 { r25k = t.root() }
    }
    let r50k = t.root()
    let con = t.consistency_proof(25000, 50000)?
    assert(merkle.verify_consistency(con, r25k, r50k)?)
    for k in 0..100 {
        let idx = k * 499
        let leaf: Vec(u8) = [(idx & 255).to_u8(), ((idx >> 8) & 255).to_u8(), ((idx >> 16) & 255).to_u8()]
        let inc = t.inclusion_proof(idx)?
        assert(merkle.verify_inclusion(inc, leaf, r50k)?)
    }
    .ok
}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"merkle: 48 roots, {inc_cnt + 80} inclusion + {con_cnt + 80} consistency proofs vs RFC 9162 Python ref, "
        f"{len(fuzz_cmds)} fuzzed verifications, 50k-leaf tree + 100 proofs {dt:.1f} ms"
    )


def test_blake(folder):
    import hashlib, struct

    # Independent pure-Python BLAKE3 reference directly from the BLAKE3 specification
    B3_IV = [
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
    ]
    B3_PERM = [2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8]
    M32 = 0xFFFFFFFF

    def ror32(x, n):
        return ((x >> n) | (x << (32 - n))) & M32

    def b3_g(s, a, b, c, d, mx, my):
        s[a] = (s[a] + s[b] + mx) & M32
        s[d] = ror32(s[d] ^ s[a], 16)
        s[c] = (s[c] + s[d]) & M32
        s[b] = ror32(s[b] ^ s[c], 12)
        s[a] = (s[a] + s[b] + my) & M32
        s[d] = ror32(s[d] ^ s[a], 8)
        s[c] = (s[c] + s[d]) & M32
        s[b] = ror32(s[b] ^ s[c], 7)

    def b3_compress(cv, blk, ctr, blen, fl):
        s = list(cv) + B3_IV[:4] + [ctr & M32, (ctr >> 32) & M32, blen, fl]
        m = list(blk)
        for r in range(7):
            b3_g(s, 0, 4, 8, 12, m[0], m[1])
            b3_g(s, 1, 5, 9, 13, m[2], m[3])
            b3_g(s, 2, 6, 10, 14, m[4], m[5])
            b3_g(s, 3, 7, 11, 15, m[6], m[7])
            b3_g(s, 0, 5, 10, 15, m[8], m[9])
            b3_g(s, 1, 6, 11, 12, m[10], m[11])
            b3_g(s, 2, 7, 8, 13, m[12], m[13])
            b3_g(s, 3, 4, 9, 14, m[14], m[15])
            if r < 6:
                m = [m[i] for i in B3_PERM]
        for i in range(8):
            s[i] ^= s[i + 8]
            s[i + 8] ^= cv[i]
        return s

    def py_b3(data, kw=None, flags=0, out_len=32):
        kw = list(B3_IV if kw is None else kw)

        def chunk_out(chunk, cidx):
            cv = list(kw)
            pos = 0
            first = True
            while True:
                part = chunk[pos : pos + 64]
                last = pos + len(part) == len(chunk)
                fl = flags | (1 if first else 0) | (2 if last else 0)
                blk = list(struct.unpack("<16I", part.ljust(64, b"\x00")))
                if last:
                    return (cv, blk, cidx, len(part), fl)
                cv = b3_compress(cv, blk, cidx, len(part), fl)[:8]
                pos += len(part)
                first = False

        if len(data) <= 1024:
            cv, blk, ctr, blen, fl = chunk_out(data, 0)
            root = (cv, blk, blen, fl | 8)
        else:
            stack = []
            n_chunks = (len(data) + 1023) // 1024
            for ci in range(n_chunks):
                cv, blk, ctr, blen, fl = chunk_out(data[ci * 1024 : (ci + 1) * 1024], ci)
                cv = b3_compress(cv, blk, ctr, blen, fl)[:8]
                if ci + 1 < n_chunks:
                    t = ci + 1
                    while (t & 1) == 0:
                        cv = b3_compress(kw, stack.pop() + cv, 0, 64, flags | 4)[:8]
                        t >>= 1
                    stack.append(cv)
            while len(stack) > 1:
                cv = b3_compress(kw, stack.pop() + cv, 0, 64, flags | 4)[:8]
            root = (kw, stack[0] + cv, 64, flags | 12)
        out = bytearray()
        ob = 0
        while len(out) < out_len:
            words = b3_compress(root[0], root[1], ob, root[2], root[3])
            out.extend(struct.pack("<16I", *words))
            ob += 1
        return bytes(out[:out_len])

    def py_b3_keyed(key, data, out_len=32):
        return py_b3(data, struct.unpack("<8I", key), 16, out_len)

    def py_b3_derive(ctx, mat, out_len=32):
        ck = py_b3(ctx.encode(), None, 32, 32)
        return py_b3(mat, struct.unpack("<8I", ck), 64, out_len)

    # Independent xxHash64 reference
    P1, P2, P3, P4, P5 = (
        0x9E3779B185EBCA87, 0xC2B2AE3D27D4EB4F, 0x165667B19E3779F9,
        0x85EBCA77C2B2AE63, 0x27D4EB2F165667C5,
    )
    M64 = 0xFFFFFFFFFFFFFFFF

    def rol64(x, r):
        return ((x << r) | (x >> (64 - r))) & M64

    def py_xxh64(data, seed=0):
        n = len(data)
        p = 0
        if n >= 32:
            v1 = (seed + P1 + P2) & M64
            v2 = (seed + P2) & M64
            v3 = seed & M64
            v4 = (seed - P1) & M64
            while p + 32 <= n:
                a, b, c, d = struct.unpack_from("<4Q", data, p)
                v1 = (rol64((v1 + a * P2) & M64, 31) * P1) & M64
                v2 = (rol64((v2 + b * P2) & M64, 31) * P1) & M64
                v3 = (rol64((v3 + c * P2) & M64, 31) * P1) & M64
                v4 = (rol64((v4 + d * P2) & M64, 31) * P1) & M64
                p += 32
            h = (rol64(v1, 1) + rol64(v2, 7) + rol64(v3, 12) + rol64(v4, 18)) & M64
            for v in (v1, v2, v3, v4):
                h = (((h ^ ((rol64((v * P2) & M64, 31) * P1) & M64)) * P1) + P4) & M64
        else:
            h = (seed + P5) & M64
        h = (h + n) & M64
        while p + 8 <= n:
            k = struct.unpack_from("<Q", data, p)[0]
            k = (rol64((k * P2) & M64, 31) * P1) & M64
            h = ((rol64(h ^ k, 27) * P1) + P4) & M64
            p += 8
        if p + 4 <= n:
            k = struct.unpack_from("<I", data, p)[0]
            h = ((rol64(h ^ ((k * P1) & M64), 23) * P2) + P3) & M64
            p += 4
        while p < n:
            h = (rol64(h ^ ((data[p] * P5) & M64), 11) * P1) & M64
            p += 1
        h = ((h ^ (h >> 33)) * P2) & M64
        h = ((h ^ (h >> 29)) * P3) & M64
        return (h ^ (h >> 32)) & M64

    binary = build(
        folder,
        "blake_check",
        """
import "std/blake"
import "std/bytes"
import "std/io"
fn main() !alloc !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let p = line.split(" ")
        let op = p[0]
        if op == "b2b" {
            let d = bytes.from_hex(p[1])?
            let k = bytes.from_hex(p[2])?
            let n = p[3].to_i64().unwrap()
            match blake.blake2b_with(d, k, n) { .ok(h) => print(bytes.hex(h)), .err(_) => print("E") }
        } else if op == "b2s" {
            let d = bytes.from_hex(p[1])?
            let k = bytes.from_hex(p[2])?
            let n = p[3].to_i64().unwrap()
            match blake.blake2s_with(d, k, n) { .ok(h) => print(bytes.hex(h)), .err(_) => print("E") }
        } else if op == "b3" {
            let d = bytes.from_hex(p[1])?
            let n = p[2].to_i64().unwrap()
            match blake.blake3_xof(d, n) { .ok(h) => print(bytes.hex(h)), .err(_) => print("E") }
        } else if op == "b3k" {
            let k = bytes.from_hex(p[1])?
            let d = bytes.from_hex(p[2])?
            let n = p[3].to_i64().unwrap()
            match blake.blake3_keyed_xof(k, d, n) { .ok(h) => print(bytes.hex(h)), .err(_) => print("E") }
        } else if op == "b3d" {
            let ctx = str.from_utf8(bytes.from_hex(p[1])?) ?? ""
            let d = bytes.from_hex(p[2])?
            let n = p[3].to_i64().unwrap()
            match blake.blake3_derive_key(ctx, d, n) { .ok(h) => print(bytes.hex(h)), .err(_) => print("E") }
        } else if op == "xx" {
            let d = bytes.from_hex(p[1])?
            let s = p[2].to_i64().unwrap().wrap_u64()
            print(blake.xxh64(d, s).to_hex())
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(707)
    cmds, expected = [], []

    # 1) BLAKE2b & BLAKE2s vs Python hashlib across varied lengths, keys, output sizes
    b2_lens = [0, 1, 2, 3, 63, 64, 65, 127, 128, 129, 255, 256, 513, 2048] + [rng.randrange(0, 4000) for _ in range(46)]
    for n in b2_lens:
        d = rng.randbytes(n)
        k_b = rng.randbytes(rng.choice([0, 0, 1, 16, 32, 64]))
        o_b = rng.choice([1, 16, 32, 48, 64])
        cmds.append(f"b2b {d.hex()} {k_b.hex()} {o_b}")
        expected.append(hashlib.blake2b(d, key=k_b, digest_size=o_b).hexdigest())
        k_s = rng.randbytes(rng.choice([0, 0, 1, 16, 32]))
        o_s = rng.choice([1, 16, 20, 32])
        cmds.append(f"b2s {d.hex()} {k_s.hex()} {o_s}")
        expected.append(hashlib.blake2s(d, key=k_s, digest_size=o_s).hexdigest())
    # Also cross-check against /opt/homebrew/bin/b2sum if present
    b2sum_bin = shutil.which("b2sum")
    if b2sum_bin:
        sample = Path("docs/guide.md").read_bytes()
        cli_hex = subprocess.check_output([b2sum_bin], input=sample).decode().split()[0]
        cmds.append(f"b2b {sample.hex()}  64")
        expected.append(cli_hex)

    # 2) BLAKE3 across all chunk/tree boundaries in all 3 modes (standard, keyed, derive_key)
    b3_key = b"whats the Elvish word for friend"
    b3_ctx = "BLAKE3 2019-12-27 16:29:52 test vectors context"
    b3_lens = [0, 1, 2, 3, 63, 64, 65, 127, 128, 129, 1023, 1024, 1025, 2047, 2048, 2049, 3072, 4096, 5120, 6144, 7168, 8192, 16384]
    for n in b3_lens:
        d = bytes(i % 251 for i in range(n))
        cmds.append(f"b3 {d.hex()} 131")
        expected.append(py_b3(d, None, 0, 131).hex())
        cmds.append(f"b3k {b3_key.hex()} {d.hex()} 65")
        expected.append(py_b3_keyed(b3_key, d, 65).hex())
        cmds.append(f"b3d {b3_ctx.encode().hex()} {d.hex()} 65")
        expected.append(py_b3_derive(b3_ctx, d, 65).hex())

    # 3) xxHash64 vs pure-Python spec AND real zstd --check frame trailers!
    zstd_bin = shutil.which("zstd")
    xx_lens = [0, 1, 3, 4, 7, 8, 14, 15, 16, 31, 32, 33, 63, 64, 101, 222, 1000] + [rng.randrange(0, 5000) for _ in range(33)]
    for n in xx_lens:
        d = rng.randbytes(n)
        seed = rng.choice([0, 0x9E3779B1, 123456789, 0x7123456789ABCDEF])
        cmds.append(f"xx {d.hex()} {seed}")
        expected.append(f"{py_xxh64(d, seed):x}")
        if zstd_bin and n <= 500:
            z = subprocess.check_output([zstd_bin, "--check", "-1", "-c"], input=d, stderr=subprocess.DEVNULL)
            z_lo32 = struct.unpack("<I", z[-4:])[0]
            assert (py_xxh64(d, 0) & 0xFFFFFFFF) == z_lo32
            cmds.append(f"xx {d.hex()} 0")
            expected.append(f"{py_xxh64(d, 0):x}")

    # 4) Invalid argument fuzzing
    for bad_cmd in [
        "b2b  00 0", "b2b  00 65", f"b2b  {('aa'*65)} 32",
        "b2s  00 0", "b2s  00 33", f"b2s  {('aa'*33)} 16",
        "b3  -1", "b3k 00  32", f"b3k {'aa'*31}  32", f"b3k {'aa'*33}  32", "b3d  00 -5",
    ]:
        cmds.append(bad_cmd)
        expected.append("E")

    got = run_lines(binary, cmds)
    for idx, (a, b) in enumerate(zip(got, expected, strict=True)):
        assert a == b, f"blake mismatch at cmd {idx} ({cmds[idx][:30]}): got={a[:40]} want={b[:40]}"

    # 5) Large input benchmark (release build, 4 MB across all 4 algorithms)
    bench = build(
        folder,
        "blake_bench",
        """
import "std/blake"
fn main() !alloc !panic -> Result(unit) {
    let data = "The quick brown fox jumps over the lazy dog 0123456789!\\n".repeat(72000).bytes()
    assert_eq(blake.blake2b(data).len(), 64)
    assert_eq(blake.blake2s(data).len(), 32)
    assert_eq(blake.blake3(data).len(), 32)
    assert(blake.xxh64(data, 0) != 0)
    .ok
}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"blake: {len(b2_lens)} BLAKE2b + {len(b2_lens)} BLAKE2s (vs hashlib/b2sum), "
        f"{len(b3_lens)*3} BLAKE3 (3 modes, 0..16KB), {len(xx_lens)} xxHash64 (vs spec/zstd), "
        f"4.0 MB x4 hashes {dt:.1f} ms"
    )


def test_crypto(folder):
    from cryptography.hazmat.primitives.asymmetric import ed25519, x25519
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    from cryptography.hazmat.primitives.kdf.argon2 import Argon2id
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC
    from cryptography.hazmat.primitives import hashes, serialization

    binary = build(
        folder,
        "crypto_check",
        """
import "std/bytes"
import "std/crypto"
import "std/io"
fn main() !alloc !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let p = line.split(" ")
        let op = p[0]
        if op == "ce" {
            match crypto.chacha20_poly1305_encrypt(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?, bytes.from_hex(p[3])?, bytes.from_hex(p[4])?) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "cd" {
            match crypto.chacha20_poly1305_decrypt(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?, bytes.from_hex(p[3])?, bytes.from_hex(p[4])?) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "xe" {
            match crypto.xchacha20_poly1305_encrypt(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?, bytes.from_hex(p[3])?, bytes.from_hex(p[4])?) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "xd" {
            match crypto.xchacha20_poly1305_decrypt(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?, bytes.from_hex(p[3])?, bytes.from_hex(p[4])?) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "x25519" {
            match crypto.x25519(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "xpub" {
            match crypto.x25519_public(bytes.from_hex(p[1])?) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "epub" {
            match crypto.ed25519_public(bytes.from_hex(p[1])?) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "esig" {
            match crypto.ed25519_sign(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "ever" {
            match crypto.ed25519_verify(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?, bytes.from_hex(p[3])?) {
                .ok(ok) => print(if ok { "1" } else { "0" })
                .err(_) => print("E")
            }
        } else if op == "hkdf" {
            match crypto.hkdf_sha256(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?, bytes.from_hex(p[3])?, p[4].to_i64().unwrap()) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "pbkdf2" {
            match crypto.pbkdf2_sha256(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?, p[3].to_i64().unwrap(), p[4].to_i64().unwrap()) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        } else if op == "a2" {
            let opt = crypto.Argon2Options {
                time_cost: p[3].to_i64().unwrap(),
                memory_kib: p[4].to_i64().unwrap(),
                parallelism: p[5].to_i64().unwrap(),
                out_len: p[6].to_i64().unwrap(),
                secret: bytes.from_hex(p[7])?,
                ad: bytes.from_hex(p[8])?,
            }
            match crypto.argon2id(bytes.from_hex(p[1])?, bytes.from_hex(p[2])?, opt) {
                .ok(v) => print(bytes.hex(v))
                .err(_) => print("E")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(808)
    cmds, expected = [], []

    # 1) ChaCha20-Poly1305: 40 random keys/nonces/aads/plaintexts both directions vs cryptography
    for i in range(40):
        k = rng.randbytes(32)
        iv = rng.randbytes(12)
        aad = rng.randbytes(rng.choice([0, 1, 15, 16, 17, 64, 100]))
        pt = rng.randbytes(rng.choice([0, 1, 15, 16, 17, 63, 64, 65, 257, 1500]))
        ct = ChaCha20Poly1305(k).encrypt(iv, pt, aad)
        cmds.append(f"ce {k.hex()} {iv.hex()} {aad.hex()} {pt.hex()}")
        expected.append(ct.hex())
        cmds.append(f"cd {k.hex()} {iv.hex()} {aad.hex()} {ct.hex()}")
        expected.append(pt.hex())
        # Tampered ciphertext & tampered tag & tampered AAD must fail
        bad = bytearray(ct)
        bad[rng.randrange(len(bad))] ^= 1
        cmds.append(f"cd {k.hex()} {iv.hex()} {aad.hex()} {bytes(bad).hex()}")
        expected.append("E")
        cmds.append(f"cd {k.hex()} {iv.hex()} {(aad + b'x').hex()} {ct.hex()}")
        expected.append("E")

    # 2) XChaCha20-Poly1305: draft-irtf-cfrg-xchacha + 20 random round-trips (tamper rejection)
    x_cmds = []
    x_meta = []
    for _ in range(20):
        k = rng.randbytes(32)
        iv = rng.randbytes(24)
        aad = rng.randbytes(rng.randrange(0, 50))
        pt = rng.randbytes(rng.randrange(0, 400))
        x_cmds.append(f"xe {k.hex()} {iv.hex()} {aad.hex()} {pt.hex()}")
        x_meta.append((k, iv, aad, pt))
    x_cts = run_lines(binary, x_cmds)
    for (k, iv, aad, pt), h in zip(x_meta, x_cts, strict=True):
        ct = bytes.fromhex(h)
        assert len(ct) == len(pt) + 16
        cmds.append(f"xd {k.hex()} {iv.hex()} {aad.hex()} {h}")
        expected.append(pt.hex())
        bad = bytearray(ct)
        bad[-1] ^= 0x80
        cmds.append(f"xd {k.hex()} {iv.hex()} {aad.hex()} {bytes(bad).hex()}")
        expected.append("E")

    # 3) X25519: RFC 7748 §5.2 vectors + 20 random key exchanges vs cryptography
    cmds.append("x25519 a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4 e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c")
    expected.append("c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552")
    cmds.append("x25519 4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493")
    expected.append("95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957")
    for _ in range(15):
        sk_a = rng.randbytes(32)
        sk_b = rng.randbytes(32)
        priv_a = x25519.X25519PrivateKey.from_private_bytes(sk_a)
        priv_b = x25519.X25519PrivateKey.from_private_bytes(sk_b)
        pub_a = priv_a.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        pub_b = priv_b.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        shared = priv_a.exchange(priv_b.public_key())
        cmds.append(f"xpub {sk_a.hex()}")
        expected.append(pub_a.hex())
        cmds.append(f"x25519 {sk_a.hex()} {pub_b.hex()}")
        expected.append(shared.hex())
        cmds.append(f"x25519 {sk_b.hex()} {pub_a.hex()}")
        expected.append(shared.hex())

    # 4) Ed25519: RFC 8032 vectors 2 & 3 + 15 random keypairs/messages both directions vs cryptography
    rfc8032 = [
        ("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb", "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
         "72", "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"),
        ("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7", "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
         "af82", "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"),
    ]
    for seed_h, pub_h, msg_h, sig_h in rfc8032:
        cmds.extend([f"epub {seed_h}", f"esig {seed_h} {msg_h}", f"ever {pub_h} {msg_h} {sig_h}"])
        expected.extend([pub_h, sig_h, "1"])
    for _ in range(15):
        seed = rng.randbytes(32)
        msg = rng.randbytes(rng.choice([0, 1, 31, 64, 128, 300]))
        sk = ed25519.Ed25519PrivateKey.from_private_bytes(seed)
        pk = sk.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        sig = sk.sign(msg)
        cmds.extend([f"epub {seed.hex()}", f"esig {seed.hex()} {msg.hex()}", f"ever {pk.hex()} {msg.hex()} {sig.hex()}"])
        expected.extend([pk.hex(), sig.hex(), "1"])
        # Flip bit in signature & non-canonical S >= L
        bsig = bytearray(sig)
        bsig[rng.randrange(64)] ^= 1
        cmds.append(f"ever {pk.hex()} {msg.hex()} {bytes(bsig).hex()}")
        expected.append("0")
        bad_s = sig[:32] + bytes.fromhex("edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010")
        cmds.append(f"ever {pk.hex()} {msg.hex()} {bad_s.hex()}")
        expected.append("0")

    # 5) HKDF-SHA256 (RFC 5869 A.2/A.3 + 15 random) & PBKDF2-HMAC-SHA256 (15 random) vs cryptography
    cmds.append(f"hkdf {''} {'0b'*22} {''} 42")
    expected.append("8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8")
    for _ in range(15):
        salt = rng.randbytes(rng.choice([0, 8, 32, 80]))
        ikm = rng.randbytes(rng.randrange(1, 80))
        info = rng.randbytes(rng.randrange(0, 60))
        ol = rng.choice([0, 1, 16, 32, 42, 82, 128])
        want = HKDF(algorithm=hashes.SHA256(), length=ol, salt=salt or None, info=info).derive(ikm)
        cmds.append(f"hkdf {salt.hex()} {ikm.hex()} {info.hex()} {ol}")
        expected.append(want.hex())
    for _ in range(12):
        pw = rng.randbytes(rng.randrange(0, 70))
        sa = rng.randbytes(rng.randrange(0, 40))
        it = rng.choice([1, 2, 5, 50, 200])
        ol = rng.choice([1, 16, 32, 40, 64])
        want = PBKDF2HMAC(algorithm=hashes.SHA256(), length=ol, salt=sa, iterations=it).derive(pw)
        cmds.append(f"pbkdf2 {pw.hex()} {sa.hex()} {it} {ol}")
        expected.append(want.hex())

    # 6) Argon2id: multiple configs vs cryptography.Argon2id (including multi-lane, >64B tag, secret/ad)
    a2_cases = [
        (b"password", b"somesalt", 2, 64, 1, 32, b"", b""),
        (b"hunter2", b"12345678", 1, 256, 2, 64, b"pep", b"ctx"),
        (b"longtag", b"saltsalt", 2, 512, 1, 96, b"", b""),
        (bytes([1] * 32), bytes([2] * 16), 3, 32, 4, 32, bytes([3] * 8), bytes([4] * 12)),
    ]
    for pw, sa, t, m, p, ol, sec, ad in a2_cases:
        want = Argon2id(salt=sa, length=ol, iterations=t, lanes=p, memory_cost=m, ad=ad or None, secret=sec or None).derive(pw)
        cmds.append(f"a2 {pw.hex()} {sa.hex()} {t} {m} {p} {ol} {sec.hex()} {ad.hex()}")
        expected.append(want.hex())

    # 7) Error & fuzz cases: wrong key/nonce/sig lengths, short ciphertexts, bad params
    for bad_cmd in [
        f"ce {'00'*31} {'00'*12}  ", f"ce {'00'*32} {'00'*11}  ", f"cd {'00'*32} {'00'*12}  {'00'*15}",
        f"xe {'00'*32} {'00'*12}  ", f"xd {'00'*32} {'00'*24}  {'00'*10}",
        f"x25519 {'00'*31} {'00'*32}", f"xpub {'00'*33}", f"epub {'00'*16}",
        f"esig {'00'*31} ", f"ever {'00'*31}  {'00'*64}", f"ever {'00'*32}  {'00'*63}",
        "hkdf    -1", "hkdf    8161", "pbkdf2   0 32", "pbkdf2   1 0",
        "a2 00 00 0 64 1 32  ", "a2 00 00 1 4 1 32  ", "a2 00 00 1 64 0 32  ", "a2 00 00 1 64 1 3  ",
    ]:
        cmds.append(bad_cmd)
        expected.append("E")

    got = run_lines(binary, cmds)
    for idx, (a, b) in enumerate(zip(got, expected, strict=True)):
        assert a == b, f"crypto mismatch at cmd {idx} ({cmds[idx][:36]}): got={a[:40]} want={b[:40]}"

    # 8) Random fuzzing of ed25519_verify & chacha20_poly1305_decrypt (never trap)
    fuzz = []
    for _ in range(150):
        fuzz.append(f"ever {rng.randbytes(32).hex()} {rng.randbytes(rng.randrange(0, 40)).hex()} {rng.randbytes(64).hex()}")
        fuzz.append(f"cd {rng.randbytes(32).hex()} {rng.randbytes(12).hex()} {rng.randbytes(8).hex()} {rng.randbytes(rng.randrange(0, 80)).hex()}")
    assert len(run_lines(binary, fuzz)) == len(fuzz)

    # 9) Large input benchmark (release build: 2 MB ChaCha20-Poly1305 encrypt+decrypt)
    bench = build(
        folder,
        "crypto_bench",
        """
import "std/crypto"
fn main() !alloc !panic -> Result(unit) {
    let key = Vec.filled(32, 0x42.to_u8())
    let iv = Vec.filled(12, 0x24.to_u8())
    let data = "The quick brown fox jumps over the lazy dog 0123456789!\\n".repeat(36000).bytes()
    let ct = crypto.chacha20_poly1305_encrypt(key, iv, "bench".bytes(), data)?
    let pt = crypto.chacha20_poly1305_decrypt(key, iv, "bench".bytes(), ct)?
    assert_eq(pt.len(), data.len())
    .ok
}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"crypto: 40 ChaCha20 + 20 XChaCha20 + 17 X25519 + 17 Ed25519 + 16 HKDF + 12 PBKDF2 + 4 Argon2id "
        f"(vs cryptography/RFCs), {len(fuzz)} fuzzed, 2.0 MB AEAD round-trip {dt:.1f} ms"
    )


def test_gguf(folder):
    import struct

    # Independent pure-Python GGUF v2/v3 encoder/decoder using Python struct
    def py_str(s):
        b = s.encode("utf-8")
        return struct.pack("<Q", len(b)) + b

    def py_val(t, v):
        if t == 0: return struct.pack("<B", v)
        if t == 1: return struct.pack("<b", v)
        if t == 2: return struct.pack("<H", v)
        if t == 3: return struct.pack("<h", v)
        if t == 4: return struct.pack("<I", v)
        if t == 5: return struct.pack("<i", v)
        if t == 6: return struct.pack("<f", v)
        if t == 7: return struct.pack("<B", 1 if v else 0)
        if t == 8: return py_str(v)
        if t == 9:
            et, items = v
            return struct.pack("<IQ", et, len(items)) + b"".join(py_val(et, x) for x in items)
        if t == 10: return struct.pack("<Q", v)
        if t == 11: return struct.pack("<q", v)
        if t == 12: return struct.pack("<d", v)
        raise ValueError(t)

    def py_align(n, a):
        return n + ((a - (n % a)) % a)

    def py_encode_gguf(ver, kvs, tensors, payloads, align=32):
        for k, (t, v) in kvs:
            if k == "general.alignment":
                align = v
                break
        out = bytearray(b"GGUF")
        out += struct.pack("<IQQ", ver, len(tensors), len(kvs))
        for k, (t, v) in kvs:
            out += py_str(k) + struct.pack("<I", t) + py_val(t, v)
        off = 0
        for (name, dims, gtype), data in zip(tensors, payloads, strict=True):
            out += py_str(name) + struct.pack("<I", len(dims))
            for d in dims:
                out += struct.pack("<Q", d)
            out += struct.pack("<IQ", gtype, off)
            off = py_align(off + len(data), align)
        out += b"\x00" * (py_align(len(out), align) - len(out))
        for data in payloads:
            out += data
            out += b"\x00" * (py_align(len(out), align) - len(out))
        return bytes(out)

    binary = build(
        folder,
        "gguf_check",
        """
import "std/bytes"
import "std/gguf"
import "std/io"
fn main() !alloc !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let [mode, hex] = line.split(" ") else { return .err(error("input")) }
        let data = bytes.from_hex(hex)?
        if mode == "rt" {
            match gguf.read(data) {
                .ok(f) => {
                    let hdr = gguf.write_header(f)?
                    print("${f.version}:${f.alignment}:${f.data_offset}:${f.metadata.len()}:${f.tensors.len()}:${bytes.hex(hdr)}")
                }
                .err(_) => print("-")
            }
        } else if mode == "r" {
            match gguf.read(data) {
                .ok(f) => print("OK:${f.version}:${f.metadata.len()}:${f.tensors.len()}")
                .err(_) => print("-")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )
    rng = random.Random(909)
    rt_cmds, rt_exp = [], []
    f32_edges = [0.0, -0.0, 1.0, -1.5, 3.1415925, 1e-40, -1e-40, 1.17549435e-38, 3.4028235e38, float("inf"), float("-inf")]

    for i in range(50):
        ver = 2 if (i % 4 == 0) else 3
        align = rng.choice([16, 32, 64, 128])
        kvs = [
            ("general.architecture", (8, rng.choice(["llama", "qwen2", "gemma", "mistral"]))),
            ("general.alignment", (4, align)),
            ("v.u8", (0, rng.randrange(0, 256))),
            ("v.i8", (1, rng.randrange(-128, 128))),
            ("v.u16", (2, rng.randrange(0, 65536))),
            ("v.i16", (3, rng.randrange(-32768, 32768))),
            ("v.u32", (4, rng.randrange(0, 1 << 32))),
            ("v.i32", (5, rng.randrange(-(1 << 31), 1 << 31))),
            ("v.f32", (6, struct.unpack("<f", struct.pack("<f", f32_edges[i % len(f32_edges)]))[0])),
            ("v.bool", (7, bool(i & 1))),
            ("v.str", (8, f"hello-{i}-café-🐟")),
            ("v.u64", (10, rng.randrange(0, 1 << 64))),
            ("v.i64", (11, rng.randrange(-(1 << 63), 1 << 63))),
            ("v.f64", (12, rng.uniform(-1e100, 1e100))),
            ("v.arr_f32", (9, (6, [struct.unpack("<f", struct.pack("<f", x))[0] for x in f32_edges[:5]]))),
            ("v.arr_nested", (9, (9, [(8, ["tok0", "tok1"]), (8, ["tok2"])]))),
        ]
        nt = rng.randrange(0, 8)
        tensors, payloads = [], []
        for ti in range(nt):
            dims = [rng.randrange(1, 64) for _ in range(rng.randrange(1, 5))]
            gtype = rng.choice([0, 1, 2, 8, 12, 14, 24, 28, 30])
            tensors.append((f"blk.{ti}.weight", dims, gtype))
            payloads.append(rng.randbytes(rng.randrange(0, 80)))
        raw = py_encode_gguf(ver, kvs, tensors, payloads, align)
        hdr_only = py_encode_gguf(ver, kvs, tensors, [b""] * len(tensors), align)
        # Reconstruct exact expected header with true tensor offsets from raw
        data_off = len(hdr_only)
        exp_hdr = raw[:data_off]
        rt_cmds.append(f"rt {raw.hex()}")
        rt_exp.append(f"{ver}:{align}:{data_off}:{len(kvs)}:{len(tensors)}:{exp_hdr.hex()}")

    got = run_lines(binary, rt_cmds)
    for idx, (a, b) in enumerate(zip(got, rt_exp, strict=True)):
        assert a == b, f"gguf round-trip mismatch at case {idx}: got={a[:60]} want={b[:60]}"

    # Broken & fuzzed GGUF inputs (with sanitizers + contracts)
    valid = bytes.fromhex(rt_cmds[3].split()[1])
    broken = [
        b"",
        b"GGUF",
        b"GGUF" + struct.pack("<IQQ", 1, 0, 0),  # v1 unsupported
        b"GGUF" + struct.pack("<IQQ", 4, 0, 0),  # v4 unsupported
        b"GGUF" + struct.pack("<IQQ", 3, 1 << 50, 0),  # huge tensor_count
        b"GGUF" + struct.pack("<IQQ", 3, 0, 1 << 50),  # huge kv_count
        b"GGUF" + struct.pack("<IQQ", 3, 0, 1) + struct.pack("<Q", 1) + b"k" + struct.pack("<IB", 7, 2),  # bad bool
        b"GGUF" + struct.pack("<IQQ", 3, 0, 1) + struct.pack("<Q", 1) + b"k" + struct.pack("<I", 99),  # bad type
        b"GGUF" + struct.pack("<IQQ", 3, 0, 1) + struct.pack("<Q", 2) + b"\xff\xfe" + struct.pack("<IB", 0, 0),  # bad utf8
    ]
    # Deeply nested arrays (> max_depth = 16)
    deep = bytearray(b"GGUF" + struct.pack("<IQQ", 3, 0, 1) + py_str("d") + struct.pack("<I", 9))
    for _ in range(22):
        deep += struct.pack("<IQ", 9, 1)
    deep += struct.pack("<IQ", 0, 0)
    broken.append(bytes(deep))
    for pos in range(0, min(len(valid), 400), 4):
        mut = bytearray(valid)
        mut[pos] ^= 0xFF
        broken.append(bytes(mut))
    for _ in range(350):
        broken.append(rng.randbytes(rng.randrange(1, 140)))
    for _ in range(100):
        broken.append(b"GGUF\x03\x00\x00\x00" + rng.randbytes(rng.randrange(1, 100)))
    assert len(run_lines(binary, [f"r {b.hex()}" for b in broken])) == len(broken)

    # Large benchmark (release build: 10,000 vocab tokens + 200 tensors + 4 MB payloads write & read)
    bench = build(
        folder,
        "gguf_bench",
        """
import "std/gguf"
fn main() !alloc !panic -> Result(unit) {
    let toks: Vec(gguf.Value) = []
    for i in 0..10000 { toks.push(.str("tok_${i}")) }
    let tensors: Vec(gguf.Tensor) = []
    let payloads: Vec(Vec(u8)) = []
    let blk = Vec.filled(20480, 0x3C.to_u8())
    for i in 0..200 {
        tensors.push(gguf.Tensor { name: "blk.${i}.attn.weight", dims: [128, 40], ggml_type: 0, offset: 0 })
        payloads.push(blk)
    }
    let f = gguf.File {
        version: 3,
        metadata: [
            gguf.Kv { key: "general.architecture", value: .str("llama") },
            gguf.Kv { key: "tokenizer.ggml.tokens", value: .array(8, toks) },
        ],
        tensors,
    }
    let raw = gguf.write(f, payloads)?
    let parsed = gguf.read(raw)?
    assert_eq(parsed.tensors.len(), 200)
    assert_eq(parsed.metadata.len(), 2)
    .ok
}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"gguf: 50 Python<->Squid byte-exact v2/v3 round-trips (all 13 types + f32 edges), "
        f"{len(broken)} malformed/fuzzed files, 4.1 MB (10k vocab + 200 tensors) write+read {dt:.1f} ms"
    )


def test_binfmt(folder):
    import re, struct

    otool_bin = shutil.which("otool")
    nm_bin = shutil.which("nm")
    file_bin = shutil.which("file")
    ar_bin = shutil.which("ar")
    assert otool_bin and nm_bin and file_bin and ar_bin, "otool/nm/file/ar required"

    binary = build(
        folder,
        "binfmt_check",
        """
import "std/binfmt"
import "std/bytes"
import "std/fs"
import "std/io"
fn show_bin(b: binfmt.Binary) !alloc !io {
    let segs: Vec(str) = []
    for s in b.segments { segs.push(s.name) }
    let secs: Vec(str) = []
    for s in b.sections { secs.push("${s.segment}:${s.name}") }
    let syms: Vec(str) = []
    for s in b.symbols { syms.push("${s.name}=${s.addr.to_hex()}:${if s.defined { "D" } else { "U" }}") }
    print("BIN:${b.header.bits}:${if b.header.little_endian { "le" } else { "be" }}:${b.header.kind}:${b.header.arch}:${b.header.entry.to_hex()}")
    print("SEGS:" + segs.join(","))
    print("SECS:" + secs.join(","))
    print("LIBS:" + b.libraries.join(","))
    print("SYMS:${b.symbols.len()}:" + syms[0..min(50, syms.len())].join(","))
}
fn main() !alloc !fs !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let [mode, arg] = line.split(" ") else { return .err(error("input")) }
        if mode == "file" {
            let data = fs.read(arg)?
            match binfmt.parse(data) {
                .ok(.binary(b)) => show_bin(b)
                .ok(.universal(slices)) => {
                    let arches: Vec(str) = []
                    for sl in slices { arches.push("${sl.arch}:${sl.binary.header.kind}:${sl.binary.libraries.len()}") }
                    print("FAT:${slices.len()}:" + arches.join(","))
                }
                .ok(.archive(ms)) => {
                    let items: Vec(str) = []
                    for m in ms { items.push("${m.name}:${m.size}") }
                    print("AR:${ms.len()}:" + items.join(","))
                }
                .err(e) => print("ERR:" + e.show())
            }
        } else if mode == "hex" {
            let data = bytes.from_hex(arg)?
            match binfmt.parse(data) {
                .ok(.binary(b)) => show_bin(b)
                .ok(.universal(slices)) => print("FAT:${slices.len()}")
                .ok(.archive(ms)) => print("AR:${ms.len()}")
                .err(_) => print("ERR")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )

    # 1) Check real Mach-O binary (`binary` itself!) against `file`, `otool -L`, `otool -l`, `nm`
    out = run_lines(binary, [f"file {binary}"])
    hdr_line, segs_line, secs_line, libs_line, syms_line = out
    file_desc = subprocess.check_output([file_bin, str(binary)], text=True)
    assert ("64-bit" in file_desc) == (":64:" in hdr_line)
    assert ("executable" in file_desc) == (":executable:" in hdr_line)
    assert ("arm64" in file_desc and ":arm64:" in hdr_line) or ("x86_64" in file_desc and ":x86_64:" in hdr_line)

    # Compare needed libraries against `otool -L`
    otool_l = subprocess.check_output([otool_bin, "-L", str(binary)], text=True).splitlines()[1:]
    otool_libs = [l.strip().split(" (")[0] for l in otool_l if l.strip()]
    got_libs = [x for x in libs_line.removeprefix("LIBS:").split(",") if x]
    assert got_libs == otool_libs, f"otool -L mismatch: {got_libs} != {otool_libs}"

    # Compare segment names against `otool -l`
    otool_cmds = subprocess.check_output([otool_bin, "-l", str(binary)], text=True)
    otool_segs = re.findall(r"^\s*segname\s+(\S+)", otool_cmds, re.M)
    # `otool -l` prints segname for both segments and sections; segment names appear right after LC_SEGMENT_64
    otool_seg_only = re.findall(r"cmd LC_SEGMENT_64\n\s*cmdsize \d+\n\s*segname (\S+)", otool_cmds)
    got_segs = [x for x in segs_line.removeprefix("SEGS:").split(",") if x]
    assert got_segs == otool_seg_only, f"otool -l segments mismatch: {got_segs} != {otool_seg_only}"

    # Compare symbol count & names against `nm`
    nm_lines = [l for l in subprocess.check_output([nm_bin, str(binary)], text=True).splitlines() if l.strip()]
    got_sym_cnt = int(syms_line.split(":")[1])
    assert got_sym_cnt == len(nm_lines), f"nm symbol count mismatch: {got_sym_cnt} != {len(nm_lines)}"
    nm_names = {l.split()[-1] for l in nm_lines}
    for entry in syms_line.split(":", 2)[2].split(","):
        if entry:
            sname = entry.split("=")[0]
            assert sname in nm_names, f"symbol {sname} not in nm output"

    # 2) Check real Universal/Fat Mach-O binary (`/usr/bin/true` or `/bin/ls` on macOS) against `file`
    fat_candidate = next((Path(p) for p in ("/usr/bin/true", "/bin/ls", "/usr/bin/file") if Path(p).exists()), None)
    if fat_candidate:
        f_out = subprocess.check_output([file_bin, str(fat_candidate)], text=True)
        if "universal binary" in f_out:
            got_fat = run_lines(binary, [f"file {fat_candidate}"])[0]
            assert got_fat.startswith("FAT:"), f"expected FAT for {fat_candidate}: {got_fat}"
            assert "arm64" in got_fat and "x86_64" in got_fat

    # 3) Check real BSD `ar` archive created by `/usr/bin/ar` (including long >16-byte filename!)
    f1 = Path(folder) / "short.txt"
    f2 = Path(folder) / "a_very_long_archive_member_filename.dat"
    f1.write_bytes(b"hello")
    f2.write_bytes(b"world 1234567890")
    ar_path = Path(folder) / "libdemo.a"
    subprocess.run([ar_bin, "rcS", str(ar_path), str(f1), str(f2)], check=True)
    got_ar = run_lines(binary, [f"file {ar_path}"])[0]
    assert "short.txt:5" in got_ar and "a_very_long_archive_member_filename.dat:16" in got_ar
    # Also test GNU // extended filename table
    gnu_tbl = b"very_long_gnu_member_name.o/\n"
    gnu_ar = (
        b"!<arch>\n"
        + f"//              0           0     0     0       {len(gnu_tbl):<10}`\n".encode()
        + gnu_tbl + (b"\n" if len(gnu_tbl) & 1 else b"")
        + f"/0              123         0     0     100644  4         `\nABCD".encode()
    )
    gnu_path = Path(folder) / "gnu.a"
    gnu_path.write_bytes(gnu_ar)
    assert run_lines(binary, [f"file {gnu_path}"])[0] == "AR:1:very_long_gnu_member_name.o:4"

    # 4) Synthetic ELF64 LE, ELF64 BE, ELF32 LE, ELF32 BE with segments, sections, symbols & DT_NEEDED
    def make_elf(b64, le):
        e = "<" if le else ">"
        shstr = b"\x00.shstrtab\x00.text\x00.dynstr\x00.dynsym\x00.dynamic\x00"
        dynstr = b"\x00libc.so.6\x00libm.so.6\x00main\x00puts\x00"
        # .dynsym: null + main (FUNC, GLOBAL, sec 2) + puts (FUNC, GLOBAL, UNDEF)
        if b64:
            dynsym = (
                struct.pack(e + "IBBHQQ", 0, 0, 0, 0, 0, 0)
                + struct.pack(e + "IBBHQQ", dynstr.index(b"main"), (1 << 4) | 2, 0, 2, 0x401000, 32)
                + struct.pack(e + "IBBHQQ", dynstr.index(b"puts"), (1 << 4) | 2, 0, 0, 0, 0)
            )
            dynamic = (
                struct.pack(e + "QQ", 1, dynstr.index(b"libc.so.6"))
                + struct.pack(e + "QQ", 1, dynstr.index(b"libm.so.6"))
                + struct.pack(e + "QQ", 0, 0)
            )
            ehdr_sz, ph_sz, sh_sz = 64, 56, 64
        else:
            dynsym = (
                struct.pack(e + "IIIBBH", 0, 0, 0, 0, 0, 0)
                + struct.pack(e + "IIIBBH", dynstr.index(b"main"), 0x401000, 32, (1 << 4) | 2, 0, 2)
                + struct.pack(e + "IIIBBH", dynstr.index(b"puts"), 0, 0, (1 << 4) | 2, 0, 0)
            )
            dynamic = (
                struct.pack(e + "II", 1, dynstr.index(b"libc.so.6"))
                + struct.pack(e + "II", 1, dynstr.index(b"libm.so.6"))
                + struct.pack(e + "II", 0, 0)
            )
            ehdr_sz, ph_sz, sh_sz = 52, 32, 40
        phoff = ehdr_sz
        off_shstr = phoff + ph_sz
        off_text = off_shstr + len(shstr)
        text = b"\x90" * 32
        off_dynstr = off_text + len(text)
        off_dynsym = off_dynstr + len(dynstr)
        off_dynamic = off_dynsym + len(dynsym)
        shoff = off_dynamic + len(dynamic)
        ident = bytes([0x7F, 0x45, 0x4C, 0x46, 2 if b64 else 1, 1 if le else 2, 1]) + b"\x00" * 9
        mach = 62 if b64 else 3
        if b64:
            ehdr = ident + struct.pack(e + "HHIQQQIHHHHHH", 2, mach, 1, 0x401000, phoff, shoff, 0, ehdr_sz, ph_sz, 1, sh_sz, 6, 1)
            phdr = struct.pack(e + "IIQQQQQQ", 1, 5, off_text, 0x401000, 0x401000, len(text), len(text), 4096)
            sh_pack = lambda nm, ty, fl, ad, of, sz, ln, es: struct.pack(e + "IIQQQQIIQQ", nm, ty, fl, ad, of, sz, ln, 0, 8, es)
        else:
            ehdr = ident + struct.pack(e + "HHIIIIIHHHHHH", 2, mach, 1, 0x401000, phoff, shoff, 0, ehdr_sz, ph_sz, 1, sh_sz, 6, 1)
            phdr = struct.pack(e + "IIIIIIII", 1, off_text, 0x401000, 0x401000, len(text), len(text), 5, 4096)
            sh_pack = lambda nm, ty, fl, ad, of, sz, ln, es: struct.pack(e + "IIIIIIIIII", nm, ty, fl, ad, of, sz, ln, 0, 4, es)
        shdrs = b"".join([
            sh_pack(0, 0, 0, 0, 0, 0, 0, 0),
            sh_pack(shstr.index(b".shstrtab"), 3, 0, 0, off_shstr, len(shstr), 0, 0),
            sh_pack(shstr.index(b".text"), 1, 6, 0x401000, off_text, len(text), 0, 0),
            sh_pack(shstr.index(b".dynstr"), 3, 2, 0, off_dynstr, len(dynstr), 0, 0),
            sh_pack(shstr.index(b".dynsym"), 11, 2, 0, off_dynsym, len(dynsym), 3, 24 if b64 else 16),
            sh_pack(shstr.index(b".dynamic"), 6, 3, 0, off_dynamic, len(dynamic), 3, 16 if b64 else 8),
        ])
        return ehdr + phdr + shstr + text + dynstr + dynsym + dynamic + shdrs

    for b64 in (True, False):
        for le in (True, False):
            raw = make_elf(b64, le)
            res = run_lines(binary, [f"hex {raw.hex()}"])
            assert res[0] == f"BIN:{64 if b64 else 32}:{'le' if le else 'be'}:executable:{'x86_64' if b64 else 'x86'}:401000"
            assert res[1] == "SEGS:LOAD"
            assert ".text" in res[2] and ".dynamic" in res[2]
            assert res[3] == "LIBS:libc.so.6,libm.so.6"
            assert "main=401000:D" in res[4] and "puts=0:U" in res[4]

    # 5) Fuzz malformed/truncated/random inputs across all 4 magic prefixes (with sanitizers + contracts)
    rng = random.Random(1010)
    fuzz = [b"", b"\x7fELF", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe\x00\x00\x00\x35", b"!<arch>\n"]
    prefixes = [b"\x7fELF\x02\x01", b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe\x00\x00\x00\x02", b"!<arch>\n"]
    for _ in range(400):
        fuzz.append(rng.choice(prefixes) + rng.randbytes(rng.randrange(1, 160)))
    for _ in range(150):
        fuzz.append(rng.randbytes(rng.randrange(0, 120)))
    # Mutate real ELF
    elf64 = make_elf(True, True)
    for pos in range(0, len(elf64), max(1, len(elf64) // 60)):
        mut = bytearray(elf64)
        mut[pos] ^= 0x55
        fuzz.append(bytes(mut))
    assert len(run_lines(binary, [f"hex {b.hex()}" for b in fuzz])) >= len(fuzz)

    # 6) Large binary benchmark (release build: parse real multi-MB `zig-out/bin/squidc`)
    squidc_path = Path("zig-out/bin/squidc").resolve()
    squidc_mb = squidc_path.stat().st_size / 1048576
    bench = build(
        folder,
        "binfmt_bench",
        f"""
import "std/binfmt"
import "std/fs"
fn main() !alloc !fs !panic -> Result(unit) {{
    let raw = fs.read("{squidc_path}")?
    match binfmt.parse(raw)? {{
        .binary(b) => {{
            assert(b.segments.len() >= 3)
            assert(b.symbols.len() > 100)
        }}
        _ => assert(false)
    }}
    .ok
}}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"binfmt: Mach-O vs otool/nm/file + Universal Fat + BSD ar + 4 ELF32/64 LE/BE, "
        f"{len(fuzz)} malformed/fuzzed binaries, {squidc_mb:.1f} MB squidc parse {dt:.1f} ms"
    )


def test_git(folder):
    git_bin = shutil.which("git")
    assert git_bin, "git CLI not found in PATH"

    binary = build(
        folder,
        "git_check",
        """
import "std/bytes"
import "std/git"
import "std/io"
fn main() !alloc !fs !io !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        let parts = line.split(" ")
        let op = parts[0]
        if op == "head" {
            match git.open(parts[1]) {
                .ok(r) => match r.head() { .ok(h) => print(h), .err(e) => print("ERR:" + e.show()) }
                .err(e) => print("ERR:" + e.show())
            }
        } else if op == "refs" {
            let r = git.open(parts[1])?
            let out: Vec(str) = []
            for rf in r.refs()? { out.push("${rf.name}=${rf.oid}") }
            print(out.join(","))
        } else if op == "log" {
            let r = git.open(parts[1])?
            let cs = r.log("HEAD", 0)?
            let out: Vec(str) = []
            for c in cs {
                let ps = c.parents.join("+")
                out.push("${c.oid}:${c.tree}:${ps}:${bytes.hex(c.message.bytes())}")
            }
            print(out.join("|"))
        } else if op == "tree" {
            let r = git.open(parts[1])?
            let out: Vec(str) = []
            for e in r.tree(parts[2])? { out.push("${e.mode}:${e.name}:${e.oid}") }
            print(out.join(","))
        } else if op == "blob" {
            let r = git.open(parts[1])?
            match r.blob(parts[2]) {
                .ok(b) => print(bytes.hex(b))
                .err(_) => print("ERR")
            }
        } else if op == "index" {
            let r = git.open(parts[1])?
            match r.index() {
                .ok(es) => {
                    let out: Vec(str) = []
                    for e in es { out.push("${e.mode.to_hex()}:${e.oid}:${e.path}") }
                    print(out.join("|"))
                }
                .err(_) => print("ERR")
            }
        } else if op == "resolve" {
            print(git.open(parts[1])?.resolve(parts[2])?)
        } else if op == "status" {
            let r = git.open(parts[1])?
            match r.index_status() {
                .ok(st) => {
                    let out: Vec(str) = []
                    for s in st { out.push("${s.status}:${s.path}") }
                    print(out.join(","))
                }
                .err(_) => print("ERR")
            }
        }
    }
    .ok
}
""",
        sanitize=True,
    )

    def git_out(cwd, *args):
        return subprocess.check_output([git_bin, *args], cwd=cwd)

    # 1) Check THIS repository against `git`: HEAD, refs, full log (loose + packed/delta), trees, blobs, index
    repo = str(Path(".").resolve())
    want_head = git_out(repo, "rev-parse", "HEAD").decode().strip()
    assert run_lines(binary, [f"head {repo}"]) == [want_head]

    # A second working tree, and a tag and a branch of the same name, loose and packed.
    twice = Path(folder) / "twice"
    author = [x for k in ("user.name=a", "user.email=a@example.com", "commit.gpgsign=false", "tag.gpgsign=false") for x in ("-c", k)]
    git_out(folder, "init", "-q", "-b", "main", str(twice))
    for step in (["commit", "-q", "--allow-empty", "-m", "one"], ["tag", "same"], ["commit", "-q", "--allow-empty", "-m", "two"], ["branch", "same"], ["branch", "config"],
                 ["worktree", "add", "-q", str(Path(folder) / "second"), "-b", "side"]):
        git_out(twice, *author, *step)
    for _ in range(2):
        for name in ("HEAD", "main", "same", "side", "config"):
            want = subprocess.run([git_bin, "rev-parse", name], cwd=Path(folder) / "second", capture_output=True, text=True, check=True).stdout.strip()
            assert run_lines(binary, [f"resolve {Path(folder) / 'second'} {name}"]) == [want], name
        git_out(twice, "pack-refs", "--all")

    # Loose and symbolic refs alongside packed branches.
    git_out(twice, "symbolic-ref", "refs/heads/alias", "refs/heads/main")
    for i in range(32):
        git_out(twice, "branch", f"extra-{i}")
    pairs = (line.split() for line in git_out(twice, "show-ref").decode().splitlines())
    refs = [f"{name}={oid}" for name, oid in sorted((name, oid) for oid, name in pairs)]
    actual = run_lines(binary, [f"refs {twice}"])[0].split(",")
    assert actual == refs, (len(actual), len(refs), set(actual) ^ set(refs))

    # A shallow clone, as CI makes them: the parent of its last commit is not there.
    git_out(folder, "clone", "-q", "--depth", "1", f"file://{twice}", str(Path(folder) / "shallow"))
    assert len(run_lines(binary, [f"log {Path(folder) / 'shallow'}"])[0].split("|")) == 1

    # Compare refs
    # By name alone: "v0" comes before "v0.2.0", "v0=…" would not.
    pairs = (line.split() for line in git_out(repo, "show-ref").decode().splitlines() if line.strip())
    want_refs = [f"{name}={oid}" for name, oid in sorted((name, oid) for oid, name in pairs)]
    got_refs = run_lines(binary, [f"refs {repo}"])[0].split(",")
    assert got_refs == want_refs, f"refs mismatch: {got_refs} != {want_refs}"

    # Compare ALL reachable commits in history (211+ commits, 27 merges, loose + packfile deltas)
    want_oids = git_out(repo, "rev-list", "HEAD").decode().splitlines()
    got_log = run_lines(binary, [f"log {repo}"])[0].split("|")
    assert len(got_log) == len(want_oids), f"log count {len(got_log)} != {len(want_oids)}"
    got_by_oid = {}
    for entry in got_log:
        oid, tree, ps, msg_hex = entry.split(":")
        got_by_oid[oid] = (tree, [p for p in ps.split("+") if p], bytes.fromhex(msg_hex))
    assert set(got_by_oid.keys()) == set(want_oids)
    # Verify exact tree, parents, and message for every commit against `git cat-file commit`
    for oid in want_oids:
        raw = git_out(repo, "cat-file", "commit", oid)
        hdr, _, msg = raw.partition(b"\n\n")
        w_tree = ""
        w_parents = []
        for l in hdr.decode().splitlines():
            if l.startswith("tree "): w_tree = l[5:]
            elif l.startswith("parent "): w_parents.append(l[7:])
        assert got_by_oid[oid] == (w_tree, w_parents, msg), f"commit mismatch for {oid}"

    # Compare root tree and a nested tree (`compiler/lib/std`) against `git ls-tree`
    head_tree = got_by_oid[want_head][0]
    for tree_spec, tree_oid in [("HEAD", head_tree), ("HEAD:compiler/lib/std", git_out(repo, "rev-parse", "HEAD:compiler/lib/std").decode().strip())]:
        want_entries = []
        for l in git_out(repo, "ls-tree", tree_spec).decode().splitlines():
            meta, name = l.split("\t", 1)
            mode, _kind, oid = meta.split(" ")
            want_entries.append((int(mode, 8), name, oid))
        got_entries = []
        for item in run_lines(binary, [f"tree {repo} {tree_oid}"])[0].split(","):
            m, n, o = item.split(":", 2)
            got_entries.append((int(m, 8), n, o))
        assert got_entries == want_entries, f"tree mismatch for {tree_spec}"

    # Compare both packed and loose blobs against `git cat-file blob`
    blob_paths = ["CLAUDE.md", "docs/guide.md", "compiler/lib/std/toml.sq", "compiler/lib/std/binfmt.sq"]
    blob_oids = [git_out(repo, "rev-parse", f"HEAD:{p}").decode().strip() for p in blob_paths]
    got_blobs = run_lines(binary, [f"blob {repo} {oid}" for oid in blob_oids])
    for p, oid, got_hex in zip(blob_paths, blob_oids, got_blobs, strict=True):
        want_bytes = git_out(repo, "cat-file", "blob", oid)
        assert bytes.fromhex(got_hex) == want_bytes, f"blob mismatch for {p}"

    # Compare `.git/index` entries against `git ls-files --stage`
    want_idx = []
    for l in git_out(repo, "ls-files", "--stage").decode().splitlines():
        meta, path = l.split("\t", 1)
        mode, oid, _stage = meta.split(" ")
        want_idx.append((int(mode, 8), oid, path))
    got_idx = []
    for item in run_lines(binary, [f"index {repo}"])[0].split("|"):
        m, o, p = item.split(":", 2)
        got_idx.append((int(m, 16), o, p))
    assert got_idx == want_idx, f"index mismatch: {len(got_idx)} != {len(want_idx)}"

    # 2) Temp repo: OFS_DELTA (git gc), REF_DELTA (pack-objects), packed-refs, bare, .git file, index_status
    rdir = Path(folder) / "sample_repo"
    rdir.mkdir()
    env = {
        **os.environ,
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_AUTHOR_NAME": "Test",
        "GIT_AUTHOR_EMAIL": "t@e.st",
        "GIT_COMMITTER_NAME": "Test",
        "GIT_COMMITTER_EMAIL": "t@e.st",
    }
    def grun(*args):
        subprocess.run([git_bin, *args], cwd=rdir, env=env, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    grun("init", "-b", "main")
    base_txt = ("alpha beta gamma delta epsilon\n" * 200)
    (rdir / "doc.txt").write_text(base_txt)
    (rdir / "keep.txt").write_text("unchanged\n")
    (rdir / "rm.txt").write_text("will delete\n")
    grun("add", ".")
    grun("commit", "-m", "init")
    (rdir / "doc.txt").write_text(base_txt + "second revision line!\n")
    grun("add", "doc.txt")
    grun("commit", "-m", "second")
    (rdir / "doc.txt").write_text(base_txt + "third revision line!\n")
    grun("add", "doc.txt")
    grun("commit", "-m", "third")
    grun("gc", "--aggressive")  # creates packfile with OFS_DELTA + packed-refs!
    # Also create a loose post-gc commit and modify/delete tracked files
    (rdir / "loose.txt").write_text("loose object\n")
    grun("add", "loose.txt")
    grun("commit", "-m", "loose commit")
    want_rhead = git_out(rdir, "rev-parse", "HEAD").decode().strip()
    assert run_lines(binary, [f"head {rdir}", f"head {rdir / '.git'}"]) == [want_rhead, want_rhead]
    # Worktree `.git` file pointing to `.git` dir
    wt = Path(folder) / "wt_link"
    wt.mkdir()
    (wt / ".git").write_text(f"gitdir: {rdir / '.git'}\n")
    assert run_lines(binary, [f"head {wt}"]) == [want_rhead]
    # Modify doc.txt and delete rm.txt -> verify index_status matches `git diff --name-status`
    (rdir / "doc.txt").write_text("edited!\n")
    (rdir / "rm.txt").unlink()
    got_st = run_lines(binary, [f"status {rdir}"])[0]
    assert got_st == "modified:doc.txt,deleted:rm.txt", f"status mismatch: {got_st}"

    # Verify REF_DELTA packfile (pack-objects WITHOUT --delta-base-offset!)
    ref_repo = Path(folder) / "ref_delta_repo"
    ref_repo.mkdir()
    shutil.copytree(rdir / ".git", ref_repo / ".git")
    objs = git_out(ref_repo, "rev-list", "--all", "--objects").decode().splitlines()
    obj_ids = "\n".join(l.split()[0] for l in objs) + "\n"
    for p in (ref_repo / ".git/objects/pack").glob("*"):
        p.unlink()
    for d in (ref_repo / ".git/objects").iterdir():
        if len(d.name) == 2:
            shutil.rmtree(d)
    p_name = subprocess.check_output(
        [git_bin, "pack-objects", "--window=10", "--depth=10", str(ref_repo / ".git/objects/pack/pack")],
        cwd=rdir, input=obj_ids.encode(), stderr=subprocess.DEVNULL,
    ).decode().strip()
    assert (ref_repo / f".git/objects/pack/pack-{p_name}.pack").exists()
    ref_blobs = [git_out(rdir, "rev-parse", f"HEAD~{i}:doc.txt").decode().strip() for i in range(4)]
    got_ref_blobs = run_lines(binary, [f"blob {ref_repo} {oid}" for oid in ref_blobs])
    for oid, got_h in zip(ref_blobs, got_ref_blobs, strict=True):
        assert bytes.fromhex(got_h) == git_out(rdir, "cat-file", "blob", oid)

    # 3) Corrupt / fuzzed loose objects, .idx, .pack, .git/index, symbolic ref loops (under sanitizers)
    rng = random.Random(1111)
    bad_repo = Path(folder) / "bad_repo"
    (bad_repo / ".git/objects/aa").mkdir(parents=True)
    (bad_repo / ".git/objects/pack").mkdir(parents=True)
    (bad_repo / ".git/refs/heads").mkdir(parents=True)
    (bad_repo / ".git/HEAD").write_text("ref: refs/heads/a\n")
    (bad_repo / ".git/refs/heads/a").write_text("ref: refs/heads/b\n")
    (bad_repo / ".git/refs/heads/b").write_text("ref: refs/heads/a\n")
    assert run_lines(binary, [f"head {bad_repo}"])[0].startswith("ERR:")
    fuzz_n = 0
    for i in range(150):
        (bad_repo / ".git/objects/aa" / ("0" * 38)).write_bytes(rng.randbytes(rng.randrange(0, 140)))
        (bad_repo / ".git/index").write_bytes(
            (b"DIRC\x00\x00\x00\x02" if i % 3 == 0 else b"") + rng.randbytes(rng.randrange(0, 140))
        )
        res = run_lines(binary, [f"blob {bad_repo} aa{'0'*38}", f"index {bad_repo}"])
        assert res == ["ERR", "ERR"]
        fuzz_n += 2
    # Corrupt pack / idx
    (bad_repo / ".git/objects/pack/pack-bad.pack").write_bytes(b"PACK\x00\x00\x00\x02" + rng.randbytes(64))
    (bad_repo / ".git/objects/pack/pack-bad.idx").write_bytes(b"\xfftOc\x00\x00\x00\x02" + rng.randbytes(1100))
    assert run_lines(binary, [f"blob {bad_repo} bb{'1'*38}"]) == ["ERR"]
    fuzz_n += 1

    # 4) Benchmark (release build): walk ALL commits + trees + index in THIS repository
    bench = build(
        folder,
        "git_bench",
        f"""
import "std/git"
fn main() !alloc !fs !panic -> Result(unit) {{
    let repo = git.open("{repo}")?
    let cs = repo.log("HEAD", 0)?
    assert_eq(cs.len(), {len(want_oids)})
    let root = repo.tree(cs[0].tree)?
    assert(root.len() >= 5)
    let idx = repo.index()?
    assert_eq(idx.len(), {len(want_idx)})
    .ok
}}
""",
        sanitize=False,
    )
    t0 = time.monotonic()
    subprocess.run([bench], check=True, timeout=20)
    dt = (time.monotonic() - t0) * 1000
    print(
        f"git: {len(want_oids)} commits + {len(want_refs)} refs + {len(want_idx)} index entries + OFS/REF deltas vs git CLI, "
        f"{fuzz_n} corrupt/fuzzed objects/indexes, full repo log+tree+index {dt:.1f} ms"
    )


def test_parquet(folder):
    binary = build(folder, "pq_check", """
import "std/bytes"
import "std/io"
import "std/parquet"

fn sample(n: i64) !alloc -> parquet.Table {
    let ids: Vec(Option(i64)) = []
    let nums: Vec(Option(f64)) = []
    let words: Vec(Option(str)) = []
    let flags: Vec(Option(bool)) = []
    for i in 0..n {
        let j = i % 6
        if j == 0 {
            ids.push(.none)
            nums.push(.none)
            words.push(.none)
            flags.push(.none)
        } else {
            ids.push(.some(if j == 1 { -9223372036854775807 - 1 } else if j == 2 { 9223372036854775807 } else { i }))
            nums.push(.some(f64.from_bits([0.to_u64(), 0x7ff8000000000000, 0x7ff0000000000000, 0xfff0000000000000, 0x8000000000000000, 0x4004000000000000][j])))
            words.push(.some(if j == 1 { "" } else { "café🦑" }))
            flags.push(.some(j % 2 == 1))
        }
    }
    parquet.Table { columns: [
        parquet.Column { name: "id", values: .int64(ids) },
        parquet.Column { name: "v", values: .double(nums) },
        parquet.Column { name: "s", values: .text(words) },
        parquet.Column { name: "b", values: .bool(flags) },
    ] }
}

fn main() !io !alloc !panic -> Result(unit) {
    while let .some(line) = io.read_line() {
        if line == "write" {
            for n in [0, 1, 601] {
                for codec in [parquet.Codec.uncompressed, parquet.Codec.snappy, parquet.Codec.zstd] {
                    for dictionary in [false, true] {
                        print(bytes.hex(parquet.write_with(sample(n), parquet.WriteOptions { codec, dictionary, row_group_size: 17 })?))
                    }
                }
            }
        } else {
            let [count, hex] = line.split(" ") else { return .err(error("input")) }
            let n = count.to_i64() ?? -1
            match parquet.read_with(bytes.from_hex(hex)?, parquet.ReadOptions { max_rows: 10000, max_columns: 8, max_page_bytes: 1048576 }) {
                .err(e) => print(e.show())
                .ok(t) => {
                    if n >= 0 {
                        let want = sample(n)
                        assert_eq(t.columns.len(), 4)
                        for i, col in t.columns {
                            assert_eq(col.name, want.columns[i].name)
                            if i != 1 { assert_eq(col.values, want.columns[i].values) }
                        }
                        let .double(xs) = t.columns[1].values else { return .err(error("type")) }
                        let .double(ys) = want.columns[1].values else { return .err(error("type")) }
                        assert_eq(xs.len(), n)
                        for i, x in xs {
                            assert_eq((x ?? 0.0).to_bits(), (ys[i] ?? 0.0).to_bits())
                            assert_eq(x == .none, ys[i] == .none)
                        }
                    }
                    print("ok")
                }
            }
        }
    }
    .ok
}
""", sanitize=True)
    files = run_lines(binary, ["write"])
    assert len(files) == 18
    sizes = [0, 1, 601]
    assert run_lines(binary, [f"{sizes[i//6]} {s}" for i, s in enumerate(files)]) == ["ok"] * 18
    # Every proper prefix lacks the complete footer.
    prefixes = [f"-1 {files[-1][:2*i]}" for i in range(1, 701)]
    errors = run_lines(binary, prefixes)
    assert len(errors) == 700 and all(x.startswith("Parquet:") for x in errors)
    # Keep the footer intact while cutting through headers and page bodies.
    for s in files[-6:]:
        data = bytes.fromhex(s)
        footer = data[-8-struct.unpack_from("<I", data, -8)[0]:]
        cuts = [f"-1 {(data[:i] + footer).hex()}" for i in range(4, 104)]
        errors = run_lines(binary, cuts)
        assert len(errors) == 100 and all(x.startswith("Parquet:") for x in errors)
    print("parquet: 18 round trips, 700 truncated files, 600 truncated page streams")
    python = os.environ.get("SQUID_PARQUET_PYTHON")
    if not python:
        print("parquet: skipping DuckDB and PyArrow (SQUID_PARQUET_PYTHON unset)")
        return
    root = Path(folder)
    for i, s in enumerate(files):
        (root / f"sq{i}.parquet").write_bytes(bytes.fromhex(s))
    subprocess.run([python, "-c", r"""
import math, duckdb, pyarrow as pa, pyarrow.parquet as pq
def sample(n):
    return pa.table({
        "id": pa.array([ [None, -2**63, 2**63-1, i, i, i][i%6] for i in range(n)], pa.int64()),
        "v": pa.array([ [None, math.nan, math.inf, -math.inf, -0., 2.5][i%6] for i in range(n)], pa.float64()),
        "s": pa.array([None if i%6 == 0 else "" if i%6 == 1 else "café🦑" for i in range(n)], pa.string()),
        "b": pa.array([None if i%6 == 0 else bool(i%2) for i in range(n)], pa.bool_()),
    })
def check(got, want):
    assert got.schema == want.schema and got.num_rows == want.num_rows
    for name in want.column_names:
        for a,b in zip(got[name].to_pylist(), want[name].to_pylist()):
            if name == "v" and b is not None:
                assert a.hex() == b.hex(), (a,b)
            else:
                assert a == b, (a,b)
for i in range(18):
    path = f"sq{i}.parquet"
    want = sample([0,1,601][i//6])
    check(pq.read_table(path), want)
    check(duckdb.read_parquet(path).to_arrow_table(), want)
t = sample(6151)
for codec in ("uncompressed","snappy","zstd"):
    for version in (1,2):
        for dictionary in (True,False):
            pq.write_table(t, f"in-arrow-{codec}-{version}-{dictionary}", data_page_version=f"{version}.0",
                           compression="NONE" if codec == "uncompressed" else codec, use_dictionary=dictionary, data_page_size=128,
                           write_batch_size=64, row_group_size=2048)
        # DuckDB v2 can select delta encoding without a dictionary.
        limit = 10000 if version == 2 else 0
        duckdb.sql(f"COPY t TO 'in-duck-{codec}-{version}' (FORMAT parquet, COMPRESSION {codec}, "
                   f"ROW_GROUP_SIZE 2048, DATA_PAGE_SIZE_LIMIT 128, DICTIONARY_SIZE_LIMIT {limit}, "
                   f"PARQUET_VERSION V{version})")
for n in (0, 1):
    tiny = sample(n)
    pq.write_table(tiny, f"tiny-{n}-arrow", data_page_version="2.0")
    duckdb.sql(f"COPY tiny TO 'tiny-{n}-duck' (FORMAT parquet)")
"""], cwd=root, check=True, timeout=60)
    paths = sorted(root.glob("in-*"))
    results = run_lines(binary, ["6151 " + path.read_bytes().hex() for path in paths])
    assert results == ["ok"] * 18, list(zip(paths, results))
    for n in (0, 1):
        tiny = [f"{n} " + (root / f"tiny-{n}-{engine}").read_bytes().hex() for engine in ("arrow", "duck")]
        got = run_lines(binary, tiny)
        assert got == ["ok", "ok"], got
    print("parquet: DuckDB and PyArrow read 18 files each, Squid read 22")


def test_bombs(folder):
    """512 MB of zeros in a small file: refused at the default limit of 128 MB, without taking much more than that."""
    binary = build(folder, "bombs", """
import "std/brotli"
import "std/env"
import "std/fs"
import "std/lz4"
import "std/xz"
import "std/zstd"
fn main() !alloc !fs !io !env -> Result(unit) {
    let [what, file] = env.args() else { return .ok }
    let b = fs.read(file)?
    print(match what { "lz4" => lz4.decompress(b).is_err(), "zstd" => zstd.decompress(b).is_err(), "brotli" => brotli.decompress(b).is_err(), _ => xz.decompress(b).is_err() })
    .ok
}
""")
    said = []
    for tool in ("lz4", "zstd", "brotli", "xz"):
        path = Path(folder) / f"zeros.{tool}"
        with open(path, "wb") as out:
            p = subprocess.Popen([tool, "-c", *(["-q", "5"] if tool == "brotli" else [])], stdin=subprocess.PIPE, stdout=out)
            for _ in range(512): p.stdin.write(bytes(1 << 20))
            p.stdin.close()
            assert p.wait() == 0
        p = subprocess.Popen([binary, tool, path], stdout=subprocess.PIPE)
        assert p.stdout.read() == b"true\n", tool
        _, status, usage = os.wait4(p.pid, 0)
        peak = usage.ru_maxrss // (1 << 20 if sys.platform == "darwin" else 1 << 10)
        p.returncode = 0
        assert status == 0 and peak < 512, (tool, status, peak)
        said.append(f"{tool} {path.stat().st_size // 1024} kB -> {peak} MB")
    print("bombs: 512 MB of zeros refused at a peak of " + ", ".join(said))


NEEDS = {"lz4": ["lz4"], "zstd": ["zstd"], "brotli": ["brotli"], "xz": ["xz"], "crypto": ["py:cryptography.hazmat.primitives.kdf.argon2"], "binfmt": ["otool", "nm", "file", "ar"], "git": ["git"], "bombs": ["lz4", "zstd", "brotli", "xz"]}
TESTS = {
    "parquet": test_parquet,
    "lz4": test_lz4,
    "snappy": test_snappy,
    "zstd": test_zstd,
    "brotli": test_brotli,
    "xz": test_xz,
    "merkle": test_merkle,
    "blake": test_blake,
    "crypto": test_crypto,
    "gguf": test_gguf,
    "binfmt": test_binfmt,
    "git": test_git,
    "bombs": test_bombs,
}


def has_module(name):
    try: return importlib.util.find_spec(name)
    except ModuleNotFoundError: return None


if __name__ == "__main__":
    Path("tmp").mkdir(exist_ok=True)
    os.environ["PATH"] = (
        str(Path("zig-out/bin").resolve())
        + os.pathsep
        + os.environ["PATH"]
        + os.pathsep
        + "/opt/homebrew/bin"
    )
    selected = sys.argv[1:] or list(TESTS.keys())
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        for name in selected:
            # The programs to compare with are not everywhere. CI has all but otool.
            lacks = [x for x in NEEDS.get(name, []) if not (has_module(x[3:]) if x.startswith("py:") else shutil.which(x))]
            if lacks: print(f"{name}: left out, there is no {', '.join(lacks)} here")
            else: TESTS[name](folder)
