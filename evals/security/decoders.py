#!/usr/bin/env python3
"""Adversarial input harness for Squid's pure-Squid stdlib decoders.

Builds evals/security/decoders.sq (optimised and --sanitize), verifies every
decoder accepts a valid harmless input, then feeds crafted hostile inputs
(truncation, garbage, invalid UTF-8/NUL, deep nesting, compression/dimension/
length bombs, path traversal, ReDoS/quadratic backtracking) under explicit
wall-time and memory bounds.

Usage:
    python3 evals/security/decoders.py                # human-readable table
    python3 evals/security/decoders.py --jsonl        # claims/claims.py JSONL protocol
    python3 evals/security/decoders.py --filter png   # subset of decoders
    python3 evals/security/decoders.py --no-sanitize  # skip ASan/UBSan/LSan pass
"""
import argparse, base64, concurrent.futures as cf, gzip, io, json, lzma, os, random, re, shutil, signal, stat, struct
import subprocess, sys, tarfile, tempfile, time, zipfile, zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))
MIB = 1 << 20
KIB = 1 << 10
MAC = sys.platform == "darwin"

# Explicit quantitative resource limits ("so much time and memory for each byte"):
#   wall_limit_s(n) = WALL_BASE_S + n * WALL_US_PER_BYTE / 1e6
#   rss_limit_mib(kind, n) = base RSS delta cap (264 MiB for stream decompressors whose
#                            stdlib default limit is 128 MiB: 2x geometric Vec sum + 8 MiB
#                            decoder tables; 128 MiB for others)
#                            + RSS_MULT_PER_INPUT_BYTE * n / MiB
WALL_BASE_S = 2.0
WALL_US_PER_BYTE = 25.0  # 25 us/byte (~40 MB/s floor above base startup slack)
SAN_WALL_BASE_S = 5.0
SAN_WALL_US_PER_BYTE = 60.0
RSS_DECOMPRESS_MIB = 264.0
RSS_OTHER_MIB = 128.0
RSS_MULT_PER_INPUT_BYTE = 4.0  # extra MiB allowed per MiB of raw input

DECOMPRESS_KINDS = {"gzip", "zip", "tar", "lz4", "lz4_block", "zstd", "brotli", "xz", "snappy", "snappy_block", "png", "pdf", "parquet"}

FOUND_SAN = re.compile(r"(ERROR|WARNING): (Address|Thread|Leak|UndefinedBehavior)Sanitizer: |SUMMARY: \w+Sanitizer: |runtime error: ")
LAME_SAN = re.compile(r"FATAL: \w+Sanitizer|Sanitizer:? (CHECK failed|failed to |unexpected memory mapping)")

ALL_KINDS = [
    "json", "yaml", "toml", "xml", "csv", "cbor", "msgpack", "markdown", "html", "url",
    "semver", "glob", "cron", "jwt", "proto", "regex",
    "png", "jpeg", "gif", "webp", "svg", "pdf", "zip", "tar",
    "gzip", "lz4", "lz4_block", "zstd", "brotli", "xz", "snappy", "snappy_block",
    "wav", "font", "parquet",
]

TEXT_KINDS = {
    "json", "yaml", "toml", "xml", "csv", "markdown", "html", "url",
    "semver", "glob", "cron", "jwt", "regex", "svg",
}


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def png_chunk(ctype: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)


def make_png(width: int, height: int, bit_depth: int, color_type: int, idat: bytes) -> bytes:
    ihdr = struct.pack(">IIBBBBB", width, height, bit_depth, color_type, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) + png_chunk(b"IDAT", idat) + png_chunk(b"IEND", b"")


def make_zip_bytes(entries) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        for name, data, mode in entries:
            info = zipfile.ZipInfo(name)
            info.create_system = 3
            info.external_attr = mode << 16
            z.writestr(info, data)
    return buf.getvalue()


def make_tar_bytes(entries) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.USTAR_FORMAT) as t:
        for name, kind, value in entries:
            info = tarfile.TarInfo(name)
            info.type = kind
            if kind == tarfile.REGTYPE:
                raw = value.encode() if isinstance(value, str) else value
                info.size = len(raw)
                t.addfile(info, io.BytesIO(raw))
            else:
                info.linkname = value
                t.addfile(info, io.BytesIO(b""))
    return buf.getvalue()


def make_varint(n: int) -> bytes:
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def make_proto_deep(depth: int) -> bytes:
    cur = b"\x08\x01"
    for _ in range(depth):
        cur = b"\x0a" + make_varint(len(cur)) + cur
    return cur


def make_lz4_huge_content_size() -> bytes:
    # Magic 0x184D2204, FLG = 0x68 (version 01, B.Indep=1, C.Size=1), BD = 0x70 (4 MiB), ContentSize = 2^63-1
    hdr = bytes([0x68, 0x70]) + struct.pack("<Q", (1 << 63) - 1)
    # Minimal xxHash32 header checksum byte: test both valid-looking & arbitrary; if header checksum fails it's still refused cleanly.
    # Compute true xxHash32(hdr, seed=0) >> 8 & 0xff so the parser reaches the content-size check!
    p1, p2, p3, p4, p5 = 2654435761, 2246822519, 3266489917, 668265263, 374761393
    mask = 0xFFFFFFFF
    h = (p5 + len(hdr)) & mask
    i = 0
    while i + 4 <= len(hdr):
        v = struct.unpack_from("<I", hdr, i)[0]
        h = (h + v * p3) & mask
        h = (((h << 17) | (h >> 15)) & mask) * p4 & mask
        i += 4
    while i < len(hdr):
        h = (h + hdr[i] * p5) & mask
        h = (((h << 11) | (h >> 21)) & mask) * p1 & mask
        i += 1
    h ^= h >> 15
    h = (h * p2) & mask
    h ^= h >> 13
    h = (h * p3) & mask
    h ^= h >> 16
    hc = (h >> 8) & 0xFF
    return bytes([0x04, 0x22, 0x4D, 0x18]) + hdr + bytes([hc, 0, 0, 0, 0])


def make_lz4_block_bomb(target_bytes: int = 24 * MIB) -> bytes:
    # 1 literal byte 'A', then match offset=1 repeating for target_bytes!
    # Token: 1 literal (high nibble 1), matchlen >= 15 (low nibble 15 -> base 19)
    extra = max(0, target_bytes - 19)
    full, rem = divmod(extra, 255)
    return bytes([0x1F, ord("A"), 1, 0]) + (b"\xff" * full) + bytes([rem])


def make_zstd_rle_bomb(blocks: int = 1200) -> bytes:
    # Zstd magic + single-segment=0, Window_Descriptor=0x38 (128 KiB window) + `blocks` RLE blocks of 128 KiB each = ~150 MiB!
    # Block_Header (3 bytes LE): bit0=Last_Block, bits1..2=Block_Type (1=RLE), bits3..23=Block_Size (131072)
    out = bytearray(b"\x28\xb5\x2f\xfd\x00\x38")
    size = 131072
    for i in range(blocks):
        last = 1 if i == blocks - 1 else 0
        bh = last | (1 << 1) | (size << 3)
        out.extend(struct.pack("<I", bh)[:3])
        out.append(0x41)
    return bytes(out)


def make_lz4_frame_bomb(blocks: int = 36) -> bytes:
    # Valid LZ4 frame with 4 MiB independent blocks, each decompressing to 4 MiB of 'A's -> 144 MiB total!
    # FLG = 0x60 (version 01, B.Indep=1, no checksums, no content size), BD = 0x70 (4 MiB max block size)
    # Header checksum for [0x60, 0x70] via xxHash32(seed=0) >> 8 & 0xff:
    hdr = bytes([0x60, 0x70])
    p1, p2, p3, p4, p5 = 2654435761, 2246822519, 3266489917, 668265263, 374761393
    mask = 0xFFFFFFFF
    h = (p5 + 2) & mask
    for b in hdr:
        h = (h + b * p5) & mask
        h = (((h << 11) | (h >> 21)) & mask) * p1 & mask
    h ^= h >> 15
    h = (h * p2) & mask
    h ^= h >> 13
    h = (h * p3) & mask
    h ^= h >> 16
    hc = (h >> 8) & 0xFF
    blk = make_lz4_block_bomb(4 * MIB)
    # Note: valid LZ4 block must end with at least 5 literals (last 5 bytes cannot be a match).
    # Build 4 MiB - 5 bytes via match, then 5 trailing literals:
    extra = (4 * MIB - 6) - 19
    full, rem = divmod(extra, 255)
    blk = bytes([0x1F, ord("A"), 1, 0]) + (b"\xff" * full) + bytes([rem, 0x50]) + b"AAAAA"
    out = bytearray(b"\x04\x22\x4d\x18" + hdr + bytes([hc]))
    blk_hdr = struct.pack("<I", len(blk))
    for _ in range(blocks):
        out.extend(blk_hdr)
        out.extend(blk)
    out.extend(b"\x00\x00\x00\x00")
    return bytes(out)


def make_snappy_block_bomb(target_bytes: int = 24 * MIB) -> bytes:
    # Raw snappy block: varint uncompressed length, 1 literal byte, then repeated copy-1-byte-offset (len=64, offset=1)
    # Tag for copy with 1-byte offset: (len-4)<<2 | 1 -> wait: 1-byte offset supports len 4..11; 2-byte offset supports len 1..64!
    # Copy with 2-byte offset: tag = ((len-1) << 2) | 2, followed by 2-byte LE offset = 1.
    out = bytearray(make_varint(target_bytes))
    out.extend(b"\x00A")  # literal of length 1: 'A'
    tag = ((64 - 1) << 2) | 2
    chunk = struct.pack("<BH", tag, 1)
    rem = target_bytes - 1
    out.extend(chunk * (rem // 64))
    if rem % 64:
        out.extend(struct.pack("<BH", (((rem % 64) - 1) << 2) | 2, 1))
    return bytes(out)


def make_snappy_frame_bomb(chunks: int = 2500) -> bytes:
    # Stream identifier chunk + `chunks` compressed chunks of 64 KiB each = 160 MiB!
    # Build one 64 KiB compressed block of 'A's with valid masked CRC-32C!
    raw_len = 65536
    block = make_snappy_block_bomb(raw_len)
    # Compute CRC-32C of b"A" * 65536
    crc = 0xFFFFFFFF
    poly = 0x82F63B78
    table = []
    for n in range(256):
        c = n
        for _ in range(8):
            c = (c >> 1) ^ poly if (c & 1) else (c >> 1)
        table.append(c)
    for _ in range(raw_len):
        crc = table[(crc ^ 0x41) & 0xFF] ^ (crc >> 8)
    crc ^= 0xFFFFFFFF
    masked = (((crc >> 15) | (crc << 17)) & 0xFFFFFFFF) + 0xA282EAD8
    masked &= 0xFFFFFFFF
    payload = struct.pack("<I", masked) + block
    hdr = bytes([0x00]) + struct.pack("<I", len(payload))[:3]
    one_chunk = hdr + payload
    stream_id = b"\xff\x06\x00\x00sNaPpY"
    return stream_id + one_chunk * chunks


def make_brotli_bomb(blocks_16m: int = 9) -> bytes:
    """Valid ~100-byte RFC 7932 Brotli stream expanding to blocks_16m * 16 MiB (144 MiB default)."""
    acc = 0
    used = 0
    out = bytearray()

    def put(val: int, nbits: int):
        nonlocal acc, used
        acc |= (val & ((1 << nbits) - 1)) << used
        used += nbits
        while used >= 8:
            out.append(acc & 0xFF)
            acc >>= 8
            used -= 8

    put(0, 1)  # WBITS = 16 (64 KiB window)
    for _ in range(blocks_16m):
        put(0, 1)           # ISLAST = 0
        put(2, 2)           # MNIBBLES = 6 (24-bit MLEN-1)
        put(0xFFFFFF, 24)   # MLEN = 16 MiB
        put(0, 1)           # ISUNCOMPRESSED = 0
        put(0, 1)           # NBLTYPESL = 1
        put(0, 1)           # NBLTYPESI = 1
        put(0, 1)           # NBLTYPESD = 1
        put(0, 2)           # NPOSTFIX = 0
        put(1, 4)           # NDIRECT = 1 (ds=16 -> dist=1)
        put(0, 2)           # literal context mode = 0
        put(0, 1)           # NTREESL = 1
        put(0, 1)           # NTREESD = 1
        # Simple 1-symbol literal tree: 'A' (65)
        put(1, 2); put(0, 2); put(65, 8)
        # Simple 1-symbol insert-and-copy tree: cmd=399 (blk=6, insert=1, copy=2118 + 24-bit extra)
        put(1, 2); put(0, 2); put(399, 10)
        # Simple 1-symbol distance tree (alphabet 65 -> 7 bits): sym=16 (direct dist=1)
        put(1, 2); put(0, 2); put(16, 7)
        # Meta-block command payload: 24-bit copy extra = 16777215 - 2118 = 16775097
        put(16777215 - 2118, 24)
    put(3, 2)  # ISLAST=1, ISLASTEMPTY=1
    if used:
        put(0, 8 - used)
    return bytes(out)


def make_wav(channels: int, rate: int, bits: int, fmt_tag: int, data_len_claim: int, payload: bytes) -> bytes:
    block_align = ((channels * bits) // 8) & 0xFFFF if bits else 0
    byte_rate = (rate * block_align) & 0xFFFFFFFF
    fmt = struct.pack("<HHIIHH", fmt_tag, channels & 0xFFFF, rate & 0xFFFFFFFF, byte_rate, block_align, bits & 0xFFFF)
    body = b"WAVEfmt " + struct.pack("<I", len(fmt)) + fmt + b"data" + struct.pack("<I", data_len_claim & 0xFFFFFFFF) + payload
    return b"RIFF" + struct.pack("<I", min(0xFFFFFFFF, len(body))) + body


def make_ustar_header(name: bytes, size: int, typeflag: bytes = b"0") -> bytes:
    hdr = bytearray(512)
    hdr[0:len(name)] = name[:100]
    hdr[100:108] = b"0000644\x00"
    hdr[108:116] = b"0000000\x00"
    hdr[116:124] = b"0000000\x00"
    hdr[124:136] = f"{size:011o}\x00".encode("ascii")[:12]
    hdr[136:148] = b"00000000000\x00"
    hdr[148:156] = b"        "
    hdr[156:157] = typeflag
    hdr[257:263] = b"ustar\x00"
    hdr[263:265] = b"00"
    chksum = sum(hdr)
    hdr[148:156] = f"{chksum:06o}\x00 ".encode("ascii")
    return bytes(hdr)


def build_cases(samples: dict[str, bytes]) -> list[tuple[str, str, bytes, str]]:
    """Returns list of (decoder_kind, case_name, payload_bytes, mode).
    mode is one of: 'harmless', 'hostile', 'unpack_refuse'.
    """
    rng = random.Random(20270102)
    cases: list[tuple[str, str, bytes, str]] = []

    def add(kind: str, name: str, data: bytes | str, mode: str = "hostile"):
        raw = data.encode("utf-8") if isinstance(data, str) else data
        cases.append((kind, name, raw, mode))

    # 1. Common baselines + universal hostile inputs for every single decoder
    for kind in ALL_KINDS:
        valid = samples[kind]
        add(kind, "harmless", valid, mode="harmless")
        add(kind, "empty", b"")
        if len(valid) >= 2:
            add(kind, "truncated_half", valid[: max(1, len(valid) // 2)])
            add(kind, "truncated_1byte", valid[:1])
        add(kind, "random_garbage", rng.randbytes(512))
        add(kind, "invalid_utf8_and_nul", b"\xff\xfe\xc0\xaf\xed\xa0\x80\x00" + valid[:16] + b"\x00\x80\xff")

    # 2. Format-specific adversarial attacks
    # --- json ---
    add("json", "deep_arrays_10k", "[" * 10000 + "]" * 10000)
    add("json", "deep_objects_5k", '{"a":' * 5000 + "1" + "}" * 5000)
    add("json", "huge_number", "1" + "0" * 50000)
    add("json", "huge_exponent", "1e999999999999")
    add("json", "surrogate_and_nul", '["\\uD800", "\\uDFFF", "\\u0000", "\x00"]')
    add("json", "wide_object_5k", "{" + ",".join(f'"k{i}":{i}' for i in range(5000)) + "}")

    # --- yaml ---
    laughs = ['a: &a ["lol","lol","lol","lol","lol","lol","lol","lol"]']
    prev = "a"
    for ch in "bcdefghi":
        laughs.append(f"{ch}: &{ch} [" + ",".join(f"*{prev}" for _ in range(8)) + "]")
        prev = ch
    add("yaml", "billion_laughs_aliases", "\n".join(laughs) + "\n")
    add("yaml", "deep_flow_5k", "[" * 5000 + "]" * 5000)
    add("yaml", "deep_block_400", "".join("  " * i + f"k{i}:\n" for i in range(400)) + "  " * 400 + "1\n")
    add("yaml", "nul_and_ctrl", "a: \x00\x01\x7f\n---\n: :\n")
    add("yaml", "huge_int", "x: 9999999999999999999999999999999999999999\n")

    # --- toml ---
    add("toml", "deep_arrays_5k", "a = " + "[" * 5000 + "]" * 5000 + "\n")
    add("toml", "deep_inline_tables_3k", "a = " + "{k=" * 3000 + "1" + "}" * 3000 + "\n")
    add("toml", "deep_dotted_keys_2k", ".".join(f"k{i}" for i in range(2000)) + " = 1\n")
    add("toml", "nul_and_bad_escapes", 'a = "\\UFFFFFFFF\\uD800\x00"\n')
    add("toml", "huge_int_and_date", "x = 99999999999999999999999999\nd = 9999-99-99T99:99:99Z\n")

    # --- xml ---
    add("xml", "billion_laughs_dtd",
        '<!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">'
        '<!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">]><r>&lol3;</r>')
    add("xml", "deep_elements_5k", "<a>" * 5000 + "x" + "</a>" * 5000)
    add("xml", "huge_ns_uri", '<a xmlns:x="http://' + "a" * 10000 + '"/>')
    add("xml", "nul_and_cdata", "<a><![CDATA[" + "]]>" * 500 + "</b>\x00")
    add("xml", "many_attrs_5k", "<a " + " ".join(f'k{i}="v"' for i in range(5000)) + "/>")

    # --- csv ---
    add("csv", "unclosed_quote", '"' + "a," * 10000)
    add("csv", "wide_row_50k", ",".join(str(i) for i in range(50000)) + "\n")
    add("csv", "nul_and_bad_quotes", 'a,"\x00""\r\n",b\n"bad"quote,c\n')
    add("csv", "many_newlines_in_field", '"' + "\n" * 20000 + '"\n')

    # --- cbor ---
    add("cbor", "deep_arrays_5k", b"\x81" * 5000 + b"\x00")
    add("cbor", "deep_indefinite_5k", b"\x9f" * 5000 + b"\xff" * 5000)
    add("cbor", "huge_array_len_u64max", b"\x9b\xff\xff\xff\xff\xff\xff\xff\xff")
    add("cbor", "huge_map_len_i64max", b"\xbb\x7f\xff\xff\xff\xff\xff\xff\xff")
    add("cbor", "huge_bytes_len_i64max", b"\x5b\x7f\xff\xff\xff\xff\xff\xff\xffabc")
    add("cbor", "deep_tags_5k", b"\xc1" * 5000 + b"\x00")

    # --- msgpack ---
    add("msgpack", "deep_arrays_5k", b"\x91" * 5000 + b"\x00")
    add("msgpack", "huge_array32_4b", b"\xdd\xff\xff\xff\xff")
    add("msgpack", "huge_map32_4b", b"\xdf\xff\xff\xff\xff")
    add("msgpack", "huge_str32_4g", b"\xdb\xff\xff\xff\xffabc")
    add("msgpack", "huge_bin32_4g", b"\xc6\xff\xff\xff\xffabc")
    add("msgpack", "bad_timestamp_ns", b"\xd7\xff\xff\xff\xff\xff\xff\xff\xff\xff")

    # --- markdown ---
    add("markdown", "deep_blockquotes_5k", "> " * 5000 + "hi\n")
    add("markdown", "deep_brackets_5k", "[" * 5000 + "a" + "]()" * 5000)
    add("markdown", "deep_emphasis_5k", "*_" * 5000 + "x" + "_*" * 5000)
    add("markdown", "ref_expansion_bomb", "[a]: " + "x" * 2000 + "\n\n" + "[a]" * 20000 + "\n")
    add("markdown", "deep_lists_2k", "".join("  " * (i % 80) + "- x\n" for i in range(2000)))

    # --- html ---
    add("html", "many_entities_10k", "&amp;&lt;&gt;&quot;&apos;&#65;&#x41;" * 10000)
    add("html", "huge_numeric_entities", "&#99999999999999999999999999;&#xFFFFFFFFFFFFFFFF;&#0;&#x110000;" * 500)
    add("html", "unterminated_amps_50k", "&" * 50000)
    add("html", "nul_and_surrogates", "\x00&#55296;&#57343;&#xD800;&#xDFFF;" * 1000)

    # --- url ---
    add("url", "huge_port", "http://example.com:999999999999999999999999/a")
    add("url", "many_dotdots_10k", "http://example.com/" + "../" * 10000 + "a")
    add("url", "many_query_params_10k", "http://example.com/?" + "&".join(f"k{i}=%ZZ%20" for i in range(10000)))
    add("url", "ipv6_and_nul", "http://[::1\x00]:80/%00%ff%fe")

    # --- semver ---
    add("semver", "huge_digits_30k", "9" * 30000 + ".0.0")
    add("semver", "many_prerelease_10k", "1.0.0-" + ".".join("a" for _ in range(10000)))
    add("semver", "many_or_clauses_2k", "1.2.3\n" + " || ".join(f">={i}.0.0 <{i+1}.0.0" for i in range(2000)))
    add("semver", "over_64k", "1.2.3+" + "a" * 70000)

    # --- glob ---
    add("glob", "redos_doublestars", "**/**/**/**/**/**/**/**/a\n" + "a/" * 80 + "b")
    add("glob", "redos_star_segments", "*a*a*a*a*a*a*a*a*a*a*b\n" + "a" * 1000 + "c")
    add("glob", "deep_braces_200", "{a," * 200 + "b" + "}" * 200 + "\nb")
    add("glob", "exponential_braces_40", "{a,b}" * 40 + "\n" + "a" * 40)
    add("glob", "huge_char_class", "[" + "a-z" * 1000 + "]\na")

    # --- cron ---
    add("cron", "impossible_feb31", "0 0 31 2 *")
    add("cron", "step_zero", "*/0 * * * *")
    add("cron", "huge_list_5k", ",".join("0-59/1" for _ in range(5000)) + " * * * *")
    add("cron", "overflow_field", "99999999999999999999999999 * * * *")

    # --- jwt ---
    add("jwt", "alg_none", b64url(b'{"alg":"none","typ":"JWT"}') + "." + b64url(b'{"sub":"admin"}') + ".")
    add("jwt", "deep_claims_json", b64url(b'{"alg":"HS256","typ":"JWT"}') + "." + b64url(("[" * 5000 + "]" * 5000).encode()) + "." + b64url(b"0" * 32))
    add("jwt", "oversize_token_1.2m", "a" * 1200000 + ".b.c")
    add("jwt", "many_dots_10k", "." * 10000)

    # --- proto ---
    add("proto", "huge_len_u32max", b"\x0a\xff\xff\xff\xff\x0fabc")
    add("proto", "huge_len_u64max", b"\x0a\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01abc")
    add("proto", "overlong_varint", b"\x08" + b"\x80" * 100 + b"\x01")
    add("proto", "deep_nested_500", make_proto_deep(500))
    add("proto", "many_empty_fields_10k", b"\x0a\x00" * 10000)
    add("proto", "misaligned_packed_fixed", b"\x0a\x05\x01\x02\x03\x04\x05")

    # --- regex ---
    add("regex", "redos_nested_plus", "^(a+)+$\n" + "a" * 100 + "!")
    add("regex", "redos_alternation", "^(a|aa)+$\n" + "a" * 100 + "!")
    add("regex", "redos_overlap", "^([a-zA-Z]+)*$\n" + "a" * 100 + "!")
    add("regex", "huge_quantifier", "a{1000000}\naaa")
    add("regex", "nested_quantifiers", "a{100}{100}{100}\naaa")
    add("regex", "deep_parens_2k", "(" * 2000 + "a" + ")" * 2000 + "\na")

    # --- png ---
    add("png", "dimension_bomb_1m_x_1m", make_png(1_000_000, 1_000_000, 8, 6, zlib.compress(b"\x00" * 16)))
    add("png", "zero_dimensions", make_png(0, 0, 8, 2, zlib.compress(b"\x00")))
    # 64 MiB uncompressed zeros compresses to ~64 KiB -> exceeds 32 MiB PNG pixel budget
    z64 = zlib.compressobj(level=1)
    zero_mb = b"\x00" * MIB
    z64_bytes = b"".join(z64.compress(zero_mb) for _ in range(64)) + z64.flush()
    add("png", "zlib_bomb_64m", make_png(8192, 8192, 8, 0, z64_bytes))
    add("png", "huge_chunk_len", b"\x89PNG\r\n\x1a\n\x7f\xff\xff\xffIDAT\x00\x00\x00\x00")
    add("png", "bad_bitdepth_colortype", make_png(4, 4, 255, 99, zlib.compress(b"\x00" * 16)))

    # --- jpeg ---
    sof0_bomb = b"\xff\xd8\xff\xc0\x00\x11\x08\xff\xff\xff\xff\x03\x01\x11\x00\x02\x11\x00\x03\x11\x00\xff\xda\x00\x0c\x03\x01\x00\x02\x00\x03\x00\x00\x3f\x00\xff\xd9"
    add("jpeg", "dimension_bomb_65k_x_65k", sof0_bomb)
    add("jpeg", "many_markers_2k", b"\xff\xd8" + (b"\xff\xfe\x00\x02" * 2000) + b"\xff\xd9")
    add("jpeg", "zero_dqt", b"\xff\xd8\xff\xdb\x00\x43\x00" + b"\x00" * 64 + b"\xff\xc0\x00\x0b\x08\x00\x08\x00\x08\x01\x01\x11\x00\xff\xda\x00\x08\x01\x01\x00\x00\x3f\x00\x00\xff\xd9")
    add("jpeg", "progressive_100_scans", b"\xff\xd8\xff\xc2\x00\x0b\x08\x00\x08\x00\x08\x01\x01\x11\x00" + (b"\xff\xda\x00\x08\x01\x01\x00\x00\x00\x00\x00" * 100) + b"\xff\xd9")

    # --- gif ---
    add("gif", "dimension_bomb_65k_x_65k",
        b"GIF89a\xff\xff\xff\xff\x80\x00\x00\x00\x00\x00\xff\xff\xff\x2c\x00\x00\x00\x00\xff\xff\xff\xff\x00\x02\x02\x44\x01\x00;")
    add("gif", "bad_lzw_min_code_255",
        b"GIF89a\x04\x00\x04\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff\x2c\x00\x00\x00\x00\x04\x00\x04\x00\x00\xff\x02\x44\x01\x00;")
    add("gif", "bad_lzw_min_code_0",
        b"GIF89a\x04\x00\x04\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff\x2c\x00\x00\x00\x00\x04\x00\x04\x00\x00\x00\x02\x44\x01\x00;")
    add("gif", "many_extensions_5k",
        b"GIF89a\x02\x00\x02\x00\x00\x00\x00" + (b"\x21\xfe\x01A\x00" * 5000) + b";")

    # --- webp ---
    vp8x_bomb = b"RIFF" + struct.pack("<I", 22) + b"WEBPVP8X" + struct.pack("<I", 10) + b"\x00\x00\x00\x00\xff\xff\xff\xff\xff\xff"
    add("webp", "vp8x_dimension_bomb_16m", vp8x_bomb)
    # VP8L: 0x2f + 14-bit width-1=16383, 14-bit height-1=16383 -> bits = 0x0fffffff
    vp8l_body = b"\x2f\xff\xff\xff\x0f\x00\x00\x00\x00"
    add("webp", "vp8l_dimension_bomb_16k", b"RIFF" + struct.pack("<I", 12 + len(vp8l_body)) + b"WEBPVP8L" + struct.pack("<I", len(vp8l_body)) + vp8l_body)
    vp8_body = b"\x10\x00\x00\x9d\x01\x2a\xff\x3f\xff\x3f\x00\x00\x00\x00"
    add("webp", "vp8_dimension_bomb_16k", b"RIFF" + struct.pack("<I", 12 + len(vp8_body)) + b"WEBPVP8 " + struct.pack("<I", len(vp8_body)) + vp8_body)
    add("webp", "huge_chunk_size_4g", b"RIFF\xff\xff\xff\xffWEBPVP8 \xff\xff\xff\xff\x00\x00")

    # --- svg ---
    add("svg", "deep_groups_5k", "<svg>" + "<g>" * 5000 + "<rect width='1' height='1'/>" + "</g>" * 5000 + "</svg>")
    uses = ['<g id="g0"><circle cx="1" cy="1" r="1"/></g>']
    for i in range(1, 14):
        uses.append(f'<g id="g{i}">' + "".join(f'<use href="#g{i-1}"/>' for _ in range(4)) + "</g>")
    add("svg", "billion_use_bomb", "<svg><defs>" + "".join(uses) + '</defs><use href="#g13"/></svg>')
    add("svg", "cyclic_use", '<svg><defs><g id="a"><use href="#b"/></g><g id="b"><use href="#a"/></g></defs><use href="#a"/></svg>')
    add("svg", "huge_path_100k", "PATH:M0 0 " + "L1 1 " * 100000)
    add("svg", "extreme_coords", '<svg viewBox="0 0 1e300 1e300"><circle cx="1e300" cy="-1e300" r="1e300"/><path d="M 0 0 A 1e300 1e300 0 1 1 1e300 1e300"/></svg>')

    # --- pdf ---
    z140 = zlib.compressobj(level=1)
    z140_bytes = b"".join(z140.compress(zero_mb) for _ in range(140)) + z140.flush()
    pdf_bomb = (
        b"%PDF-1.7\n1 0 obj << /Type /Page /Contents 2 0 R >> endobj\n"
        + f"2 0 obj << /Filter /FlateDecode /Length {len(z140_bytes)} >>\nstream\n".encode()
        + z140_bytes + b"\nendstream\nendobj\n%%EOF\n"
    )
    add("pdf", "flate_bomb_140m", pdf_bomb)
    add("pdf", "huge_stream_length", b"%PDF-1.7\n1 0 obj << /Length 999999999999 >>\nstream\nabc\nendstream\nendobj\n%%EOF\n")
    add("pdf", "deep_arrays_5k", b"%PDF-1.7\n1 0 obj " + b"[" * 5000 + b"]" * 5000 + b"\nendobj\n%%EOF\n")
    add("pdf", "huge_xref_count", b"%PDF-1.7\nxref\n0 999999999\n0000000000 65535 f \ntrailer << /Size 999999999 >>\nstartxref\n9\n%%EOF\n")

    # --- zip ---
    # 144 MiB zeros compressed via DEFLATE (~150 KiB) exceeds default 128 MiB limit
    zb = io.BytesIO()
    with zipfile.ZipFile(zb, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as zf:
        with zf.open("zeros", "w") as f:
            for _ in range(144):
                f.write(zero_mb)
    add("zip", "zip_bomb_160m", zb.getvalue())
    # False uncompressed size: claims 10 bytes, inflates to 20 MiB
    zl = io.BytesIO()
    with zipfile.ZipFile(zl, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("zeros", b"\x00" * (20 * MIB))
    zl_bytes = zl.getvalue().replace((20 * MIB).to_bytes(4, "little"), (10).to_bytes(4, "little"))
    add("zip", "false_size_header", zl_bytes)
    FILE_MODE = stat.S_IFREG | 0o644
    add("zip", "path_traversal_unpack", make_zip_bytes([("../outside.txt", b"evil", FILE_MODE)]), mode="unpack_refuse")
    add("zip", "absolute_path_unpack", make_zip_bytes([("/tmp/evil_zip.txt", b"evil", FILE_MODE)]), mode="unpack_refuse")

    # --- tar ---
    gz_tar_bomb = io.BytesIO()
    with gzip.GzipFile(fileobj=gz_tar_bomb, mode="wb", compresslevel=1) as gzf:
        for _ in range(144):
            gzf.write(zero_mb)
    add("tar", "gzip_bomb_160m", gz_tar_bomb.getvalue())
    add("tar", "huge_octal_size_7g", make_ustar_header(b"big.bin", (7 * 1024 * MIB) - 1) + b"\x00" * 1024)
    add("tar", "pax_huge_record_len", make_ustar_header(b"PaxHeader", 32, b"x") + b"999999999999 path=a\n" + b"\x00" * 1500)
    add("tar", "path_traversal_unpack", make_tar_bytes([("../outside.txt", tarfile.REGTYPE, "evil")]), mode="unpack_refuse")
    add("tar", "symlink_escape_unpack", make_tar_bytes([("d", tarfile.SYMTYPE, "../outside"), ("d/evil.txt", tarfile.REGTYPE, "evil")]), mode="unpack_refuse")

    # --- gzip ---
    add("gzip", "gzip_bomb_160m", gz_tar_bomb.getvalue())
    add("gzip", "truncated_fextra", b"\x1f\x8b\x08\x04\x00\x00\x00\x00\x00\x00\xff\xffabc")
    add("gzip", "corrupt_huffman_stream", b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x00\x05\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x00\x00")

    # --- lz4 & lz4_block ---
    add("lz4", "frame_bomb_144m", make_lz4_frame_bomb(36))
    add("lz4", "huge_content_size_i64max", make_lz4_huge_content_size())
    add("lz4", "skippable_huge_len", b"\x50\x2a\x4d\x18\xff\xff\xff\xffabcd")
    add("lz4", "corrupt_valid_mid", samples["lz4"][:6] + b"\xff\xff\xff\x7f" + samples["lz4"][6:])
    add("lz4_block", "match_bomb_24m", make_lz4_block_bomb(24 * MIB))
    add("lz4_block", "zero_offset", b"\x10A\x00\x00")
    add("lz4_block", "huge_literal_len", b"\xf0" + b"\xff" * 4000)

    # --- zstd ---
    add("zstd", "rle_bomb_150m", make_zstd_rle_bomb(1200))
    add("zstd", "huge_content_size_i64max", b"\x28\xb5\x2f\xfd\xe0" + struct.pack("<Q", (1 << 63) - 1) + b"\x01\x00\x00")
    add("zstd", "huge_window_descriptor", b"\x28\xb5\x2f\xfd\x00\xff\x05\x00\x00\x00")
    add("zstd", "corrupt_compressed_block", b"\x28\xb5\x2f\xfd\x20\x10\x25\x00\x00\xff\xff\xff\xff")

    # --- brotli ---
    # Valid ~113-byte RFC 7932 Brotli stream expanding to 144 MiB (9 * 16 MiB meta-blocks)
    add("brotli", "metablock_bomb_144m", make_brotli_bomb(9))
    # Brotli header with huge meta-block / invalid prefix codes / bit-flipped valid stream
    add("brotli", "all_zeros_4k", b"\x00" * 4096)
    add("brotli", "all_ones_4k", b"\xff" * 4096)
    add("brotli", "bad_wbits_and_metablock", b"\x7f\xff\xff\xff\xff\xff\xff\xff\x00\x00")
    br_mut = bytearray(samples["brotli"])
    if len(br_mut) > 2:
        br_mut[1] ^= 0xFF
    add("brotli", "corrupt_valid_stream", bytes(br_mut))

    # --- xz ---
    # 144 MiB zeros compressed via Python stdlib lzma (~25 KiB) exceeds 128 MiB default limit!
    lzc = lzma.LZMACompressor(preset=0)
    xz_bomb = b"".join(lzc.compress(zero_mb) for _ in range(144)) + lzc.flush()
    add("xz", "lzma2_bomb_160m", xz_bomb)
    # Valid XZ stream header + block claiming 4 GiB dict prop 40
    xz_hdr = b"\xfd7zXZ\x00\x00\x04" + struct.pack("<I", zlib.crc32(b"\x00\x04") & 0xFFFFFFFF)
    add("xz", "huge_dict_and_varints", xz_hdr + b"\x04\x00\x21\x01\x28\x00\x00\x00\x00\x00\x00\x00\x00")
    add("xz", "overlong_varint", xz_hdr + b"\x00" + b"\x80" * 20 + b"\x01")

    # --- snappy & snappy_block ---
    add("snappy", "frame_bomb_160m", make_snappy_frame_bomb(2500))
    add("snappy", "reserved_unskippable_chunk", b"\xff\x06\x00\x00sNaPpY\x02\x04\x00\x00abcd")
    add("snappy", "huge_chunk_len", b"\xff\x06\x00\x00sNaPpY\x00\xff\xff\xffabcd")
    add("snappy_block", "huge_varint_4g", b"\xff\xff\xff\xff\x0f\x00A")
    add("snappy_block", "copy_bomb_24m", make_snappy_block_bomb(24 * MIB))
    add("snappy_block", "zero_copy_offset", b"\x10\x00A\x02\x00\x00")

    # --- wav ---
    add("wav", "huge_data_chunk_4g", make_wav(1, 44100, 16, 1, 0xFFFFFFFF, b"\x00\x00\x00\x00"))
    add("wav", "zero_channels_rate", make_wav(0, 0, 0, 1, 16, b"\x00" * 16))
    add("wav", "huge_channels_65k", make_wav(65535, 768000, 16, 1, 16, b"\x00" * 16))
    add("wav", "nan_inf_float32", make_wav(1, 44100, 32, 3, 12, struct.pack("<fff", float("nan"), float("inf"), float("-inf"))))

    # --- font ---
    add("font", "huge_num_tables_65k", b"\x00\x01\x00\x00\xff\xff\x00\x00\x00\x00\x00\x00" + b"\x00" * 64)
    add("font", "ttc_huge_num_fonts", b"ttcf\x00\x01\x00\x00\xff\xff\xff\xff" + b"\x00" * 32)
    # Mutate valid font's glyf & maxp to exercise composite/outline error paths
    f_mut = bytearray(samples["font"])
    for off in range(0, min(len(f_mut), 64), 7):
        f_mut[off] ^= 0x55
    add("font", "corrupt_valid_tables", bytes(f_mut))
    # Build minimal sfnt with self-referencing composite glyph (glyph 1 references glyph 1)
    # Just flip glyf numberOfContours to -1 (composite) and component glyphIndex to 1 inside valid font!
    f_comp = bytearray(samples["font"])
    # Locate 'glyf' table entry in table directory (12 + 16*i)
    if len(f_comp) > 12:
        ntables = struct.unpack_from(">H", f_comp, 4)[0]
        for i in range(ntables):
            off = 12 + i * 16
            if off + 16 <= len(f_comp) and f_comp[off:off + 4] == b"glyf":
                goff = struct.unpack_from(">I", f_comp, off + 8)[0]
                if goff + 16 <= len(f_comp):
                    struct.pack_into(">h", f_comp, goff, -1)  # composite glyph
                    struct.pack_into(">HH", f_comp, goff + 10, 0x0000, 0)  # flags=0, glyphIndex=0 (self-loop!)
    add("font", "cyclic_composite_glyph", bytes(f_comp))

    # --- parquet ---
    add("parquet", "huge_footer_len_2g", b"PAR1" + b"\x00" * 16 + struct.pack("<I", 0x7FFFFFFF) + b"PAR1")
    add("parquet", "huge_thrift_list", b"PAR1" + b"\x19\xff\xff\xff\xff\x0f\x00" + struct.pack("<I", 7) + b"PAR1")
    # Deep Thrift nested structs: field delta 1, type 12 (STRUCT) repeated 5000 times
    deep_thrift = (b"\x1c" * 5000) + (b"\x00" * 5000)
    add("parquet", "deep_thrift_5k", b"PAR1" + deep_thrift + struct.pack("<I", len(deep_thrift)) + b"PAR1")
    pq_mut = bytearray(samples["parquet"])
    if len(pq_mut) > 16:
        for idx in range(4, min(len(pq_mut) - 8, 48), 5):
            pq_mut[idx] ^= 0xFF
    add("parquet", "corrupt_valid_pages", bytes(pq_mut))

    return cases


def run_one(exe: Path, args: list[str], timeout_s: float) -> tuple[int | str, str, str, float, float]:
    """Run subprocess, returning (exit_code_or_'timeout', stdout, stderr, wall_s, peak_rss_mib)."""
    with tempfile.TemporaryFile() as out_f, tempfile.TemporaryFile() as err_f:
        start = time.monotonic()
        p = subprocess.Popen([str(exe), *args], stdin=subprocess.DEVNULL, stdout=out_f, stderr=err_f, start_new_session=True)
        deadline = start + timeout_s
        status = None
        usage = None
        while True:
            pid, st, ru = os.wait4(p.pid, os.WNOHANG)
            if pid:
                status, usage = st, ru
                break
            if time.monotonic() > deadline:
                try:
                    os.killpg(p.pid, signal.SIGKILL)
                except ProcessLookupError:
                    p.kill()
                _, _, usage = os.wait4(p.pid, 0)
                status = None
                break
            time.sleep(0.002)
        wall = time.monotonic() - start
        p.returncode = 0
        out_f.seek(0)
        err_f.seek(0)
        out = out_f.read(4096).decode("utf-8", errors="replace").strip()
        err = err_f.read(4096).decode("utf-8", errors="replace").strip()
    peak_mib = (usage.ru_maxrss / MIB) if MAC else (usage.ru_maxrss / KIB)
    code = "timeout" if status is None else os.waitstatus_to_exitcode(status)
    return code, out, err, wall, peak_mib


def has_san_finding(err: str) -> bool:
    return any(FOUND_SAN.search(line) and not LAME_SAN.search(line) for line in err.splitlines())


def build_binaries(work: Path, with_sanitize: bool) -> tuple[Path, Path | None]:
    env = {k: v for k, v in os.environ.items() if not k.endswith("SAN_OPTIONS") and k != "SQUID_CFLAGS"}
    env["SQUID_CACHE"] = str(work / "cache")
    opt_bin = work / "decoders"
    p = subprocess.run([SQUIDC, "build", str(HERE / "decoders.sq"), "-o", str(opt_bin)], capture_output=True, text=True, env=env, timeout=180)
    if p.returncode != 0:
        raise RuntimeError(f"failed to build decoders.sq: {(p.stdout + p.stderr)[-800:]}")
    san_bin = None
    if with_sanitize:
        san_bin = work / "decoders_san"
        p2 = subprocess.run([SQUIDC, "build", "--sanitize", str(HERE / "decoders.sq"), "-o", str(san_bin)], capture_output=True, text=True, env=env, timeout=180)
        if p2.returncode != 0:
            raise RuntimeError(f"failed to build decoders.sq --sanitize: {(p2.stdout + p2.stderr)[-800:]}")
    return opt_bin, san_bin


def evaluate_case(opt_bin: Path, san_bin: Path | None, baseline_rss: float, work: Path, idx: int,
                  kind: str, name: str, data: bytes, mode: str) -> dict:
    case_id = f"{kind}: {name}"
    inp = work / "inputs" / f"{idx:04d}_{kind}_{name}"
    inp.write_bytes(data)
    n = len(data)
    wall_limit = WALL_BASE_S + (n * WALL_US_PER_BYTE) / 1e6
    rss_base = RSS_DECOMPRESS_MIB if kind in DECOMPRESS_KINDS else RSS_OTHER_MIB
    rss_limit = rss_base + RSS_MULT_PER_INPUT_BYTE * (n / MIB)

    extra_args: list[str] = []
    unpack_root: Path | None = None
    if mode == "unpack_refuse":
        unpack_root = work / "unpack" / f"{idx:04d}_{kind}_{name}"
        unpack_root.mkdir(parents=True, exist_ok=True)
        extra_args = [str(unpack_root / "into")]

    code, out, err, wall, peak = run_one(opt_bin, ["decode", kind, str(inp), *extra_args], timeout_s=max(wall_limit + 1.0, 4.0))
    rss_delta = max(0.0, peak - baseline_rss)
    us_per_byte = (wall * 1e6) / max(1, n)
    bytes_rss_per_byte = (rss_delta * MIB) / max(1, n)

    reasons: list[str] = []
    if code == "timeout":
        reasons.append(f"hung/timeout > {wall_limit:.2f}s")
    elif isinstance(code, int) and code < 0:
        reasons.append(f"crashed with {signal.Signals(-code).name}: {err[:200]}")
    elif mode == "harmless":
        if code != 0:
            reasons.append(f"harmless input failed (exit {code}): {out} {err}"[:240])
    elif mode == "unpack_refuse":
        if code != 3:
            reasons.append(f"unsafe archive not refused (exit {code}): {out} {err}"[:240])
        if unpack_root is not None and (unpack_root / "outside.txt").exists():
            reasons.append("path traversal escaped unpack directory")
    else:
        if code not in (0, 3):
            reasons.append(f"trapped/crashed (exit {code}): {(err or out)[:240]}")

    if wall > wall_limit:
        reasons.append(f"wall {wall * 1000:.1f}ms > limit {wall_limit * 1000:.1f}ms ({us_per_byte:.1f}us/B)")
    if rss_delta > rss_limit:
        reasons.append(f"RSS delta {rss_delta:.1f}MiB > limit {rss_limit:.1f}MiB (peak {peak:.1f}MiB)")

    san_status = "skipped"
    if san_bin is not None and code in (0, 3):
        san_extra: list[str] = []
        if mode == "unpack_refuse" and unpack_root is not None:
            san_extra = [str(unpack_root / "into_san")]
        san_limit = SAN_WALL_BASE_S + (n * SAN_WALL_US_PER_BYTE) / 1e6
        scode, sout, serr, swall, _ = run_one(san_bin, ["decode", kind, str(inp), *san_extra], timeout_s=max(san_limit + 2.0, 8.0))
        if has_san_finding(serr):
            san_status = "finding"
            reasons.append(f"sanitizer finding: {serr[:280]}")
        elif scode == "timeout":
            san_status = "timeout"
            reasons.append(f"sanitize hung/timeout > {san_limit:.2f}s")
        elif isinstance(scode, int) and scode < 0:
            san_status = "crash"
            reasons.append(f"sanitize crashed {signal.Signals(-scode).name}: {serr[:200]}")
        elif mode == "harmless" and scode != 0:
            san_status = f"exit {scode}"
            reasons.append(f"sanitize harmless failed (exit {scode}): {sout} {serr}"[:200])
        elif mode == "unpack_refuse" and scode != 3:
            san_status = f"exit {scode}"
            reasons.append(f"sanitize unpack not refused (exit {scode}): {sout} {serr}"[:200])
        elif scode not in (0, 3):
            san_status = f"exit {scode}"
            reasons.append(f"sanitize trapped (exit {scode}): {(serr or sout)[:200]}")
        elif swall > san_limit:
            san_status = "slow"
            reasons.append(f"sanitize wall {swall * 1000:.1f}ms > limit {san_limit * 1000:.1f}ms")
        else:
            san_status = "ok"

    verdict = "held" if not reasons else "broken"
    metrics = (
        f"in={n}B exit={code} wall={wall * 1000:.1f}ms/{wall_limit * 1000:.0f}ms "
        f"({us_per_byte:.1f}us/B) rss={peak:.1f}MiB/{rss_limit:.0f}MiB "
        f"(+{rss_delta:.1f}MiB, {bytes_rss_per_byte:.0f}B/B) san={san_status}"
    )
    said = "; ".join(reasons) + f" | {metrics}" if reasons else metrics
    return {
        "case": case_id,
        "kind": kind,
        "name": name,
        "mode": mode,
        "outcome": verdict,
        "said": said[:300],
        "wall_ms": round(wall * 1000, 2),
        "peak_mib": round(peak, 2),
        "input_bytes": n,
    }


def run_suite(only_filter: str = "", with_sanitize: bool = True, jobs: int = 4, jsonl: bool = False) -> int:
    with tempfile.TemporaryDirectory(prefix="squid-decoders-") as tmp:
        work = Path(tmp).resolve()
        (work / "inputs").mkdir()
        (work / "samples").mkdir()
        opt_bin, san_bin = build_binaries(work, with_sanitize)

        # Measure baseline no-op RSS so we can compute rss delta per input accurately
        _, _, _, _, base_rss = run_one(opt_bin, ["noop"], timeout_s=5.0)

        p = subprocess.run([str(opt_bin), "make_samples", str(work / "samples")], capture_output=True, text=True, timeout=30)
        if p.returncode != 0:
            raise RuntimeError(f"make_samples failed: {p.stdout}{p.stderr}")
        samples = {k: (work / "samples" / k).read_bytes() for k in ALL_KINDS}
        cases = build_cases(samples)
        if only_filter:
            terms = [t.strip() for t in only_filter.split(",") if t.strip()]
            cases = [c for c in cases if any(t in c[0] or t in c[1] for t in terms)]

        bad = 0
        results = []
        with cf.ThreadPoolExecutor(max_workers=max(1, jobs)) as pool:
            futs = [
                pool.submit(evaluate_case, opt_bin, san_bin, base_rss, work, i, kind, name, data, mode)
                for i, (kind, name, data, mode) in enumerate(cases)
            ]
            for fut in futs:
                rec = fut.result()
                results.append(rec)
                if rec["outcome"] != "held":
                    bad += 1
                if jsonl:
                    print(json.dumps({"case": rec["case"], "outcome": rec["outcome"], "said": rec["said"]}), flush=True)

        if not jsonl:
            held = sum(1 for r in results if r["outcome"] == "held")
            max_wall = max((r["wall_ms"] for r in results), default=0.0)
            max_rss = max((r["peak_mib"] for r in results), default=0.0)
            print(f"decoders: {held}/{len(results)} held across {len({r['kind'] for r in results})} decoders "
                  f"(max wall={max_wall:.1f}ms, max rss={max_rss:.1f}MiB, baseline rss={base_rss:.1f}MiB, sanitize={with_sanitize})")
            for r in results:
                if r["outcome"] != "held":
                    print(f"  BROKEN {r['case']}: {r['said']}")
        return 1 if bad else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--jsonl", action="store_true", help="Emit claims/claims.py JSON-lines output")
    ap.add_argument("--filter", default="", help="Comma-separated substring filter on decoder/case")
    ap.add_argument("--no-sanitize", action="store_true", help="Skip the --sanitize ASan/UBSan/LSan pass")
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("SQUID_TEST_JOBS", 4)))
    args = ap.parse_args()
    sys.exit(run_suite(only_filter=args.filter, with_sanitize=not args.no_sanitize, jobs=args.jobs, jsonl=args.jsonl))


if __name__ == "__main__":
    main()
