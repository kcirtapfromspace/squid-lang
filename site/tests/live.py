"""Run after squidc build site -o site/build/site."""
from concurrent.futures import ThreadPoolExecutor
from html import unescape
from http.client import HTTPConnection, IncompleteRead
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
from tempfile import TemporaryDirectory
import time
from urllib.parse import urlencode

SITE = Path(__file__).resolve().parents[1]
HOST = "127.0.0.1"


def request(path, status=200, data=None, method=None, **headers):
    conn = HTTPConnection(HOST, port, timeout=8)
    if data is not None:
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        data = urlencode(data)
    conn.request(method or ("POST" if data is not None else "GET"), path, data, headers)
    response = conn.getresponse()
    assert response.status == status, (path, response.status, status)
    policy = response.getheader("Content-Security-Policy", "")
    for rule in ("default-src 'self'", "script-src 'none'", "style-src 'self' 'unsafe-inline'",
                 "frame-ancestors 'self'", "form-action 'self'", "base-uri 'none'"):
        assert rule in policy, policy
    assert response.getheader("Referrer-Policy") == "same-origin"
    assert response.getheader("X-Content-Type-Options") == "nosniff"
    if path == "/live/on":
        assert response.chunked
        return response
    text = response.read().decode()
    conn.close()
    return text


def until(stream, phrase):
    data = ""
    while phrase not in data:
        chunk = stream.read1()
        assert chunk, data[-200:]
        data += chunk.decode()
    return data


def touch(address, status=204):
    request("/live/touch", status, {"c": 27}, **{"X-Forwarded-For": address})


def skin():
    still = request("/live/")
    assert "Connect" in still and still.count('<button name="c"') == 312
    one = request("/live/on")
    until(one, "1 page is connected")
    two = request("/live/on")
    for stream in (one, two):
        until(stream, "2 pages are connected")
    start = time.monotonic()
    touch("a")
    for stream in (one, two):
        update = until(stream, "1 cell touched")
        assert "#c27::before" in update and "openA" in update and update.count("::before") == 7
    assert time.monotonic() - start < .25
    time.sleep(.04)
    three = request("/live/on")
    assert "linear -" in until(three, "3 pages are connected")
    two.close()
    until(three, "2 pages are connected")
    touch("a")
    assert "openB" in until(one, "2 cells touched")
    return one, three


def limits():
    time.sleep(1.01)
    start = time.monotonic()
    for i in range(10):
        touch(f"{i}, 192.0.2.1")
    touch("different, 192.0.2.1", 429)
    for i in range(190):
        touch(str(i))
    touch("another", 429)
    assert time.monotonic() - start < 1


def checker():
    default = request("/try/")
    assert "EFF_MISSING" in default and "// title:" not in default
    assert "<mark>send</mark>" in default and "Note:" in default and "Fix can repair" in default
    code = unescape(re.search(r"<textarea[^>]*>(.*?)</textarea>", default, re.S)[1])
    fixed = request("/try/", data={"code": code, "action": "fix"})
    assert '!net' in fixed.split("</textarea>")[0] and 'class="cell e-net on"' in fixed
    for name, result in [("2-errors", "TYP_UNUSED_RESULT"), ("3-cases", "PAT_NOT_EXHAUSTIVE"),
                         ("4-values", "Check passed"), ("5-threads", "MUT_CAPTURED"),
                         ("6-server", "Check passed")]:
        assert result in request("/try/" + name)
    good = request("/try/", data={"code": 'fn main() !io { print("!net") }'})
    assert good.count('class="cell ') == 11 and 'e-io on' in good and 'e-net on' not in good
    bad = request("/try/", data={"code": 'fn main() { print("</textarea><script>") }'})
    assert "EFF_MISSING" in bad and "<script>" not in bad and "&lt;script&gt;" in bad
    for action in ("check", "fix"):
        for path in ("../secret", "./local", "/etc/hosts", "pkg", "std/../secret"):
            hostile = request("/try/", data={"action": action, "code": f'import // x\n "{path}"'})
            assert "Only imports" in hostile
    request("/try/", 413, {"code": "a" * 20001})
    request("/try/", 413, {"code": "a" * 100000})
    assert "Check passed" in request("/try/", data={"code": "fn main() {}"},
                                     Origin=f"http://{HOST}:{port}", **{"Sec-Fetch-Site": "same-origin"})
    request("/try/", 403, {}, Origin="https://other.test")
    request("/live/touch", 403, {"c": 1}, **{"Sec-Fetch-Site": "cross-site"})
    request("/try/unknown", 404)
    request("/live/touch", 405)
    request("/", 405, method="PUT")
    request("/live.css")
    request("/missing", 404)


def backlog(root):
    # Hold exactly four compilers until a fifth request times out in the queue.
    gate = root / "hold"
    gate.touch()
    with ThreadPoolExecutor(max_workers=4) as pool:
        jobs = [pool.submit(request, "/try/", 200, {"code": "fn main() {}"}) for _ in range(4)]
        try:
            for _ in range(100):
                if len(list(root.glob("active-*"))) == 4:
                    break
                time.sleep(.02)
            else:
                raise AssertionError("four compiler slots did not fill")
            assert "busy" in request("/try/", 503, {"code": "fn main() {}"})
            assert len(list(root.glob("active-*"))) == 4
        finally:
            gate.unlink()
        for job in jobs:
            assert "Check passed" in job.result()
    (root / "slow").touch()
    try:
        start = time.monotonic()
        request("/try/", 503, {"code": "fn main() {}"})
        assert 4.8 < time.monotonic() - start < 7
    finally:
        (root / "slow").unlink()
    for marker in root.glob("active-*"):
        assert not Path(marker.read_text()).exists()


with TemporaryDirectory() as tmp:
    root = Path(tmp)
    shutil.copytree(SITE / "code/try", root / "code/try")
    (root / "out").mkdir()
    shutil.copy(SITE / "static/live.css", root / "out")
    with socket.socket() as sock:
        sock.bind((HOST, 0))
        port = sock.getsockname()[1]
    wrapper = root / "compiler"
    wrapper.write_text("""#!/usr/bin/env python3
import os, sys, time
from pathlib import Path
root = Path(__file__).parent
if (root / "slow").exists():
    time.sleep(12)
if (root / "hold").exists():
    (root / f"active-{os.getpid()}").write_text(str(Path.cwd()))
    while (root / "hold").exists():
        time.sleep(.01)
exe = os.environ["REAL_SQUIDC"]
os.execv(exe, [exe, *sys.argv[1:]])
""")
    wrapper.chmod(0o700)
    env = dict(os.environ, PORT=str(port), TRUST_PROXY="1", SQUIDC=str(wrapper),
               REAL_SQUIDC=str(SITE.parent / "zig-out/bin/squidc"))
    server = subprocess.Popen([SITE / "build/site", "serve"], cwd=root, env=env)
    try:
        for _ in range(100):
            try:
                with socket.create_connection((HOST, port), timeout=.1):
                    break
            except OSError:
                assert server.poll() is None
                time.sleep(.05)
        streams = skin()
        checker()
        backlog(root)
        limits()
    finally:
        server.terminate()
        try:
            assert server.wait(timeout=5) == 0
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()
            raise
    for stream in streams:
        # std/http currently omits the final zero chunk on SIGTERM.
        # Require EOF and a successful process exit, never a timeout or reset.
        try:
            while stream.read1():
                pass
        except IncompleteRead as exc:
            assert not exc.partial
        stream.close()
    print("Live pages, compiler, limits, headers and shutdown passed.")
