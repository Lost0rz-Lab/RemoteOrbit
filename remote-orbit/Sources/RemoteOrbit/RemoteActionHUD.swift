import AppKit
import SwiftUI

/// Action and voice phases projected by the input runtime.
enum RemoteActionHUDState: Equatable {
    case pending
    case voiceStarting
    case voiceAudioReady
    case recording
    case ending
    case queued
    case success
    case failure

    var title: String {
        switch self {
        case .pending: return "识别中"
        case .voiceStarting: return "等待输入法"
        case .voiceAudioReady: return "音频已就绪"
        case .recording: return "正在语音中"
        case .ending: return "收尾中"
        case .queued: return "已排队"
        case .success: return "已执行"
        case .failure: return "执行失败"
        }
    }

    var color: NSColor {
        switch self {
        case .recording, .success:
            return NSColor(KeymapConsolePalette.green)
        case .pending, .voiceStarting, .voiceAudioReady, .ending, .queued:
            return NSColor(srgbRed: 1, green: 0.80, blue: 0.28, alpha: 1)
        case .failure:
            return NSColor(srgbRed: 1, green: 0.42, blue: 0.42, alpha: 1)
        }
    }

}

final class RemoteActionHUD {
    private let panelSize = NSSize(width: 430, height: 78)
    private var panel: NSPanel?
    private var dismissWorkItem: DispatchWorkItem?
    private let isEnabled: () -> Bool
    private var preferenceObserver: NSObjectProtocol?

    init(isEnabled: @escaping () -> Bool = { AppStorage.actionHUDEnabled }) {
        self.isEnabled = isEnabled
        preferenceObserver = NotificationCenter.default.addObserver(
            forName: AppStorage.actionHUDPreferenceDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.isEnabled() else { return }
            self.dismiss()
        }
    }

    deinit {
        if let preferenceObserver { NotificationCenter.default.removeObserver(preferenceObserver) }
        dismissWorkItem?.cancel()
    }

    func show(
        button: RemoteButton,
        gesture: String,
        action: String,
        state: RemoteActionHUDState,
        keepsVisible: Bool = false
    ) {
        guard isEnabled() else { return }
        if Thread.isMainThread {
            present(
                button: button,
                gesture: gesture,
                action: action,
                state: state,
                keepsVisible: keepsVisible
            )
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.present(
                    button: button,
                    gesture: gesture,
                    action: action,
                    state: state,
                    keepsVisible: keepsVisible
                )
            }
        }
    }

    /// Hide an unfinished gesture hint, for example when the HID device
    /// disconnects before sending its release edge.
    func dismiss() {
        if Thread.isMainThread {
            dismissNow()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.dismissNow()
            }
        }
    }

    private func present(
        button: RemoteButton,
        gesture: String,
        action: String,
        state: RemoteActionHUDState,
        keepsVisible: Bool
    ) {
        // Recheck on the main queue so a queued event cannot resurrect a disabled HUD.
        guard isEnabled() else {
            dismissNow()
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        dismissWorkItem?.cancel()

        let content = makeContent(button: button, gesture: gesture, action: action, state: state)
        panel.contentView = content
        panel.setContentSize(panelSize)
        position(panel)
        if !panel.isVisible { panel.orderFrontRegardless() }

        // A gesture-enabled button is undecided between single, double, and
        // long press at the first down edge. Keep that pending state visible
        // until the recognizer emits a result and the action is dispatched.
        // Recording voice input is also persistent and is dismissed by the
        // voice state machine when the physical hold ends.
        guard !keepsVisible else { return }

        let work = DispatchWorkItem { [weak self, weak panel] in
            panel?.orderOut(nil)
            if self?.panel === panel {
                self?.dismissWorkItem = nil
            }
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (state == .failure ? 2.5 : 1.5), execute: work)
    }

    // Build the actual AppKit content separately from the nonactivating panel
    // so the same layout can be verified without showing a desktop window.
    func makeContent(button: RemoteButton, gesture: String, action: String, state: RemoteActionHUDState) -> NSView {
        // A real alpha-composited fill, not a blur material: text behind the
        // floating panel remains visible, while the HUD labels stay legible.
        let content = NSView(frame: NSRect(origin: .zero, size: panelSize))
        content.wantsLayer = true
        content.appearance = NSAppearance(named: .darkAqua)
        content.layer?.cornerRadius = 16
        content.layer?.masksToBounds = true
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor.white.withAlphaComponent(0.30).cgColor
        content.layer?.backgroundColor = NSColor(KeymapConsolePalette.background).withAlphaComponent(0.30).cgColor

        let marker = NSImageView(image: markerImage(for: state))
        marker.contentTintColor = state.color
        marker.imageScaling = .scaleProportionallyUpOrDown
        marker.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "\(button.displayName) · \(gesture)")
        title.alignment = .center
        title.identifier = NSUserInterfaceItemIdentifier("hud-title")
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = NSColor.white.withAlphaComponent(0.96)
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail

        let detail = NSTextField(labelWithString: "\(action) · \(state.title)")
        detail.alignment = .center
        detail.identifier = NSUserInterfaceItemIdentifier("hud-detail")
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.font = .systemFont(ofSize: 16, weight: .medium)
        detail.textColor = state.color.withAlphaComponent(0.92)
        detail.maximumNumberOfLines = 1
        // Keep the final state visible when an unusually long action is elided.
        detail.lineBreakMode = .byTruncatingMiddle

        let row = NSStackView(views: [marker, title])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        row.identifier = NSUserInterfaceItemIdentifier("hud-title-row")
        row.translatesAutoresizingMaskIntoConstraints = false

        let column = NSStackView(views: [row, detail])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 5
        column.identifier = NSUserInterfaceItemIdentifier("hud-content")
        column.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(column)
        // Auto Layout constrains the alignment rect, not the full NSTextField
        // frame. Account for native cell insets so the visible field remains
        // inside the same physical 16pt margins as the content column.
        let detailInsets = detail.alignmentRectInsets
        let detailHorizontalOutset = max(0, detailInsets.left + detailInsets.right)
        NSLayoutConstraint.activate([
            marker.widthAnchor.constraint(equalToConstant: 25),
            marker.heightAnchor.constraint(equalToConstant: 25),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            column.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            row.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            detail.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -detailHorizontalOutset),
        ])
        return content
    }

    private func dismissNow() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        panel?.orderOut(nil)
    }

    private func markerImage(for state: RemoteActionHUDState) -> NSImage {
        let symbolName: String
        switch state {
        case .pending: symbolName = "waveform"
        case .voiceStarting: symbolName = "waveform"
        case .voiceAudioReady: symbolName = "waveform"
        case .recording: symbolName = "waveform"
        case .ending: symbolName = "hourglass"
        case .queued: symbolName = "clock"
        case .success: symbolName = "checkmark"
        case .failure: symbolName = "exclamationmark"
        }
        return NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: state.title
        ) ?? NSImage()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func position(_ panel: NSPanel) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }

        let visible = screen.visibleFrame
        panel.setFrameOrigin(
            NSPoint(
                x: visible.midX - panel.frame.width / 2,
                y: visible.minY + 72
            )
        )
    }
}
