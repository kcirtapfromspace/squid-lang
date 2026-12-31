"""Local TLS clients, including simultaneous reads and writes under ThreadSanitizer."""
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import time

SQUIDC = os.environ.get("SQUIDC", "zig-out/bin/squidc")
CLIENT = r'''
import "std/fs"
import "std/net"
import "std/task"
import "std/env"
import "std/redis"
import "std/mail"

fn main() -> Result(unit) {
    let args = env.args()
    let mode = args[0]
    let port = args[1].to_i64().unwrap()
    let host = "127.0.0.1"
    let tls = net.Tls { ca: fs.read_text(args[2])?, server_name: "server.test" }
    if mode == "line" { tls.server_name = "" }
    if mode == "wrong" { tls.server_name = "wrong.test" }
    if mode == "unknown" { tls.ca = "" }
    if mode == "smtp" {
        let auth = mail.Credentials { user: "u", password: "p" }
        mail.send(mail.Options { host, port, credentials: .some(auth), tls: .some(tls) }, mail.Message { from: "a@b", to: ["c@d"], text: "hello" })?
        return .ok
    }
    if mode == "redis" {
        let db = redis.connect(redis.Options { host, port, tls: .some(tls) })?
        assert_eq(db.command(["PING"])?, .simple("PONG"))
        return .ok
    }
    let result = net.connect_tls(host, port, if mode == "stall" { 0.25 } else { 3.0 }, tls)
    if mode != "echo" && mode != "line" {
        assert(result.is_err())
        return .ok
    }
    let c = result?
    assert_eq(c.peer(), host)
    if mode == "line" {
        c.set_timeout(0.05)?
        assert(c.read_line().is_err())
        c.set_timeout(2.0)?
        c.write_text("go")?
        assert_eq(c.read_line()?, .some("hello"))
        assert_eq(c.read(8)?, [])
    } else {
        c.set_timeout(10.0)?
        let block = "0123456789abcdef".repeat(524288)
        let writer = task.spawn(|| c.write_text(block))
        let received = ""
        while received.len() < block.len() {
            let data = c.read(65536)?
            assert(!data.is_empty())
            received += str.from_utf8(data).unwrap()
        }
        writer.join()?
        assert(received == block)
    }
    c.close()?
    c.close()?
    .ok
}
'''


def certificates(root):
    def openssl(*args):
        subprocess.run(["openssl", *args], cwd=root, check=True, stdout=subprocess.DEVNULL,
                       stderr=subprocess.PIPE)

    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key",
            "-out", "ca.pem", "-subj", "/CN=Test CA", "-days", "2",
            "-addext", "basicConstraints=critical,CA:TRUE")
    openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", "server.key",
            "-out", "server.csr", "-subj", "/CN=server.test")
    (root / "extensions").write_text("subjectAltName=DNS:server.test,IP:127.0.0.1\n")
    (root / "index").touch()
    (root / "serial").write_text("01\n")
    (root / "ca.cnf").write_text("""[ca]
default_ca = test
[test]
database = index
serial = serial
new_certs_dir = .
certificate = ca.pem
private_key = ca.key
default_md = sha256
policy = names
unique_subject = no
[names]
commonName = supplied
""")
    for name, dates in [("valid", ["-days", "1"]),
                        ("expired", ["-startdate", "200101000000Z", "-enddate", "200102000000Z"])]:
        openssl("ca", "-batch", "-config", "ca.cnf", "-in", "server.csr", *dates,
                "-extfile", "extensions", "-out", name + ".pem")


def serve(s, mode):
    if mode == "echo":
        remaining = 8 * 1024 * 1024
        while remaining:
            data = s.recv(32768)
            assert data
            s.sendall(data)
            remaining -= len(data)
    elif mode == "line":
        s.sendall(b"hel")
        with s.makefile("rb") as f:
            assert f.read(2) == b"go"
        s.sendall(b"lo\r\n")
        try:
            s.unwrap().close()
        except (ConnectionError, ssl.SSLError):
            pass  # The client can shut down TCP after seeing close_notify.
    elif mode == "redis":
        with s.makefile("rb") as f:
            assert f.read(14) == b"*1\r\n$4\r\nPING\r\n"
            s.sendall(b"+PONG\r\n")
    elif mode == "smtp":
        with s.makefile("rb") as f:
            s.sendall(b"220 ready\r\n")
            for request, reply in [(b"EHLO localhost", b"250 AUTH PLAIN"), (b"AUTH PLAIN AHUAcA==", b"235 ok"),
                                   (b"MAIL FROM:<a@b>", b"250 ok"), (b"RCPT TO:<c@d>", b"250 ok"),
                                   (b"DATA", b"354 ready")]:
                assert f.readline() == request + b"\r\n"
                s.sendall(reply + b"\r\n")
            while True:
                line = f.readline()
                assert line
                if line == b".\r\n":
                    break
            s.sendall(b"250 ok\r\n")
            assert f.readline() == b"QUIT\r\n"
            s.sendall(b"221 bye\r\n")


def trial(root, mode):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(root / ("expired.pem" if mode == "expired" else "valid.pem"), root / "server.key")
    names = []
    context.set_servername_callback(lambda sock, name, ctx: names.append(name))
    with socket.create_server(("127.0.0.1", 0)) as listener:
        listener.settimeout(30) # A Mac looks at a new program before it lets it start.
        cmd = [root / "client", mode, str(listener.getsockname()[1]), root / "ca.pem"]
        with subprocess.Popen(cmd) as client:
            try:
                raw, _ = listener.accept()
                with raw:
                    raw.settimeout(12)
                    if mode == "stall":
                        assert raw.recv(5)
                        start = time.monotonic()
                        assert client.wait(timeout=2) == 0
                        assert time.monotonic() - start >= 0.1
                    else:
                        try:
                            stream = context.wrap_socket(raw, server_side=True)
                        except ssl.SSLError:
                            if mode not in ("expired", "unknown", "wrong"):
                                raise
                        else:
                            with stream:
                                if mode == "echo":
                                    assert names == ["server.test"]
                                serve(stream, mode)
                assert client.wait(timeout=10) == 0
            finally:
                if client.poll() is None:
                    client.kill()
    print("ok", mode, flush=True)


def main():
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        root = Path(folder)
        certificates(root)
        source = root / "client.sq"
        source.write_text(CLIENT)
        subprocess.run([SQUIDC, "fix", source], check=True)
        for flag in ("--sanitize", "--sanitize=thread"):
            subprocess.run([SQUIDC, "build", flag, source, "-o", root / "client"], check=True)
            if flag == "--sanitize":
                for mode in ("line", "wrong", "unknown", "expired", "stall", "smtp", "redis"):
                    trial(root, mode)
            trial(root, "echo")


if __name__ == "__main__":
    main()
