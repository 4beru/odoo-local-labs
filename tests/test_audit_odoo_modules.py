"""Offline regression tests for module audit policy (no Odoo required)."""
import importlib.util
import tempfile
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location("audit", Path(__file__).resolve().parents[1] / "scripts/audit-odoo-modules.py")
AUDIT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(AUDIT)


class AuditTests(unittest.TestCase):
    def run_case(self, rows, manifests, duplicate=None, external_fail=None):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            paths = [root / "core", root / "custom"]
            for path in paths:
                path.mkdir()
            locations = {}
            for name in manifests:
                path = paths[0] / name
                path.mkdir()
                (path / "__manifest__.py").write_text("{}")
                locations[name] = str(path)
            if duplicate:
                path = paths[1] / duplicate
                path.mkdir()
                (path / "__manifest__.py").write_text("{}")
            logs = []
            def external(info):
                if info.get("name") == external_fail and external_fail:
                    raise RuntimeError("missing library")
            result = AUDIT.audit(rows, list(map(str, paths)), list(map(str, paths)),
                                 locations.get, lambda n, p: manifests[n], external, logs.append)
            return result, "\n".join(logs)

    def row(self, name, version="18.0.1.0", deps=()):
        return dict(name=name, version=version, state="installed", db_dependencies=list(deps))

    def manifest(self, name, deps=(), version="18.0.1.0"):
        return dict(name=name, depends=list(deps), version=version)

    def test_valid_and_version_warning(self):
        rows = [self.row("base"), self.row("custom", deps=["base"])]
        manifests = {"base": self.manifest("base"), "custom": self.manifest("custom", ["base"], "18.0.2.0")}
        code, output = self.run_case(rows, manifests)
        self.assertEqual(code, 0, output)
        self.assertIn("WARN custom: DB version", output)

    def test_missing_transitive_dependency(self):
        rows = [self.row("base"), self.row("custom")]
        manifests = {"base": self.manifest("base"), "custom": self.manifest("custom", ["missing"])}
        code, output = self.run_case(rows, manifests)
        self.assertEqual(code, 1)
        self.assertIn("Missing module: missing", output)

    def test_duplicate_required_module(self):
        code, output = self.run_case([self.row("base")], {"base": self.manifest("base")}, duplicate="base")
        self.assertEqual(code, 1)
        self.assertIn("Duplicate required module base", output)

    def test_external_dependency_failure(self):
        code, output = self.run_case([self.row("base")], {"base": self.manifest("base")}, external_fail="base")
        self.assertEqual(code, 1)
        self.assertIn("external dependency check failed", output)

    def test_missing_installed_module(self):
        code, output = self.run_case([self.row("base"), self.row("custom")], {"base": self.manifest("base")})
        self.assertEqual(code, 1)
        self.assertIn("Missing module: custom", output)

    def test_recorded_dependency_not_in_manifest(self):
        rows = [self.row("base"), self.row("custom", deps=["old_dep"])]
        manifests = {"base": self.manifest("base"), "custom": self.manifest("custom")}
        code, output = self.run_case(rows, manifests)
        self.assertEqual(code, 1)
        self.assertIn("recorded DB dependency old_dep", output)


if __name__ == "__main__":
    unittest.main()
