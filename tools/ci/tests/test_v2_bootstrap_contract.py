"""Permanent native report contract checks, preserving accepted lane command paths."""
import unittest
from test_ci_contract import ROOT, CAPABILITIES, targets

class NativeCatalogBootstrapTests(unittest.TestCase):
    def test_report_adapters_present(self):
        for filename in ("ci-swiftpm-junit.py", "ci-unittest-junit.py"):
            self.assertTrue((ROOT / "tools/ci" / filename).is_file())

    def test_native_xctests_are_not_command_only(self):
        for lane in CAPABILITIES["tests"]:
            if targets(lane):
                self.assertNotEqual(lane.get("evidence_kind"), "command")

    def test_legacy_catalog_and_temporary_workflow_removed(self):
        for path in (".github/ci-capabilities.json", ".github/workflows/ci-v2-catalog-bootstrap.yml"):
            self.assertFalse((ROOT / path).exists(), path)
