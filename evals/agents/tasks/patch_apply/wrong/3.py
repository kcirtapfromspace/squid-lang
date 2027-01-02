import os
import re
import stat
import sys

HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(?: .*)?$")
NO_NL = r"\ No newline at end of file"


def fail(reason):
    sys.stdout.write(f"ERR {reason}\n")
    sys.exit(1)


def valid_rel_path(p):
    if not p or p.startswith("/") or p.endswith("/") or "//" in p or "\\" in p or "\x00" in p:
        return False
    return all(part and part not in (".", "..") for part in p.split("/"))


def parse_patch(text):
    if not text or "\r" in text: fail("SYNTAX")
    if text.endswith("\n"): text = text[:-1]
    lines, i, files = text.split("\n"), 0, []
    n = len(lines)
    while i < n:
        if i + 1 >= n or not lines[i].startswith("--- ") or not lines[i + 1].startswith("+++ "): fail("SYNTAX")
        old_hdr, new_hdr = lines[i][4:], lines[i + 1][4:]
        i += 2
        if old_hdr == "/dev/null" and new_hdr == "/dev/null": fail("SYNTAX")
        if old_hdr == "/dev/null":
            if not new_hdr.startswith("b/"): fail("SYNTAX")
            op, path, bad_path = "CREATE", new_hdr[2:], not valid_rel_path(new_hdr[2:])
        elif new_hdr == "/dev/null":
            if not old_hdr.startswith("a/"): fail("SYNTAX")
            op, path, bad_path = "DELETE", old_hdr[2:], not valid_rel_path(old_hdr[2:])
        else:
            if not old_hdr.startswith("a/") or not new_hdr.startswith("b/"): fail("SYNTAX")
            op, path = "MODIFY", old_hdr[2:]
            bad_path = (old_hdr[2:] != new_hdr[2:]) or not valid_rel_path(path)
        hunks = []
        while i < n and lines[i].startswith("@@ "):
            m = HUNK_RE.match(lines[i])
            if not m: fail("SYNTAX")
            os_, oc = int(m.group(1)), int(m.group(2)) if m.group(2) is not None else 1
            ns, nc = int(m.group(3)), int(m.group(4)) if m.group(4) is not None else 1
            if max(os_, oc, ns, nc) > 10_000_000: fail("SYNTAX")
            i += 1
            old_lines, new_lines, added, removed = [], [], 0, 0
            old_no_nl = new_no_nl = False
            last_tag = None
            while i < n and not lines[i].startswith("@@ ") and not lines[i].startswith("--- "):
                ln = lines[i]; i += 1
                if ln == NO_NL:
                    if last_tag is None: fail("SYNTAX")
                    if last_tag in ("-", " "): old_no_nl = True
                    if last_tag in ("+", " "): new_no_nl = True
                    last_tag = None
                elif ln.startswith(" "): old_lines.append(ln[1:]); new_lines.append(ln[1:]); last_tag = " "
                elif ln.startswith("-"): old_lines.append(ln[1:]); removed += 1; last_tag = "-"
                elif ln.startswith("+"): new_lines.append(ln[1:]); added += 1; last_tag = "+"
                else: fail("SYNTAX")
            if len(old_lines) != oc or len(new_lines) != nc: fail("SYNTAX")
            hunks.append({"old_start": os_, "old_count": oc, "new_start": ns, "new_count": nc,
                          "old_lines": old_lines, "new_lines": new_lines, "added": added, "removed": removed,
                          "old_no_nl": old_no_nl, "new_no_nl": new_no_nl})
        if not hunks: fail("SYNTAX")
        files.append({"op": op, "path": path, "bad_path": bad_path, "hunks": hunks})
    if not files: fail("SYNTAX")
    return files


def check_no_symlinks(root, rel):
    cur, parts = root, rel.split("/")
    for idx, part in enumerate(parts):
        cur = os.path.join(cur, part)
        try: st = os.lstat(cur)
        except FileNotFoundError: return None
        if stat.S_ISLNK(st.st_mode): return "SYMLINK"
        if idx < len(parts) - 1 and not stat.S_ISDIR(st.st_mode): return "NOTDIR"
    return "OK"


def split_file_bytes(raw):
    if b"\x00" in raw: fail("BINARY")
    try: text = raw.decode("utf-8")
    except UnicodeDecodeError: fail("BINARY")
    if not text: return [], False, "\n"
    stripped = text.replace("\r\n", "")
    delim = "\r\n" if ("\r\n" in text and "\n" not in stripped and "\r" not in stripped) else "\n"
    ends_nl = text.endswith(delim)
    body = text[:-len(delim)] if ends_nl else text
    lines = [""] if (body == "" and ends_nl) else (body.split(delim) if body else [])
    return lines, ends_nl, delim


def join_file_bytes(lines, ends_nl, delim):
    return b"" if not lines else (delim.join(lines) + (delim if ends_nl else "")).encode("utf-8")


def apply_hunks(lines, ends_nl, hunks):
    cur, delta, min_pos = list(lines), 0, 0
    for h in hunks:
        os_, oc, nc = h["old_start"], h["old_count"], h["new_count"]
        if oc == 0: base = os_ + delta
        else:
            if os_ < 1: fail("CONTEXT")
            base = (os_ - 1) + delta
        # BUG: searches -k before +k instead of +k before -k
        offsets = [0] + [x for k in range(1, 51) for x in (-k, k)]
        matched = None
        for d in offsets:
            pos = base + d
            if pos < min_pos or pos + oc > len(cur) or cur[pos:pos + oc] != h["old_lines"]: continue
            at_end = pos + oc == len(cur)
            if h["old_no_nl"] and not (at_end and not ends_nl): continue
            if not h["old_no_nl"] and at_end and oc > 0 and not ends_nl: continue
            matched = pos; break
        if matched is None: fail("CONTEXT")
        old_len = len(cur)
        cur[matched:matched + oc] = h["new_lines"]
        if matched + oc == old_len:
            ends_nl = False if len(cur) == 0 else (not h["new_no_nl"] if (nc > 0 or oc > 0) else ends_nl)
        delta += nc - oc; min_pos = matched + nc
    return cur, ends_nl


def main():
    args = sys.argv[1:]
    if len(args) != 1 or not os.path.isdir(args[0]): fail("PATH")
    root = args[0]
    raw_patch = sys.stdin.buffer.read()
    if b"\x00" in raw_patch: fail("BINARY")
    try: patch_text = raw_patch.decode("utf-8")
    except UnicodeDecodeError: fail("BINARY")
    files = parse_patch(patch_text)
    seen_paths, plan = set(), []
    for f in files:
        op, path, hunks = f["op"], f["path"], f["hunks"]
        if f["bad_path"] or path in seen_paths or check_no_symlinks(root, path) in ("SYMLINK", "NOTDIR"): fail("PATH")
        seen_paths.add(path)
        full = os.path.join(root, path)
        exists = os.path.lexists(full)
        added, removed = sum(h["added"] for h in hunks), sum(h["removed"] for h in hunks)
        if op == "CREATE":
            if exists: fail("EXISTS")
            if len(hunks) != 1 or hunks[0]["old_start"] != 0 or hunks[0]["old_count"] != 0: fail("CONTEXT")
            nl = hunks[0]["new_lines"]
            plan.append(("CREATE", path, full, join_file_bytes(nl, len(nl) > 0 and not hunks[0]["new_no_nl"], "\n"), len(hunks), added, removed))
        else:
            if not exists: fail("MISSING")
            if not stat.S_ISREG(os.lstat(full).st_mode): fail("PATH")
            lines, ends_nl, delim = split_file_bytes(open(full, "rb").read())
            new_lines, new_ends_nl = apply_hunks(lines, ends_nl, hunks)
            if op == "DELETE":
                if len(new_lines) != 0: fail("DELETE")
                plan.append(("DELETE", path, full, None, len(hunks), added, removed))
            else:
                plan.append(("MODIFY", path, full, join_file_bytes(new_lines, new_ends_nl, delim), len(hunks), added, removed))
    for op, path, full, out_bytes, nh, added, removed in plan:
        if op == "DELETE": os.unlink(full)
        else:
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "wb") as fp: fp.write(out_bytes)
        sys.stdout.write(f"{op} {path} {nh} {added} {removed}\n")
    sys.stdout.write(f"OK {len(plan)}\n")


if __name__ == "__main__":
    main()
