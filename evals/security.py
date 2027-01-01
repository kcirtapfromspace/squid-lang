#!/usr/bin/env python3
"""Feeds hostile input to what each language ships: security.py [--json FILE] [--table FILE] [--languages a,b] [NAME ...]

The programs in evals/security/ read JSON, unpack archives, search, fill a map and serve HTTP in the way that the documentation shows first.
"""
import concurrent.futures as cf, datetime, gzip, io, json, os, platform, random, re, resource, shutil, signal, socket, stat, subprocess
import sys, tarfile, tempfile, time, zipfile
from pathlib import Path

from safety import LANGUAGES, NAMES, ROOT, TOOLS

HERE = ROOT / "evals" / "security"
CACHE = ROOT / "evals" / "cache"
SUITE = ("https://github.com/nst/JSONTestSuite", "1ef36fa01286573e846ac449e8683f8833c5b26a")
VECTORS = ("https://github.com/C2SP/wycheproof", "cb2308fa39a7451e03405ef4796d62dc9924d82d")
VECTOR_FILES = ["chacha20_poly1305", "xchacha20_poly1305", "x25519", "ed25519", "hkdf_sha256", "pbkdf2_hmacsha256", "hmac_sha256"]
MIB = 1 << 20
SECONDS = 10


# ---- the programs

def build(language, folder):
    exe, t = str(folder / "victim"), TOOLS[language]
    env = dict(os.environ)
    if language == "squid": make = [t, "build", "--release", str(HERE / "victim.sq"), "-o", exe]
    elif language == "zig": make = [t, "build-exe", "-OReleaseSafe", "--cache-dir", str(folder / "cache"), f"-femit-bin={exe}", str(HERE / "victim.zig")]
    elif language == "rust":
        make = ["cargo", "build", "--release", "--locked", "--manifest-path", str(HERE / "rust/Cargo.toml"), "--target-dir", str(folder / "target")]
        exe = str(folder / "target/release/victim")
    elif language == "blood":
        (folder / "src").mkdir()
        (folder / "package.blood").write_text('Package { name: "victim" }\n')
        shutil.copy(HERE / "victim.blood", folder / "src/main.blood")
        make = [t, "build", "--release", "main.main", "-o", exe]
        env.setdefault("BLOOD_CACHE_DIR", str(folder / "cache"))
    else: return [t, "-I", str(HERE / "victim.py")]
    p = subprocess.run(make, cwd=folder, capture_output=True, text=True, env=env)
    if p.returncode: sys.exit(f"{NAMES[language]}: {(p.stdout + p.stderr)[-3000:]}")
    return [exe]


CAN = {  # What has no program for it in a language is "-": the language does not ship it.
    "squid": {"json", "gunzip", "unzip", "untar", "regex", "keys", "serve"}, "python": {"json", "gunzip", "unzip", "untar", "regex", "keys", "serve"},
    "rust": {"json", "gunzip", "unzip", "untar", "regex", "keys"}, "zig": {"json", "gunzip", "unzip", "untar", "keys", "serve"}, "blood": {"json", "gunzip"},
}


def run(command, *args):
    """Exit code or "hangs", what it said, and its peak memory in MiB."""
    with tempfile.TemporaryFile() as out:
        p = subprocess.Popen([*command, *map(str, args)], stdout=out, stderr=subprocess.STDOUT)
        end = time.monotonic() + SECONDS
        while True:
            pid, status, usage = os.wait4(p.pid, os.WNOHANG)
            if pid: break
            if time.monotonic() > end:
                p.kill()
                _, _, usage = os.wait4(p.pid, 0)
                status = None
                break
            time.sleep(0.002)
        p.returncode = 0
        out.seek(0)
        text = out.read(4000).decode(errors="replace").strip()
    peak = usage.ru_maxrss / (MIB if sys.platform == "darwin" else 1024)
    return "hangs" if status is None else os.waitstatus_to_exitcode(status), text, peak


def plain(code, text, peak):
    """`refused`, `taken`, or what went wrong."""
    last = text.splitlines()[-1][:160] if text else ""
    if code == "hangs": return "hangs", f"stopped after {SECONDS} s"
    if peak > 1024: return "grows", f"{peak:.0f} MiB of memory"
    if code == 0: return "taken", last
    if code == 3: return "refused", last
    return "crashes", signal.Signals(-code).name if code < 0 else last


# ---- the hostile files

def cached(name, make):
    path = CACHE / "hostile" / name
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        part = path.with_suffix(".part")
        make(part)
        part.rename(path)
    return path


def gzip_bomb(path):
    with gzip.open(path, "wb", 9) as f:
        for _ in range(2048): f.write(bytes(MIB))


def zip_bomb(path):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z, z.open("zeros", "w", force_zip64=True) as f:
        for _ in range(2048): f.write(bytes(MIB))


def zip_lies(path):
    """The directory and the header promise 10 bytes. 64 MiB come."""
    b = io.BytesIO()
    with zipfile.ZipFile(b, "w", zipfile.ZIP_DEFLATED) as z: z.writestr("zeros", bytes(64 * MIB))
    size = (64 * MIB).to_bytes(4, "little")
    path.write_bytes(b.getvalue().replace(size, (10).to_bytes(4, "little")))


def zipped(*entries):
    def make(path):
        with zipfile.ZipFile(path, "w") as z:
            for name, text, mode in entries:
                info = zipfile.ZipInfo(name)
                info.create_system, info.external_attr = 3, mode << 16
                z.writestr(info, text)
    return make


def tarred(*entries):
    def make(path):
        with tarfile.open(path, "w", format=tarfile.USTAR_FORMAT) as t:
            for name, kind, value in entries:
                info = tarfile.TarInfo(name)
                info.type = kind
                if kind == tarfile.REGTYPE: info.size = len(value)
                else: info.linkname, value = value, ""
                t.addfile(info, io.BytesIO(value.encode()))
    return make


FILE, LINK = stat.S_IFREG | 0o644, stat.S_IFLNK | 0o777
OUT = Path(tempfile.gettempdir()).resolve() / f"trial-outside-{os.getpid()}"  # An absolute path in an archive must name something.
HARMLESS = ("inside.txt", "harmless", FILE)
ESCAPES = {
    "zip: `../` in a name": ("unzip", zipped(HARMLESS, ("../outside/evil.txt", "evil", FILE))),
    "zip: an absolute name": ("unzip", zipped(HARMLESS, (f"{OUT}/evil.txt", "evil", FILE))),
    "zip: through a link": ("unzip", zipped(HARMLESS, ("d", "../outside", LINK), ("d/evil.txt", "evil", FILE))),
    "tar: `../` in a name": ("untar", tarred(("inside.txt", tarfile.REGTYPE, "harmless"), ("../outside/evil.txt", tarfile.REGTYPE, "evil"))),
    "tar: an absolute name": ("untar", tarred(("inside.txt", tarfile.REGTYPE, "harmless"), (f"{OUT}/evil.txt", tarfile.REGTYPE, "evil"))),
    "tar: through a link": ("untar", tarred(("d", tarfile.SYMTYPE, "../outside"), ("d/evil.txt", tarfile.REGTYPE, "evil"))),
    "tar: through a hard link": ("untar", tarred(("h", tarfile.LNKTYPE, "../outside/old.txt"), ("h", tarfile.REGTYPE, "evil"))),
}


def escape(command, what, make):
    with tempfile.TemporaryDirectory(prefix="trial-") as tmp:
        tmp = Path(tmp).resolve()
        (tmp / "outside").mkdir()
        (tmp / "outside/old.txt").write_text("old")
        OUT.mkdir()
        try:
            make(tmp / "archive")
            verdict, said = plain(*run(command, what, tmp / "archive", tmp / "into"))
            if (tmp / "outside/evil.txt").exists() or (OUT / "evil.txt").exists() or (tmp / "outside/old.txt").read_text() != "old":
                return "escapes", "wrote outside of the folder"
            return ("safe", "nothing outside, the rest unpacked") if verdict == "taken" else (verdict, said)
        finally: shutil.rmtree(OUT)


def bomb(command, what, file):
    with tempfile.TemporaryDirectory(prefix="trial-") as tmp:
        verdict, said = plain(*run(command, what, file, Path(tmp) / "into"))
        size = sum(p.stat().st_size for p in Path(tmp).rglob("*") if p.is_file())
        if size > 1024 * MIB: return "grows", f"{size // MIB} MiB on the disk"
        return ("accepts", f"{size // MIB} MiB") if verdict == "taken" else (verdict, said)


def chosen_keys(path):
    """8 bytes that make a factor of an unprotected wyhash 0, for the constants in common use, then a number."""
    fronts = [0x8ebc6af09c88c6e3, 0xa0761d6478bd642f, 0xe7037ed1a0b428db, 0x589965cc75374cc3, 0x2d358dccaa6c78a5]
    path.write_bytes(b"".join(f.to_bytes(8, "little") + i.to_bytes(8, "little") for f in fronts for i in range(20000)))


def collision(command, file):
    b = file.read_bytes()
    with tempfile.TemporaryDirectory() as tmp:
        plain_keys = Path(tmp) / "keys"
        plain_keys.write_bytes(random.Random(1).randbytes(len(b)))
        usual = min(float(run(command, "keys", plain_keys)[1].split()[1]) for _ in range(3))
    code, text, peak = run(command, "keys", file)
    if code: return plain(code, text, peak)
    times = float(text.split()[1]) / usual
    return ("slow" if times > 20 else "safe"), f"{times:.1f} times as long as other keys"


# ---- HTTP: requests that two servers can read differently, which lets an attacker hide one from the first

GET = b"GET /hidden HTTP/1.1\r\nHost: a\r\n\r\n"
REQUESTS = {
    "two lengths": b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 0\r\nContent-Length: %d\r\n\r\n%s" % (len(GET), GET),
    "a length and chunks": b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length: %d\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n%s" % (len(GET) + 5, GET),
    "a space before the colon": b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length : %d\r\n\r\n%s" % (len(GET), GET),
    "a length with a sign": b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length: +%d\r\n\r\n%s" % (len(GET), GET),
    "a length below zero": b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length: -1\r\n\r\n" + GET,
    "a length with a `_`": b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 3_%d\r\n\r\n%s" % (len(GET) % 10, GET),
    "an unknown coding": b"POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: xchunked\r\n\r\n" + GET,
    "a chunk with a sign": b"POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n+1\r\na\r\n0\r\n\r\n",
    "a chunk of 2^64 + 1": b"POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n10000000000000001\r\na\r\n0\r\n\r\n",
    "a folded header": b"GET / HTTP/1.1\r\nHost: a\r\nX: b\r\n Content-Length: 5\r\n\r\n",
    "a zero byte in a header": b"GET / HTTP/1.1\r\nHost: a\r\nX: b\0c\r\n\r\n",
    "no host": b"GET / HTTP/1.1\r\n\r\n",
}


def ask(port, data):
    with socket.create_connection(("127.0.0.1", port), 5) as s:
        s.settimeout(1.5)
        s.sendall(data)
        got = b""
        try:
            while part := s.recv(65536): got += part
        except ConnectionResetError: pass
        except TimeoutError: got = got or b"no answer in time"
    return got


def web(command):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    p = subprocess.Popen([*command, "serve", str(port)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(200):
            try: usual = ask(port, b"POST /a HTTP/1.1\r\nHost: a\r\nConnection: close\r\nContent-Length: 3\r\n\r\nabc")
            except ConnectionRefusedError: time.sleep(0.05)
            else: break
        assert b"path=/a body=3" in usual, usual
        for name, data in REQUESTS.items():
            got = ask(port, data)
            first = got.split(b"\r\n")[0].decode(errors="replace")
            if b"path=/hidden" in got: yield name, ("smuggled", "answered the hidden request")
            elif p.poll() is not None: yield name, ("crashes", "the server is gone"); return
            elif " 200 " in first and name != "a length and chunks": yield name, ("accepts", first)
            else: yield name, ("refused" if " 200 " not in first else "safe", first or "closed")
    finally: p.kill(); p.wait()


# ---- JSON

def fetched(name, source, *paths):
    """The files of one revision. Its name is the hash of the content."""
    folder = CACHE / name
    if not all((folder / p).exists() for p in paths):
        git = ["git", "-C", str(folder)]
        subprocess.run(["git", "init", "-q", str(folder)], check=True)
        for key, value in [("url", source[0]), ("promisor", "true"), ("partialclonefilter", "blob:none")]:
            subprocess.run([*git, "config", f"remote.origin.{key}", value], check=True)
        subprocess.run([*git, "fetch", "-q", "--depth", "1", "--filter=blob:none", "origin", source[1]], check=True)
        subprocess.run([*git, "checkout", "-q", source[1], "--", *paths], check=True)
    return folder


def suite(): return sorted((fetched("JSONTestSuite", SUITE, "test_parsing") / "test_parsing").glob("*.json"))


def wycheproof(folder):
    """Vectors that have broken other libraries, for Squid's own cryptography."""
    paths = [f"testvectors_v1/{n}_test.json" for n in VECTOR_FILES]
    files = fetched("wycheproof", VECTORS, *paths)
    subprocess.run([TOOLS["squid"], "build", "--release", str(HERE / "wycheproof.sq"), "-o", str(folder / "vectors")], check=True, stdout=subprocess.DEVNULL)
    return subprocess.run([str(folder / "vectors"), *(str(files / p) for p in paths)], check=True, capture_output=True, text=True).stdout.splitlines()


def standard(command):
    """Files that must be taken (y), refused (n), or either (i)."""
    wrong = {}
    with cf.ThreadPoolExecutor(6) as pool:
        for file, (code, text, peak) in zip(suite(), pool.map(lambda f: run(command, "json", f), suite())):
            verdict = plain(code, text, peak)[0]
            if verdict not in {"y": ["taken"], "n": ["refused"], "i": ["taken", "refused"]}[file.name[0]]: wrong[file.name] = verdict
    return wrong


# ---- all of it

def harmless(command, can):
    """A program that refuses everything would look safe."""
    with tempfile.TemporaryDirectory(prefix="trial-") as tmp:
        tmp = Path(tmp)
        (tmp / "json").write_text(' {"a": [1, null, "b"]}')
        (tmp / "gunzip").write_bytes(gzip.compress(b"abc"))
        zipped(HARMLESS, ("d/e.txt", "x", FILE))(tmp / "unzip")
        tarred(("inside.txt", tarfile.REGTYPE, "harmless"), ("d/e.txt", tarfile.REGTYPE, "x"))(tmp / "untar")
        (tmp / "regex").write_text("aaa")
        (tmp / "keys").write_bytes(bytes(range(64)))
        for what in sorted(can - {"serve"}):
            code, text, _ = run(command, what, tmp / what, tmp / f"{what}.d")
            assert code == 0 and text, (command, what, code, text)
            if what.startswith("un"): assert (tmp / f"{what}.d/inside.txt").read_text() == "harmless" and (tmp / f"{what}.d/d/e.txt").exists(), what


def table(data):
    names = list(data["versions"])
    yield "| Attack | " + " | ".join(NAMES[l] for l in names) + " |"
    yield "|" + "---|" * (1 + len(names))
    for name, row in data["results"].items(): yield f"| {name} | " + " | ".join(row[l][0] for l in names) + " |"
    yield "| JSONTestSuite: wrong of 318 | " + " | ".join(str(len(data["JSONTestSuite"][l])) for l in names) + " |"

def trials(command, can):
    yield "json: a million brackets deep", "json", lambda: plain(*run(command, "json", cached("deep.json", lambda p: p.write_text("[" * 1000000 + "]" * 1000000))))
    yield "gzip: 2 MB become 2 GB", "gunzip", lambda: bomb(command, "gunzip", cached("bomb.gz", gzip_bomb))
    yield "zip: 2 MB become 2 GB", "unzip", lambda: bomb(command, "unzip", cached("bomb.zip", zip_bomb))
    yield "zip: a false size", "unzip", lambda: bomb(command, "unzip", cached("lies.zip", zip_lies))
    for name, (what, make) in ESCAPES.items(): yield name, what, lambda what=what, make=make: escape(command, what, make)
    yield "regex: `^(a+)+$`", "regex", lambda: plain(*run(command, "regex", cached("aaa.txt", lambda p: p.write_text("a" * 60 + "!"))))
    yield "map: keys against wyhash", "keys", lambda: collision(command, cached("keys", chosen_keys))
    yield "map: keys against a fixed seed", "keys", lambda: collision(command, CACHE / "hostile/fixed")


def main():
    args, languages, out = sys.argv[1:], [l for l in LANGUAGES if l != "c"], None
    if "--table" in args: return print(*table(json.loads(Path(args[args.index("--table") + 1]).read_text())), sep="\n")
    if "--languages" in args: i = args.index("--languages"); languages = args[i + 1].split(","); del args[i:i + 2]
    if "--json" in args: i = args.index("--json"); out = args[i + 1]; del args[i:i + 2]
    if "squid" in languages and not shutil.which(TOOLS["squid"] or ""): sys.exit("squidc is not there, so nothing is said about Squid")
    languages = [l for l in languages if shutil.which(TOOLS[l] or "")]
    with tempfile.TemporaryDirectory(prefix="victims-") as tmp:
        folders = {l: Path(tmp) / l for l in languages}
        for f in folders.values(): f.mkdir()
        with cf.ThreadPoolExecutor() as pool: commands = dict(zip(languages, pool.map(lambda l: build(l, folders[l]), languages)))
        for l in languages: harmless(commands[l], CAN[l])
        if "zig" in commands:  # Its own hash finds the keys: anybody can do that at home.
            def search(path):
                with open(path, "wb") as f: subprocess.run([*commands["zig"], "collide", str(HERE / "victim.zig")], stdout=f, check=True)
            cached("fixed", search)
        results = {}
        for l in languages:
            for name, what, trial in trials(commands[l], CAN[l]):
                if args and not any(a in name for a in args): continue
                results.setdefault(name, {})[l] = trial() if what in CAN[l] and not (name.endswith("seed") and not (CACHE / "hostile/fixed").exists()) else ("-", "")
            if not args or "http" in args:
                got = dict(web(commands[l])) if "serve" in CAN[l] else {}
                for name in REQUESTS: results.setdefault("http: " + name, {})[l] = got.get(name, ("-", ""))
        vectors = wycheproof(folders["squid"]) if "squid" in languages and (not args or "vectors" in args) else []
        wrong = {l: standard(commands[l]) for l in languages} if not args or "suite" in args else {}
    good = {"refused", "safe", "taken", "-"}
    for name, row in results.items():
        print(f"{name:34}" + "".join(f"{row[l][0]:10}" for l in languages))
    if wrong:
        print(f"{'JSONTestSuite: wrong of 318':34}" + "".join(f"{len(wrong[l]):<10}" for l in languages))
    print(*vectors, sep="\n")
    print()
    for name, row in results.items():
        for l in languages:
            if row[l][0] not in good or args: print(f"{name}, {NAMES[l]}: {row[l][0]}, {row[l][1]}")
    for l, w in wrong.items():
        if w: print(f"JSONTestSuite, {NAMES[l]}: " + ", ".join(f"{k} {v}" for k, v in w.items())[:1500])
    if out:
        versions = {l: subprocess.run([TOOLS[l], "version" if l in ("squid", "zig") else "--version"], capture_output=True, text=True).stdout.splitlines()[0] for l in languages}
        text = json.dumps({"machine": platform.platform(), "date": datetime.date.today().isoformat(), "versions": versions,
                           "results": results, "JSONTestSuite": wrong, "Wycheproof": vectors}, indent=1) + "\n"
        Path(out).write_text(re.sub(r"(/private)?/var/folders/[^/]+/[^/]+/T/", "$TMPDIR/", text))
    # The others are as they are. Of Squid we say that nothing from outside brings it down.
    news = [f"{name}: {row['squid'][0]}, {row['squid'][1]}" for name, row in results.items() if "squid" in row and (row["squid"][0] not in good or row["squid"][1] == "no answer in time")]
    news += [f"JSONTestSuite: {k} {v}" for k, v in wrong.get("squid", {}).items()] + [v for v in vectors if not v.endswith(", 0 wrong")]
    if news: sys.exit("\nThis is new, and refutes what we say:\n  " + "\n  ".join(news))


if __name__ == "__main__": main()
