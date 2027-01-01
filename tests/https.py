"""The server with a certificate: what http_stress.py and ws.py ask of it without one, and what TLS adds."""
import contextlib
import functools
import os
from pathlib import Path
import select
import signal
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import warnings
import http_stress
import ws

SQUIDC, SAN, STRETCH = http_stress.SQUIDC, http_stress.SAN, http_stress.STRETCH
ROOT = http_stress.ROOT
GET = http_stress.GET
QUICK = "--quick" in __import__("sys").argv
STREAMS = http_stress.STREAMS

SERVER = """
import "std/env"
import "std/fs"
import "std/http"
import "std/ws"

fn main() !io !net !env !fs !alloc -> Result(unit) {
    let read = |name: str| fs.read_text(env.args()[0] + "/" + name)
    let c = http.certificate(read("chain.pem")?, read("server.key")?)?
    let s = http.listen(http.Server { host: "127.0.0.1", port: 0, threads: 2, idle: 1.0, max_body: 20000000, certificate: .some(c) })?
    eprint(s.port())
    s.run(|req| {
        if req.path == "/big" { return http.text(200, "0123456789abcdef".repeat(500000)) }
        if req.path == "/echo" { return http.Reply { status: 200, body: req.body } }
        if req.path == "/ws" { return ws.accept(req, |socket| {
            while let .some(m) = socket.receive()? { if let .text(t) = m { socket.send(t)? } }
            .ok
        }) }
        if req.path == "/stream" { return http.stream(200, [], |out| {
            while out.write_text("0123456789abcdef".repeat(10000)).is_ok() {}
        }) }
        if req.path == "/replace" {
            let name = req.param("name") ?? ""
            let chain = read(name + ".pem") ?? ""
            let done = c.replace(chain, read(name + ".key") ?? "")
            return http.text(200, if let .err(e) = done { "${e}" } else { "replaced" })
        }
        http.text(200, "hello")
    })?
    .ok
}
"""

# No `!fs`: chain and key come as text. OpenSSL looks for files of its own.
HELD = """
import "std/http"
import "std/io"

fn main() !io !net !alloc -> Result(unit) {
    let pems = io.read_all().split("---next---\\n")
    let c = http.certificate(pems[0], pems[1])?
    let s = http.listen(http.Server { host: "127.0.0.1", port: 0, certificate: .some(c) })?
    eprint(s.port())
    s.run(|req| http.text(200, "hello"))?
    .ok
}
"""

REFUSED = """
import "std/env"
import "std/fs"
import "std/http"

fn main() !io !net !env !fs !alloc -> Result(unit) {
    let args = env.args()
    for i in 0..args.len() / 2 {
        match http.certificate(fs.read_text(args[i * 2])?, fs.read_text(args[i * 2 + 1])?) {
            .ok(_) => print("good")
            .err(e) => print(e)
        }
    }
    .ok
}
"""


class Socket(ssl.SSLSocket):
    """As a plain one: it can end its side and still read, and one thread can read while another one writes. OpenSSL does not
    allow the second, and Python crashes. So each looks for a moment and waits outside."""
    turn = threading.Lock()

    def shutdown(self, how):
        socket.socket.shutdown(self, how)

    def _turn(self, what, *args):
        while True:
            with Socket.turn:
                limit = self.gettimeout()
                self.settimeout(0)
                try:
                    return what(*args)
                except (ssl.SSLWantReadError, ssl.SSLWantWriteError) as e:
                    wants = [self], [self] if isinstance(e, ssl.SSLWantWriteError) else []
                finally:
                    if self.fileno() >= 0: self.settimeout(limit)
            if limit == 0: raise BlockingIOError
            if not any(select.select(*wants, [], limit)): raise socket.timeout("timed out")

    def read(self, *args):
        return self._turn(super().read, *args)

    def send(self, *args):
        return self._turn(super().send, *args)


def openssl(root, *args, **more):
    return subprocess.run(["openssl", *args], cwd=root, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, **more)


def certificates(root):
    """An authority, one below it, and two servers of that one. server.key fits chain.pem."""
    def make(name, by, *more, key=("ec", "-pkeyopt", "ec_paramgen_curve:P-256")):
        openssl(root, "req", "-x509", "-newkey", *key, "-nodes", "-keyout", f"{name}.key", "-out", f"{name}-only.pem", "-days", "2",
                "-subj", f"/CN={name}.test", *(("-CA", f"{by}-only.pem", "-CAkey", f"{by}.key") if by else ()), *more)

    authority = "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign"
    server = "-addext", "subjectAltName=DNS:server.test,IP:127.0.0.1", "-addext", "basicConstraints=CA:FALSE"
    make("root", None, *authority)
    make("middle", "root", *authority)
    make("server", "middle", *server)
    make("second", "middle", *server, key=("rsa:2048",))
    middle = (root / "middle-only.pem").read_text()
    (root / "chain.pem").write_text((root / "server-only.pem").read_text() + middle)
    (root / "second.pem").write_text((root / "second-only.pem").read_text() + middle)
    openssl(root, "ec", "-in", "server.key", "-aes256", "-passout", "pass:hidden-word", "-out", "locked.key")


def client(root, version=None, alpn=None, **more):
    c = ssl.create_default_context(cafile=root / "root-only.pem")
    c.sslsocket_class = Socket
    if version: c.minimum_version = c.maximum_version = version
    if alpn: c.set_alpn_protocols(alpn)
    return c


@contextlib.contextmanager
def running(binary, *args, code=0):
    with subprocess.Popen([binary, *map(str, args)], stderr=subprocess.PIPE, bufsize=0) as p:
        try:
            yield p, int(p.stderr.readline())
            p.terminate()
            said = p.communicate(timeout=15 * STRETCH)[1]
            assert p.returncode == code and not said, (p.returncode, said)
        finally:
            if p.poll() is None:
                p.kill()


def build(root, source, name, *flags):
    (root / f"{name}.sq").write_text(source)
    subprocess.run([SQUIDC, "build", *flags, root / f"{name}.sq", "-o", root / name], check=True, stdout=subprocess.DEVNULL)
    return root / name


def secured(source, root):
    """The same server with a certificate."""
    old = "port: 0,"
    assert source.count(old) == 1
    source = source.replace(old, old + " certificate: .some(certificate()),")
    if 'import "std/fs"' not in source: source = 'import "std/fs"\n' + source
    source = source.replace("fn main() ", "fn main() !fs !panic ") if "!panic" not in source else source.replace("fn main() ", "fn main() !fs ")
    return source + f"""
fn certificate() !fs !net !alloc !panic -> http.Certificate {{
    http.certificate(fs.read_text("{root}/chain.pem").unwrap(), fs.read_text("{root}/server.key").unwrap()).unwrap()
}}
"""


@contextlib.contextmanager
def over_tls(root):
    """Everything that connects in the other suites does it with TLS."""
    context = client(root)
    plain = socket.create_connection

    def connect(address, timeout=None, **more):
        return context.wrap_socket(plain(address, timeout=timeout, **more), server_hostname="server.test")

    socket.create_connection = connect
    try:
        yield
    finally:
        socket.create_connection = plain


def refused(root):
    """What is wrong with a certificate is said, and nothing of the key."""
    binary = build(root, REFUSED, "refused", *SAN)
    pem = (root / "chain.pem").read_text()
    (root / "empty.pem").write_text("")
    (root / "cut.pem").write_text(pem[:len(pem) - 200])
    (root / "wrong.pem").write_text(pem.replace("\nMII", "\nMIJ", 1))
    (root / "bad.key").write_text((root / "server.key").read_text().replace("\nM", "\nN", 1))
    cases = [("chain.pem", "server.key", "good"), ("second.pem", "second.key", "good"),
             ("chain.pem", "second.key", "the key does not belong to it"), ("chain.pem", "middle.key", "the key does not belong to it"),
             ("chain.pem", "empty.pem", "there is no key in it"),
             ("chain.pem", "bad.key", "there is no key in it"),
             ("empty.pem", "server.key", "there is no certificate in it"), ("server.key", "server.key", "there is no certificate in it"),
             ("wrong.pem", "server.key", "there is no certificate in it"), ("cut.pem", "server.key", "one of the chain cannot be read"),
             ("chain.pem", "locked.key", "the key has a password; take it off first")]
    # Without a terminal and with one: nothing asks for the password.
    said = subprocess.run([binary, *(root / x for c in cases for x in c[:2])], capture_output=True, text=True, check=True, timeout=20)
    lines = said.stdout.splitlines()
    assert len(lines) == len(cases) and not said.stderr, said
    for case, line in zip(cases, lines):
        assert line.startswith("good" if case[2] == "good" else "certificate: " + case[2]), (case, line)
    secret = (root / "server.key").read_text().splitlines()[1:-1]
    assert not any(part[:12] in said.stdout for part in secret)


def handshakes(root, port, p):
    def ask(c, request=GET):
        with c, c.makefile("rb") as f:
            c.sendall(request)
            return http_stress.reply(f, 200)

    def connect(name="server.test", **more):
        return client(root, **more).wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=5), server_hostname=name)

    warnings.simplefilter("ignore", DeprecationWarning)  # That is the point of the old versions.
    V = ssl.TLSVersion
    for version, name in (V.TLSv1_2, "TLSv1.2"), (V.TLSv1_3, "TLSv1.3"):
        c = connect(version=version)
        assert c.version() == name and c.compression() is None and "GCM" in c.cipher()[0] or "CHACHA20" in c.cipher()[0], c.cipher()
        assert c.selected_alpn_protocol() is None
        assert ask(c) == b"hello"
    # The client also has names that we do not know. If it has none that we do, there is nothing to talk about.
    c = connect(alpn=["spdy/3", "http/1.1"])
    assert c.selected_alpn_protocol() == "http/1.1" and ask(c) == b"hello"
    for wrong in dict(alpn=["spdy/3", "http/1.0"]), dict(version=V.TLSv1_1), dict(version=V.TLSv1), dict(version=V.TLSv1_2, ciphers="kRSA:ECDHE+AES+SHA256:ECDHE+AES+SHA1"):
        try:
            context = client(root)
            context.set_ciphers(wrong.get("ciphers", "ALL") + ":@SECLEVEL=0")
            if "version" in wrong: context.minimum_version, context.maximum_version = V.TLSv1, wrong["version"]
            else: context.set_alpn_protocols(wrong["alpn"])
            context.wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=5), server_hostname="server.test").close()
        except ssl.SSLError as e:
            # An older OpenSSL on the client's side has no name for "no application protocol".
            # And some say the name of an alert in capitals, others in a sentence.
            assert "alert" in str(e).lower() or ("alpn" in wrong and e.reason is None and "unknown error" in str(e)), e
        else:
            raise AssertionError(wrong)
    # Something else than TLS, in one piece and in single bytes, and a client that says nothing or stops in the middle.
    hello = ssl.MemoryBIO()
    with contextlib.suppress(ssl.SSLWantReadError):
        client(root).wrap_bio(ssl.MemoryBIO(), hello, server_hostname="server.test").do_handshake()
    hello = hello.read()
    for what, pause in (GET, 0), (b"\x16\x03\x01\xff\xff" + os.urandom(3000), 0), (os.urandom(50), 0.001), (b"", 0), (hello[:100], 0):
        with socket.create_connection(("127.0.0.1", port), timeout=5) as c:
            start = time.monotonic()
            with contextlib.suppress(ConnectionError):
                for piece in [what[i:i + 1] for i in range(len(what))] if pause else [what]:
                    c.sendall(piece)
                    time.sleep(pause)
                while piece := c.recv(1000): assert b"HTTP" not in piece
            assert time.monotonic() - start < 3 * STRETCH, what[:10]
    # A record comes in pieces, and a head in many records.
    raw = socket.create_connection(("127.0.0.1", port), timeout=5)
    inside, out = ssl.MemoryBIO(), ssl.MemoryBIO()
    s = client(root).wrap_bio(inside, out, server_hostname="server.test")

    def turn(what):
        while True:
            try:
                return what()
            except ssl.SSLWantReadError:
                raw.sendall(out.read())
                inside.write(raw.recv(65536))

    with raw:
        turn(s.do_handshake)
        for b in GET: s.write(bytes([b]))
        data = out.read()
        for i in range(0, len(data), 100):
            raw.sendall(data[i:i + 100])
            time.sleep(0.001)
        assert turn(lambda: s.read(1000)).endswith(b"hello")
    # A goodbye is answered, and a client that is just gone is no harm.
    c = connect()
    assert c.unwrap().recv(10) == b""
    c.close()


def bodies(root, port):
    """Large ones, both ways at once and for a slow reader."""
    context = client(root)
    body = os.urandom(5000000)
    raw = socket.socket()
    raw.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 65536)
    raw.settimeout(6 * STRETCH)
    raw.connect(("127.0.0.1", port))
    with context.wrap_socket(raw, server_hostname="server.test") as c, c.makefile("rb") as f:
        sender = threading.Thread(target=c.sendall, args=(b"POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n" % len(body) + body + GET * 50,))
        sender.start()
        assert http_stress.reply(f, 200) == body
        for _ in range(50): assert http_stress.reply(f, 200) == b"hello"
        sender.join()
        # Longer than `idle`, but it goes on.
        c.sendall(GET.replace(b"/", b"/big", 1))
        size, start = 0, time.monotonic()
        while size < 8000000:
            piece = c.recv(16384)
            assert piece, size
            size += len(piece)
            time.sleep(0.003)
        assert time.monotonic() - start > 1.3
    # One who reads nothing is let go after a while.
    for path in b"/big", b"/stream":
        with context.wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=5), server_hostname="server.test") as c:
            c.sendall(GET.replace(b"/", path, 1))
            time.sleep(3 * STRETCH)
            size = 0
            with contextlib.suppress(ConnectionError, ssl.SSLError):
                while piece := c.recv(65536): size += len(piece)
            assert path == b"/stream" or size < 8000000, size


def replaced(root, port):
    """A new certificate while it runs. What had begun goes on, what is wrong changes nothing."""
    def shown(c): return dict(x[0] for x in c.getpeercert()["subject"])["commonName"]

    def connect():
        return client(root).wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=5), server_hostname="server.test")

    def ask(c, path):
        with c.makefile("rb") as f:
            c.sendall(GET.replace(b"/", b"/replace?name=" + path, 1))
            return http_stress.reply(f, 200)

    with connect() as c:
        assert shown(c) == "server.test"
        assert ask(c, b"second") == b"replaced" and ask(c, b"second") == b"replaced"
        with connect() as d: assert shown(d) == "second.test"
        (root / "mixed.pem").write_text((root / "chain.pem").read_text())
        (root / "mixed.key").write_text((root / "second.key").read_text())
        assert b"the key does not belong to it" in ask(c, b"mixed")
        with connect() as d: assert shown(d) == "second.test"


def tools(root, port):
    """Other people's clients."""
    out = subprocess.run(["curl", "-sS", "--http1.1", "--cacert", root / "root-only.pem", "--resolve", f"server.test:{port}:127.0.0.1",
                          f"https://server.test:{port}/big", f"https://server.test:{port}/"], capture_output=True, timeout=20)
    assert out.stdout == b"0123456789abcdef" * 500000 + b"hello", out.stderr
    s_client = ["openssl", "s_client", "-connect", f"127.0.0.1:{port}", "-CAfile", root / "root-only.pem", "-verify_return_error", "-servername", "server.test"]
    # Another key in the middle of a connection: K asks for one of ours as well.
    with subprocess.Popen([*s_client, "-tls1_3"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as p:
        time.sleep(0.3)
        for line in b"K\n", b"k\n", b"K\n", GET:
            p.stdin.write(line)
            p.stdin.flush()
            time.sleep(0.1)
        said = p.communicate(timeout=10)[0]
        assert said.count(b"KEYUPDATE") == 3 and b"\r\n\r\nhello" in said, said[-600:]
    # A renegotiation costs the server much and the client nothing.
    with subprocess.Popen([*s_client, "-tls1_2"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as p:
        time.sleep(0.3)
        p.stdin.write(b"R\n")
        p.stdin.flush()
        said = p.communicate(timeout=10)[0]
        assert b"RENEGOTIATING" in said and b"no renegotiation" in said, said[-600:]


def crowd(root, binary):
    """Handshakes that are broken off everywhere, and many at once."""
    with running(binary, root) as (p, port):
        context = client(root)

        def one(i):
            raw = socket.create_connection(("127.0.0.1", port), timeout=10 * STRETCH)
            if i % 4 == 0:
                with raw: raw.sendall(b"\x16\x03\x01" + os.urandom(i % 90))
                return
            c = context.wrap_socket(raw, server_hostname="server.test")
            with c, c.makefile("rb") as f:
                c.sendall(GET)
                if i % 4 == 1: return
                assert http_stress.reply(f, 200) == b"hello"

        with http_stress.concurrent.futures.ThreadPoolExecutor(16) as pool:
            list(pool.map(one, range(600)))


def held(root):
    """The kernel holds a program to `main`, and it can still do this."""
    binary = build(root, HELD, "held")
    env = {**os.environ, "SQUID_CONFINED": "1"}
    with subprocess.Popen([binary], stdin=subprocess.PIPE, stderr=subprocess.PIPE, env=env) as p:
        try:
            p.stdin.write(b"---next---\n".join((root / x).read_bytes() for x in ("chain.pem", "server.key")))
            p.stdin.close()
            said = p.stderr.readline()
            assert said.startswith(b"confined: ") and b"no files" in said, said
            port = int(p.stderr.readline())
            with client(root).wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=5), server_hostname="server.test") as c, c.makefile("rb") as f:
                c.sendall(GET)
                assert http_stress.reply(f, 200) == b"hello"
        finally:
            p.kill()
            p.stderr.close()


LIMITED = HELD.replace("!io !net !alloc", "!net !fs !io !alloc").replace('import "std/io"', 'import "std/fs"').replace("    let pems = io.read_all().split(\"---next---\\n\")\n", "") \
    .replace("http.certificate(pems[0], pems[1])", 'http.certificate(fs.read_text("chain.pem")?, fs.read_text("server.key")?)')


def project(root, source, name):
    """A program that may read its certificate, listen at one port, and nothing else. Gives the program and the port."""
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    folder = root / name
    (folder / "src").mkdir(parents=True)
    (folder / "squid.toml").write_text(f'[package]\nname = "{name}"\n\n[limits]\nread = ["chain.pem", "server.key"]\nlisten = [{port}]\n')
    (folder / "src/main.sq").write_text(source.replace("port: 0", f"port: {port}"))
    subprocess.run([SQUIDC, "build", folder, "-o", folder / "out"], check=True, stdout=subprocess.DEVNULL)
    return folder / "out", port


def limited(root):
    """`!net` and `!fs`, of which `[limits]` leaves one port and two files. Then the same under the debugger."""
    assert "chain.pem" in LIMITED and "io" not in LIMITED.split("fn main")[0]
    binary, port = project(root, LIMITED, "limited")
    # The debugger is in the compiler written in Squid.
    debugger = next((x for x in (Path(SQUIDC), Path(SQUIDC).with_name("squidc-self")) if x.exists() and b"compiler that builds the first one" not in subprocess.run([x, "debug", root / "none"], stdin=subprocess.DEVNULL, capture_output=True).stderr), None)
    if not debugger: print("left out: under the debugger, as there is no compiler with one", flush=True)
    for command, env in ([binary], {}), ([binary], {"SQUID_CONFINED": "1"}), *([([debugger, "debug", root / "limited"], {})] if debugger else []):
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, cwd=root, env={**os.environ, **env}) as p:
            try:
                if len(command) > 1:
                    p.stdin.write(b"run\n")
                    p.stdin.flush()
                said = b""
                while (line := p.stderr.readline()) and line.strip() != str(port).encode(): said += line
                assert line, (command, said)
                for alpn in ["http/1.1"], ["h2"]:
                    with client(root, alpn=alpn).wrap_socket(socket.create_connection(("127.0.0.1", port), timeout=20), server_hostname="server.test") as c:
                        assert c.selected_alpn_protocol() == alpn[0]
                        if alpn[0] == "h2": continue
                        with c.makefile("rb") as f:
                            c.sendall(GET)
                            assert http_stress.reply(f, 200) == b"hello"
            finally:
                p.kill()
                p.stderr.close()


def missing(root):
    """Without OpenSSL, building says what to install. Without a certificate, it is not needed."""
    compiler = root / "cc"
    compiler.write_text("#!/bin/sh\ncase \"$*\" in *-lssl*) echo \"ld: library 'ssl' not found\" >&2; exit 1;; esac\nexec cc \"$@\"\n")
    compiler.chmod(0o755)
    env = dict(os.environ, SQUID_CC=str(compiler), SQUID_CACHE=str(root / "cache"))
    r = subprocess.run([SQUIDC, "build", root / "held.sq", "-o", root / "none"], env=env, capture_output=True, text=True)
    assert r.returncode == 3 and "brew install openssl@3" in r.stderr and "apt install libssl-dev" in r.stderr, r
    (root / "plain.sq").write_text(HELD.replace(", certificate: .some(c)", "").replace("let pems =", "let _ =").replace("    let c = http.certificate(pems[0], pems[1])?\n", ""))
    subprocess.run([SQUIDC, "build", root / "plain.sq", "-o", root / "none"], env=env, check=True, stdout=subprocess.DEVNULL)


def main():
    soft, hard = http_stress.resource.getrlimit(http_stress.resource.RLIMIT_NOFILE)
    if soft < 4096: http_stress.resource.setrlimit(http_stress.resource.RLIMIT_NOFILE, (min(4096, hard), hard))
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        root = Path(folder).resolve()
        certificates(root)
        refused(root)
        held(root)
        limited(root)
        missing(root)
        binary = build(root, SERVER, "server", *SAN)
        crowd(root, binary)
        with running(binary, root) as (p, port):
            handshakes(root, port, p)
            bodies(root, port)
            tools(root, port)
            replaced(root, port)
        print("ok TLS", flush=True)
        for flags in [SAN, ["--sanitize=thread"]][:1 if http_stress.THREAD or QUICK else 2]:
            source = secured(Path(ROOT, "tests/programs/http_server.sq").read_text(), root)
            with over_tls(root), running(build(root, source, "cases", *flags)) as (p, port): http_stress.cases(port)
            print("ok the cases of http_stress.py", *flags, flush=True)
            http_stress.SAN, http_stress.STREAMS = flags, secured(STREAMS, root)
            with over_tls(root): http_stress.streams(root)
            print("ok streams", *flags, flush=True)
            server = str(build(root, secured(ws.SERVER_SQ, root), "ws", *flags))
            with over_tls(root):
                with ws.run_server(server, {"WS_MAX_MSG": "4096"}) as (p, port):
                    ws.test_server_handshakes(port)
                    ws.test_server_frames(port)
                    p.terminate()
                    assert p.wait(timeout=5) == 0
                ws.test_stop_and_10s_cut(server)
            print("ok the cases of ws.py", *flags, flush=True)


if __name__ == "__main__":
    main()
