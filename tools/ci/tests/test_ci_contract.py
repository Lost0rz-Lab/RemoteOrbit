"""Permanent V2 route contracts; no system installation or native execution."""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CAPABILITIES = json.loads((ROOT / ".github/ci-capabilities-v2.json").read_text(encoding="utf-8"))
WORKFLOW = (ROOT / ".github/workflows/remoteorbit-ci.yml").read_text(encoding="utf-8")
SUITE_DIR = ROOT / "remote-orbit/Tests/RemoteOrbitTests"


def matches(pattern, path):
    """Mirror the Governance path-glob rules: '*' never crosses a slash."""
    sections = ["^"]
    index = 0
    while index < len(pattern):
        if pattern.startswith("**/", index):
            sections.append("(?:.*/)?")
            index += 3
        elif pattern.startswith("**", index):
            sections.append(".*")
            index += 2
        elif pattern[index] == "*":
            sections.append("[^/]*")
            index += 1
        elif pattern[index] == "?":
            sections.append("[^/]")
            index += 1
        else:
            sections.append(re.escape(pattern[index]))
            index += 1
    return re.fullmatch("".join(sections) + "$", path) is not None


def selected(path):
    return [
        lane["id"]
        for lane in CAPABILITIES["tests"]
        if any(matches(pattern, path) for pattern in lane["paths"])
    ]



def targets(lane):
    return set(lane["command"][4:]) if lane["command"][:4] == ["python3", "-I", "-B", "tools/ci/ci-swiftpm-junit.py"] else set()

class RemoteOrbitCIRoutingContractTests(unittest.TestCase):
    def test_catalog_host_and_no_overbroad_doc_routes(self):
        self.assertEqual(CAPABILITIES["contract"], "EG_CI_CAPABILITIES_V2")
        self.assertEqual(CAPABILITIES["mode"], "lightweight")
        for lane in CAPABILITIES["tests"]:
            self.assertEqual(lane["runner"], ["macos-26"])
            self.assertFalse(lane.get("fork_safe", False))
        for pattern in CAPABILITIES["documentation_paths"]:
            self.assertNotIn(pattern, ("**", "*"))
            self.assertFalse(pattern.startswith("**/"))
            if "/" not in pattern:
                self.assertNotIn("*", pattern)
                self.assertNotIn("?", pattern)

    def test_sources_and_tests_have_routes(self):
        for directory in ("remote-orbit/Sources", "remote-orbit/Tests"):
            for path in (ROOT / directory).rglob("*"):
                if path.is_file():
                    rel = path.relative_to(ROOT).as_posix()
                    self.assertTrue(selected(rel), rel)

    def test_representative_affected_routes(self):
        for path, expected in [
          [
            "remote-orbit/Sources/RemoteOrbit/VoiceReceiverReadiness.swift",
            [
              "voice-focused"
            ]
          ],
          [
            "remote-orbit/Sources/RemoteOrbit/AudioPipe.swift",
            [
              "audio-focused"
            ]
          ],
          [
            "remote-orbit/Sources/RemoteOrbit/KeyMapping/SettingsView.swift",
            [
              "shortcuts-focused",
              "shortcuts-native-hid-shared",
              "settings-focused"
            ]
          ],
          [
            "remote-orbit/Sources/RemoteOrbit/VoiceShortcutEmitter.swift",
            [
              "voice-focused",
              "shortcuts-focused",
              "shortcuts-native-hid-shared"
            ]
          ],
          [
            "remote-orbit/Sources/RemoteOrbit/KeyMapping/HIDMonitor.swift",
            [
              "hid-focused",
              "hid-native-hid-shared",
              "voice-focused"
            ]
          ],
          [
            "remote-orbit/Sources/RemoteOrbit/BLEBridge.swift",
            [
              "protocol-focused",
              "audio-focused",
              "voice-focused",
              "protocol-selftest"
            ]
          ],
          [
            "remote-orbit/Sources/RemoteOrbit/AudioPipePlayoutReserve.swift",
            [
              "audio-focused",
              "voice-focused"
            ]
          ],
          [
            "remote-orbit/Sources/RemoteOrbit/Diagnostics/DiagnosticCLI.swift",
            [
              "diagnostics-focused"
            ]
          ],
          [
            "remote-orbit/Tests/RemoteOrbitTests/VoiceShortcutEmitterTests.swift",
            [
              "shortcuts-focused",
              "shortcuts-native-hid-shared"
            ]
          ],
          [
            "remote-orbit/Brand/RemoteOrbitMark.svg",
            [
              "package-contracts",
              "package-smoke"
            ]
          ],
          [
            "remote-orbit/SelfTests/main.swift",
            [
              "protocol-focused",
              "protocol-selftest"
            ]
          ]
        ]:
            self.assertEqual(set(selected(path)), set(expected), path)
        self.assertEqual(selected("remote-orbit/new-unknown-executable.bin"), [])

    def test_every_xctest_is_owned_and_executed_for_its_file(self):
        actual = [target for lane in CAPABILITIES["tests"] for target in targets(lane)]
        defined = set()
        for file in SUITE_DIR.glob("*.swift"):
            classes = set(re.findall(r"\bclass\s+(\w+)\s*:\s*XCTestCase\b", file.read_text()))
            self.assertTrue(classes, file)
            chosen = set(selected(file.relative_to(ROOT).as_posix()))
            self.assertTrue(classes <= set().union(*(targets(lane) for lane in CAPABILITIES["tests"] if lane["id"] in chosen)), file)
            self.assertLess(len(chosen), 10, file)
            defined.update(classes)
        self.assertEqual(set(actual), defined)
        self.assertEqual(len(actual), len(defined))

    def test_high_impact_boundaries_select_all_native_targets(self):
        all_lanes = {l["id"] for l in CAPABILITIES["tests"] if targets(l)}
        for path in ("remote-orbit/Package.swift", "remote-orbit/Sources/RemoteOrbit/main.swift"):
            self.assertTrue(all_lanes <= set(selected(path)), path)
        self.assertIn("native-hid-focused", selected("remote-orbit/Sources/RemoteOrbitHIDBridge/vendor/upstream/manifest.json"))

    def test_builds_are_command_evidence_without_system_installation(self):
        by_id = {l["id"]: l for l in CAPABILITIES["tests"]}
        for id in ("protocol-selftest", "swift-build", "driver-build", "package-smoke"):
            self.assertEqual(by_id[id]["evidence_kind"], "command")
        for lane in CAPABILITIES["tests"]:
            command = " ".join(lane["command"])
            for unsafe in ("install-app.sh", "install-driver.sh", "coreaudiod", "killall ", "sudo ", "open /Applications"):
                self.assertNotIn(unsafe, command, lane["id"])
        self.assertEqual(by_id["driver-build"]["paths"], ["remote-orbit-audio-driver/build-driver.sh"])
        self.assertNotIn("driver-build", selected("remote-orbit-audio-driver/install-driver.sh"))

    def test_one_pinned_caller_and_no_duplicate_execution(self):
        self.assertIn("Lost0rz-Lab/Engineering-Governance/.github/workflows/ci-v2-reusable.yml@11f95e02bd14250e0f4dea80d7a78c8510f2f6e5", WORKFLOW)
        self.assertIn("hosted_runner: macos-26", WORKFLOW)
        for event in ("pull_request", "push", "workflow_dispatch"):
            self.assertIn("  " + event + ":", WORKFLOW)
        self.assertIn("default: none", WORKFLOW)
        self.assertIn("github.event_name == 'push'", WORKFLOW)
        self.assertIn("github.event.pull_request.draft == false", WORKFLOW)
        self.assertIn("RemoteOrbit Ready verification", WORKFLOW)
        self.assertIn('[[ "$GOVERNED_RESULT" == "success" && "$IS_FORK" == "false" ]]', WORKFLOW)
        for obsolete in ("ci-router-reusable.yml", "push_route:", "push_execute:", "push_result:", "swift test", "package-app.sh"):
            self.assertNotIn(obsolete, WORKFLOW)
