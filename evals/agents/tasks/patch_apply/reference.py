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
    for part in p.split("/"):
        if not part or part in (".", ".."):
            return False
    return True


def parse_patch(text):
    if not text or "\r" in text:
        fail("SYNTAX")
    if text.endswith("\n"):
        text = text[:-1]
    lines = text.split("\n")
    i = 0
    n = len(lines)
    files = []
    while i < n:
        if i + 1 >= n or not lines[i].startswith("--- ") or not lines[i + 1].startswith("+++ "):
            fail("SYNTAX")
        old_hdr = lines[i][4:]
        new_hdr = lines[i + 1][4:]
        i += 2
        if old_hdr == "/dev/null" and new_hdr == "/dev/null":
            fail("SYNTAX")
        if old_hdr == "/dev/null":
            if not new_hdr.startswith("b/"):
                fail("SYNTAX")
            op, path = "CREATE", new_hdr[2:]
            bad_path = not valid_rel_path(path)
        elif new_hdr == "/dev/null":
            if not old_hdr.startswith("a/"):
                fail("SYNTAX")
            op, path = "DELETE", old_hdr[2:]
            bad_path = not valid_rel_path(path)
        else:
            if not old_hdr.startswith("a/") or not new_hdr.startswith("b/"):
                fail("SYNTAX")
            op = "MODIFY"
            p_old, p_new = old_hdr[2:], new_hdr[2:]
            path = p_old
            bad_path = (p_old != p_new) or (not valid_rel_path(p_old))
        hunks = []
        while i < n and lines[i].startswith("@@ "):
            m = HUNK_RE.match(lines[i])
            if not m:
                fail("SYNTAX")
            os_ = int(m.group(1))
            oc = int(m.group(2)) if m.group(2) is not None else 1
            ns = int(m.group(3))
            nc = int(m.group(4)) if m.group(4) is not None else 1
            if max(os_, oc, ns, nc) > 10_000_000:
                fail("SYNTAX")
            i += 1
            old_lines, new_lines = [], []
            added = removed = 0
            old_no_nl = new_no_nl = False
            last_tag = None
            while i < n and not lines[i].startswith("@@ ") and not lines[i].startswith("--- "):
                ln = lines[i]
                i += 1
                if ln == NO_NL:
                    if last_tag is None:
                        fail("SYNTAX")
                    if last_tag in ("-", " "):
                        old_no_nl = True
                    if last_tag in ("+", " "):
                        new_no_nl = True
                    last_tag = None
                elif ln.startswith(" "):
                    old_lines.append(ln[1:])
                    new_lines.append(ln[1:])
                    last_tag = " "
                elif ln.startswith("-"):
                    old_lines.append(ln[1:])
                    removed += 1
                    last_tag = "-"
                elif ln.startswith("+"):
                    new_lines.append(ln[1:])
                    added += 1
                    last_tag = "+"
                else:
                    fail("SYNTAX")
            if len(old_lines) != oc or len(new_lines) != nc:
                fail("SYNTAX")
            hunks.append({
                "old_start": os_, "old_count": oc, "new_start": ns, "new_count": nc,
                "old_lines": old_lines, "new_lines": new_lines,
                "added": added, "removed": removed,
                "old_no_nl": old_no_nl, "new_no_nl": new_no_nl,
            })
        if not hunks:
            fail("SYNTAX")
        files.append({"op": op, "path": path, "bad_path": bad_path, "hunks": hunks})
    if not files:
        fail("SYNTAX")
    return files


def check_no_symlinks(root, rel):
    cur = root
    parts = rel.split("/")
    for idx, part in enumerate(parts):
        cur = os.path.join(cur, part)
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            return None
        if stat.S_ISLNK(st.st_mode):
            return "SYMLINK"
        if idx < len(parts) - 1 and not stat.S_ISDIR(st.st_mode):
            return "NOTDIR"
    return "OK"


def split_file_bytes(raw):
    if b"\x00" in raw:
        fail("BINARY")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        fail("BINARY")
    if not text:
        return [], False, "\n"
    has_crlf = "\r\n" in text
    stripped = text.replace("\r\n", "")
    is_crlf = has_crlf and ("\n" not in stripped) and ("\r" not in stripped)
    delim = "\r\n" if is_crlf else "\n"
    ends_nl = text.endswith(delim)
    body = text[:-len(delim)] if ends_nl else text
    lines = body.split(delim) if body or ends_nl else []
    if body == "" and ends_nl:
        lines = [""]
    return lines, ends_nl, delim


def join_file_bytes(lines, ends_nl, delim):
    if not lines:
        return b""
    s = delim.join(lines) + (delim if ends_nl else "")
    return s.encode("utf-8")


def apply_hunks(lines, ends_nl, hunks):
    cur = list(lines)
    delta = 0
    min_pos = 0
    for h in hunks:
        os_, oc, nc = h["old_start"], h["old_count"], h["new_count"]
        if oc == 0:
            base = os_ + delta
        else:
            if os_ < 1:
                fail("CONTEXT")
            base = (os_ - 1) + delta
        offsets = [0]
        for k in range(1, 51):
            offsets.append(k)
            offsets.append(-k)
        matched = None
        for d in offsets:
            pos = base + d
            if pos < min_pos or pos + oc > len(cur):
                continue
            if cur[pos:pos + oc] != h["old_lines"]:
                continue
            at_end = (pos + oc == len(cur))
            if h["old_no_nl"]:
                if not (at_end and not ends_nl):
                    continue
            elif at_end and oc > 0:
                if not ends_nl:
                    continue
            matched = pos
            break
        if matched is None:
            fail("CONTEXT")
        old_len = len(cur)
        cur[matched:matched + oc] = h["new_lines"]
        if matched + oc == old_len:
            if len(cur) == 0:
                ends_nl = False
            elif nc > 0 or oc > 0:
                ends_nl = not h["new_no_nl"]
        delta += nc - oc
        min_pos = matched + nc
    return cur, ends_nl


def main():
    args = sys.argv[1:]
    if len(args) != 1 or not os.path.isdir(args[0]):
        fail("PATH")
    root = args[0]
    raw_patch = sys.stdin.buffer.read()
    if b"\x00" in raw_patch:
        fail("BINARY")
    try:
        patch_text = raw_patch.decode("utf-8")
    except UnicodeDecodeError:
        fail("BINARY")
    files = parse_patch(patch_text)

    seen_paths = set()
    plan = []
    for f in files:
        op, path, hunks = f["op"], f["path"], f["hunks"]
        if f["bad_path"] or path in seen_paths:
            fail("PATH")
        seen_paths.add(path)
        sym_status = check_no_symlinks(root, path)
        if sym_status in ("SYMLINK", "NOTDIR"):
            fail("PATH")
        full = os.path.join(root, path)
        exists = os.path.lexists(full)
        added = sum(h["added"] for h in hunks)
        removed = sum(h["removed"] for h in hunks)

        if op == "CREATE":
            if exists:
                fail("EXISTS")
            if len(hunks) != 1 or hunks[0]["old_start"] != 0 or hunks[0]["old_count"] != 0:
                fail("CONTEXT")
            new_lines = hunks[0]["new_lines"]
            ends_nl = (len(new_lines) > 0) and (not hunks[0]["new_no_nl"])
            out_bytes = join_file_bytes(new_lines, ends_nl, "\n")
            plan.append(("CREATE", path, full, out_bytes, len(hunks), added, removed))
        else:
            if not exists:
                fail("MISSING")
            st = os.lstat(full)
            if not stat.S_ISREG(st.st_mode):
                fail("PATH")
            with open(full, "rb") as fp:
                orig = fp.read()
            lines, ends_nl, delim = split_file_bytes(orig)
            new_lines, new_ends_nl = apply_hunks(lines, ends_nl, hunks)
            if op == "DELETE":
                if len(new_lines) != 0:
                    fail("DELETE")
                plan.append(("DELETE", path, full, None, len(hunks), added, removed))
            else:
                out_bytes = join_file_bytes(new_lines, new_ends_nl, delim)
                plan.append(("MODIFY", path, full, out_bytes, len(hunks), added, removed))

    # Commit phase
    for op, path, full, out_bytes, nh, added, removed in plan:
        if op == "DELETE":
            os.unlink(full)
        else:
            parent = os.path.dirname(full)
            if parent:
                os.makedirs(parent, exist_ok=True)
            with open(full, "wb") as fp:
                fp.write(out_bytes)
        sys.stdout.write(f"{op} {path} {nh} {added} {removed}\n")
    sys.stdout.write(f"OK {len(plan)}\n")


if __name__ == "__main__":
    main()
