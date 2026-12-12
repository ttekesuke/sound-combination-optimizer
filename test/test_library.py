import csv
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import bootstrap_demo_library as demo
from import_philharmonia import metadata


class LibraryTest(unittest.TestCase):
    def test_technique(self):
        self.assertIsNone(metadata(Path("violin_C4_long_forte_tremolo.wav")))
        self.assertEqual(metadata(Path("violin_C4_long_forte_arco-normal.wav")),
                         ("violin", "C4", 60, "forte", "arco-normal"))

    def test_existing_library(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            path = root / "manifest.csv"
            original = "path,instrument,note,midi,dynamic,technique,source\nreal.wav,violin,C4,60,f,normal,real\n"
            path.write_text(original, encoding="utf-8")
            with patch.multiple(demo, LIBRARY=root, MANIFEST=path):
                demo.main()
            self.assertEqual(path.read_text(encoding="utf-8"), original)
            p = subprocess.run([sys.executable, "scripts/import_philharmonia.py", temp, "--output", temp],
                               capture_output=True)
            self.assertNotEqual(p.returncode, 0)
            self.assertEqual(path.read_text(encoding="utf-8"), original)

    def test_catalog(self):
        with demo.MANIFEST.open(newline="", encoding="utf-8") as f:
            rows = list(csv.DictReader(f))
        self.assertEqual(len(rows), 148)
        self.assertEqual({int(r["midi"]) for r in rows}, set(range(48, 85)))
        self.assertTrue(all((demo.LIBRARY / r["path"]).exists() for r in rows))

if __name__ == "__main__":
    unittest.main()
