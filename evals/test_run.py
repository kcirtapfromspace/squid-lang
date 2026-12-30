"""Offline harness checks. Run with python3 evals/test_run.py."""
import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import run


class Trial(unittest.TestCase):
    def test_order(self):
        calls = []

        def execute(cmd, source, target):
            calls.append(cmd)
            return len(calls), 123

        a, b = {}, {}
        with patch.object(run, "execute", execute):
            run.measure([(a, "A", None), (b, "B", None)], Path("."),
                        SimpleNamespace(rounds=2, force=True))
        self.assertEqual(calls, list("ABBA"))
        self.assertEqual(a, {"ns": [1, 4], "rss": [123, 123]})
        self.assertEqual(run.iqr([4, 1, 3, 2]), 1.5)

    def test_wrong_answer_is_retained_but_never_timed(self):
        rows = []
        run.TMP.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=run.TMP) as work:
            opts = SimpleNamespace(quick=True, only=None, rounds=2, force=True)
            bad = (dict(language="wrong"), [run.sys.executable, "-c", "print(1)"])
            with patch.object(run, "execute", wraps=run.execute) as execute:
                run.speed("nbody", [bad], Path(work), opts, rows)
                self.assertEqual(execute.call_count, 1)
        self.assertIn("error", rows[0])
        self.assertNotIn("ns", rows[0])

    def test_json(self):
        self.assertEqual(run.json_value('{"x": 2, "y": null}'),
                         run.json_value('{"y": null, "x": 2.0}'))
        self.assertNotEqual(run.json_value("true"), run.json_value("1"))
        with self.assertRaises(ValueError):
            run.json_value('{"x":1,"x":2}')

    def test_losses_first(self):
        rows = [
            dict(name=case, language=lang, ns=times, rss=[100]*len(times))
            for case, squid in [("win",[1,1]), ("tie",[9,12]), ("loss",[40,40])]
            for lang, times in [("rust-checked",[10,10]), ("squid",squid)]
        ]
        result = dict(rows=rows, versions={}, date="test", machine="test",
                      rounds=2, diagnostic=True)
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            run.report(json.loads(json.dumps(result)))
        table = buffer.getvalue()
        self.assertLess(table.index("|loss|"), table.index("|win|"))
        self.assertIn("|same|", table)

    def test_busy(self):
        with patch.object(run.os, "cpu_count", return_value=8):
            self.assertTrue(run.busy(6))
            self.assertFalse(run.busy(0.1))


if __name__ == "__main__":
    unittest.main()
