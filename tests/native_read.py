#!/usr/bin/env python3
"""The native back end up to the machine: does the C of `codegen.sq` still do the same after a way through `native_read.sq`?

    tests/native_read.py [PART ...]     all parts without one; -j N for the number of workers

Each program becomes C, is read into the tree K, comes back as other C (`native_print.sq`), and has to print what it always
prints. Nothing falls back: a function that is refused is a failure, and is counted. The suites that exist run
unchanged, with this file standing in for `squidc`.

SQUIDC       the compiler that makes the C; the one in Squid
NATIVE_STEP  `k` for the tree, `ir` for what `native_lower.sq` makes of it, also as C
"""
import argparse, concurrent.futures as cf, hashlib, json, os, pathlib, random, re, shutil, subprocess, sys, tempfile, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
WORK = pathlib.Path(os.environ.get("NATIVE_WORK", ROOT / ".cache/native_read"))
REAL = os.environ.get("NATIVE_SQUIDC") or os.environ.get("SQUIDC") or str(ROOT / "zig-out/bin/squidc-self")
TOOL = WORK / "tool/tool.bin"
LOG = WORK / "log.jsonl"
FLAGS = ["-std=gnu17", "-O1", "-fno-strict-aliasing", "-fno-finite-loops", "-ffp-contract=off", "-w", "-pthread", "-fno-omit-frame-pointer"]

# What reads a program and writes it again. It is no part of the compiler, so it is written here.
DRIVER = r'''
import "std/env"
import "std/fs"
import "std/proc"
import "./native_check" as check
import "./native_lower" as lower
import "./native_print" as print_
import "./native_read" as k

fn main() !env !fs !io !alloc !panic !proc {
    let args = env.args()
    if args[0] == "runtime" { return print(k.runtime()) }
    let text = fs.read_text(args[1]).unwrap()
    let at = text.find("\n// types\n").unwrap()
    let u = k.read(text[at..])
    print("{\"functions\": ${u.funcs.len()}, \"refused\": [")
    for i, r in u.refused { print("${if i > 0 { "," } else { "" }}\"${r.name}: ${r.why.replace("\\", "/").replace("\"", "'").replace("\t", " ")}\"") }
    print("]}")
    if u.refused.len() > 0 { proc.exit(9) }
    if args[0] == "layouts" { return fs.write_text(args[2], print_.layouts(u)).unwrap() }
    let c = ""
    if args[0] == "ir" {
        let m = match lower.lower(u) {
            .ok(m) => m
            .err(e) => {
                eprint("not lowered: ${e.what}")
                proc.exit(8)
            }
        }
        let wrong = check.check(m)
        for i in 0..min(20, wrong.len()) { eprint("wrong: ${wrong[i]}") }
        if wrong.len() > 0 { proc.exit(7) }
        c = check.text(m, u.may)
    } else { c = print_.text(u) }
    fs.write_text(args[2], text[0..at] + c).unwrap()
}
'''


def run(*cmd, **kw):
    return subprocess.run([str(c) for c in cmd], capture_output=True, text=True, errors="replace", **kw)


def build_tool():
    """The modules in a folder of their own, with a `main`."""
    folder = WORK / "tool"
    folder.mkdir(parents=True, exist_ok=True)
    (WORK / ".gitignore").write_text("*\n")
    for p in (ROOT / "self/src").glob("native_*.sq"):
        if p.name in ("native_ir.sq", "native_protos.sq", "native_read.sq", "native_print.sq", "native_lower.sq", "native_check.sq"):
            shutil.copy(p, folder / p.name)
    (folder / "main.sq").write_text(DRIVER)
    p = run(REAL, "build", folder / "main.sq", "-o", TOOL, env=dict(os.environ, SQUID_CACHE=str(WORK / "cache")))
    if p.returncode:
        sys.exit(p.stdout + p.stderr)


def note(**what):
    with open(LOG, "a") as f:
        f.write(json.dumps(what) + "\n")


def libraries(c):
    """What the driver passes on for the modules of the library that are in there."""
    out = ["-lm"]
    for name, lib in {"sqx_http__send(": "curl", "sqx_net__tls(": "curl", "sqx_ws__connect_tls(": "curl", "sqx_sqlite__open(": "sqlite3", "sqx_gzip_compress(": "z", "sqx_postgres__open(": "pq"}.items():
        if name in c:
            out.append(f"-l{lib}")
    if "-lpq" in out:
        out[-1:] = [f"-L{run('pg_config', '--libdir').stdout.strip()}", "-lpq"]
    return list(dict.fromkeys(out))


def compiled(c_file, flags, shown):
    """The program after its way through the tree: path of the binary."""
    folder = c_file.parent
    step = os.environ.get("NATIVE_STEP", "k")
    other = folder / "again.c"
    p = run(TOOL, step, c_file, other)
    try:
        seen = json.loads(p.stdout)
    except ValueError:
        seen = {"functions": 0, "refused": [f"the tool failed with {p.returncode}: {p.stderr[-600:]}"]}
    if p.returncode in (7, 8):
        seen["refused"].append("ir: " + p.stderr.splitlines()[0])
    note(program=shown, **seen)
    if p.returncode:
        sys.stderr.write(f"native_read: refused\n{p.stdout}{p.stderr}")
        sys.exit(99)
    text = other.read_text(errors="surrogateescape")
    # What the program never set must not look like zero by luck.
    cmd = [os.environ.get("SQUID_CC", "cc"), *FLAGS, "-ftrivial-auto-var-init=pattern", *flags, *os.environ.get("SQUID_CFLAGS", "").split()]
    key = hashlib.sha256((" ".join(cmd) + text).encode(errors="surrogateescape")).hexdigest()[:24]
    out = WORK / "bin" / key
    if not out.exists():
        out.parent.mkdir(exist_ok=True)
        fresh = folder / "a.out"
        p = run(*cmd, "-o", fresh, other, *libraries(text))
        if p.returncode:
            note(program=shown, cc=p.stderr[:2000])
            kept = WORK / f"cc-{key}.c"
            shutil.copy(other, kept)
            sys.stderr.write(f"native_read: the C compiler failed on {kept}\n{p.stderr[:4000]}")
            sys.exit(98)
        os.replace(fresh, out)
    return out


def stand_in(args):
    """`squidc run`, `test` and `build` by way of the tree. Everything else goes to the real one."""
    command = args[0] if args else ""
    if command not in ("run", "test", "build") or "--target" in args or "--emit-c" in args or os.environ.get("SQUID_CC") == "":
        os.execv(REAL, [REAL, *args])
    paths, rest, extra, flags, out = [], [], [], [], None
    i = 1
    while i < len(args):
        a = args[i]
        i += 1
        if a == "--":
            rest = args[i:]
            break
        if a == "-o": out, i = args[i], i + 1
        elif a == "--filter": extra, i = ["--filter", args[i]], i + 1
        elif a in ("--seed", "--samples"): rest, i = rest + [a, args[i]], i + 1
        elif a == "--json" and command == "test": rest = ["--json", *rest]
        elif a == "--sanitize": flags += ["-g", "-DSQ_LEAKS", "-DSQ_UNCONFINED", "-fsanitize=address,undefined", "-fno-sanitize=function", "-fno-sanitize-recover=all"]
        elif a == "--sanitize=thread": flags += ["-g", "-DSQ_TSAN", "-DSQ_UNCONFINED", "-fsanitize=thread"]
        elif a == "--confined": flags.append("-DSQ_CONFINED")
        elif a == "--unconfined": flags.append("-DSQ_UNCONFINED")
        elif a == "--release": pass
        elif a.startswith("-"): os.execv(REAL, [REAL, *args])
        else: paths.append(a)
    if "--samples" in args or "--seed" in args or "--json" in args:
        rest = [x for x in args[1:] if x == "--json"] + [x for j, a in enumerate(args) if a in ("--samples", "--seed") for x in (a, args[j + 1])] + (args[args.index("--") + 1:] if "--" in args else [])
    if command == "build" and out is None:
        os.execv(REAL, [REAL, *args])
    if command != "build":
        flags += ["-DSQ_DEV", "-fno-optimize-sibling-calls"]
    (WORK / "tmp").mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=WORK / "tmp") as folder:
        c_file = pathlib.Path(folder) / "program.c"
        p = subprocess.run([REAL, "test" if command == "test" else "build", "--emit-c", *paths, *extra, "-o", str(c_file)], capture_output=True)
        sys.stdout.buffer.write(p.stdout)
        sys.stderr.buffer.write(p.stderr)
        if p.returncode:
            sys.exit(p.returncode)
        made = compiled(c_file, flags, " ".join([command, *paths]))
    if command == "build":
        shutil.copy(made, out)
        print(out, file=sys.stderr)
        return
    sys.stdout.flush()
    sys.stderr.flush()
    os.execv(made, [str(made), *rest])


# ---- the parts

SUITES = {
    "run": ["run.py", "tests/run"], "std": ["std.py"], "docs": ["docs.py"], "regex": ["regex.py"], "threads": ["threads.py"],
    "libs": ["libs.py"], "libs_numbers": ["libs_numbers.py"], "libs_services": ["libs_services.py"], "libs_media": ["libs_media.py"],
    "libs_packing": ["libs_packing.py"], "confine": ["confine.py"], "cli": ["cli.py"],
    "fuzz": ["fuzz.py"], "flow": ["flow.py"], "http_stress": ["http_stress.py"], "ws": ["ws.py"], "tls": ["tls.py"], "term": ["term.py"],
}


def suite(name, jobs, random_args):
    shim = WORK / "squidc"
    env = dict(os.environ, SQUIDC=str(shim), NATIVE_SQUIDC=REAL, SQUID_TEST_JOBS=str(jobs), SQUID_CACHE=str(WORK / "cache"), NATIVE_WORK=str(WORK))
    if name == "threads":
        # A struct of 256 KB there: clang works on the copies of its bytes for minutes if it is to optimise them.
        env["SQUID_CFLAGS"] = "-O0"
    if name in ("std", "fuzz", "libs_packing") and os.environ.get("NATIVE_STEP") == "ir":
        # Thousands of variables and blocks in one function, and the sanitizers on top.
        env["SQUID_CFLAGS"] = "-O0"
    start = time.time()
    p = run(sys.executable, ROOT / "tests" / SUITES[name][0], *SUITES[name][1:], *(random_args if name in ("fuzz", "flow") else []), cwd=ROOT, env=env)
    lines = (p.stdout + p.stderr).strip().splitlines()
    print(f"{'FAIL' if p.returncode else 'ok  '} {name} ({time.time() - start:.0f} s): {lines[-1] if lines else ''}", flush=True)
    if p.returncode:
        print("\n".join("    " + l for l in lines if not l.startswith("ok"))[:6000], flush=True)
    return p.returncode == 0


# ---- programs in the C of `codegen.sq` that no Squid program would show so clearly

ROWS_HEAD = """
// types
typedef struct { int8_t f0; } T1;
typedef struct { uint8_t f0; int16_t f1; int32_t f2; } T2;
typedef struct { int32_t f0; int32_t f1; int32_t f2; } T3;
typedef struct { T2 f0; double f1; } T4;
typedef struct { int64_t f0; SqStr f1; uint8_t f2; } T5;
typedef struct { int32_t tag; union { struct { double p0; } v0; struct { int32_t p0; uint8_t p1; } v1; } u; } T6;
typedef struct { uint8_t f0; uint8_t f1; uint8_t f2; } T7;
typedef struct { int32_t f0; T2 f1; } T8;
typedef struct { T7 f0; T7 f1; T7 f2; } T9;
typedef struct { int32_t f0; T3 f1; } T10;
typedef struct { T3 f0; T2 f1; } T11;
// constants and descriptions
static const SqSite S0 = {"rows.sq:1:1", "row"};
static const SqType D3 = { .size = sizeof(T3), .name = "T3", .kind = SQ_STRUCT };
static const SqType D7 = { .size = sizeof(T7), .name = "T7", .kind = SQ_STRUCT };
static const SqType D5 = { .size = sizeof(T5), .name = "T5", .kind = SQ_STRUCT };
static int64_t c0;
// functions
static void say(int64_t);
static void say_u(uint64_t);
static void say_f(double);
static void say_s(SqStr);
static int64_t tick(int64_t *);
static SQ_BY_VALUE int64_t spoil(T5, int64_t);
static SQ_BY_VALUE int64_t passes_on(T5);
static SQ_BY_VALUE T5 same(T5);
static SQ_BY_VALUE T3 turn(T3, T7);
static SQ_BY_VALUE T9 nine(T7, T9);
static SQ_BY_VALUE T4 swap(T4, double);
static SQ_BY_VALUE T10 inner(T10, T3);
static SQ_BY_VALUE T11 twenty(T11, int64_t);
static void change(T5 *);
// bodies
static void say(int64_t x) { SqLine t1; t1.len = 0; t1.locked = false; sqx_line_i64(&t1, x); sqx_line_end(&t1); }
static void say_u(uint64_t x) { SqLine t1; t1.len = 0; t1.locked = false; sqx_line_u64(&t1, x); sqx_line_end(&t1); }
static void say_f(double x) { SqLine t1; t1.len = 0; t1.locked = false; sqx_line_f64(&t1, x); sqx_line_end(&t1); }
static void say_s(SqStr x) { SqLine t1; t1.len = 0; t1.locked = false; sqx_line_str(&t1, x); sqx_line_end(&t1); }
static int64_t tick(int64_t *n) { *n = sq_add_i64(*n, ((int64_t)1), &S0); return *n; }
static SQ_BY_VALUE int64_t spoil(T5 x, int64_t n) { x.f0 = ((int64_t)99); x.f2 = ((uint8_t)7ULL); change(&x); if (n == ((int64_t)0)) { return x.f0; } return spoil(x, sq_sub_i64(n, ((int64_t)1), &S0)); }
static SQ_BY_VALUE int64_t passes_on(T5 x) { int64_t t1 = spoil(x, ((int64_t)3)); return sq_add_i64(t1, x.f0, &S0); }
static SQ_BY_VALUE T5 same(T5 x) { return x; }
static SQ_BY_VALUE T3 turn(T3 x, T7 y) { return ((T3){ .f0 = x.f2, .f1 = x.f0, .f2 = (int32_t)y.f1 }); }
static SQ_BY_VALUE T9 nine(T7 x, T9 y) { return ((T9){ .f0 = y.f2, .f1 = x, .f2 = y.f0 }); }
static SQ_BY_VALUE T4 swap(T4 x, double y) { T4 t1 = x; t1.f1 = y; t1.f0.f1 = ((int16_t)-3LL); return t1; }
static SQ_BY_VALUE T10 inner(T10 x, T3 y) { T3 t1 = x.f1; x.f1 = y; x.f1.f1 = t1.f2; return ((T10){ .f0 = t1.f0, .f1 = x.f1 }); }
static SQ_BY_VALUE T11 twenty(T11 x, int64_t n) { x.f1.f2 = (int32_t)n; if (n == ((int64_t)0)) { return x; } return twenty(x, sq_sub_i64(n, ((int64_t)1), &S0)); }
static void change(T5 *x) { (*x).f0 = sq_add_i64((*x).f0, ((int64_t)1), &S0); }
"""

# Name, body, the traps that it is to end in ("" for none).
ROWS = [
    ("numbers at the ends of their types", """
        int64_t a = INT64_MIN; int64_t b = ((int64_t)9223372036854775807); uint64_t c = ((uint64_t)18446744073709551615ULL);
        int8_t d = ((int8_t)-128LL); uint8_t e = ((uint8_t)255ULL); uint32_t f = ((uint32_t)4294967295ULL);
        say(a); say(b); say_u(c); say((int64_t)d); say((int64_t)e); say((int64_t)f);
        say((int64_t)(int8_t)e); say((int64_t)(uint8_t)d); say((int64_t)(int32_t)f); say((int64_t)(uint16_t)a); say_u((uint64_t)d); say_u((uint64_t)(uint32_t)d);""", ""),
    ("small numbers are added as `int`", """
        uint8_t a = ((uint8_t)200ULL); uint8_t b = ((uint8_t)100ULL); int8_t c = ((int8_t)-1LL);
        say((int64_t)(a + b)); say((int64_t)(uint8_t)(a + b)); say((int64_t)(a - b - b - b)); say((int64_t)~a); say((int64_t)(uint8_t)~a); say((int64_t)-a);
        say((int64_t)(a > c)); say((int64_t)(a >> 3)); say((int64_t)(c >> 1)); say((int64_t)(uint8_t)(a << 1)); say((int64_t)(c * a));""", ""),
    ("comparing with and without a sign", """
        int64_t a = ((int64_t)-1LL); int64_t b = ((int64_t)1); uint64_t c = ((uint64_t)a); uint64_t d = ((uint64_t)b); uint32_t e = ((uint32_t)4294967295ULL); int32_t f = ((int32_t)-1LL);
        say((int64_t)(a < b)); say((int64_t)(c < d)); say((int64_t)(c > d)); say((int64_t)((uint64_t)a >= (uint64_t)b)); say((int64_t)(e > ((uint32_t)1ULL))); say((int64_t)(f > ((int32_t)1)));
        say((int64_t)(e == (uint32_t)f)); say((int64_t)((int64_t)e == (int64_t)f)); say((int64_t)(d <= c)); say((int64_t)(c >= c)); say((int64_t)(a >= b));""", ""),
    ("floats that are no numbers", """
        double a = ((0x0.0p0) / (0x0.0p0)); double b = (0x1.8p1);
        say((int64_t)(a == a)); say((int64_t)(a != a)); say((int64_t)(a < b)); say((int64_t)(a >= b)); say((int64_t)(!(a < b))); say((int64_t)(b >= b)); say_f(-b); say_f((-(0x0.0p0))); say_f(b * b - b / ((double)((int64_t)7)));
        if (a < b) { say(((int64_t)1)); } else { say(((int64_t)2)); }
        if ((!(a >= b))) { say(((int64_t)3)); } else { say(((int64_t)4)); }
        say_f((double)((uint64_t)18446744073709551615ULL)); say_f((double)INT64_MIN); say((int64_t)(0x1.8p1)); say_u((uint64_t)(0x1.0p63));""", ""),
    ("the rest of a division", """
        int64_t t1 = INT64_MIN; int8_t t2 = ((int8_t)-128LL); int64_t m = ((int64_t)-1LL); int8_t n = ((int8_t)-1LL);
        say(sq_rem_i64(t1, m, &S0)); say((int64_t)sq_rem_i8(t2, n, &S0)); say(sq_rem_i64(((int64_t)-7LL), ((int64_t)3), &S0)); say(sq_div_i64(((int64_t)-7LL), ((int64_t)3), &S0)); say(sq_div_i64(((int64_t)-7LL), m, &S0));
        say((int64_t)sq_div_u8(((uint8_t)255ULL), ((uint8_t)2ULL), &S0)); say_u(sq_rem_u64(((uint64_t)18446744073709551615ULL), ((uint64_t)10ULL), &S0)); say((int64_t)sq_neg_i8(((int8_t)127), &S0));""", ""),
    ("shifts", """
        int8_t a = ((int8_t)-64LL); uint8_t b = ((uint8_t)255ULL); uint64_t n = ((uint64_t)1ULL); uint64_t k = ((uint64_t)63ULL);
        say((int64_t)sq_shl_i8(a, n, &S0)); say((int64_t)sq_shl_u8(b, n, &S0)); say((int64_t)sq_shr_i8(a, n, &S0)); say((int64_t)sq_shr_u8(b, n, &S0));
        say_u(sq_shl_u64(((uint64_t)3ULL), k, &S0)); say(sq_shr_i64(INT64_MIN, k, &S0)); say(sq_shl_i64(((int64_t)-1LL), k, &S0));""", ""),
    ("numbers to other types", """
        say((int64_t)sq_to_i8_s(((int64_t)-128LL), &S0)); say((int64_t)sq_to_u8_s(((int64_t)255), &S0)); say(sq_to_i64_u(((uint64_t)9223372036854775807ULL), &S0)); say_u(sq_to_u64_s(((int64_t)5), &S0));
        say((int64_t)sq_to_i8_f((-(0x1.01ccccccccccdp7)), &S0)); say((int64_t)sq_to_u8_f((0x1.fffffffffffffp7), &S0)); say(sq_to_i64_f((-(0x1.0p63)), &S0)); say_u(sq_to_u64_f((0x1.fffffffffffffp63), &S0)); say((int64_t)sq_to_u8_f((-(0x1.fffffffffffffp-1)), &S0)); say((int64_t)sq_to_i32_u(((uint64_t)2147483647ULL), &S0));""", ""),
    *[(f"trap: {e}", f"say_u((uint64_t){e});", why) for e, why in [
        ("sq_add_i8(((int8_t)127), ((int8_t)1), &S0)", "integer overflow"), ("sq_add_u8(((uint8_t)255ULL), ((uint8_t)1ULL), &S0)", "integer overflow"),
        ("sq_sub_u64(((uint64_t)0ULL), ((uint64_t)1ULL), &S0)", "integer overflow"), ("sq_sub_u16(((uint16_t)0ULL), ((uint16_t)1ULL), &S0)", "integer overflow"),
        ("sq_mul_i64(((int64_t)4294967296), ((int64_t)2147483648), &S0)", "integer overflow"), ("sq_mul_u64(((uint64_t)4294967296ULL), ((uint64_t)4294967296ULL), &S0)", "integer overflow"),
        ("sq_mul_i32(((int32_t)65536), ((int32_t)32768), &S0)", "integer overflow"), ("sq_mul_u32(((uint32_t)65536ULL), ((uint32_t)65536ULL), &S0)", "integer overflow"),
        ("sq_div_i8(((int8_t)-128LL), ((int8_t)-1LL), &S0)", "integer overflow"), ("sq_div_i64(INT64_MIN, ((int64_t)-1LL), &S0)", "integer overflow"),
        ("sq_div_i64(((int64_t)1), ((int64_t)0), &S0)", "division by zero"), ("sq_rem_u8(((uint8_t)1ULL), ((uint8_t)0ULL), &S0)", "division by zero"),
        ("sq_neg_i16(((int16_t)-32768LL), &S0)", "integer overflow"), ("sq_neg_i64(INT64_MIN, &S0)", "integer overflow"),
        ("sq_shl_i64(((int64_t)1), (uint64_t)((int64_t)-1LL), &S0)", "shift out of range"), ("sq_shr_u8(((uint8_t)1ULL), ((uint64_t)8ULL), &S0)", "shift out of range"),
        ("sq_shl_i8(((int8_t)64), ((uint64_t)1ULL), &S0)", "integer overflow"), ("sq_shl_i64(((int64_t)1), ((uint64_t)63ULL), &S0)", "integer overflow"),
        ("sq_to_i8_s(((int64_t)128), &S0)", "i8"), ("sq_to_u32_s(((int64_t)-1LL), &S0)", "u32"), ("sq_to_u64_s(((int64_t)-1LL), &S0)", "u64"), ("sq_to_i64_u(((uint64_t)9223372036854775808ULL), &S0)", "i64"),
        ("sq_to_i32_u(((uint64_t)2147483648ULL), &S0)", "i32"), ("sq_to_i64_f((0x1.0p63), &S0)", "i64"), ("sq_to_u8_f((-(0x1.0p0)), &S0)", "u8"), ("sq_to_i64_f((0x0.0p0) / (0x0.0p0), &S0)", "i64"), ("sq_to_i64_f((-(0x1.0000000000001p63)), &S0)", "i64"),
    ]],
    ("each side once, from left to right, and only if it is wanted", """
        int64_t n = ((int64_t)0);
        bool a = ((tick(&n) == ((int64_t)1)) && (tick(&n) == ((int64_t)5))) || (tick(&n) == ((int64_t)3)); say((int64_t)a); say(n);
        bool b = ((tick(&n) == ((int64_t)4)) || (tick(&n) == ((int64_t)0))); say((int64_t)b); say(n);
        int64_t t1 = (a ? tick(&n) : sq_div_i64(n, ((int64_t)0), &S0)); say(t1); say(n);
        int64_t t2 = n; int64_t t3 = tick(&n); say(t2); say(t3); say(n);
        bool c = false; c = (c || (tick(&n) == ((int64_t)7))); say((int64_t)c); if ((c && (!(tick(&n) == ((int64_t)8))))) { say(((int64_t)-1LL)); } say(n);""", ""),
    ("what is left out of a struct is zero", """
        T5 x = (T5){ .f2 = ((uint8_t)3ULL) }; say(x.f0); say(x.f1.len); say((int64_t)x.f2);
        T2 y = (T2){ .f1 = ((int16_t)-2LL) }; say((int64_t)y.f0); say((int64_t)y.f1); say((int64_t)y.f2);
        T6 z = (T6){ .tag = 1, .u.v1.p1 = ((uint8_t)9ULL) }; say((int64_t)z.tag); say((int64_t)z.u.v1.p0); say((int64_t)z.u.v1.p1);
        T8 w = (T8){ .f1 = (T2){ .f2 = ((int32_t)5) } }; say((int64_t)w.f0); say((int64_t)w.f1.f0); say((int64_t)w.f1.f1); say((int64_t)w.f1.f2);""", ""),
    ("a struct without a name has an address, for as long as the block around it", """
        T3 *p = (&(T3){ .f1 = ((int32_t)4) }); (*p).f0 = ((int32_t)3); (*p).f1 = (*p).f1 + ((int32_t)1); say((int64_t)(*p).f0); say((int64_t)(*p).f1); say((int64_t)(*p).f2);
        SqStr s = sq_str_concat_all(3, (SqStr[]){((SqStr){0, "one", 3}), ((SqStr){0, " two", 4}), ((SqStr){0, " three", 6})}); say_s(s); sq_str_drop(s);
        for (int64_t i = 0; i < ((int64_t)3); i++) { T3 *q = (&(T3){ .f0 = ((int32_t)1) }); (*q).f1 = (*q).f1 + (*q).f0; say((int64_t)(*q).f1); }""", ""),
    ("structs by value are the callee's own", """
        T5 x = (T5){ .f0 = ((int64_t)5), .f1 = ((SqStr){0, "text", 4}), .f2 = ((uint8_t)1ULL) };
        say(spoil(x, ((int64_t)2))); say(x.f0); say((int64_t)x.f2); say(passes_on(x)); say(x.f0); T5 y = same(x); change(&y); say(x.f0); say(y.f0); say_s(y.f1); x = same(y); say(x.f0); x = same(x); say(x.f0); change(&x); say(x.f0); say(y.f0);""", ""),
    ("small structs in registers", """
        T3 a = (T3){ .f0 = ((int32_t)-1LL), .f1 = ((int32_t)2), .f2 = ((int32_t)-3LL) }; T7 b = (T7){ .f0 = ((uint8_t)250ULL), .f1 = ((uint8_t)251ULL), .f2 = ((uint8_t)252ULL) };
        a = turn(a, b); say((int64_t)a.f0); say((int64_t)a.f1); say((int64_t)a.f2);
        T9 c = (T9){ .f0 = b, .f1 = (T7){ .f0 = ((uint8_t)1ULL) }, .f2 = (T7){ .f2 = ((uint8_t)2ULL) } }; c.f1.f1 = ((uint8_t)77ULL); c = nine(c.f1, c); c.f0.f0 = c.f2.f1; T7 d = c.f1; c.f2 = d;
        say((int64_t)c.f0.f0); say((int64_t)c.f0.f1); say((int64_t)c.f0.f2); say((int64_t)c.f1.f0); say((int64_t)c.f1.f1); say((int64_t)c.f1.f2); say((int64_t)c.f2.f0); say((int64_t)c.f2.f1); say((int64_t)c.f2.f2);
        T4 e = (T4){ .f0 = (T2){ .f0 = ((uint8_t)1ULL), .f1 = ((int16_t)2), .f2 = ((int32_t)-9LL) }, .f1 = (0x1.8p1) }; T4 f = swap(e, (-(0x1.0p-1))); say((int64_t)f.f0.f0); say((int64_t)f.f0.f1); say((int64_t)f.f0.f2); say_f(f.f1); say((int64_t)e.f0.f1); say_f(e.f1);
        a = (T3){ .f0 = a.f1, .f1 = a.f0, .f2 = a.f0 }; say((int64_t)a.f0); say((int64_t)a.f1); say((int64_t)a.f2);
        T8 g = (T8){0}; g.f1 = e.f0; g.f0 = ((int32_t)8); T2 h = g.f1; say((int64_t)g.f0); say((int64_t)h.f0); say((int64_t)h.f1); say((int64_t)h.f2); memset(&g, 0, sizeof g); say((int64_t)g.f1.f2); say((int64_t)h.f2);
        T1 i = (T1){ .f0 = ((int8_t)-5LL) }; T1 j = i; j.f0 = ((int8_t)6); say((int64_t)i.f0); say((int64_t)j.f0);""", ""),
    ("a struct of twelve bytes behind the first four, and one of twenty", """
        T3 a = (T3){ .f0 = ((int32_t)-1LL), .f1 = ((int32_t)2), .f2 = ((int32_t)-3LL) }; T10 b = (T10){ .f0 = ((int32_t)7), .f1 = a }; b = inner(b, (T3){ .f0 = ((int32_t)10), .f1 = ((int32_t)11), .f2 = ((int32_t)12) });
        say((int64_t)b.f0); say((int64_t)b.f1.f0); say((int64_t)b.f1.f1); say((int64_t)b.f1.f2); a = b.f1; b.f1.f2 = ((int32_t)-8LL); say((int64_t)a.f2); b.f1 = a; say((int64_t)b.f1.f2); memset(&b.f1, 0, sizeof b.f1); say((int64_t)b.f0); say((int64_t)b.f1.f2);
        T11 c[2] = {0}; c[1] = (T11){ .f0 = a, .f1 = (T2){ .f0 = ((uint8_t)200ULL), .f1 = ((int16_t)-2LL) } }; c[1] = twenty(c[1], ((int64_t)3)); T11 d = twenty(c[1], ((int64_t)2)); say((int64_t)c[1].f0.f2); say((int64_t)c[1].f1.f0); say((int64_t)d.f1.f1); say((int64_t)d.f1.f2); say((int64_t)c[0].f1.f2);""", ""),
    ("lists of elements of every size", """
        SqVec * v = ((SqVec *)0); SqVec * w = ((SqVec *)0); SqVec * x = ((SqVec *)0); SqVec * y = ((SqVec *)0);
        for (int64_t i = 0; i < ((int64_t)20); i++) {
            T3 a = (T3){ .f0 = (int32_t)i, .f2 = (int32_t)-i }; sqx_Vec_push((&v), &a, &D3); T7 b = (T7){ .f1 = (uint8_t)i }; sqx_Vec_push((&w), &b, &D7);
            uint16_t c = (uint16_t)(i * ((int64_t)1000)); sqx_Vec_push((&x), &c, &sq_t_u16); T5 d = (T5){ .f0 = i, .f1 = ((SqStr){0, "x", 1}) }; sqx_Vec_push((&y), &d, &D5);
        }
        int64_t n = sq_vec_len(v); say(n); int64_t t = ((int64_t)0);
        for (int64_t i = 0; i < n; i++) {
            if (i == ((int64_t)3)) { continue; }
            t = sq_add_i64(t, (int64_t)(*(T3 *)sq_vec_at(v, i, sizeof(T3), &S0)).f2, &S0); t = sq_add_i64(t, (int64_t)(*(T7 *)sq_vec_at(w, i, sizeof(T7), &S0)).f1, &S0);
            t = sq_add_i64(t, (int64_t)(*(uint16_t *)sq_vec_at(x, i, sizeof(uint16_t), &S0)), &S0); t = sq_add_i64(t, (*(T5 *)sq_vec_at(y, i, sizeof(T5), &S0)).f0, &S0);
        }
        say(t); SqVec * z = v; sq_retain((SqHdr *)z); (*(T3 *)sq_vec_mut(&z, ((int64_t)2), &D3, &S0)).f1 = ((int32_t)42); say((int64_t)((T3 *)v->data)[2].f1); say((int64_t)((T3 *)z->data)[2].f1);
        void *data = sq_vec_data(z); bool mine = false; SqVec * u = z; sq_retain((SqHdr *)u); (*(T3 *)sq_seen_mut(&z, &data, &mine, n, ((int64_t)5), &D3, &S0, sizeof(T3))).f1 = ((int32_t)43); (*(T3 *)sq_seen_mut(&z, &data, &mine, n, ((int64_t)6), &D3, &S0, sizeof(T3))).f1 = ((int32_t)44);
        say((int64_t)mine); say((int64_t)((T3 *)u->data)[5].f1); say((int64_t)((T3 *)z->data)[5].f1); say((int64_t)((T3 *)z->data)[6].f1);
        sq_vec_drop(u, &D3); sq_vec_drop(z, &D3); sq_vec_drop(v, &D3); sq_vec_drop(w, &D7); sq_vec_drop(x, &sq_t_u16); sq_vec_drop(y, &D5); say(sq_vec_len(((SqVec *)0)));""", ""),
    ("trap: an element that is not there", "SqVec * v = ((SqVec *)0); say((*(int64_t *)sq_vec_at(v, ((int64_t)0), sizeof(int64_t), &S0)));", "index 0"),
    ("trap: an element before the first", "SqVec * v = ((SqVec *)0); int64_t a = ((int64_t)1); sqx_Vec_push((&v), &a, &sq_t_i64); say((*(int64_t *)sq_vec_at(v, ((int64_t)-1LL), sizeof(int64_t), &S0)));", "index -1"),
    ("jumps, loops and cases", """
        int64_t n = ((int64_t)0);
        for (int64_t i = 0; i < ((int64_t)4); i++) { for (;;) { n = n + ((int64_t)1); if (n % ((int64_t)5) == ((int64_t)0)) break; if (n > ((int64_t)12)) { goto done; } } if (i == ((int64_t)1)) { continue; } say(n); }
        done: ; say(n);
        for (int64_t k = ((int64_t)-2LL); k < ((int64_t)3); k++) { switch (k) { case -2: { say(((int64_t)100)); } break; case 0: { say(((int64_t)200)); } break; case 1: { say(((int64_t)300)); } break; } }
        T6 z = (T6){ .tag = 0, .u.v0.p0 = (0x1.0p0) }; if (z.tag == 0) { double q = z.u.v0.p0; z = (T6){ .tag = 1, .u.v1.p0 = (int32_t)q, .u.v1.p1 = ((uint8_t)200ULL) }; } say((int64_t)z.tag); say((int64_t)z.u.v1.p0); say((int64_t)z.u.v1.p1);""", ""),
    ("cases that go to labels", """
        for (int64_t k = ((int64_t)-1LL); k < ((int64_t)7); k++) {
            switch (k) { case ((int64_t)0): goto a; case ((int64_t)1): case ((int64_t)4): goto b; case ((int64_t)5): goto d; default: goto c; }
            { a:; int64_t x = ((int64_t)10); say(x); goto e; } { b:; int64_t x = k; say(x + ((int64_t)20)); goto e; } { d:; continue; } { c:; say(((int64_t)30)); goto e; } __builtin_unreachable(); e:; say(k);
        }
        T6 z = (T6){ .tag = 1, .u.v1.p0 = ((int32_t)7), .u.v1.p1 = ((uint8_t)2ULL) };
        switch (z.tag) { case 0: goto f; case 1: goto g; default: __builtin_unreachable(); }
        { f:; say(((int64_t)1)); goto h; } { g:; say((int64_t)z.u.v1.p0); goto h; } __builtin_unreachable(); h:; say(((int64_t)9));""", ""),
    ("counts of what is shared", """
        SqStr s = sq_str_concat(((SqStr){0, "ab", 2}), ((SqStr){0, "cd", 2})); sq_str_retain(s); sq_str_retain(s); say((*s.buf).rc); sq_str_drop(s); say((*s.buf).rc); say((int64_t)sq_release(s.buf)); say((*s.buf).rc); say((int64_t)sq_str_eq(s, ((SqStr){0, "abcd", 4}))); say((int64_t)sq_str_eq(s, ((SqStr){0, "abcx", 4}))); say((int64_t)sq_str_eq(s, ((SqStr){0, "abc", 3}))); sq_str_drop(s);
        sq_retain(((SqHdr *)0)); say((int64_t)sq_release(((SqHdr *)0))); sq_vec_drop(((SqVec *)0), &sq_t_i64);
        sq_threads = true; SqStr t = sq_str_concat(((SqStr){0, "ab", 2}), ((SqStr){0, "cd", 2})); sq_str_retain(t); say((*t.buf).rc); say((int64_t)sq_release(t.buf)); say((*t.buf).rc); SqVec * v = ((SqVec *)0); int64_t a = ((int64_t)7); sqx_Vec_push((&v), &a, &sq_t_i64); SqVec * w = v; sq_retain((SqHdr *)w); sqx_Vec_push((&v), &a, &sq_t_i64); say(sq_vec_len(v)); say(sq_vec_len(w)); sq_vec_drop(v, &sq_t_i64); sq_vec_drop(w, &sq_t_i64); sq_str_drop(t); sq_threads = false;""", ""),
]

# What nobody writes today, and what the reader must not take for something else if somebody does.
REFUSED = [
    ("_Generic", "int64_t x = _Generic(1, int: 2, default: 3); say(x);"),
    ("a statement as a value", "int64_t x = ({ int64_t y = ((int64_t)1); y; }); say(x);"),
    ("volatile", "volatile int64_t x = ((int64_t)1); say(x);"),
    ("atomics", "int64_t x = ((int64_t)1); __atomic_fetch_add(&x, 1, 5); say(x);"),
    ("_Atomic", "_Atomic int64_t x = 1; say(x);"),
    ("a function that nobody knows", "say(sq_unheard_of(((int64_t)1)));"),
    ("inline assembly", '__asm__("nop");'),
    ("a case that falls through", "switch (((int64_t)1)) { case 1: say(((int64_t)1)); case 2: say(((int64_t)2)); break; }"),
    ("two cases with one body", "switch (((int64_t)1)) { case 1: case 2: { say(((int64_t)1)); } break; }"),
    ("a default with a body", "switch (((int64_t)1)) { case 1: goto a; default: { say(((int64_t)1)); } } a:; say(((int64_t)2));"),
    ("a default beside a break", "switch (((int64_t)1)) { case 1: { say(((int64_t)1)); } break; default: goto a; } a:; say(((int64_t)2));"),
    ("a case after a default", "switch (((int64_t)1)) { default: goto a; case 1: goto a; } a:; say(((int64_t)2));"),
    ("float", "float x = 1; say((int64_t)x);"),
    ("a comma between values", "int64_t x = (say(((int64_t)1)), ((int64_t)2)); say(x);"),
    ("a value that is set in a value", "int64_t x = ((int64_t)0); int64_t y = (x = ((int64_t)2)); say(y);"),
    ("memcpy", "int64_t x = ((int64_t)0); int64_t y = ((int64_t)1); memcpy(&x, &y, sizeof x); say(x);"),
    ("memset with something else than zero", "int64_t x; memset(&x, 1, sizeof x); say(x);"),
    ("memset of another size", "T5 x; memset(&x, 0, sizeof(T3)); say(x.f0);"),
    ("fewer arguments", "say();"),
    ("a list of arguments that is open", 'fprintf(stderr, "%d", 1);'),
]


def frame(head, bodies, main):
    """A whole program: the runtime of an empty one, then this."""
    base = WORK / "empty.c"
    if not base.exists():
        source = WORK / "empty.sq"
        source.write_text("fn main() {}\n")
        p = run(REAL, "build", "--emit-c", source, "-o", base, env=dict(os.environ, SQUID_CACHE=str(WORK / "cache")))
        if p.returncode: sys.exit(p.stderr)
    text = base.read_text()
    return text[: text.index("\n// types\n")] + head + bodies + "static void sq_init_constants(void) {\n}\n\n" + (
        "int main(int argc, char **argv) {\n    sq_confine();\n    sq_start(argc, argv);\n    sq_init_constants();\n    sq_leaks_from_here();\n" + main + "    return sq_finish(0);\n}\n"
        "const uint32_t sq_may = 0;\nconst char sq_limits[] = \"\";\nconst SqTraceName sq_trace_names[] = {\n    {0, 0}\n};\n")


def three_ways(name, text, folder):
    """What the C itself does, and what it does after each way: a list of what differs, and what it printed."""
    folder = pathlib.Path(folder)
    c = folder / f"{name}.c"
    c.write_text(text)
    outs = []
    for step in (None, "k", "ir"):
        source, bin_ = c, folder / f"{name}-{step}"
        if step:
            source = folder / f"{name}-{step}.c"
            p = run(TOOL, step, c, source)
            if p.returncode: return [f"{name}: {step}: {p.stdout.strip()} {p.stderr.strip()[:1500]}"], ""
        flags = ["-DSQ_DEV", "-DSQ_LEAKS", "-DSQ_UNCONFINED", "-g", "-fsanitize=address,undefined", "-fno-sanitize=function", "-fno-sanitize-recover=all"]
        p = run("cc", *FLAGS, *flags, "-ftrivial-auto-var-init=pattern" if step else "-DSQ_AS_IT_IS", "-o", bin_, source, "-lm")
        if p.returncode: return [f"{name}: {step or 'as it is'}: cc: {p.stderr[:1500]}"], ""
        p = run(bin_)
        outs.append(f"{p.stdout}exit {p.returncode}\n" + "".join(l + "\n" for l in p.stderr.splitlines() if not l.startswith("  ")))
    wrong = [f"{name}: {step}\n--- as it is\n{outs[0][-1500:]}\n--- after it\n{o[-1500:]}" for step, o in (("k", outs[1]), ("ir", outs[2])) if o != outs[0]]
    return wrong, outs[0]


def layouts(jobs):
    """Whether the C compiler agrees with the sizes and offsets of every struct, and with what the reader knows of the runtime."""
    listed = run(sys.executable, ROOT / "tools/native_protos.py", "--check")
    if listed.returncode:
        print(f"FAIL layouts: {listed.stderr.strip()}")
        return False
    names = sorted(p.stem for p in (ROOT / "compiler/lib/std").glob("*.sq") if p.stem != "core")
    sources = [("test", ROOT / f"compiler/lib/std/{n}.sq") for n in names] + [("build", p) for p in sorted((ROOT / "tests/run").glob("*.sq"))]
    lines = run(TOOL, "runtime").stdout.splitlines()
    known = [l.strip() for l in lines if l.strip().endswith(";") and not re.match(r"\s*(typedef|struct|enum|\}|[a-z].*\[\])", l) and not l.startswith("     ")]
    known = [l for l in known if re.match(r"(_Noreturn |_Thread_local |const |struct )*\w[\w ]*[ *]+(sq\w+)\b", l)]
    word = lambda l: re.search(r"\b(sqx?_\w+)", l)[1]
    seen, bad, count = set(), [], 0

    def one(i):
        how, path = sources[i]
        folder = WORK / "tmp" / f"layouts{i}"
        folder.mkdir(parents=True, exist_ok=True)
        c, more = folder / "a.c", folder / "more.c"
        p = run(REAL, how, "--emit-c", path, "-o", c, env=dict(os.environ, SQUID_CACHE=str(WORK / "cache")))
        if p.returncode: return [f"{path.name}: {p.stderr[:300]}"], set(), 0
        p = run(TOOL, "layouts", c, more)
        if p.returncode: return [f"{path.name}: {p.stdout[:300]}{p.stderr[:300]}"], set(), 0
        text, asserts = c.read_text(errors="surrogateescape"), more.read_text()
        # What only `squidc debug` or a server certificate (`squid:ssl`) puts into a program.
        extra = (ROOT / "compiler/lib/runtime/debug.c").read_text()
        if path == ROOT / "compiler/lib/std/http.sq" and "sqx_http__certificate" not in text:
            for rt in ("ssl.c", "quic.c"):
                extra += "\n" + (ROOT / "compiler/lib/runtime" / rt).read_text().split('#include "squid.h"\n', 1)[-1]
        text = text.replace("\n// types\n", "\n" + extra + "\n// types\n", 1)
        before = text[: text.index("\n// types\n")]
        # Those of `SQ_ARITH`, `SQ_HEAP` and their kind have no name of their own in the text.
        here = [l for l in known if re.search(rf"\b{word(l)}\b", before) or re.match(r"sq_(add|sub|mul|div|rem|neg|shl|shr|to)_[iu]\d+|sq_heap_(up|down|less)_|sqx_f64_|sq_t_\w+_(eq|hash)$", word(l))]
        tags = "".join(f"typedef struct {t} {t};\n" for t in re.findall(r"^struct (\w+) \{", text[len(before):], re.M))
        again = "".join((l if "(" in l else "extern " + l) + "\n" for l in here)
        c.write_text(text + "\n" + tags + again + asserts, errors="surrogateescape")
        p = run("cc", "-std=gnu17", "-w", "-DSQ_DEBUG", "-fsyntax-only", c)
        shutil.rmtree(folder)
        return [f"{path.name}: {p.stderr[:1500]}"] if p.returncode else [], {word(l) for l in here}, asserts.count("\n")
    with cf.ThreadPoolExecutor(jobs) as pool:
        for wrong, names_, n in pool.map(one, range(len(sources))):
            bad += wrong
            seen |= names_
            count += n
    missing = sorted({word(l) for l in known} - seen)
    print(f"{'FAIL' if bad or missing else 'ok  '} layouts: {count} sizes and offsets in {len(sources)} programs, {len(seen)} of {len(known)} functions and variables of the runtime declared alike, {len(bad)} bad")
    if missing: print("    never met: " + " ".join(missing))
    print("\n".join("    " + b.replace("\n", "\n    ") for b in bad[:8]), end="\n" if bad else "")
    return not bad and not missing


def rows(jobs):
    """The rows above: the same as the C itself, the trap that is due, and a refusal where one is due."""
    bad = []
    with tempfile.TemporaryDirectory(dir=WORK / "tmp") as folder, cf.ThreadPoolExecutor(jobs) as pool:
        def one(i):
            name, body, why = ROWS[i]
            wrong, said = three_ways(f"row{i}", frame(ROWS_HEAD, f"static void row(void) {{\n{body}\n}}\n", "    row();\n"), folder)
            last = said.splitlines()[-1:] or [""]
            if not wrong and (why not in last[0] if why else "exit 0" != last[0]): wrong = [f"it should end with {why or 'nothing'}: {said[-300:]}"]
            return [f"{name}: {w}" for w in wrong]

        def refused(i):
            name, body = REFUSED[i]
            c = pathlib.Path(folder) / f"no{i}.c"
            c.write_text(frame(ROWS_HEAD, f"static void row(void) {{\n{body}\n}}\n", "    row();\n"))
            p = [run(TOOL, step, c, "/dev/null") for step in ("k", "ir")]
            # An open list of arguments is known to the tree, for the printer; no machine code is made of it.
            return [] if p[1].returncode in (8, 9) and (p[0].returncode == 9 or "open" in name) else [f"not refused: {name}: {p[0].stdout}{p[0].stderr}{p[1].stderr}"]
        for r in [*pool.map(one, range(len(ROWS))), *pool.map(refused, range(len(REFUSED)))]: bad += r
    print(f"{'FAIL' if bad else 'ok  '} rows: {len(ROWS)} programs in C of the kind that codegen writes, {len(REFUSED)} that must be refused, {len(bad)} bad")
    print("\n".join("    " + b.replace("\n", "\n    ") for b in bad[:8]), end="\n" if bad else "")
    return not bad

class Mixed:
    """A random program in that C: structs of every shape, in registers and in memory, moved in every way there is.

    It prints a number made of every field after each step. Nothing in it is undefined, and nothing depends on an order
    that C leaves open."""
    INTS = {"bool": 1, "int8_t": 8, "int16_t": 16, "int32_t": 32, "int64_t": 64, "uint8_t": 8, "uint16_t": 16, "uint32_t": 32, "uint64_t": 64}

    def __init__(self, seed):
        self.r = random.Random(seed)
        self.types, self.leaves, self.heads, self.bodies, self.n = [], {}, [], [], 0
        for i in range(self.r.randint(3, 7)): self.struct(i)
        self.names = [t for t, _ in self.types]

    def scalar(self): return self.r.choice([*self.INTS, "double", "int32_t", "int64_t", "uint8_t"])

    def struct(self, i):
        name, leaves = f"T{i}", []
        def field(at):
            old = [t for t, _ in self.types]
            if old and self.r.random() < 0.35:
                t = self.r.choice(old)
                if len(self.leaves[t]) < 9:
                    leaves.extend((f"{at}.{p}", u) for p, u in self.leaves[t])
                    return t
            t = self.scalar()
            leaves.append((at, t))
            return t
        if self.r.random() < 0.35:
            # Only the first variant is ever looked at, so the others are there for the layout.
            both = f"struct {{ {field('u.v0.p0')} p0; {field('u.v0.p1')} p1; }} v0;"
            keep = list(leaves)
            both += f" struct {{ {field('u.v1.p0')} p0; }} v1;"
            leaves[:] = [("tag", "int32_t"), *keep]
            text = f"typedef struct {{ int32_t tag; union {{ {both} }} u; }} {name};"
        else:
            text = f"typedef struct {{ {' '.join(f'{field(f_)} {f_};' for f_ in (f'f{k}' for k in range(self.r.randint(1, 5))))} }} {name};"
        self.types.append((name, text))
        self.leaves[name] = leaves

    def number(self, t, vars_, deep=0):
        """An expression of type `t`."""
        r = self.r
        if t == "double":
            k = r.random()
            if deep > 2 or k < 0.3: return r.choice(["(0x0.0p0)", "(0x1.8p1)", "(-(0x1.0p-1))", "(0x1.0p60)"])
            if k < 0.6:
                x = self.read("double", vars_)
                if x: return x
            if k < 0.8: return f"((double)({self.number(r.choice(['int32_t', 'uint8_t', 'int64_t', 'uint64_t']), vars_, deep + 1)}))"
            return f"({self.number(t, vars_, deep + 1)} {r.choice('+-*')} {self.number(t, vars_, deep + 1)})"
        if t == "bool":
            u = r.choice(["int32_t", "uint8_t", "int64_t", "uint64_t", "double", "int8_t"])
            k = r.random()
            if deep < 3 and k < 0.2: return f"({self.number('bool', vars_, deep + 1)} {r.choice(['&&', '||', '=='])} {self.number('bool', vars_, deep + 1)})"
            if deep < 3 and k < 0.3: return f"(!{self.number('bool', vars_, deep + 1)})"
            if deep < 3: return f"({self.number(u, vars_, deep + 1)} {r.choice(['<', '<=', '==', '!=', '>', '>='])} {self.number(u, vars_, deep + 1)})"
            return r.choice(["true", "false"])
        bits = self.INTS[t]
        sign = not t.startswith("u")
        k = r.random()
        if deep > 2 or k < 0.2:
            v = r.choice([0, 1, 2, 7, (1 << (bits - 1)) - 1, r.getrandbits(bits - 1), -1 if sign else (1 << bits) - 1, -(1 << (bits - 1)) if sign and bits < 64 else 3])
            return f"(({t}){v}{'LL' if v < 0 else '' if sign else 'ULL'})"
        if k < 0.55:
            x = self.read(t, vars_)
            if x: return x
        if k < 0.75:
            u = r.choice([x for x in self.INTS])
            return f"({t})({self.number(u, vars_, deep + 1)})"
        if k < 0.8: return f"({self.number('bool', vars_, deep + 1)} ? {self.number(t, vars_, deep + 1)} : {self.number(t, vars_, deep + 1)})"
        if k < 0.85: return f"({t})(~{self.number(t, vars_, deep + 1)})"
        if k < 0.9:
            # Never by zero, and never the smallest number by -1.
            return f"({t})({self.number(t, vars_, deep + 1)} {r.choice('/%')} (({t}){r.randint(1, 100)}))"
        if k < 0.95:
            wide = "uint64_t" if bits == 64 else "uint32_t"
            return f"({t})({self.number(wide, vars_, deep + 1)} {r.choice(['<<', '>>'])} {r.randint(0, bits - 1)})"
        # Unsigned and wide enough, so that nothing overflows as C sees it.
        wide = "uint64_t" if bits == 64 else "uint32_t"
        return f"({t})(({wide})({self.number(t, vars_, deep + 1)}) {r.choice('+-*&|^')} ({wide})({self.number(t, vars_, deep + 1)}))"

    def read(self, t, vars_):
        all_ = [f"{v}.{p}" for v, vt in vars_ for p, u in self.leaves.get(vt, []) if u == t] + [v for v, vt in vars_ if vt == t]
        return self.r.choice(all_) if all_ else ""

    def built(self, t, vars_):
        """`(T){ ... }` with some of its fields."""
        parts = [(p, u) for p, u in self.leaves[t] if self.r.random() < 0.8]
        return f"(({t}){{ {', '.join(f'.{p} = {self.number(u, vars_, 2)}' for p, u in parts)} }})" if parts else f"(({t}){{0}})"

    def whole(self, t, vars_, calls=True):
        r = self.r
        same = [v for v, vt in vars_ if vt == t]
        inner = [f"{v}.{p}" for v, vt in vars_ for p, u in self.parts(vt) if u == t]
        k = r.random()
        if same and k < 0.3: return r.choice(same)
        if inner and k < 0.4: return r.choice(inner)
        if calls and self.funcs and k < 0.75:
            fs = [f for f in self.funcs if f[1] == t]
            if fs: return self.called(r.choice(fs), vars_)
        return self.built(t, vars_)

    def parts(self, t):
        """The structs that lie directly or further down in a struct."""
        out = []
        text = dict(self.types).get(t, "")
        for u, f in re.findall(r"\b(T\d+) (f\d+);", text): out += [(f, u), *((f"{f}.{p}", w) for p, w in self.parts(u))]
        for u, f in re.findall(r"v0;|(T\d+) (p\d)(?=;.*\} v0;)", text):
            if u: out += [(f"u.v0.{f}", u), *((f"u.v0.{f}.{p}", w) for p, w in self.parts(u))]
        return out

    def called(self, f, vars_):
        name, _, ps = f
        return f"{name}({', '.join(self.whole(p, vars_, False) if p in self.leaves else self.number(p, vars_, 1) for p in ps)})"

    def known(self, vars_):
        """A condition, often one that is always the same."""
        return self.r.choice(["true", "false", "(((int64_t)4) == ((int64_t)2))", "(true && false)", "(!false)", self.number("bool", vars_, 2), self.number("bool", vars_, 2)])

    def leap(self, vars_, deep):
        """Ways that part, end and meet again, some of which nobody takes."""
        r = self.r
        self.n += 1
        n = self.n
        step = lambda more=(): self.step([*vars_, *more], deep + 1)
        k = r.random()
        if k < 0.25: return f"if ({self.known(vars_)}) {{ {step()} }} else {{ {step()} {step()} }}"
        if k < 0.6:
            # As `defer`, `?` and early exits come out: the last one may be certain.
            jumps = " ".join(f"if ({self.known(vars_)}) {{ {step()} goto t{n}; }}" for _ in range(r.randint(1, 3)))
            sure = f"if (true) {{ {step()} goto t{n}; }} __builtin_unreachable();" if r.random() < 0.4 else step()
            return f"{{ {jumps} {sure} t{n}:; {step()} }}"
        if k < 0.65:
            # As a match over variants comes out.
            many = r.randint(2, 5)
            to = [r.randrange(3) for _ in range(many)]
            cases = " ".join("".join(f"case {i}: " for i in range(many) if to[i] == j) + f"goto t{n}_{j};" for j in range(3) if j in to)
            arms = " ".join(f"{{ t{n}_{j}:; {step()} goto t{n}; }}" for j in range(3) if j in to or j == 0)
            return f"{{ switch ({r.choice(['((int64_t)1)', self.number('int64_t', vars_, 2)])}) {{ {cases} default: goto t{n}_0; }} {arms} __builtin_unreachable(); t{n}:; {step()} }}"
        if k < 0.7:
            arms = " ".join(f"case {i}: {{ {step()} }} break;" for i in range(r.randint(1, 4)))
            return f"switch ({r.choice(['((int64_t)1)', self.number('int64_t', vars_, 2)])}) {{ {arms} }}"
        i = (f"j{n}", "int64_t")
        out = f"if ({self.known(vars_)}) {{ {r.choice(['break', 'continue'])}; }}"
        last = r.choice(["", "break;", f"if (true) {{ break; }}", out])
        return f"{{ int64_t j{n} = ((int64_t)0); for (;;) {{ j{n} = (int64_t)((uint64_t)j{n} + (uint64_t)((int64_t)1)); if (j{n} > ((int64_t){r.randint(1, 3)})) {{ break; }} {step([i])} {out} {step([i])} {last} }} }}"

    def step(self, vars_, deep=0):
        r = self.r
        if deep < 3 and r.random() < 0.2: return self.leap(vars_, deep)
        structs = [(v, t) for v, t in vars_ if t in self.leaves and not v.startswith("(")]
        k = r.random()
        v, t = r.choice(structs)
        if k < 0.3: return f"{v} = {self.whole(t, vars_)};"
        if k < 0.55:
            p, u = r.choice(self.leaves[t])
            return f"{v}.{p} = {self.number(u, vars_)};"
        if k < 0.62:
            ps = self.parts(t)
            if ps:
                p, u = r.choice(ps)
                return f"{v}.{p} = {self.whole(u, vars_)};"
        if k < 0.67: return f"memset(&{v}, 0, sizeof {v});"
        if k < 0.75 and self.changers.get(t): return f"{r.choice(self.changers[t])}(&{v}, {self.number('int64_t', vars_, 1)});"
        if k < 0.8:
            self.n += 1
            p, u = r.choice(self.leaves[t])
            return f"{{ {t} *q{self.n} = (&{v}); (*q{self.n}).{p} = {self.number(u, vars_, 1)}; }}"
        if deep < 2 and k < 0.9: return f"if ({self.number('bool', vars_)}) {{ {self.step(vars_, deep + 1)} }} else {{ {self.step(vars_, deep + 1)} }}"
        if deep < 2 and k < 0.95:
            self.n += 1
            i = f"i{self.n}"
            inside = [*vars_, (i, "int64_t")]
            stop = f"if ({self.number('bool', inside, 1)}) {{ {r.choice(['break', 'continue'])}; }} " if r.random() < 0.5 else ""
            return f"for (int64_t {i} = 0; {i} < ((int64_t){r.randint(1, 4)}); {i}++) {{ {self.step(inside, deep + 1)} {stop}{self.step(inside, deep + 1)} }}"
        if deep < 2:
            self.n += 1
            u = r.choice(self.names)
            w = f"w{self.n}"
            return f"{{ {u} {w} = {self.whole(u, vars_)}; {self.step([*vars_, (w, u)], deep + 1)} {self.step([*vars_, (w, u)], deep + 1)} {v}.{self.leaves[t][0][0]} = {self.number(self.leaves[t][0][1], [(w, u)], 1)}; }}"
        return f"say({self.number('int64_t', vars_)});"

    def program(self):
        self.funcs, self.changers, protos, bodies = [], {}, [], []
        for t in self.names:
            text = "uint64_t h = ((uint64_t)17ULL); "
            for p, u in self.leaves[t]:
                x = f"sqx_f64_to_bits(x.{p})" if u == "double" else f"(uint64_t)x.{p}"
                text += f"h = (h * ((uint64_t)1099511628211ULL)) ^ {x}; "
            protos.append(f"static SQ_BY_VALUE uint64_t hash_{t}({t});")
            bodies.append(f"static SQ_BY_VALUE uint64_t hash_{t}({t} x) {{ {text}return h; }}")
        for i in range(self.r.randint(3, 8)):
            t = self.r.choice(self.names)
            ps = [self.r.choice([*self.names, *self.names, self.scalar()]) for _ in range(self.r.randint(1, 5))]
            vars_ = [(f"a{k}", p) for k, p in enumerate(ps)] + [("x", t)]
            steps = " ".join(self.step(vars_) for _ in range(self.r.randint(1, 4)))
            protos.append(f"static SQ_BY_VALUE {t} f{i}({', '.join(ps)});")
            bodies.append(f"static SQ_BY_VALUE {t} f{i}({', '.join(f'{p} a{k}' for k, p in enumerate(ps))}) {{ {t} x = {self.whole(t, vars_[:-1])}; {steps} return {self.whole(t, vars_)}; }}")
            self.funcs.append((f"f{i}", t, ps))
        for i, t in enumerate(self.names):
            vars_ = [("(*x)", t), ("n", "int64_t")]
            p, u = self.r.choice(self.leaves[t])
            protos.append(f"static void c{i}({t} *, int64_t);")
            bodies.append(f"static void c{i}({t} *x, int64_t n) {{ (*x).{p} = {self.number(u, vars_)}; (*x) = {self.whole(t, vars_)}; }}")
            self.changers[t] = [f"c{i}"]
        vars_ = [(f"v{k}", t) for k, t in enumerate(self.names)] + [("n", "int64_t"), ("d", "double"), ("b", "uint8_t")]
        main = "".join(f"{t} v{k} = {self.built(t, [])};\n" for k, t in enumerate(self.names)) + "int64_t n = ((int64_t)3); double d = (0x1.4p2); uint8_t b = ((uint8_t)200ULL);\n"
        # A union is one variant at a time: the others are only written over.
        for _ in range(self.r.randint(10, 25)):
            main += self.step(vars_) + "\n" + "".join(f"say_u(hash_{t}(v{k})); " for k, t in enumerate(self.names)) + "\n"
        head = "\n// types\n" + "".join(t + "\n" for _, t in self.types) + "// constants and descriptions\n// functions\nstatic void say(int64_t);\nstatic void say_u(uint64_t);\n" + "\n".join(protos)
        say = "".join(f"static void {n}({t} x) {{ SqLine t1; t1.len = 0; t1.locked = false; sqx_line_{k}(&t1, x); sqx_line_end(&t1); }}\n" for n, t, k in (("say", "int64_t", "i64"), ("say_u", "uint64_t", "u64")))
        return frame(head + "\n// bodies\n", say + "\n".join(bodies) + f"\nstatic void row(void) {{\n{main}}}\n", "    row();\n")


def mixed(jobs, count, first):
    """Random programs of the class above, the same after each way."""
    with tempfile.TemporaryDirectory(dir=WORK / "tmp") as folder, cf.ThreadPoolExecutor(jobs) as pool:
        def one(seed):
            text = Mixed(seed).program()
            wrong, said = three_ways(f"mixed{seed}", text, folder)
            if wrong: (WORK / f"mixed{seed}.c").write_text(text)
            for f in pathlib.Path(folder).glob(f"mixed{seed}[-.]*"):
                shutil.rmtree(f) if f.is_dir() else f.unlink()
            return wrong, said.count("\n"), "exit 0" in said
        done = list(pool.map(one, range(first, first + count)))
    bad = [w for d in done for w in d[0]]
    odd = sum(not d[2] for d in done if not d[0])
    print(f"{'FAIL' if bad or odd else 'ok  '} mixed: {count} random programs in that C, {sum(d[1] for d in done)} lines of numbers, {len(bad)} bad, {odd} that stop by themselves")
    print("\n".join("    " + b.replace("\n", "\n    ") for b in bad[:6]), end="\n" if bad else "")
    return not bad and not odd


def summary(start):
    """How many functions went through, and why others did not."""
    seen, functions, why, failed = {}, 0, {}, 0
    for line in open(LOG).read().splitlines()[start:]:
        x = json.loads(line)
        if "cc" in x:
            failed += 1
            continue
        functions += x["functions"]
        seen[x["program"]] = True
        for r in x["refused"]:
            text = re.sub(r"\d+", "N", r.split(": ", 1)[1].split(" >>> ")[0].split(":")[0])
            why[text] = why.get(text, 0) + 1
    print(f"{functions} functions in {len(open(LOG).read().splitlines()) - start} runs of the reader, {sum(why.values())} refused, {failed} programs that the C compiler did not take")
    for text, n in sorted(why.items(), key=lambda x: -x[1]):
        print(f"    {n} × {text}")
    return not why and not failed


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--squidc":
        return stand_in(sys.argv[2:])
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("parts", nargs="*", default=[])
    parser.add_argument("-j", "--jobs", type=int, default=6)
    parser.add_argument("--count", default="200")
    parser.add_argument("--seed", default="1")
    parser.add_argument("--no-build", action="store_true", help="the tool is there already")
    o = parser.parse_args()
    if not o.no_build:
        build_tool()
        shim = WORK / "squidc"
        shim.write_text(f'#!/bin/sh\nexec "{sys.executable}" "{pathlib.Path(__file__).resolve()}" --squidc "$@"\n')
        shim.chmod(0o755)
    LOG.touch()
    start = len(LOG.read_text().splitlines())
    (WORK / "tmp").mkdir(parents=True, exist_ok=True)
    # The runtime in an old one may have changed since. Once, before several write it.
    (WORK / "empty.c").unlink(missing_ok=True)
    frame("", "", "")
    own = {"rows": lambda: rows(o.jobs), "layouts": lambda: layouts(o.jobs), "mixed": lambda: mixed(o.jobs, int(o.count), int(o.seed))}
    good = [own[name]() if name in own else suite(name, o.jobs, [o.count, o.seed]) for name in (o.parts or ["layouts", "rows", "mixed", "run", "std", "docs", "fuzz", "flow"])]
    good.append(summary(start))
    sys.exit(not all(good))


main()
