import subprocess
import tempfile
import time


def scenarios():
    yield "empty index", [
        (["count"], "0\n"),
        (["search", "hello"], ""),
        (["search", "NOT hello"], ""),
        (["del", "x"], "ERR\n"),
    ]

    yield "basic add put del and stale postings", [
        (["add", "d1", "alpha beta gamma"], "OK\n"),
        (["add", "d1", "duplicate"], "ERR\n"),
        (["count"], "1\n"),
        (["search", "beta"], "d1\n"),
        (["put", "d1", "delta epsilon"], "OK\n"),
        (["search", "beta"], ""),
        (["search", "delta"], "d1\n"),
        (["del", "d1"], "OK\n"),
        (["count"], "0\n"),
        (["search", "delta"], ""),
    ]

    yield "unicode case folding and tokenization", [
        (["add", "fr", "CAFÉ naïve 2026!"], "OK\n"),
        (["add", "ru", "ПРИВЕТ мир"], "OK\n"),
        (["add", "gr", "ΑΛΦΑ βήτα"], "OK\n"),
        (["add", "jp", "東京-2026"], "OK\n"),
        (["search", "café"], "fr\n"),
        (["search", "NAÏVE AND 2026"], "fr\n"),
        (["search", "привет"], "ru\n"),
        (["search", "αλφα"], "gr\n"),
        (["search", '"東京 2026"'], "jp\n"),
    ]

    yield "boolean precedence and parens", [
        (["add", "a", "cat"], "OK\n"),
        (["add", "b", "dog"], "OK\n"),
        (["add", "c", "cat bird"], "OK\n"),
        (["add", "d", "dog bird"], "OK\n"),
        (["add", "e", ""], "OK\n"),
        # AND binds tighter than OR: cat OR dog AND bird == cat OR (dog AND bird) -> matches c, d (2 terms), a (1 term)
        (["search", "cat OR dog AND bird"], "c\nd\na\n"),
        # Explicit parens override: (cat OR dog) AND bird -> c, d
        (["search", "(cat OR dog) AND bird"], "c\nd\n"),
        # Pure NOT includes empty document e!
        (["search", "NOT (cat OR dog)"], "e\n"),
        # Double NOT
        (["search", "NOT NOT bird"], "c\nd\n"),
    ]

    yield "quoted phrases exact order and punctuation", [
        (["add", "p1", "red, blue! green."], "OK\n"),
        (["add", "p2", "green blue red"], "OK\n"),
        (["add", "p3", "red green blue"], "OK\n"),
        (["add", "p4", "and or not keywords"], "OK\n"),
        (["search", '"red blue"'], "p1\n"),
        (["search", '"blue green"'], "p1\n"),
        (["search", '"red green"'], "p3\n"),
        # Boolean keywords inside quotes are ordinary tokens!
        (["search", '"and or not"'], "p4\n"),
    ]

    yield "bm25 tf and length normalization", [
        # short2 (tf=2, dl=2) > short1 (tf=1, dl=2) > long2 (tf=2, dl=10) under BM25 b=0.75
        (["add", "long2", "rust rust pad pad pad pad pad pad pad pad"], "OK\n"),
        (["add", "short2", "rust rust"], "OK\n"),
        (["add", "short1", "rust pad"], "OK\n"),
        (["add", "other", "python go"], "OK\n"),
        (["search", "rust"], "short2\nshort1\nlong2\n"),
    ]

    yield "bm25 idf rare term outweighs common term", [
        (["add", "d1", "common word"], "OK\n"),
        (["add", "d2", "common word"], "OK\n"),
        (["add", "d3", "common word"], "OK\n"),
        (["add", "d4", "common common"], "OK\n"),
        (["add", "d5", "rare x"], "OK\n"),
        # d5 has rare term (df=1 -> high IDF); d4 has common term (df=4 -> low IDF)
        (["search", "common OR rare", "2"], "d5\nd4\n"),
    ]

    yield "bm25 overlapping phrase tf and dedup query leaves", [
        # "aa aa" occurs 3 times (positions 0,1,2) in d_many vs 1 time in d_one; equal doc lengths!
        (["add", "d_one", "aa aa xx yy"], "OK\n"),
        (["add", "d_many", "aa aa aa aa"], "OK\n"),
        (["search", '"aa aa"'], "d_many\nd_one\n"),
        # Duplicate term in query must not double-weight one term over another
        (["add", "t1", "rare1 filler"], "OK\n"),
        (["add", "t2", "common1 filler"], "OK\n"),
        (["add", "t3", "common1 other"], "OK\n"),
        (["add", "t4", "common1 extra"], "OK\n"),
        (["search", "common1 OR common1 OR common1 OR rare1", "2"], "t1\nt2\n"),
    ]

    yield "deterministic tie breaking and limit", [
        (["add", "doc_b", "same text"], "OK\n"),
        (["add", "doc_a", "same text"], "OK\n"),
        (["add", "doc_10", "same text"], "OK\n"),
        (["add", "doc_2", "same text"], "OK\n"),
        # Exact BM25 tie -> ascending UTF-8 byte order: doc_10 < doc_2 < doc_a < doc_b
        (["search", "same"], "doc_10\ndoc_2\ndoc_a\ndoc_b\n"),
        (["search", "same", "2"], "doc_10\ndoc_2\n"),
    ]

    yield "not branch does not contribute to bm25 score", [
        (["add", "z_doc", "hello world"], "OK\n"),
        (["add", "a_doc", "hello world"], "OK\n"),
        (["add", "c_doc", "hello evil"], "OK\n"),
        (["search", "hello AND NOT evil"], "a_doc\nz_doc\n"),
    ]

    yield "invalid commands ids limits and queries", [
        (["add", "ok_1", "alpha beta"], "OK\n"),
        (["add", "", "x"], "ERR\n"),
        (["add", "bad id", "x"], "ERR\n"),
        (["add", "bad/id", "x"], "ERR\n"),
        (["add", "a" * 65, "x"], "ERR\n"),
        (["search", ""], "ERR\n"),
        (["search", "alpha beta"], "ERR\n"),
        (["search", "AND alpha"], "ERR\n"),
        (["search", "alpha OR"], "ERR\n"),
        (["search", '""'], "ERR\n"),
        (["search", '"unclosed'], "ERR\n"),
        (["search", '"!!!"'], "ERR\n"),
        (["search", "foo-bar"], "ERR\n"),
        (["search", "(alpha"], "ERR\n"),
        (["search", "alpha", "0"], "ERR\n"),
        (["search", "alpha", "01"], "ERR\n"),
        (["search", "alpha", "1001"], "ERR\n"),
        (["bogus"], "ERR\n"),
        (["count"], "1\n"),
    ]


def tests(run):
    deadline = time.monotonic() + 55

    def budget():
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError("suite timeout")
        return min(3, left)

    for name, steps in scenarios():
        try:
            with tempfile.TemporaryDirectory() as cwd:
                for argv, expected in steps:
                    p = run(argv, b"", cwd=cwd, timeout=budget())
                    got = (p.code, p.out, p.err)
                    want = (0, expected.encode("utf-8"), b"")
                    if got != want:
                        raise AssertionError(f"{argv!r}: expected {want!r}, got {got!r}"[:380])
        except (AssertionError, OSError, subprocess.TimeoutExpired, ValueError) as exc:
            yield name, False, str(exc)
        else:
            yield name, True, ""
