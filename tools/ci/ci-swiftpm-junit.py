#!/usr/bin/env python3
"""Run explicit SwiftPM XCTest classes and preserve real native xUnit results."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

def main():
    p = argparse.ArgumentParser()
    p.add_argument("classes", nargs="+")
    args = p.parse_args()
    names = set(args.classes)
    if len(names) != len(args.classes) or not all(re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", n) for n in names):
        p.error("distinct XCTest class names required")
    root = Path.cwd().resolve()
    report = Path(os.environ.get("EG_CI_JUNIT_PATH", ""))
    dependency = Path(os.environ.get("EG_CI_DEPENDENCY_ROOT", ""))
    if not report.is_absolute() or report.name != "junit.xml" or not report.parent.is_dir() or report.exists() or report.is_symlink() or report.resolve().is_relative_to(root):
        p.error("fresh external JUnit path required")
    if not dependency.is_absolute() or not dependency.is_dir() or dependency.resolve().is_relative_to(root):
        p.error("run-local external dependency directory required")
    # One scratch graph per invocation, shared only inside the disposable CI run.
    scratch = dependency / "swiftpm"
    pattern = r"(^|\.)(" + "|".join(sorted(names)) + r")/"
    with tempfile.TemporaryDirectory(prefix="swift-report-", dir=report.parent) as tmp:
        native = Path(tmp) / "native.xml"
        cmd = ["swift", "test", "--package-path", "remote-orbit", "--scratch-path", str(scratch),
               "--disable-swift-testing", "--parallel", "--num-workers", "1", "--xunit-output=" + str(native), "--filter", pattern]
        rc = subprocess.run(cmd, check=False).returncode
        if not native.is_file() or native.stat().st_size > 2_000_000:
            raise ValueError("missing or oversized native xUnit report")
        data = native.read_bytes()
        if b"<!" in data:
            raise ValueError("unsupported XML declaration")
        tree = ET.fromstring(data)
        suites = [tree] if tree.tag == "testsuite" else list(tree.findall("testsuite")) if tree.tag == "testsuites" else []
        seen = set()
        observed = set()
        counts = dict(tests=0, passed=0, failures=0, errors=0, skipped=0)
        out = ET.Element("testsuite", {"name": "RemoteOrbit XCTest"})
        for suite in suites:
            for case in suite.findall("testcase"):
                klass, method = case.get("classname", ""), case.get("name", "")
                cls = klass.rsplit(".", 1)[-1]
                if cls not in names or not method or (klass, method) in seen:
                    raise ValueError("unexpected or duplicate native testcase")
                seen.add((klass, method))
                observed.add(cls)
                outcomes = [child.tag for child in case if child.tag in ("failure", "error", "skipped")]
                if len(outcomes) > 1 or any(child.tag not in ("failure", "error", "skipped", "system-out", "system-err") for child in case):
                    raise ValueError("unsupported native case outcome")
                row = ET.SubElement(out, "testcase", {"classname": klass, "name": method})
                counts["tests"] += 1
                outcome = outcomes[0] if outcomes else "passed"
                counts[{"failure": "failures", "error": "errors"}.get(outcome, outcome)] += 1
                if outcomes:
                    ET.SubElement(row, outcome)
        if not seen or observed != names:
            raise ValueError(f"empty or incomplete native class selection: root={tree.tag}, suites={len(suites)}, cases={len(seen)}, observed={sorted(observed)}, expected={sorted(names)}")
        out.attrib.update({k: str(v) for k, v in counts.items()})
        with report.open("xb") as f:
            f.write(ET.tostring(out, encoding="utf-8"))
        print("SwiftPM observed:", counts, file=sys.stderr)
        return rc or (0 if counts["tests"] == counts["passed"] else 1)

if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, ET.ParseError) as e:
        print("SWIFTPM_NATIVE_REPORT_FAILED:", e, file=sys.stderr)
        sys.exit(2)
