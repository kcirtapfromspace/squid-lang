"""Local application adapters. Only edit copies in the run directory."""
import hashlib
import http.client
import os
import re
import socket
import subprocess
import time


def digest(data):
    return hashlib.sha256(data).hexdigest()


def require(ok, message):
    if not ok:
        raise ValueError(message)


def replace_once(text, old, new):
    require(text.count(old) == 1, f"fixture drift at {old!r}")
    return text.replace(old, new)


def isolate_spotter(project):
    main = project / "src/main.sq"
    text = main.read_text()
    # The original fixture predates the split of !env from !proc.
    text = text.replace(" !proc ", " !env ")
    text = replace_once(text, "http.Server { port }",
                        'http.Server { port, host: "127.0.0.1", threads: 2 }')
    text = replace_once(text, "beat: clock() }",
                        'beat: clock(), shell: "<flight-log></flight-log>" }')
    # The collector refreshes lists from hardcoded external hosts.
    start = text.index("    let stop = task.Event.new()")
    end = text.index("    .ok(served?)", start)
    main.write_text(text[:start] + "    let served = server.run(|req| site.answer(req))\n" + text[end:])


def request(port, path, status):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        conn.request("GET", path)
        response = conn.getresponse()
        body = response.read()
        require(response.status == status and body, f"{path}: {response.status}, {body[:120]!r}")
        return body
    finally:
        conn.close()


def loopback(app, folder, env, rounds):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    with (folder / "server.log").open("w+") as log:
        proc = subprocess.Popen([app], cwd=folder, stderr=log, stdout=log,
                                env=dict(env, PORT=str(port), DATA_DIR=str(folder)))
        try:
            for _ in range(500):
                if proc.poll() is not None:
                    log.seek(0)
                    raise ValueError("Spotter exited: " + log.read())
                try:
                    require(request(port, "/healthz", 200) == b"ok", "bad health check")
                    break
                except ConnectionRefusedError:
                    time.sleep(.01)
            else:
                raise ValueError("Spotter startup timeout")
            results = []
            start = time.perf_counter()
            for _ in range(rounds):
                results.append((request(port, "/flights/", 200), request(port, "/flights/1/", 404)))
            elapsed = (time.perf_counter() - start) * 1000
            require(all(x == results[0] for x in results), "Spotter response changed")
            require(b"Nothing unusual yet" in results[0][0] and b"<flight-log>" in results[0][1],
                    "unexpected Spotter pages")
        finally:
            if proc.returncode is None:
                proc.kill()
                _, status, usage = os.wait4(proc.pid, 0)
                proc.returncode = os.waitstatus_to_exitcode(status)
        return elapsed, usage, list(map(digest, results[0]))


def render(side, binary, svg, count, verify):
    out = side.root / "last.png"
    out.unlink(missing_ok=True)
    args = [binary, svg, str(count), out]
    if verify:
        args.append("pixels")
    data = side.run("renderer.verify" if verify else "renderer.run", *args).decode()
    if verify:
        frames = re.findall(r"^frame (\d+) ([0-9a-f]{64})$", data, re.M)
        require([int(i) for i, _ in frames] == list(range(1, count + 1)), "missing frames")
        side.check("frames", frames)
    else:
        match = re.search(rf"each of {count}: going on ([\d.]+) ms, drawing ([\d.]+) ms", data)
        require(match, "missing renderer timings")
        side.rows["renderer.run"].update(advance_ms=float(match[1]), draw_ms=float(match[2]))
    png = out.read_bytes()
    require(png.startswith(b"\x89PNG\r\n\x1a\n") and png.endswith(b"IEND\xaeB`\x82"), "invalid PNG")
    side.check("png", digest(png))
