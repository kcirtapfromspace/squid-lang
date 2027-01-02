import hashlib
import json
import os
import stat
import sys


def classify(full):
    st = os.lstat(full)
    mode = st.st_mode
    if stat.S_ISLNK(mode):
        return "link", {"target": os.readlink(full)}
    if stat.S_ISDIR(mode):
        return "dir", {}
    if stat.S_ISREG(mode):
        with open(full, "rb") as f:
            raw = f.read()
        try:
            raw.decode("utf-8")
            is_text = b"\x00" not in raw
        except UnicodeDecodeError:
            is_text = False
        return "file", {
            "encoding": "text" if is_text else "binary",
            "exec": bool(mode & stat.S_IXUSR),
            "size": len(raw),
            "sha256": hashlib.sha256(raw).hexdigest(),
            "_raw": raw,
        }
    return "other", {}


def list_dir(path):
    return sorted(os.listdir(path), key=lambda s: s.encode("utf-8"))


def emit_subtree(op, root, rel, changes):
    full = os.path.join(root, rel)
    kind, info = classify(full)
    if kind == "dir":
        changes.append({"op": op, "path": rel, "kind": "dir"})
        for name in list_dir(full):
            emit_subtree(op, root, f"{rel}/{name}", changes)
    elif kind == "link":
        changes.append({"op": op, "path": rel, "kind": "link", "target": info["target"]})
    elif kind == "file":
        changes.append({
            "op": op,
            "path": rel,
            "kind": "file",
            "encoding": info["encoding"],
            "exec": info["exec"],
            "size": info["size"],
            "sha256": info["sha256"],
        })


def diff_dirs(left_root, right_root, rel_prefix, changes):
    l_dir = os.path.join(left_root, rel_prefix) if rel_prefix else left_root
    r_dir = os.path.join(right_root, rel_prefix) if rel_prefix else right_root
    l_names = set(os.listdir(l_dir))
    r_names = set(os.listdir(r_dir))
    for name in sorted(l_names | r_names, key=lambda s: s.encode("utf-8")):
        rel = f"{rel_prefix}/{name}" if rel_prefix else name
        in_l = name in l_names
        in_r = name in r_names
        if in_l and not in_r:
            emit_subtree("del", left_root, rel, changes)
        elif in_r and not in_l:
            emit_subtree("add", right_root, rel, changes)
        else:
            lk, li = classify(os.path.join(left_root, rel))
            rk, ri = classify(os.path.join(right_root, rel))
            if lk != rk:
                changes.append({"op": "type", "path": rel, "from": lk, "to": rk})
            elif lk == "dir":
                diff_dirs(left_root, right_root, rel, changes)
            elif lk == "link":
                if li["target"] != ri["target"]:
                    changes.append({
                        "op": "mod",
                        "path": rel,
                        "kind": "link",
                        "from": li["target"],
                        "to": ri["target"],
                    })
            elif lk == "file":
                content = li["_raw"] != ri["_raw"]
                mode = li["exec"] != ri["exec"]
                if content or mode:
                    changes.append({
                        "op": "mod",
                        "path": rel,
                        "kind": "file",
                        "content": content,
                        "mode": mode,
                        "from_encoding": li["encoding"],
                        "to_encoding": ri["encoding"],
                        "from_exec": li["exec"],
                        "to_exec": ri["exec"],
                        "from_size": li["size"],
                        "to_size": ri["size"],
                        "from_sha256": li["sha256"],
                        "to_sha256": ri["sha256"],
                    })


def main():
    args = sys.argv[1:]
    if len(args) != 2:
        sys.stdout.write("ERR\n")
        sys.exit(2)
    left, right = args[0], args[1]
    if not (os.path.isdir(left) and os.path.isdir(right)):
        sys.stdout.write("ERR\n")
        sys.exit(2)
    changes = []
    diff_dirs(left, right, "", changes)
    changes.sort(key=lambda c: c["path"].encode("utf-8"))
    summary = {"add": 0, "del": 0, "mod": 0, "type": 0}
    for c in changes:
        summary[c["op"]] += 1
    sys.stdout.write(json.dumps({"summary": summary, "changes": changes}, separators=(",", ":"), ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
