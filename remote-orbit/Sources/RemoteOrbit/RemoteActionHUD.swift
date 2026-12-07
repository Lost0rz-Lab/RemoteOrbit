import AppKit
import SwiftUI

/// A small, non-interactive overlay for confirming the action selected by a
/// physical remote button. It does not activate RemoteOrbit or run a polling
/// loop, so the current text field or web page keeps focus.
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
    static let backgroundAlpha: CGFloat = 0.52
    static let borderAlpha: CGFloat = 0.32
    static let reducedTransparencyBackgroundAlpha: CGFloat = 0.88
    static let increasedContrastBorderAlpha: CGFloat = 0.65
    static let increasedContrastBackgroundAlpha: CGFloat = 0.62

    private struct HUDViews {
        let container: RemoteActionHUDContainerView
        let marker: NSImageView
        let title: NSTextField
        let detail: NSTextField
    }

    private let panelSize = NSSize(width: 430, height: 78)
    private let isEnabledProvider: () -> Bool
    private let reduceTransparencyProvider: () -> Bool
    private let increaseContrastProvider: () -> Bool
    private let presentPanel: (NSPanel) -> Void
    private let dismissPanel: (NSPanel) -> Void
    private var panel: NSPanel?
    private var hudViews: HUDViews?
    private var dismissWorkItem: DispatchWorkItem?

    var hasPendingAutoDismiss: Bool {
        dismissWorkItem != nil
    }

    init(
        isEnabled: @escaping () -> Bool = { AppStorage.actionHUDEnabled },
        reduceTransparency: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency },
        increaseContrast: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast },
        presentPanel: @escaping (NSPanel) -> Void = { panel in
            panel.orderFrontRegardless()
        },
        dismissPanel: @escaping (NSPanel) -> Void = { panel in
            panel.orderOut(nil)
        }
    ) {
        self.isEnabledProvider = isEnabled
        self.reduceTransparencyProvider = reduceTransparency
        self.increaseContrastProvider = increaseContrast
        self.presentPanel = presentPanel
        self.dismissPanel = dismissPanel
    }

    func show(
        button: RemoteButton,
        gesture: String,
        action: String,
        state: RemoteActionHUDState,
        keepsVisible: Bool = false
    ) {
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
        guard isEnabledProvider() else {
            dismissNow()
            return
        }

        let panel = panel ?? makePanel()
        self.panel = panel
        dismissWorkItem?.cancel()
        dismissWorkItem = nil

        let views: HUDViews
        if let existing = hudViews, panel.contentView === existing.container {
            views = existing
        } else {
            views = buildContentViews()
            hudViews = views
            panel.contentView = views.container
        }
        configure(views, button: button, gesture: gesture, action: action, state: state)
        panel.setContentSize(panelSize)
        views.container.layoutSubtreeIfNeeded()
        position(panel)
        presentPanel(panel)

        // A gesture-enabled button is undecided between single, double, and
        // long press at the first down edge. Keep that pending state visible
        // until the recognizer emits a result and the action is dispatched.
        // Recording voice input is also persistent and is dismissed by the
        // voice state machine when the physical hold ends.
        guard !keepsVisible else { return }

        let work = DispatchWorkItem { [weak self, weak panel] in
            if let self {
                if self.panel === panel {
                    self.dismissWorkItem = nil
                }
                if let panel {
                    self.dismissPanel(panel)
                }
            } else {
                panel?.orderOut(nil)
            }
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (state == .failure ? 2.5 : 1.5), execute: work)
    }

    // Build the actual AppKit content separately from the nonactivating panel
    // so the same layout can be verified without showing a desktop window.
    func makeContent(button: RemoteButton, gesture: String, action: String, state: RemoteActionHUDState) -> NSView {
        let views = buildContentViews()
        configure(views, button: button, gesture: gesture, action: action, state: state)
        return views.container
    }

    private func buildContentViews() -> HUDViews {
        let content = RemoteActionHUDContainerView(
            frame: NSRect(origin: .zero, size: panelSize),
            alphasProvider: { [weak self] in
                self?.effectiveSurfaceAlphas() ?? (Self.backgroundAlpha, Self.borderAlpha)
            }
        )
        content.appearance = NSAppearance(named: .darkAqua)

        let marker = NSImageView()
        marker.identifier = NSUserInterfaceItemIdentifier("hud-marker")
        marker.imageScaling = .scaleProportionallyUpOrDown
        marker.translatesAutoresizingMaskIntoConstraints = false
        marker.wantsLayer = true
        marker.shadow = makeLegibilityShadow()

        let title = NSTextField(labelWithString: "")
        title.alignment = .center
        title.identifier = NSUserInterfaceItemIdentifier("hud-title")
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = NSColor.white
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        title.wantsLayer = true
        title.shadow = makeLegibilityShadow()

        let detail = NSTextField(labelWithString: "")
        detail.alignment = .center
        detail.identifier = NSUserInterfaceItemIdentifier("hud-detail")
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.font = .systemFont(ofSize: 16, weight: .medium)
        detail.maximumNumberOfLines = 1
        // Keep the final state visible when an unusually long action is elided.
        detail.lineBreakMode = .byTruncatingMiddle
        detail.wantsLayer = true
        detail.shadow = makeLegibilityShadow()

        let row = NSStackView(views: [marker, title])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        row.identifier = NSUserInterfaceItemIdentifier("hud-title-row")
        row.translatesAutoresizingMaskIntoConstraints = false
        row.setHuggingPriority(.defaultHigh, for: .horizontal)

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
        return HUDViews(container: content, marker: marker, title: title, detail: detail)
    }

    private func configure(
        _ views: HUDViews,
        button: RemoteButton,
        gesture: String,
        action: String,
        state: RemoteActionHUDState
    ) {
        views.container.applyLayerAppearance()
        views.marker.image = markerImage(for: state)
        views.marker.contentTintColor = state.color
        views.title.stringValue = "\(button.displayName) · \(gesture)"
        views.detail.stringValue = "\(action) · \(state.title)"
        views.detail.textColor = state.color
    }

    private func effectiveSurfaceAlphas() -> (background: CGFloat, border: CGFloat) {
        let reduceTransparency = reduceTransparencyProvider()
        let increaseContrast = increaseContrastProvider()
        let backgroundAlpha: CGFloat
        if reduceTransparency {
            backgroundAlpha = Self.reducedTransparencyBackgroundAlpha
        } else if increaseContrast {
            backgroundAlpha = Self.increasedContrastBackgroundAlpha
        } else {
            backgroundAlpha = Self.backgroundAlpha
        }
        let borderAlpha = increaseContrast ? Self.increasedContrastBorderAlpha : Self.borderAlpha
        return (backgroundAlpha, borderAlpha)
    }

    private func dismissNow() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        if let panel {
            dismissPanel(panel)
        }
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

    private func makeLegibilityShadow() -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        return shadow
    }

    func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // WindowServer window shadows darken the interior of borderless translucent panels on macOS.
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

private final class RemoteActionHUDContainerView: NSView {
    private let alphasProvider: () -> (background: CGFloat, border: CGFloat)

    override var wantsUpdateLayer: Bool { true }

    init(
        frame frameRect: NSRect,
        alphasProvider: @escaping () -> (background: CGFloat, border: CGFloat)
    ) {
        self.alphasProvider = alphasProvider
        super.init(frame: frameRect)
        wantsLayer = true
        applyLayerAppearance()
    }

    required init?(coder: NSCoder) {
        self.alphasProvider = { (RemoteActionHUD.backgroundAlpha, RemoteActionHUD.borderAlpha) }
        super.init(coder: coder)
        wantsLayer = true
        applyLayerAppearance()
    }

    override func updateLayer() {
        applyLayerAppearance()
    }

    func applyLayerAppearance() {
        guard let layer else { return }
        let (backgroundAlpha, borderAlpha) = alphasProvider()
        let baseColor = NSColor(KeymapConsolePalette.background)
        let tintColor = baseColor.usingColorSpace(.sRGB) ?? baseColor
        layer.cornerRadius = 16
        layer.masksToBounds = true
        layer.borderWidth = 1
        layer.borderColor = NSColor.white.withAlphaComponent(borderAlpha).cgColor
        layer.backgroundColor = tintColor.withAlphaComponent(backgroundAlpha).cgColor
    }
}
