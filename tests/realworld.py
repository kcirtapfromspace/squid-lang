"""Focused checks for bench/realworld. No external apps or compilers required."""
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bench/realworld"))
from run import Side, execute
from workloads import render


class Suite(unittest.TestCase):
    def setUp(self):
        (ROOT / "tmp").mkdir(exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=ROOT / "tmp")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_missing_input_report(self):
        target = self.root / "result.json"
        result = subprocess.run([sys.executable, ROOT / "bench/realworld/run.py",
                                 sys.executable, sys.executable, "--skip-self",
                                 "--spotter", self.root / "missing", "--json", target],
                                capture_output=True)
        self.assertEqual(result.returncode, 1)
        report = json.loads(target.read_text())
        self.assertEqual(report["schema"], 1)
        self.assertEqual(report["status"], "failed")
        self.assertIn("missing input", report["error"])

    def test_bad_exit(self):
        with self.assertRaisesRegex(ValueError, "exited 3"):
            execute([sys.executable, "-c", "raise SystemExit(3)"], self.root, os.environ)

    def test_bad_failure(self):
        side = Side.__new__(Side)
        side.run = lambda *a, **kw: '{"test":"inline","ok":false,"message":"other failure"}'
        with self.assertRaisesRegex(ValueError, "wrong failure"):
            side.test("broken", "cc", "wrong1")

    def test_renderer_mismatch(self):
        # Exercise the actual renderer adapter, including cross-side comparison.
        answers = {}
        for i in range(2):
            side = Side.__new__(Side)
            side.root, side.answers, side.rows, side.env = self.root, answers, {}, os.environ
            script = self.root / "fake.py"
            script.write_text('import pathlib, sys\n'
                              'pathlib.Path(sys.argv[2]).write_bytes(bytes.fromhex('
                              '"89504e470d0a1a0a49454e44ae426082"))\n'
                              f'print("frame 1", "{i}" * 64)\n')
            if not i:
                render(side, sys.executable, script, 1, True)
            else:
                with self.assertRaisesRegex(ValueError, "output mismatch: frames"):
                    render(side, sys.executable, script, 1, True)


class RecordedRun(unittest.TestCase):
    @unittest.skipUnless(os.getenv("REALWORLD_REPORT"), "optional local result")
    def test_report(self):
        report = json.loads(Path(os.environ["REALWORLD_REPORT"]).read_text())
        self.assertEqual((report["schema"], report["status"]), (1, "ok"))
        self.assertEqual(len(report["compilers"]), 2)
        options = report["options"]
        pairs = report["pairs"]
        self.assertEqual(len(pairs), options["pairs"])
        for i, pair in enumerate(pairs):
            self.assertEqual(pair["order"], [i % 2, 1 - i % 2])
            self.assertIn(f"wrong{i + 1}", report["outputs"])
            for side in pair["rows"]:
                self.assertEqual(side.keys(), report["medians"].keys())
                phases = ("broken.build", "broken.test", "fixed.build", "fixed.test")
                self.assertGreaterEqual(side["edit.cycle"]["ms"], sum(side[p]["ms"] for p in phases))
                for row in side.values():
                    self.assertGreater(row["peak_rss_bytes"], 0)
                    self.assertGreater(row["ms"], 0)
        for key, medians in report["medians"].items():
            for side, row in enumerate(medians):
                for metric, value in row.items():
                    samples = [p["rows"][side][key][metric] for p in pairs]
                    self.assertEqual(statistics.median(samples), value)
        if options["svg"]:
            self.assertEqual(len(report["outputs"]["frames"]), options["frames"])
        if options["spotter"]:
            self.assertEqual(len(report["outputs"]["spotter"]), 2)
        if not options["skip_self"]:
            self.assertIn("self.build", report["medians"])
        if not options["skip_profile"]:
            for data in report["profiles"]:
                self.assertEqual(set(data), {"copies", "allocations"})


if __name__ == "__main__":
    unittest.main()
