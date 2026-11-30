"""Bootstrap route equivalence; V1 production entry remains authoritative."""
import json
import re
import unittest
from pathlib import Path
from test_ci_contract import matches

ROOT = Path(__file__).resolve().parents[3]
OLD = json.loads((ROOT / ".github/ci-capabilities.json").read_text())
NEW = json.loads((ROOT / ".github/ci-capabilities-v2.json").read_text())

def old_classes(lane):
    if not lane["id"].endswith("-focused"):
        return set()
    if lane["id"] == "protocol-focused":
        return {"ATVVKeepAliveTelemetryTests", "BLEBridgeTests"}
    return set(lane["command"][-1][1:-1].split("|"))

def new_classes(lane):
    return set(lane["command"][4:]) if lane["command"][:4] == ["python3", "-I", "-B", "tools/ci/ci-swiftpm-junit.py"] else set()

class NativeCatalogBootstrapTests(unittest.TestCase):
    def test_unique_class_ownership(self):
        targets = [cls for lane in NEW["tests"] for cls in new_classes(lane)]
        expected = set().union(*(old_classes(lane) for lane in OLD["tests"]))
        self.assertEqual(set(targets), expected)
        self.assertEqual(len(targets), len(expected))
        for lane in NEW["tests"]:
            self.assertEqual(lane["runner"], ["macos-26"])

    def test_precise_existing_route_union(self):
        for folder in ("remote-orbit/Sources", "remote-orbit/Tests", "remote-orbit/SelfTests"):
            for file in (ROOT / folder).rglob("*"):
                if not file.is_file():
                    continue
                path = file.relative_to(ROOT).as_posix()
                if path == "remote-orbit/Sources/RemoteOrbit/main.swift":
                    continue
                old = set().union(*(old_classes(lane) for lane in OLD["tests"] if any(matches(p, path) for p in lane["paths"])))
                new = set().union(*(new_classes(lane) for lane in NEW["tests"] if any(matches(p, path) for p in lane["paths"])))
                self.assertEqual(new, old, path)

    def test_all_xctest_classes_have_real_commands(self):
        classes = set()
        for file in (ROOT / "remote-orbit/Tests/RemoteOrbitTests").glob("*.swift"):
            classes.update(re.findall(r"\bclass\s+(\w+)\s*:\s*XCTestCase\b", file.read_text()))
        self.assertEqual(classes, set().union(*(new_classes(lane) for lane in NEW["tests"])))
