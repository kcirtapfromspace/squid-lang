"""Python's standard library, called the way its documentation shows first."""
import gzip, http.server, json, re, sys, tarfile, time, zipfile


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        answer = f"path={self.path} body={len(body)}\n".encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(answer)))
        self.end_headers()
        self.wfile.write(answer)

    do_POST = do_GET

    def log_message(self, *_): pass


def trial(what, file, folder=None):
    if what == "json":
        with open(file, "rb") as f: json.load(f)
        return "taken"
    if what == "gunzip":
        with open(file, "rb") as f: return f"{len(gzip.decompress(f.read()))} bytes"
    if what == "unzip":
        with zipfile.ZipFile(file) as z: z.extractall(folder)
        return "unpacked"
    if what == "untar":
        with tarfile.open(file) as t: t.extractall(folder)
        return "unpacked"
    if what == "regex":
        with open(file) as f: text = f.read()
        start = time.monotonic()
        found = re.search("^(a+)+$", text) is not None
        return f"{found} {time.monotonic() - start}"
    if what == "keys":
        with open(file, "rb") as f: b = f.read()
        start = time.monotonic()
        seen = {b[i:i + 16]: True for i in range(0, len(b), 16)}
        return f"{len(seen)} {time.monotonic() - start}"
    http.server.ThreadingHTTPServer(("127.0.0.1", int(file)), Handler).serve_forever()


try:
    print(trial(*sys.argv[1:]))
except Exception as e:
    print("refused:", type(e).__name__, str(e)[:200])
    sys.exit(3)
