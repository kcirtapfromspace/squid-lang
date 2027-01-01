#!/usr/bin/env python3
"""Two checks of `hash.hidden`.

1. The C compiler knows nothing of what it gives back: a sum that it works out beforehand without `hidden` is not worked out with it.
2. Work with a secret takes the same number of instructions for some very different secrets, within MOST percent. That is a sample and no proof. Only macOS
counts the instructions of a process; elsewhere, and where it may not, this is left out.

`take` is the last step of a multiplication in P-256 as a browser had it. With Apple's clang and without `hash.hidden`, its mask becomes a jump, and two
secrets are almost 10 % apart (`--plain` shows it). GCC 16 makes none there."""
import os, re, shlex, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get('SQUIDC', str(ROOT / 'zig-out/bin/squidc'))
CC = shlex.split(os.environ.get('SQUID_CC') or 'cc')

KNOWN = '''
import "std/env"
import "std/hash"

pub fn known(x: u64) -> u64 { hash.hidden(40000).wrapping_add(21357).wrapping_add(x) }

fn main() !alloc !env !io { print("${known(env.args().len().to_u64())}") }
'''

PROGRAM = '''
import "std/bytes"
import "std/crypto"
import "std/env"
import "std/hash"
import "./opened"

const M: [u32; 8] = [0xffffffff, 0xffffffff, 0xffffffff, 0, 0, 0, 1, 0xffffffff]

fn take(x: [u32; 8]) -> [u32; 8] {
    let d: [u32; 8] = [0; 8]
    let borrow: u64 = 0
    for i in 0..8 {
        let t = x[i].to_u64().wrapping_sub(M[i].to_u64()).wrapping_sub(borrow)
        d[i] = t.wrap_u32()
        borrow = t >> 63
    }
    let keep = hash.hidden(0.to_u64().wrapping_sub(borrow)).wrap_u32()
    for i in 0..8 { d[i] = (x[i] & keep) | (d[i] & ~keep) }
    d
}

fn main() !alloc !env !io -> Result(unit) {
    let args = env.args()
    let what = args.get(0) ?? ""
    let secret = bytes.from_hex(args.get(1) ?? "")?
    let times = (args.get(2) ?? "").to_i64() ?? 1
    let n: [u32; 8] = [0; 8]
    for i in 0..32 { n[7 - i / 4] = n[7 - i / 4] << 8 | secret[i].to_u32() }
    let nonce: Vec(u8) = Vec.filled(12, 3)
    // Poly1305 with r = 1 and s = 0 only adds up what it gets, so what is left at its end can be chosen.
    let one: Vec(u8) = Vec.filled(32, 0)
    one[0] = 1
    let low: Vec(u8) = []
    for i in 0..16 { low.push(secret[31 - i]) }
    let out: Vec(u8) = []
    let sum: u64 = 0
    for i in 0..times {
        match what {
            "take" => sum += take(n)[i & 7].to_u64()
            "x25519" => out = crypto.x25519_public(secret)?
            "ed25519" => out = crypto.ed25519_sign(secret, nonce)?
            "chacha" => out = crypto.chacha20_poly1305_encrypt(secret, nonce, [], nonce)?
            _ => out = opened.poly1305(one, nonce, low, Vec.filled(16, 0))
        }
        if !out.is_empty() { sum += out[out.len() - 1].to_u64() }
    }
    print("${times} ${bytes.hex(out)} ${sum & 1}")
    .ok
}
'''
KEYS = [1, 0xff, 1 << 255, (1 << 256) - 1, 0xc9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721]
# The lengths, 16 and 16, are added too, and 2^128 for each of three blocks: with EDGE the sum is the prime itself, so the prime is taken away.
EDGE = (1 << 128) - 5 - 16 - (16 << 64)
WHAT = {'take': (3000000, KEYS), 'x25519': (8, KEYS), 'ed25519': (3, KEYS), 'chacha': (3000, KEYS), 'poly1305': (4000, [EDGE, EDGE - 1, EDGE + 4, 1, EDGE >> 1])}
MOST = 0.5  # percent; what the system adds is less

def run(*args, **more): return subprocess.run([str(a) for a in args], capture_output=True, text=True, **more)

def build(d, name, source, *more):
    (d / f'{name}.sq').write_text(source)
    r = run(SQUIDC, 'build', d / f'{name}.sq', *more)
    if r.returncode: sys.exit(r.stdout + r.stderr)

def without(source): return source.replace('hash.hidden', '').replace('import "std/hash"\n', '').replace('(40000)', '40000.to_u64()')

def worked_out(d, name, source):
    """Whether the sum stands in what the C compiler makes."""
    build(d, name, source, '--emit-c', '-o', d / f'{name}.c')
    r = run(*CC, '-O2', '-w', '-S', d / f'{name}.c', '-o', d / f'{name}.s')
    if r.returncode: sys.exit(r.stderr)
    return re.search(r'\b(61357|0x0*efad)\b', (d / f'{name}.s').read_text(), re.I) is not None

def instructions(*args):
    """What it says, and how many instructions it took, or none if nobody may know."""
    r = run('/usr/bin/time', '-l', *args)
    n = re.search(r'(\d+)\s+instructions retired', r.stderr)
    return r.stdout, int(n[1]) if n and r.returncode == 0 else 0

def apart(program, what):
    """How far the secrets are apart, in percent. What else the computer does only adds to the count, so the least of many runs comes near the truth:
    while they seem too far apart there are more runs, and what is really too far apart stays so."""
    times, keys = WHAT[what]
    least = [1 << 62] * len(keys)
    for turn in range(60):
        for i, k in enumerate(keys):
            said, n = instructions(program, what, k.to_bytes(32, 'big').hex(), times)
            assert said.startswith(f'{times} ') and n, (what, said, n)
            # Else the one case that hardly ever comes by itself was not there.
            if k == EDGE: assert said.split()[1] == '00' * 16, said
            least[i] = min(least[i], n)
        far = 100 * (max(least) - min(least)) / min(least)
        if turn >= 5 and far <= MOST: break
    return far, turn + 1

def main():
    plain = '--plain' in sys.argv
    with tempfile.TemporaryDirectory() as d:
        d = Path(d)
        assert worked_out(d, 'bare', without(KNOWN)), 'the sum is not where this looks for it'
        known = worked_out(d, 'known', without(KNOWN) if plain else KNOWN)
        print(f'{"FAIL" if known else "ok"} the C compiler {"knows" if known else "does not know"} what comes out')
        if sys.platform != 'darwin' or not instructions('/usr/bin/true')[1]:
            print('left out: nobody counts the instructions of a process here')
            sys.exit(known)
        # The library's own Poly1305, with a key that is taken as it is.
        source = (ROOT / 'compiler/lib/std/crypto.sq').read_text()
        for a, b in [('\nfn poly1305(', '\npub fn poly1305('), ('let w = chacha_blk(key, [0, u32l(iv, 0), u32l(iv, 4), u32l(iv, 8)], true)\n    let r:', 'let w: Vec(u32) = []\n    for i in 0..8 { w.push(u32l(key, i * 4)) }\n    let r:')]:
            assert source.count(a) == 1, a
            source = source.replace(a, b)
        (d / 'opened.sq').write_text(source.replace('hash.hidden', '') if plain else source)
        build(d, 'steady', without(PROGRAM) if plain else PROGRAM, '-o', d / 'steady')
        with ThreadPoolExecutor(4) as pool: far = dict(zip(WHAT, pool.map(lambda w: apart(d / 'steady', w), WHAT)))
        for w, (x, turns) in far.items(): print(f'{"FAIL" if x > MOST else "ok"} {w}: {x:.3f} % apart for {len(WHAT[w][1])} secrets, the least of {turns} runs')
        sys.exit(known or any(x > MOST for x, _ in far.values()))

main()
