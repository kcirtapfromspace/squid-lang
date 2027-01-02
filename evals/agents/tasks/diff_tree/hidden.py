import hashlib
import json
import os
import subprocess
import tempfile
import time


def sha(data):
    return hashlib.sha256(data).hexdigest()


def mkfile(path, data, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)
    os.chmod(path, mode)


def run_case(run, left, right, timeout):
    p = run([left, right], b"", timeout=timeout)
    return p


def tests(run):
    deadline = time.monotonic() + 55

    def budget():
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError("suite timeout")
        return min(4, left)

    def check_json(left, right, expected):
        p = run([left, right], b"", timeout=budget())
        if p.code != 0 or p.err != b"":
            raise AssertionError(f"expected exit 0 empty err, got code={p.code} err={p.err!r} out={p.out!r}"[:350])
        if not p.out.endswith(b"\n"):
            raise AssertionError(f"missing trailing LF: {p.out!r}"[:350])
        got = json.loads(p.out.decode("utf-8"))
        if got != expected:
            raise AssertionError(f"expected {expected!r}, got {got!r}"[:380])

    def check_err(args):
        p = run(args, b"", timeout=budget())
        if (p.code, p.out, p.err) != (2, b"ERR\n", b""):
            raise AssertionError(f"expected (2, b'ERR\\n', b''), got {(p.code, p.out, p.err)!r}"[:350])

    def t_identical(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        mkfile(f"{l}/a.txt", b"hello\n")
        mkfile(f"{r}/a.txt", b"hello\n")
        os.makedirs(f"{l}/sub/empty")
        os.makedirs(f"{r}/sub/empty")
        check_json(l, r, {"summary": {"add": 0, "del": 0, "mod": 0, "type": 0}, "changes": []})

    def t_trailing_slashes(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        os.makedirs(l)
        os.makedirs(r)
        mkfile(f"{r}/x.txt", b"1")
        check_json(l + "///", r + "/", {
            "summary": {"add": 1, "del": 0, "mod": 0, "type": 0},
            "changes": [{"op": "add", "path": "x.txt", "kind": "file", "encoding": "text", "exec": False, "size": 1, "sha256": sha(b"1")}],
        })

    def t_empty_dirs(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        os.makedirs(f"{l}/gone")
        os.makedirs(f"{r}/fresh/inner")
        check_json(l, r, {
            "summary": {"add": 2, "del": 1, "mod": 0, "type": 0},
            "changes": [
                {"op": "add", "path": "fresh", "kind": "dir"},
                {"op": "add", "path": "fresh/inner", "kind": "dir"},
                {"op": "del", "path": "gone", "kind": "dir"},
            ],
        })

    def t_sort_order_dash_vs_slash(d):
        # ASCII '-' (45) < '/' (47) < '0' (48): "a-b" must appear BEFORE "a/c"!
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        os.makedirs(l)
        mkfile(f"{r}/a/c", b"1")
        mkfile(f"{r}/a-b", b"2")
        mkfile(f"{r}/a0", b"3")
        check_json(l, r, {
            "summary": {"add": 4, "del": 0, "mod": 0, "type": 0},
            "changes": [
                {"op": "add", "path": "a", "kind": "dir"},
                {"op": "add", "path": "a-b", "kind": "file", "encoding": "text", "exec": False, "size": 1, "sha256": sha(b"2")},
                {"op": "add", "path": "a/c", "kind": "file", "encoding": "text", "exec": False, "size": 1, "sha256": sha(b"1")},
                {"op": "add", "path": "a0", "kind": "file", "encoding": "text", "exec": False, "size": 1, "sha256": sha(b"3")},
            ],
        })

    def t_mode_only_change(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        mkfile(f"{l}/run.sh", b"#!/bin/sh\n", 0o644)
        mkfile(f"{r}/run.sh", b"#!/bin/sh\n", 0o755)
        h = sha(b"#!/bin/sh\n")
        check_json(l, r, {
            "summary": {"add": 0, "del": 0, "mod": 1, "type": 0},
            "changes": [{
                "op": "mod", "path": "run.sh", "kind": "file", "content": False, "mode": True,
                "from_encoding": "text", "to_encoding": "text", "from_exec": False, "to_exec": True,
                "from_size": 10, "to_size": 10, "from_sha256": h, "to_sha256": h,
            }],
        })

    def t_binary_and_nul(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        mkfile(f"{l}/nul.dat", b"abc\x00def")
        mkfile(f"{r}/nul.dat", b"abcdef")
        mkfile(f"{l}/badutf8", b"ok")
        mkfile(f"{r}/badutf8", b"\xff\xfe\x80")
        check_json(l, r, {
            "summary": {"add": 0, "del": 0, "mod": 2, "type": 0},
            "changes": [
                {
                    "op": "mod", "path": "badutf8", "kind": "file", "content": True, "mode": False,
                    "from_encoding": "text", "to_encoding": "binary", "from_exec": False, "to_exec": False,
                    "from_size": 2, "to_size": 3, "from_sha256": sha(b"ok"), "to_sha256": sha(b"\xff\xfe\x80"),
                },
                {
                    "op": "mod", "path": "nul.dat", "kind": "file", "content": True, "mode": False,
                    "from_encoding": "binary", "to_encoding": "text", "from_exec": False, "to_exec": False,
                    "from_size": 7, "to_size": 6, "from_sha256": sha(b"abc\x00def"), "to_sha256": sha(b"abcdef"),
                },
            ],
        })

    def t_empty_and_large_files(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        big = b"0123456789abcdef" * 65536  # 1 MiB
        mkfile(f"{l}/empty", b"")
        mkfile(f"{r}/empty", b"")
        mkfile(f"{l}/grow", b"")
        mkfile(f"{r}/grow", big)
        check_json(l, r, {
            "summary": {"add": 0, "del": 0, "mod": 1, "type": 0},
            "changes": [{
                "op": "mod", "path": "grow", "kind": "file", "content": True, "mode": False,
                "from_encoding": "text", "to_encoding": "text", "from_exec": False, "to_exec": False,
                "from_size": 0, "to_size": len(big), "from_sha256": sha(b""), "to_sha256": sha(big),
            }],
        })

    def t_dangling_and_loop_symlinks(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        os.makedirs(l)
        os.makedirs(r)
        os.symlink("does_not_exist_1", f"{l}/dang")
        os.symlink("does_not_exist_2", f"{r}/dang")
        os.symlink(".", f"{l}/self_loop")
        os.symlink(".", f"{r}/self_loop")
        os.symlink("..", f"{r}/up_loop")
        check_json(l, r, {
            "summary": {"add": 1, "del": 0, "mod": 1, "type": 0},
            "changes": [
                {"op": "mod", "path": "dang", "kind": "link", "from": "does_not_exist_1", "to": "does_not_exist_2"},
                {"op": "add", "path": "up_loop", "kind": "link", "target": ".."},
            ],
        })

    def t_kind_change_no_descend(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        mkfile(f"{l}/box/inner/a.txt", b"secret")
        mkfile(f"{r}/box", b"now a file")
        mkfile(f"{l}/flip", b"file")
        os.symlink("flip_target", f"{r}/flip")
        os.symlink(l, f"{l}/dirlink")
        os.makedirs(f"{r}/dirlink")
        mkfile(f"{r}/dirlink/inside", b"x")
        check_json(l, r, {
            "summary": {"add": 0, "del": 0, "mod": 0, "type": 3},
            "changes": [
                {"op": "type", "path": "box", "from": "dir", "to": "file"},
                {"op": "type", "path": "dirlink", "from": "link", "to": "dir"},
                {"op": "type", "path": "flip", "from": "file", "to": "link"},
            ],
        })

    def t_deep_nesting(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        os.makedirs(l)
        parts = [f"d{i:02d}" for i in range(25)]
        deep_rel = "/".join(parts)
        mkfile(f"{r}/{deep_rel}/leaf.txt", b"deep")
        expected = [{"op": "add", "path": "/".join(parts[: i + 1]), "kind": "dir"} for i in range(25)]
        expected.append({
            "op": "add", "path": f"{deep_rel}/leaf.txt", "kind": "file",
            "encoding": "text", "exec": False, "size": 4, "sha256": sha(b"deep"),
        })
        check_json(l, r, {"summary": {"add": 26, "del": 0, "mod": 0, "type": 0}, "changes": expected})

    def t_unicode_names_and_content(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        mkfile(f"{l}/café.txt", "naïve\n".encode("utf-8"))
        mkfile(f"{r}/café.txt", "naïve!\n".encode("utf-8"))
        mkfile(f"{r}/雪.txt", "☃".encode("utf-8"))
        check_json(l, r, {
            "summary": {"add": 1, "del": 0, "mod": 1, "type": 0},
            "changes": [
                {
                    "op": "mod", "path": "café.txt", "kind": "file", "content": True, "mode": False,
                    "from_encoding": "text", "to_encoding": "text", "from_exec": False, "to_exec": False,
                    "from_size": 7, "to_size": 8,
                    "from_sha256": sha("naïve\n".encode("utf-8")), "to_sha256": sha("naïve!\n".encode("utf-8")),
                },
                {
                    "op": "add", "path": "雪.txt", "kind": "file", "encoding": "text", "exec": False,
                    "size": 3, "sha256": sha("☃".encode("utf-8")),
                },
            ],
        })

    def t_root_symlink_allowed(d):
        real_l, real_r = os.path.join(d, "real_l"), os.path.join(d, "real_r")
        mkfile(f"{real_l}/a", b"1")
        mkfile(f"{real_r}/a", b"2")
        link_l, link_r = os.path.join(d, "link_l"), os.path.join(d, "link_r")
        os.symlink(real_l, link_l)
        os.symlink(real_r, link_r)
        check_json(link_l, link_r, {
            "summary": {"add": 0, "del": 0, "mod": 1, "type": 0},
            "changes": [{
                "op": "mod", "path": "a", "kind": "file", "content": True, "mode": False,
                "from_encoding": "text", "to_encoding": "text", "from_exec": False, "to_exec": False,
                "from_size": 1, "to_size": 1, "from_sha256": sha(b"1"), "to_sha256": sha(b"2"),
            }],
        })

    def t_delete_subtree(d):
        l, r = os.path.join(d, "l"), os.path.join(d, "r")
        mkfile(f"{l}/old/a.txt", b"x")
        os.symlink("target", f"{l}/old/s")
        os.makedirs(r)
        check_json(l, r, {
            "summary": {"add": 0, "del": 3, "mod": 0, "type": 0},
            "changes": [
                {"op": "del", "path": "old", "kind": "dir"},
                {"op": "del", "path": "old/a.txt", "kind": "file", "encoding": "text", "exec": False, "size": 1, "sha256": sha(b"x")},
                {"op": "del", "path": "old/s", "kind": "link", "target": "target"},
            ],
        })

    def t_invalid_args(d):
        existing = os.path.join(d, "dir")
        os.makedirs(existing)
        afile = os.path.join(d, "file")
        mkfile(afile, b"hi")
        check_err([])
        check_err([existing])
        check_err([existing, existing, existing])
        check_err([existing, os.path.join(d, "missing")])
        check_err([existing, afile])

    suite = [
        ("identical", t_identical),
        ("trailing slashes", t_trailing_slashes),
        ("empty dirs", t_empty_dirs),
        ("sort dash vs slash", t_sort_order_dash_vs_slash),
        ("mode only change", t_mode_only_change),
        ("binary and nul", t_binary_and_nul),
        ("empty and large files", t_empty_and_large_files),
        ("dangling and loop symlinks", t_dangling_and_loop_symlinks),
        ("kind change no descend", t_kind_change_no_descend),
        ("deep nesting", t_deep_nesting),
        ("unicode names and content", t_unicode_names_and_content),
        ("root symlink allowed", t_root_symlink_allowed),
        ("delete subtree", t_delete_subtree),
        ("invalid args", t_invalid_args),
    ]

    for name, fn in suite:
        try:
            with tempfile.TemporaryDirectory() as d:
                fn(d)
        except (AssertionError, OSError, subprocess.TimeoutExpired, ValueError, KeyError, json.JSONDecodeError) as exc:
            yield name, False, str(exc)[:380]
        else:
            yield name, True, ""
