#!/usr/bin/env python3
"""Generates the compact zstd+base64 RFC 7932 table blob for std/brotli.

Reconstructs from RFC 7932 via the `brotli` CLI:
  - Bytes 0..122784:     Appendix A static dictionary (verified against RFC 7932 SHA-256)
  - Bytes 122784..123040: Section 7.2 UTF-8 context LUT0 (256 bytes)
  - Bytes 123040..123296: Section 7.2 UTF-8 context LUT1 (256 bytes)
  - Bytes 123296..end:   Appendix B 121 transforms, each [op, pre_len, suf_len, pre..., suf...]
"""
import base64
import hashlib
import shutil
import subprocess
import sys

RFC7932_DICT_SHA256 = "20e42eb1b511c21806d4d227d07e5dd06877d8ce7b3a817f378f313653f35c70"
NBITS = [0, 0, 0, 0, 10, 10, 11, 11, 10, 10, 10, 10, 10, 9, 9, 8, 7, 7, 8, 7, 7, 6, 6, 5, 5]


class BitWriter:
    def __init__(self):
        self.v = 0
        self.n = 0

    def put(self, val, bits):
        self.v |= (val & ((1 << bits) - 1)) << self.n
        self.n += bits

    def to_bytes(self):
        return self.v.to_bytes((self.n + 7) // 8, "little")


def rev6(x):
    r = 0
    for _ in range(6):
        r = (r << 1) | (x & 1)
        x >>= 1
    return r


def emit_flat6_tree(bw):
    bw.put(0, 2)
    for i in range(9):
        bw.put(0b0111 if i in (7, 8) else 0b00, 4 if i in (7, 8) else 2)
    for _ in range(64):
        bw.put(0, 1)


def copy_enc(clen):
    if clen <= 9:
        return (clen - 2, 0, 0)
    if clen <= 11:
        return (8, clen - 10, 1)
    if clen <= 13:
        return (9, clen - 12, 1)
    if clen <= 17:
        return (10, clen - 14, 2)
    if clen <= 21:
        return (11, clen - 18, 2)
    return (12, clen - 22, 3)


def dist_enc(dist):
    x = dist + 3
    nbits = x.bit_length() - 2
    hbit = (x >> nbits) & 1
    d = ((nbits - 1) << 1) | hbit
    extra = x - ((2 + hbit) << nbits)
    return (16 + d, extra, nbits)


def extract_length_bucket(brotli_bin, clen, nwords):
    max_back = (1 << 10) - 16
    mlen = clen * nwords
    bw = BitWriter()
    bw.put(1, 1); bw.put(0, 3); bw.put(2, 3)  # WBITS=10
    bw.put(1, 1); bw.put(0, 1)
    nibbles = 4 if mlen <= 65536 else 5
    bw.put(nibbles - 4, 2); bw.put(mlen - 1, nibbles * 4)
    bw.put(0, 1); bw.put(0, 1); bw.put(0, 1); bw.put(0, 2); bw.put(0, 4); bw.put(0, 2); bw.put(0, 1); bw.put(0, 1)
    bw.put(1, 2); bw.put(0, 2); bw.put(0, 8)
    cc, c_ext, c_eb = copy_enc(clen)
    iac = 128 + cc if cc < 8 else 192 + (cc - 8)
    bw.put(1, 2); bw.put(0, 2); bw.put(iac, 10)
    emit_flat6_tree(bw)
    pos = 0
    for widx in range(nwords):
        dist = min(pos, max_back) + 1 + widx
        ds, d_ext, d_eb = dist_enc(dist)
        bw.put(c_ext, c_eb)
        bw.put(rev6(ds), 6)
        bw.put(d_ext, d_eb)
        pos += clen
    out = subprocess.check_output([brotli_bin, "-d"], input=bw.to_bytes())
    assert len(out) == mlen
    return out


def probe_utf8_lut(brotli_bin, pairs):
    bw = BitWriter()
    bw.put(0, 1)
    for idx, (p2, p1) in enumerate(pairs):
        bw.put(0, 1); bw.put(0, 2); bw.put(1, 16); bw.put(1, 1)
        bw.put(0, (-bw.n) % 8); bw.put(p2, 8); bw.put(p1, 8)
        is_last = 1 if idx == len(pairs) - 1 else 0
        bw.put(is_last, 1)
        if is_last:
            bw.put(0, 1)
        bw.put(0, 2); bw.put(0, 16)
        if not is_last:
            bw.put(0, 1)
        bw.put(0, 1); bw.put(0, 1); bw.put(0, 1); bw.put(0, 2); bw.put(0, 4); bw.put(2, 2)
        bw.put(1, 1); bw.put(5, 3); bw.put(31, 5)
        bw.put(0, 1)
        emit_flat6_tree(bw)
        for c in range(64):
            bw.put(rev6(c), 6)
        bw.put(0, 1); bw.put(0, 1)
        for k in range(64):
            bw.put(1, 2); bw.put(0, 2); bw.put(k, 8)
        bw.put(1, 2); bw.put(0, 2); bw.put(8, 10)
        bw.put(1, 2); bw.put(0, 2); bw.put(0, 6)
    out = subprocess.check_output([brotli_bin, "-d"], input=bw.to_bytes())
    assert len(out) == 3 * len(pairs)
    return bytes(out[3 * i + 2] for i in range(len(pairs)))


def probe_transforms(brotli_bin, raw_dict):
    off = sum(l * (1 << NBITS[l]) for l in range(4, 10))
    w0, w1 = raw_dict[off : off + 10], raw_dict[off + 10 : off + 20]
    cc, c_ext, c_eb = copy_enc(10)
    iac = 128 + cc if cc < 8 else 192 + (cc - 8)

    def run_t(widx, tid):
        ds, d_ext, d_eb = dist_enc(1 + widx + (tid << NBITS[10]))
        for mlen in range(1, 30):
            b = BitWriter()
            b.put(0, 1); b.put(1, 1); b.put(0, 1); b.put(0, 2); b.put(mlen - 1, 16)
            b.put(0, 1); b.put(0, 1); b.put(0, 1); b.put(0, 2); b.put(0, 4); b.put(0, 2); b.put(0, 1); b.put(0, 1)
            b.put(1, 2); b.put(0, 2); b.put(0, 8)
            b.put(1, 2); b.put(0, 2); b.put(iac, 10)
            b.put(1, 2); b.put(0, 2); b.put(ds, 6)
            b.put(c_ext, c_eb); b.put(d_ext, d_eb)
            r = subprocess.run([brotli_bin, "-d"], input=b.to_bytes(), capture_output=True)
            if r.returncode == 0 and len(r.stdout) == mlen:
                return r.stdout
        raise RuntimeError(f"transform {tid} failed")

    cands = [(0, lambda s: s), (10, lambda s: s[:1].upper() + s[1:]), (11, lambda s: s.upper())]
    for k in range(1, 10):
        cands.append((k, lambda s, k=k: s[:-k]))
        cands.append((11 + k, lambda s, k=k: s[k:]))
    out = bytearray()
    for tid in range(121):
        o0, o1 = run_t(0, tid), run_t(1, tid)
        matched = None
        for op_id, fn in cands:
            m0, m1 = fn(w0), fn(w1)
            p0, p1 = o0.find(m0), o1.find(m1)
            if p0 >= 0 and p0 == p1:
                pre, suf = o0[:p0], o0[p0 + len(m0) :]
                if o1 == pre + m1 + suf:
                    matched = (op_id, pre, suf)
                    break
        assert matched is not None, (tid, o0, o1)
        op_id, pre, suf = matched
        out.extend([op_id, len(pre), len(suf)])
        out.extend(pre)
        out.extend(suf)
    return bytes(out)


def build_all():
    brotli_bin = shutil.which("brotli")
    zstd_bin = shutil.which("zstd")
    assert brotli_bin and zstd_bin, "brotli and zstd CLIs are required"
    raw_dict = bytearray()
    for clen in range(4, 25):
        raw_dict.extend(extract_length_bucket(brotli_bin, clen, 1 << NBITS[clen]))
    assert len(raw_dict) == 122784
    assert hashlib.sha256(raw_dict).hexdigest() == RFC7932_DICT_SHA256
    lut0 = probe_utf8_lut(brotli_bin, [(0, p1) for p1 in range(256)])
    lut1 = probe_utf8_lut(brotli_bin, [(p2, 0) for p2 in range(256)])
    transforms = probe_transforms(brotli_bin, bytes(raw_dict))
    blob = bytes(raw_dict) + lut0 + lut1 + transforms
    packed = subprocess.check_output([zstd_bin, "-19", "--no-check", "-c"], input=blob, stderr=subprocess.DEVNULL)
    return blob, packed


if __name__ == "__main__":
    blob, packed = build_all()
    b64 = base64.b64encode(packed).decode("ascii")
    if "--write" in sys.argv:
        idx = sys.argv.index("--write")
        open(sys.argv[idx + 1], "w").write(b64)
    else:
        print(f"blob={len(blob)} bytes, zstd={len(packed)} bytes, b64={len(b64)} chars")
