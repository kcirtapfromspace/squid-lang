import os
import subprocess
import tempfile
import time


def mkfile(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def rd(path):
    with open(path, "rb") as f:
        return f.read()


def tests(run):
    deadline = time.monotonic() + 55

    def budget():
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError("suite timeout")
        return min(4, left)

    def check(root, patch, want_code, want_out):
        data = patch if isinstance(patch, bytes) else patch.encode("utf-8")
        p = run([root], data, timeout=budget())
        got = (p.code, p.out, p.err)
        want = (want_code, want_out.encode("utf-8"), b"")
        if got != want:
            raise AssertionError(f"expected {want!r}, got {got!r}"[:380])

    def t_basic_modify_multi_hunk(d):
        mkfile(f"{d}/a.txt", b"1\n2\n3\n4\n5\n6\n7\n8\n")
        patch = (
            "--- a/a.txt\n+++ b/a.txt\n"
            "@@ -1,3 +1,4 @@\n 1\n-2\n+two\n+two_b\n 3\n"
            "@@ -6,3 +7,2 @@\n 6\n-7\n 8\n"
        )
        check(d, patch, 0, "MODIFY a.txt 2 2 2\nOK 1\n")
        assert rd(f"{d}/a.txt") == b"1\ntwo\ntwo_b\n3\n4\n5\n6\n8\n"

    def t_offset_search_positive_and_negative(d):
        # Target line shifted down by +3 lines from hunk header
        mkfile(f"{d}/f.txt", b"pad1\npad2\npad3\nalpha\nbeta\ngamma\n")
        patch = "--- a/f.txt\n+++ b/f.txt\n@@ -1,3 +1,3 @@\n alpha\n-beta\n+BETA\n gamma\n"
        check(d, patch, 0, "MODIFY f.txt 1 1 1\nOK 1\n")
        assert rd(f"{d}/f.txt") == b"pad1\npad2\npad3\nalpha\nBETA\ngamma\n"

    def t_offset_tie_break_prefers_plus_over_minus(d):
        # Identical blocks at lines 1..2 (offset -2 from line 3) and lines 5..6 (offset +2 from line 3):
        # Order is 0, +1, -1, +2, -2 -> MUST pick +2 (lines 5..6)!
        mkfile(f"{d}/t.txt", b"k\nv\nx\ny\nk\nv\n")
        patch = "--- a/t.txt\n+++ b/t.txt\n@@ -3,2 +3,2 @@\n k\n-v\n+V\n"
        check(d, patch, 0, "MODIFY t.txt 1 1 1\nOK 1\n")
        assert rd(f"{d}/t.txt") == b"k\nv\nx\ny\nk\nV\n"

    def t_offset_beyond_50_fails(d):
        body = "".join(f"p{i}\n" for i in range(55)) + "target\nend\n"
        mkfile(f"{d}/far.txt", body.encode())
        patch = "--- a/far.txt\n+++ b/far.txt\n@@ -1,2 +1,2 @@\n-target\n+HIT\n end\n"
        check(d, patch, 1, "ERR CONTEXT\n")
        assert rd(f"{d}/far.txt") == body.encode()

    def t_crlf_preservation(d):
        mkfile(f"{d}/win.txt", b"a\r\nb\r\nc\r\n")
        patch = "--- a/win.txt\n+++ b/win.txt\n@@ -1,3 +1,4 @@\n a\n-b\n+B1\n+B2\n c\n"
        check(d, patch, 0, "MODIFY win.txt 1 2 1\nOK 1\n")
        assert rd(f"{d}/win.txt") == b"a\r\nB1\r\nB2\r\nc\r\n"

    def t_no_newline_eof_both_ways(d):
        mkfile(f"{d}/n.txt", b"a\nb")
        p1 = "--- a/n.txt\n+++ b/n.txt\n@@ -1,2 +1,2 @@\n a\n-b\n\\ No newline at end of file\n+B\n"
        check(d, p1, 0, "MODIFY n.txt 1 1 1\nOK 1\n")
        assert rd(f"{d}/n.txt") == b"a\nB\n"
        # Now mismatching no-newline expectation must fail!
        p_bad = "--- a/n.txt\n+++ b/n.txt\n@@ -1,2 +1,2 @@\n a\n-B\n\\ No newline at end of file\n+C\n"
        check(d, p_bad, 1, "ERR CONTEXT\n")
        assert rd(f"{d}/n.txt") == b"a\nB\n"
        # Remove trailing newline cleanly
        p2 = "--- a/n.txt\n+++ b/n.txt\n@@ -1,2 +1,2 @@\n a\n-B\n+C\n\\ No newline at end of file\n"
        check(d, p2, 0, "MODIFY n.txt 1 1 1\nOK 1\n")
        assert rd(f"{d}/n.txt") == b"a\nC"

    def t_create_and_delete(d):
        mkfile(f"{d}/gone.txt", b"bye\nnow\n")
        patch = (
            "--- /dev/null\n+++ b/sub/new.txt\n@@ -0,0 +1,2 @@\n+hello\n+world\n"
            "--- a/gone.txt\n+++ /dev/null\n@@ -1,2 +0,0 @@\n-bye\n-now\n"
        )
        check(d, patch, 0, "CREATE sub/new.txt 1 2 0\nDELETE gone.txt 1 0 2\nOK 2\n")
        assert rd(f"{d}/sub/new.txt") == b"hello\nworld\n"
        assert not os.path.exists(f"{d}/gone.txt")

    def t_atomic_rollback_on_later_failure(d):
        mkfile(f"{d}/ok1.txt", b"keep\n")
        mkfile(f"{d}/ok2.txt", b"stay\n")
        patch = (
            "--- /dev/null\n+++ b/created_dir/new.txt\n@@ -0,0 +1,1 @@\n+hi\n"
            "--- a/ok1.txt\n+++ b/ok1.txt\n@@ -1 +1 @@\n-keep\n+changed\n"
            "--- a/ok2.txt\n+++ b/ok2.txt\n@@ -1 +1 @@\n-WRONG\n+fail\n"
        )
        check(d, patch, 1, "ERR CONTEXT\n")
        assert rd(f"{d}/ok1.txt") == b"keep\n"
        assert rd(f"{d}/ok2.txt") == b"stay\n"
        assert not os.path.exists(f"{d}/created_dir")

    def t_binary_target_and_patch_rejected(d):
        mkfile(f"{d}/good.txt", b"a\n")
        mkfile(f"{d}/bin.dat", b"a\x00b\n")
        patch1 = (
            "--- a/good.txt\n+++ b/good.txt\n@@ -1 +1 @@\n-a\n+b\n"
            "--- a/bin.dat\n+++ b/bin.dat\n@@ -1 +1 @@\n-a\n+b\n"
        )
        check(d, patch1, 1, "ERR BINARY\n")
        assert rd(f"{d}/good.txt") == b"a\n"
        # Invalid UTF-8 in target file
        mkfile(f"{d}/badu.txt", b"\xff\xfe\n")
        patch2 = "--- a/badu.txt\n+++ b/badu.txt\n@@ -1 +1 @@\n-a\n+b\n"
        check(d, patch2, 1, "ERR BINARY\n")
        # NUL or invalid UTF-8 in patch stdin
        check(d, b"--- a/good.txt\n+++ b/good.txt\n@@ -1 +1 @@\n-a\n+\x00\n", 1, "ERR BINARY\n")
        check(d, b"--- a/good.txt\n+++ b/good.txt\n@@ -1 +1 @@\n-a\n+\xff\n", 1, "ERR BINARY\n")

    def t_path_traversal_and_symlink_rejected(d):
        mkfile(f"{d}/real.txt", b"x\n")
        os.symlink("real.txt", f"{d}/link.txt")
        os.makedirs(f"{d}/realdir")
        os.symlink("realdir", f"{d}/dirlink")
        check(d, "--- /dev/null\n+++ b/../escape.txt\n@@ -0,0 +1 @@\n+x\n", 1, "ERR PATH\n")
        check(d, "--- a/link.txt\n+++ b/link.txt\n@@ -1 +1 @@\n-x\n+y\n", 1, "ERR PATH\n")
        check(d, "--- /dev/null\n+++ b/dirlink/new.txt\n@@ -0,0 +1 @@\n+y\n", 1, "ERR PATH\n")
        assert rd(f"{d}/real.txt") == b"x\n"

    def t_duplicate_file_in_patch(d):
        mkfile(f"{d}/a.txt", b"1\n2\n")
        patch = (
            "--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-1\n+one\n"
            "--- a/a.txt\n+++ b/a.txt\n@@ -2 +2 @@\n-2\n+two\n"
        )
        check(d, patch, 1, "ERR PATH\n")
        assert rd(f"{d}/a.txt") == b"1\n2\n"

    def t_partial_delete_rejected(d):
        mkfile(f"{d}/a.txt", b"line1\nline2\n")
        patch = "--- a/a.txt\n+++ /dev/null\n@@ -1,1 +0,0 @@\n-line1\n"
        check(d, patch, 1, "ERR DELETE\n")
        assert rd(f"{d}/a.txt") == b"line1\nline2\n"

    def t_create_existing_rejected(d):
        mkfile(f"{d}/a.txt", b"old\n")
        patch = "--- /dev/null\n+++ b/a.txt\n@@ -0,0 +1 @@\n+new\n"
        check(d, patch, 1, "ERR EXISTS\n")
        assert rd(f"{d}/a.txt") == b"old\n"

    def t_insert_into_empty_and_zero_old_count(d):
        mkfile(f"{d}/e.txt", b"")
        p1 = "--- a/e.txt\n+++ b/e.txt\n@@ -0,0 +1,2 @@\n+first\n+second\n"
        check(d, p1, 0, "MODIFY e.txt 1 2 0\nOK 1\n")
        assert rd(f"{d}/e.txt") == b"first\nsecond\n"
        # Insert after line 1 with old_count=0
        p2 = "--- a/e.txt\n+++ b/e.txt\n@@ -1,0 +2,1 @@\n+mid\n"
        check(d, p2, 0, "MODIFY e.txt 1 1 0\nOK 1\n")
        assert rd(f"{d}/e.txt") == b"first\nmid\nsecond\n"

    def t_syntax_and_hunk_count_errors(d):
        mkfile(f"{d}/a.txt", b"x\n")
        check(d, "", 1, "ERR SYNTAX\n")
        check(d, "--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,1 @@\n-x\n+y\n", 1, "ERR SYNTAX\n")
        check(d, "--- a/a.txt\r\n+++ b/a.txt\r\n@@ -1 +1 @@\r\n-x\r\n+y\r\n", 1, "ERR SYNTAX\n")
        # Overlapping / out-of-order hunks
        mkfile(f"{d}/o.txt", b"a\nb\nc\n")
        check(d, "--- a/o.txt\n+++ b/o.txt\n@@ -2,2 +2,2 @@\n-b\n+B\n c\n@@ -1,2 +1,2 @@\n a\n-b\n+X\n", 1, "ERR CONTEXT\n")
        assert rd(f"{d}/o.txt") == b"a\nb\nc\n"

    def t_bad_root_args(d):
        p = run([os.path.join(d, "nope")], b"--- /dev/null\n+++ b/a\n@@ -0,0 +1 @@\n+x\n", timeout=budget())
        if (p.code, p.out, p.err) != (1, b"ERR PATH\n", b""):
            raise AssertionError(f"bad root failed: {(p.code, p.out, p.err)!r}")
        p2 = run([], b"", timeout=budget())
        if (p2.code, p2.out, p2.err) != (1, b"ERR PATH\n", b""):
            raise AssertionError(f"no args failed: {(p2.code, p2.out, p2.err)!r}")

    suite = [
        ("basic modify multi hunk", t_basic_modify_multi_hunk),
        ("offset search", t_offset_search_positive_and_negative),
        ("offset tie break plus before minus", t_offset_tie_break_prefers_plus_over_minus),
        ("offset beyond 50 fails", t_offset_beyond_50_fails),
        ("crlf preservation", t_crlf_preservation),
        ("no newline eof", t_no_newline_eof_both_ways),
        ("create and delete", t_create_and_delete),
        ("atomic rollback", t_atomic_rollback_on_later_failure),
        ("binary rejected", t_binary_target_and_patch_rejected),
        ("path traversal and symlink", t_path_traversal_and_symlink_rejected),
        ("duplicate file", t_duplicate_file_in_patch),
        ("partial delete rejected", t_partial_delete_rejected),
        ("create existing rejected", t_create_existing_rejected),
        ("empty and zero old count", t_insert_into_empty_and_zero_old_count),
        ("syntax and overlap errors", t_syntax_and_hunk_count_errors),
        ("bad root args", t_bad_root_args),
    ]

    for name, fn in suite:
        try:
            with tempfile.TemporaryDirectory() as d:
                fn(d)
        except (AssertionError, OSError, subprocess.TimeoutExpired, ValueError) as exc:
            yield name, False, str(exc)[:380]
        else:
            yield name, True, ""
