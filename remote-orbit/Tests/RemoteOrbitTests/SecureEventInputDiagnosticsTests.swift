import AppKit
import Foundation
import XCTest
@testable import RemoteOrbit

final class SecureEventInputDiagnosticsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        DiagnosticsRuntimeGate.shared.configureForTesting(loggingEnabled: true)
    }

    override func tearDown() {
        DiagnosticsRuntimeGate.shared.configureForTesting(loggingEnabled: false)
        super.tearDown()
    }

    func testTransitionCatalogAcceptsPayloadAndRejectsInvalidTypes() throws {
        let payload: [String: DiagnosticJSONValue] = [
            "active": .bool(true),
            "previous_active": .bool(false),
            "owner_process_id": .unsignedInteger(101),
            "owner_bundle_identifier": .string("com.example.editor"),
            "owner_name": .string("Editor"),
            "frontmost_bundle_identifier": .string("com.example.browser"),
            "frontmost_process_id": .unsignedInteger(202),
            "trigger": .string("poll"),
            "duration_ms": .unsignedInteger(0),
        ]
        let input = try transitionInput(payload)
        XCTAssertEqual(input.payload, payload)

        var invalid = payload
        invalid["active"] = .string("true")
        XCTAssertThrowsError(try transitionInput(invalid))
    }

    func testReporterHandlesBaselineActivationSteadyOwnerChangeAndClear() throws {
        let (authority, directory) = try makeAuthority()
        defer { try? FileManager.default.removeItem(at: directory) }
        var now = 10.0
        var logs: [String] = []
        var transitions: [SecureEventInputSnapshot] = []
        let reporter = SecureEventInputTransitionReporter(
            authority: authority,
            uptimeProvider: { now },
            logWriter: { logs.append($0) },
            onTransition: { transitions.append($0) }
        )
        let frontmost = try identity("com.example.browser", pid: 202)
        let inactive = snapshot(false)
        let ownerA = snapshot(true, pid: 101, bundle: "com.example.editor", name: "Editor")
        let ownerB = snapshot(true, pid: 303, bundle: "com.example.terminal", name: "Terminal")

        reporter.establishBaseline(inactive, frontmost: frontmost)
        XCTAssertTrue(try secureEvents(from: authority).isEmpty)
        reporter.observe(ownerA, frontmost: frontmost, trigger: "poll")
        reporter.observe(ownerA, frontmost: frontmost, trigger: "poll")
        now = 14.5
        reporter.observe(ownerB, frontmost: frontmost, trigger: "poll")
        now = 18.0
        reporter.observe(inactive, frontmost: frontmost, trigger: "poll")

        let events = try secureEvents(from: authority)
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events.map { $0.payload["active"] }, [.bool(true), .bool(true), .bool(false)])
        XCTAssertEqual(events.map { $0.payload["previous_active"] }, [.bool(false), .bool(true), .bool(true)])
        XCTAssertEqual(events[0].payload["duration_ms"], .integer(0))
        XCTAssertEqual(events[1].payload["owner_process_id"], .integer(303))
        XCTAssertEqual(events[1].payload["duration_ms"], .integer(4_500))
        XCTAssertEqual(events[2].payload["duration_ms"], .integer(3_500))
        XCTAssertEqual(transitions.count, 3)
        XCTAssertTrue(logs.contains { $0.contains("owner=Editor") && $0.contains("pid=101") })
        XCTAssertTrue(logs.contains { $0.contains("previous_owner=Terminal (PID 303)") })

        for event in events {
            let payloadData = try JSONEncoder().encode(event.payload)
            let payloadText = try XCTUnwrap(String(data: payloadData, encoding: .utf8))
            XCTAssertFalse(payloadText.contains("/"))
            XCTAssertFalse(payloadText.lowercased().contains("audio"))
            XCTAssertFalse(payloadText.lowercased().contains("file_path"))
            XCTAssertFalse(payloadText.lowercased().contains("user_text"))
        }
    }

    func testActiveStartupBaselineEmitsOnce() throws {
        let (authority, directory) = try makeAuthority()
        defer { try? FileManager.default.removeItem(at: directory) }
        var logs: [String] = []
        var updates = 0
        let reporter = SecureEventInputTransitionReporter(
            authority: authority,
            uptimeProvider: { 4 },
            logWriter: { logs.append($0) },
            onTransition: { _ in updates += 1 }
        )
        let active = snapshot(true, pid: 99, name: "Input Method")
        reporter.establishBaseline(active, frontmost: nil)
        reporter.observe(active, frontmost: nil, trigger: "poll")

        let events = try secureEvents(from: authority)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].payload["trigger"], .string("startup_baseline"))
        XCTAssertEqual(events[0].payload["duration_ms"], .integer(0))
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(updates, 1)
    }

    func testBLEFallbackCapturesUnseenActivationAndWritesFallbackLog() throws {
        let (authority, directory) = try makeAuthority()
        defer { try? FileManager.default.removeItem(at: directory) }
        var logs: [String] = []
        let reporter = SecureEventInputTransitionReporter(
            authority: authority,
            uptimeProvider: { 12 },
            logWriter: { logs.append($0) }
        )
        let active = snapshot(true, pid: 88, bundle: "com.example.ime", name: "IME")
        let frontmost = try identity("com.example.editor", pid: 55)
        reporter.establishBaseline(snapshot(false), frontmost: frontmost)
        reporter.recordBLEFallback(snapshot: active, frontmost: frontmost)

        let events = try secureEvents(from: authority)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].payload["trigger"], .string("ble_voice_fallback"))
        XCTAssertTrue(logs.contains { $0.contains("ble_voice_fallback owner=IME (PID 88)") })
    }

    func testSnapshotOwnerSummaryRules() {
        XCTAssertNil(snapshot(false, pid: 1, name: "Name").ownerSummary)
        XCTAssertEqual(snapshot(true).ownerSummary, "已开启（未知进程）")
        XCTAssertNil(snapshot(true).identifiedOwnerSummary)
        XCTAssertNil(snapshot(false, pid: 1, name: "Name").identifiedOwnerSummary)
        XCTAssertEqual(snapshot(true, pid: 10, name: " App ").ownerSummary, "App (PID 10)")
        XCTAssertEqual(snapshot(true, pid: 10, name: " App ").identifiedOwnerSummary, "App (PID 10)")
        XCTAssertEqual(snapshot(true, pid: 10, bundle: "com.example.app").ownerSummary, "com.example.app (PID 10)")
        XCTAssertEqual(snapshot(true, pid: 10).ownerSummary, "PID 10")
    }

    func testLifecycleAndObserverStartStopAreIdempotentAndGateControlled() throws {
        let (authority, directory) = try makeAuthority()
        defer { try? FileManager.default.removeItem(at: directory) }
        var observer: SecureEventInputDiagnosticsObserver?
        let lifecycle = SecureEventInputDiagnosticsLifecycle {
            let created = SecureEventInputDiagnosticsObserver(
                authority: authority,
                snapshotProvider: { self.snapshot(false) },
                logWriter: { _ in }
            )
            observer = created
            return created
        }
        defer { lifecycle.stop() }
        DiagnosticsRuntimeGate.shared.configureForTesting(loggingEnabled: false)
        lifecycle.setEnabled(false)
        XCTAssertEqual(lifecycle.activeObserverCountForTesting, 0)
        XCTAssertNil(observer)

        DiagnosticsRuntimeGate.shared.observe { [weak lifecycle] enabled in
            lifecycle?.setEnabled(enabled)
        }
        XCTAssertEqual(lifecycle.activeObserverCountForTesting, 0)
        DiagnosticsRuntimeGate.shared.configureForTesting(loggingEnabled: true)
        XCTAssertEqual(lifecycle.activeObserverCountForTesting, 1)
        XCTAssertEqual(observer?.timerCountForTesting, 1)
        XCTAssertEqual(observer?.observerTokenCountForTesting, 2)
        lifecycle.setEnabled(true)
        XCTAssertEqual(observer?.timerCountForTesting, 1)
        XCTAssertEqual(observer?.observerTokenCountForTesting, 2)

        DiagnosticsRuntimeGate.shared.configureForTesting(loggingEnabled: false)
        XCTAssertEqual(lifecycle.activeObserverCountForTesting, 0)
        XCTAssertEqual(observer?.timerCountForTesting, 0)
        XCTAssertEqual(observer?.observerTokenCountForTesting, 0)
        lifecycle.stop()
        XCTAssertEqual(observer?.timerCountForTesting, 0)
        XCTAssertEqual(lifecycle.activeObserverCountForTesting, 0)
    }

    func testStatusFormattersWithAndWithoutOwnerSummary() {
        XCTAssertEqual(
            SecureEventInputStatusFormatter.menuBarTitle(ownerSummary: "Editor (PID 101)"),
            "遥控器 · HID 已连接（安全输入：Editor (PID 101)，语音可用）"
        )
        XCTAssertEqual(
            SecureEventInputStatusFormatter.menuBarTitle(ownerSummary: nil),
            "遥控器 · HID 已连接（安全输入激活，语音可用）"
        )
        XCTAssertEqual(
            SecureEventInputStatusFormatter.keymapDetail(isActive: true, ownerSummary: "Editor (PID 101)"),
            "激活 · Editor (PID 101)"
        )
        XCTAssertEqual(
            SecureEventInputStatusFormatter.keymapDetail(isActive: true, ownerSummary: nil),
            "激活 · 普通按键受限"
        )
        XCTAssertEqual(SecureEventInputStatusFormatter.keymapDetail(isActive: false, ownerSummary: nil), "未激活")
    }

    private func transitionInput(_ payload: [String: DiagnosticJSONValue]) throws -> DiagnosticEventInput {
        try DiagnosticEventInput(
            eventType: "system.secure_input.transition",
            subsystem: "system.secure_input",
            category: "transition",
            severity: .warning,
            sourceComponent: "secure_input_observer",
            payload: payload
        )
    }

    private func makeAuthority() throws -> (DiagnosticAuthorityService, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteOrbitSecureInputTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let authority = DiagnosticAuthorityService(
            journal: JSONLinesDiagnosticJournal(fileURL: directory.appendingPathComponent("events.jsonl")),
            runtimeContext: .current(),
            clock: SystemDiagnosticClock(),
            queueLabel: "com.remoteorbit.tests.secure-input.\(UUID().uuidString)"
        )
        return (authority, directory)
    }

    private func secureEvents(from authority: DiagnosticAuthorityService) throws -> [DiagnosticEvent] {
        try authority.query(DiagnosticQueryFilter(eventTypes: ["system.secure_input.transition"])).events
    }

    private func snapshot(
        _ enabled: Bool,
        pid: pid_t? = nil,
        bundle: String? = nil,
        name: String? = nil
    ) -> SecureEventInputSnapshot {
        SecureEventInputSnapshot(
            isEnabled: enabled,
            ownerPID: pid,
            ownerBundleIdentifier: bundle,
            ownerName: name
        )
    }

    private func identity(_ bundleIdentifier: String, pid: Int32) throws -> FrontmostApplicationIdentity {
        try XCTUnwrap(FrontmostApplicationIdentity(bundleIdentifier: bundleIdentifier, processIdentifier: pid))
    }
}
