"""Regression tests for the Odoo 18 database-manager ZIP extractor."""
import json
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

EXTRACTOR = Path(__file__).resolve().parents[1] / "scripts" / "extract-odoo-zip.py"


class ExtractOdooZipTests(unittest.TestCase):
    def extract(self, version):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            archive = root / "backup.zip"
            dest = root / "dest"
            dest.mkdir()
            with zipfile.ZipFile(archive, "w") as z:
                z.writestr("manifest.json", json.dumps({"version": version}))
                z.writestr("dump.sql", "SELECT 1;")
                z.writestr("filestore/ab/abcdef", b"fixture")
            result = subprocess.run(
                [sys.executable, str(EXTRACTOR), str(archive), str(dest)],
                capture_output=True, text=True,
            )
            return result, (dest / "dump.sql").exists(), (dest / "filestore/ab/abcdef").exists()

    def test_supported_versions(self):
        for version in ("18.0", "18.0-20260609", "18.0.20260420", "18.1", "18.2.3", "18.0+custom", "18.0-dev"):
            with self.subTest(version=version):
                result, sql, filestore = self.extract(version)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(sql and filestore)

    def test_other_versions_rejected(self):
        for version in ("17.0-20260609", "19.0", "180.0", "18", "18.", "18.invalid", "18.0-", ""):
            with self.subTest(version=version):
                result, sql, filestore = self.extract(version)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(sql or filestore)


if __name__ == "__main__":
    unittest.main()
