"""Drive the installed server over stdio. Run after zig build."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
from urllib.parse import unquote, urlparse


def frame(method, **fields):
    data = json.dumps(dict(jsonrpc="2.0", method=method, **fields),
                      ensure_ascii=False).encode()
    return b"Content-Length: %d\r\n\r\n" % len(data) + data


def send(method, **fields):
    proc.stdin.write(frame(method, **fields))
    proc.stdin.flush()


def receive():
    signal.alarm(15)
    header = proc.stdout.readline()
    assert header.startswith(b"Content-Length:"), header
    assert proc.stdout.readline() == b"\r\n"
    raw = proc.stdout.read(int(header.split()[1]))
    if log := os.environ.get("SQUID_LSP_LOG"):  # For tests/self.py, which compares two servers.
        with open(log, "ab") as f:
            f.write(header + raw.replace(root.as_uri()[7:].encode(), b"ROOT") + b"\n")
    msg = json.loads(raw)
    signal.alarm(0)
    return msg


def call(method, fail=False, **params):
    send(method, id="test", params=params)
    while True:
        msg = receive()
        if "id" in msg:
            assert msg["id"] == "test", msg
            assert ("error" in msg) == fail, msg
            return msg["error" if fail else "result"]
        assert msg["method"] == "textDocument/publishDiagnostics"


def diagnostics(target):
    while True:
        msg = receive()
        assert msg["method"] == "textDocument/publishDiagnostics", msg
        if msg["params"]["uri"] == target:
            return msg["params"]["diagnostics"]


def pos(line, character):
    return dict(line=line, character=character)


def query(method, line=0, col=0, **params):
    return call("textDocument/" + method, textDocument=doc,
                position=pos(line, col), **params)


def change(text):
    send("textDocument/didChange", params=dict(
        textDocument=doc, contentChanges=[dict(text=text)]))
    return diagnostics(uri)


def labels(line, col):
    return {item["label"] for item in query("completion", line, col)}


def test(root):
    proc.stdin.write(b"Content-Length: bad\r\n\r\nContent-Length: 1\r\n\r\n{")
    proc.stdin.flush()
    assert receive()["error"]["code"] == -32700
    assert call("initialize")["capabilities"]["textDocumentSync"]["change"] == 2
    send("initialized")
    assert call("other", fail=True)["code"] == -32601
    send("textDocument/didChange", params=42)
    text = '''/// Log a value.
fn log(x: str, y: i64) !io { print(x) }
fn main() !io {
    let n = 42
    log("😀é", n)
}
'''
    send("textDocument/didOpen", params=dict(textDocument=dict(doc, text=text)))
    assert not diagnostics(uri)
    assert "i64" in query("hover", 4, 16)["contents"]["value"]
    hover = query("hover", 4, 5)["contents"]["value"]
    assert "!io" in hover and "Log a value" in hover
    std = query("definition", 1, 31)
    path = Path(unquote(urlparse(std["uri"]).path))
    assert "fn print" in path.read_text() and not path.stat().st_mode & 0o222
    cached = dict(uri=std["uri"])
    send("textDocument/didOpen", params=dict(textDocument=dict(
        cached, text=path.read_text())))
    assert not diagnostics(std["uri"])
    call("textDocument/rename", textDocument=cached, position=std["range"]["start"],
         newName="output", fail=True)
    send("textDocument/didClose", params=dict(textDocument=cached))
    assert not diagnostics(uri)
    assert query("definition", 4, 16)["range"]["start"] == pos(3, 8)
    assert len(query("references", 3, 8, context=dict(includeDeclaration=True))) == 2
    assert len(query("rename", 4, 16, newName="count")["changes"][uri]) == 2
    for name in ["let", "a b", "3", "", "a\n"]:
        query("rename", 3, 8, newName=name, fail=True)
    assert query("signatureHelp", 4, 16)["activeParameter"] == 1
    # Splitting the surrogate pair must leave the whole transaction unapplied.
    send("textDocument/didChange", params=dict(textDocument=doc, contentChanges=[
        dict(range=dict(start=pos(4, 10), end=pos(4, 11)), text="bad")]))
    assert query("definition", 4, 16)["range"]["start"] == pos(3, 8)
    assert len(query("documentSymbol")) == 2
    assert query("formatting")[0]["range"]["end"] == pos(6, 0)
    assert {"n", "fn", "log", "print"} <= labels(4, 4)
    send("textDocument/didChange", params=dict(textDocument=doc, contentChanges=[
        dict(range=dict(start=pos(4, 16), end=pos(4, 17)), text="bad")]))
    errors = diagnostics(uri)
    assert any(e["range"]["start"] == pos(4, 16) and e["code"] for e in errors), errors
    fixes = query("codeAction")
    assert {f["kind"] for f in fixes} == {"quickfix", "source.fixAll.squid"}
    assert fixes[0]["edit"]["changes"][uri][0]["newText"] == "_"
    assert not change(text)
    assert not change('test "sample" (n: i64) requires n > 0 { assert(n > 0) }\n')
    assert "i64" in query("hover", 0, 47)["contents"]["value"]
    assert query("definition", 0, 47)["range"]["start"] == pos(0, 15)
    assert not change(text)
    assert change(text + "fn unfinished(")
    assert "i64" in query("hover", 4, 16)["contents"]["value"]
    for broken in ['extern fn f() from "', 'import "', 'test "\n{}']:
        assert any(e["code"] == "LEX_UNCLOSED_STRING" for e in change(broken))
    change(text.split('    log(')[0] + '    log("a,b", ')
    assert query("signatureHelp", 4, 15)["activeParameter"] == 1
    # Both notifications are waiting in the pipe before the first analysis.
    proc.stdin.write(b"".join(frame("textDocument/didChange", params=dict(
        textDocument=doc, contentChanges=[dict(text=value)]))
        for value in ("bad", text)))
    proc.stdin.flush()
    assert not diagnostics(uri)
    assert change("fn f() {}\nfn f() {}")[0]["relatedInformation"]
    change("enum E { one, two }\nfn f() -> E { .")
    assert {"one", "two"} <= labels(1, 16)
    change("enum E { one, two }\nfn f(e: E) { match e { .")
    assert {"one", "two"} <= labels(1, 24)
    change('fn f() { "hi".')
    assert "trim" in labels(0, 14)
    base = "struct P { x: i64 }\nfn P.get(self: P) -> i64 { self.x }\n"
    change(base + "fn f(p: P) { p.")
    assert {"x", "get"} <= labels(2, 15)
    assert not change(base)
    assert "x: i64" in query("hover", 0, 7)["contents"]["value"]
    assert len(query("rename", 0, 7, newName="Point")["changes"][uri]) == 3
    query("rename", 0, 7, newName="point", fail=True)
    assert not change(base + "fn make(x: i64) -> P { P { x } }")
    edits = query("rename", 2, 8, newName="y")["changes"][uri]
    assert {e["newText"] for e in edits} == {"y", "x: y"}
    change('import "std/math"\nfn f() -> f64 { math.')
    assert "PI" in labels(1, 21)
    change("fn f(n: i64) { n.")
    assert {"to_f64", "abs"} <= labels(0, 17)

    (root / "squid.toml").write_text('[package]\nname = "sample"\n')
    lib = root / "src/lib.sq"
    lib.write_text("pub const N = missing\n")
    main = 'import "./lib"\nfn main() -> i64 { lib.N }'
    change(main)
    assert diagnostics(lib.as_uri())
    lib.write_text("pub const N = 3\n")
    send("textDocument/didSave", params=dict(textDocument=doc))
    assert not diagnostics(lib.as_uri())
    assert query("definition", 1, 23)["uri"] == lib.as_uri()
    assert set(query("rename", 1, 23, newName="SIZE")["changes"]) == {uri, lib.as_uri()}
    lib_doc = dict(uri=lib.as_uri())
    send("textDocument/didOpen", params=dict(textDocument=dict(
        lib_doc, text="pub const N = 4")))
    assert not diagnostics(lib.as_uri())
    refs = call("textDocument/references", textDocument=lib_doc, position=pos(0, 10),
                context=dict(includeDeclaration=False))
    assert len(refs) == 1 and refs[0]["uri"] == uri, refs
    send("textDocument/didClose", params=dict(textDocument=lib_doc))
    assert not diagnostics(lib.as_uri())
    change(main[:-3])
    assert "N" in labels(1, 23)
    send("textDocument/didClose", params=dict(textDocument=doc))
    send("textDocument/didOpen", params=dict(textDocument=dict(doc, text=text)))
    assert not diagnostics(uri)
    for i in range(2000):
        assert not change(text.replace("42", str(i)))
    # What makes no sense, and names that are used often.
    query("missing", fail=True)
    query("hover", 99999, 42, fail=True)
    query("hover", 0, 99999)
    query("hover", -1, 0, fail=True)
    query("hover", 4, 10, fail=True)
    query("hover", 1, 1.0, fail=True)
    query("hover", 4, 16)
    change("fn f(x: i64) -> i64 { x + x + x + x + x + x + x + x + x + x + x + x + x }")
    query("references", 0, 5, context=dict(includeDeclaration=True))
    query("rename", 0, 5, newName="val")
    change("fn f(x: i64) { x.whatever() }")
    query("hover", 0, 19)
    query("definition", 0, 19)
    query("completion", 0, 17)
    change("fn f() { let a = ")
    for method in ("codeAction", "documentSymbol", "formatting"):
        query(method)
    query("references", 0, 1)
    assert call("shutdown") is None
    send("exit")
    signal.alarm(10)
    usage = os.wait4(proc.pid, 0)
    signal.alarm(0)
    proc.returncode = os.waitstatus_to_exitcode(usage[1])
    assert proc.returncode == 0
    peak = usage[2].ru_maxrss
    if sys.platform == "darwin":
        peak //= 1024
    print("Peak RSS over 2000 edits (KiB)", peak)
    assert peak < 128 * 1024


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="squid lsp ") as tmp:
        root = Path(tmp).resolve()
        (root / "src").mkdir()
        uri = (root / "src/main.sq").as_uri()
        doc = dict(uri=uri)
        proc = subprocess.Popen([os.environ.get("SQUIDC", "zig-out/bin/squidc"), "lsp"], stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE,
                                env=dict(os.environ, SQUID_CACHE=str(root / "cache")))
        try:
            test(root)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
