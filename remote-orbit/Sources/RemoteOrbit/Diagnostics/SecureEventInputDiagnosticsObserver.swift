import AppKit
import Foundation

enum SecureEventInputStatusFormatter {
    static func menuBarTitle(ownerSummary: String?) -> String {
        if let ownerSummary {
            return "遥控器 · HID 已连接（安全输入：\(ownerSummary)，语音可用）"
        }
        return "遥控器 · HID 已连接（安全输入激活，语音可用）"
    }

    static func keymapDetail(isActive: Bool, ownerSummary: String?) -> String {
        guard isActive else { return "未激活" }
        if let ownerSummary { return "激活 · \(ownerSummary)" }
        return "激活 · 普通按键受限"
    }
}

final class SecureEventInputTransitionReporter {
    private let authority: any DiagnosticAuthority
    private let uptimeProvider: () -> TimeInterval
    private let logWriter: (String) -> Void
    private let onTransition: ((SecureEventInputSnapshot) -> Void)?
    private var previousSnapshot: SecureEventInputSnapshot?
    private var activatedUptime: TimeInterval?

    init(
        authority: any DiagnosticAuthority,
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        logWriter: @escaping (String) -> Void = { print($0) },
        onTransition: ((SecureEventInputSnapshot) -> Void)? = nil
    ) {
        self.authority = authority
        self.uptimeProvider = uptimeProvider
        self.logWriter = logWriter
        self.onTransition = onTransition
    }

    func establishBaseline(
        _ snapshot: SecureEventInputSnapshot,
        frontmost: FrontmostApplicationIdentity?
    ) {
        previousSnapshot = snapshot
        guard snapshot.isEnabled else { return }
        activatedUptime = uptimeProvider()
        emit(
            snapshot: snapshot,
            previous: nil,
            frontmost: frontmost,
            trigger: "startup_baseline",
            durationMs: 0
        )
        logActive(snapshot, frontmost: frontmost, trigger: "startup_baseline")
        onTransition?(snapshot)
    }

    func observe(
        _ snapshot: SecureEventInputSnapshot,
        frontmost: FrontmostApplicationIdentity?,
        trigger: String
    ) {
        guard let previous = previousSnapshot else {
            establishBaseline(snapshot, frontmost: frontmost)
            return
        }
        guard previous.isEnabled != snapshot.isEnabled
                || (snapshot.isEnabled && previous.ownerPID != snapshot.ownerPID) else { return }

        previousSnapshot = snapshot
        let durationMs: UInt64
        if snapshot.isEnabled {
            if previous.isEnabled {
                durationMs = elapsedMilliseconds(since: activatedUptime)
            } else {
                durationMs = 0
            }
            activatedUptime = uptimeProvider()
        } else {
            durationMs = elapsedMilliseconds(since: activatedUptime)
            activatedUptime = nil
        }
        emit(
            snapshot: snapshot,
            previous: previous,
            frontmost: frontmost,
            trigger: trigger,
            durationMs: durationMs
        )
        if snapshot.isEnabled {
            logActive(snapshot, frontmost: frontmost, trigger: trigger)
        } else {
            logWriter(
                "[SECURE-INPUT] active=false previous_owner=\(previous.ownerSummary ?? "unknown") "
                    + "duration_ms=\(durationMs) frontmost=\(frontmostBundle(frontmost)) "
                    + "trigger=\(trigger)"
            )
        }
        onTransition?(snapshot)
    }

    func recordBLEFallback(
        snapshot: SecureEventInputSnapshot,
        frontmost: FrontmostApplicationIdentity?
    ) {
        observe(snapshot, frontmost: frontmost, trigger: "ble_voice_fallback")
        logWriter(
            "[SECURE-INPUT] ble_voice_fallback owner=\(snapshot.ownerSummary ?? "unknown") "
                + "bundle=\(snapshot.ownerBundleIdentifier ?? "unknown") "
                + "frontmost=\(frontmostBundle(frontmost))"
        )
    }

    private func elapsedMilliseconds(since start: TimeInterval?) -> UInt64 {
        guard let start else { return 0 }
        return UInt64(max(0, ((uptimeProvider() - start) * 1_000).rounded(.down)))
    }

    private func emit(
        snapshot: SecureEventInputSnapshot,
        previous: SecureEventInputSnapshot?,
        frontmost: FrontmostApplicationIdentity?,
        trigger: String,
        durationMs: UInt64
    ) {
        let owner = snapshot.isEnabled ? snapshot : (previous ?? snapshot)
        guard let input = try? DiagnosticEventInput(
            eventType: "system.secure_input.transition",
            subsystem: "system.secure_input",
            category: "transition",
            severity: .warning,
            sourceComponent: "secure_input_observer",
            payload: [
                "active": .bool(snapshot.isEnabled),
                "previous_active": .bool(previous?.isEnabled ?? false),
                "owner_process_id": .unsignedInteger(UInt64(max(owner.ownerPID ?? 0, 0))),
                "owner_bundle_identifier": .string(owner.ownerBundleIdentifier ?? "unknown"),
                "owner_name": .string(owner.ownerName ?? "unknown"),
                "frontmost_bundle_identifier": .string(frontmost?.bundleIdentifier ?? "unknown"),
                "frontmost_process_id": .unsignedInteger(UInt64(max(frontmost?.processIdentifier ?? 0, 0))),
                "trigger": .string(trigger),
                "duration_ms": .unsignedInteger(durationMs),
            ]
        ) else { return }
        authority.emit(input)
    }

    private func logActive(
        _ snapshot: SecureEventInputSnapshot,
        frontmost: FrontmostApplicationIdentity?,
        trigger: String
    ) {
        let name = snapshot.ownerName?.isEmpty == false ? snapshot.ownerName! : "unknown"
        logWriter(
            "[SECURE-INPUT] active=true owner=\(name) bundle=\(snapshot.ownerBundleIdentifier ?? "unknown") "
                + "pid=\(snapshot.ownerPID ?? 0) frontmost=\(frontmostBundle(frontmost)) trigger=\(trigger)"
        )
    }

    private func frontmostBundle(_ frontmost: FrontmostApplicationIdentity?) -> String {
        "\(frontmost?.bundleIdentifier ?? "unknown")(pid=\(frontmost?.processIdentifier ?? 0))"
    }
}

protocol SecureEventInputDiagnosticsObserving: AnyObject {
    func start()
    func stop()
    func recordBLEFallback()
}

final class SecureEventInputDiagnosticsLifecycle {
    private let makeObserver: () -> any SecureEventInputDiagnosticsObserving
    private var observer: (any SecureEventInputDiagnosticsObserving)?

    init(makeObserver: @escaping () -> any SecureEventInputDiagnosticsObserving) {
        self.makeObserver = makeObserver
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            guard observer == nil else { return }
            let observer = makeObserver()
            observer.start()
            self.observer = observer
        } else if let observer {
            observer.stop()
            self.observer = nil
        }
    }

    func stop() { setEnabled(false) }

    func recordBLEFallback() {
        observer?.recordBLEFallback()
    }

    var activeObserverCountForTesting: Int { observer == nil ? 0 : 1 }
}

final class SecureEventInputDiagnosticsObserver: SecureEventInputDiagnosticsObserving {
    private let workspace: NSWorkspace
    private let notificationCenter: NotificationCenter
    private let authority: any DiagnosticAuthority
    private let snapshotProvider: () -> SecureEventInputSnapshot
    private let frontmostProvider: () -> FrontmostApplicationIdentity?
    private let onTransition: ((SecureEventInputSnapshot) -> Void)?
    private let uptimeProvider: () -> TimeInterval
    private let logWriter: (String) -> Void
    private var observerTokens: [NSObjectProtocol] = []
    private var timer: DispatchSourceTimer?
    private var isRunning = false
    private lazy var reporter = SecureEventInputTransitionReporter(
        authority: authority,
        uptimeProvider: uptimeProvider,
        logWriter: logWriter,
        onTransition: onTransition
    )

    init(
        workspace: NSWorkspace = .shared,
        authority: any DiagnosticAuthority = DiagnosticAuthorityService.shared,
        snapshotProvider: @escaping () -> SecureEventInputSnapshot = { SecureEventInputDiagnostics.currentSnapshot() },
        frontmostProvider: (() -> FrontmostApplicationIdentity?)? = nil,
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        logWriter: @escaping (String) -> Void = { print($0) },
        onTransition: ((SecureEventInputSnapshot) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.notificationCenter = workspace.notificationCenter
        self.authority = authority
        self.snapshotProvider = snapshotProvider
        self.frontmostProvider = frontmostProvider ?? {
            FrontmostApplicationIdentity(application: workspace.frontmostApplication)
        }
        self.uptimeProvider = uptimeProvider
        self.logWriter = logWriter
        self.onTransition = onTransition
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let notifications: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
        ]
        observerTokens = notifications.map { name in
            notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.sample(trigger: "workspace_application_change")
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.sample(trigger: "poll") }
        self.timer = timer
        timer.resume()
        let snapshot = snapshotProvider()
        reporter.establishBaseline(snapshot, frontmost: frontmostProvider())
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        observerTokens.forEach(notificationCenter.removeObserver)
        observerTokens.removeAll()
    }

    func recordBLEFallback() {
        guard isRunning else { return }
        reporter.recordBLEFallback(snapshot: snapshotProvider(), frontmost: frontmostProvider())
    }

    var timerCountForTesting: Int { timer == nil ? 0 : 1 }
    var observerTokenCountForTesting: Int { observerTokens.count }

    private func sample(trigger: String) {
        guard isRunning else { return }
        reporter.observe(snapshotProvider(), frontmost: frontmostProvider(), trigger: trigger)
    }
}
