// KeymapOverlay.swift — contextual remote-control map
//
// Shows the effective mapping for the current foreground application as a
// translucent, interactive controller-shaped reference. The target route is
// captured before the panel can take keyboard focus.

import AppKit
import SwiftUI

struct KeymapActionLine: Identifiable, Equatable {
    let id: String
    let gesture: String
    let action: String
}

struct KeymapButtonPresentation: Identifiable, Equatable {
    let button: RemoteButton
    let lines: [KeymapActionLine]

    var id: String { button.id }
}

struct KeymapPresentation: Equatable {
    let appName: String
    let scopeName: String
    let targetBundleIdentifier: String?
    let routeSource: String
    let buttons: [KeymapButtonPresentation]

    static func resolve(
        store: MappingStore,
        route: ApplicationRouteSnapshot = MappingStore.preferredApplicationRoute(),
        scope frozenScope: MappingEditScope? = nil
    ) -> KeymapPresentation {
        let bundleID = route.bundleIdentifier
        let appName = displayName(for: bundleID)
        let template = bundleID.flatMap { store.activeTemplate(for: $0) }
        let scope = frozenScope ?? template.map {
            MappingEditScope.app(bundleID: $0.appBundleIdentifier, templateID: $0.id)
        } ?? .global
        let scopeName: String
        switch scope {
        case .global: scopeName = "通用映射"
        case let .app(targetBundleID, id):
            let target = store.activeTemplate(for: targetBundleID)
            scopeName = target?.id == id ? (target?.templateName ?? "程序模板") : "模板已变更 · 请重新打开"
        }
        let buttons = RemoteButton.allCases.map { button in
            let snapshot = store.buttonEditSnapshot(for: button, scope: scope)
            return KeymapButtonPresentation(
                button: button,
                lines: snapshot.map {
                    actionLines(for: button, binding: $0.effectiveBinding, profile: $0.effectiveProfile)
                } ?? []
            )
        }

        return KeymapPresentation(
            appName: appName,
            scopeName: scopeName,
            targetBundleIdentifier: bundleID,
            routeSource: routeSourceLabel(route.source),
            buttons: buttons
        )
    }

    static func displayName(for bundleIdentifier: String?) -> String {
        guard let bundleIdentifier else { return "通用映射" }
        if let known = AppTemplatePresetLibrary.knownApps.first(where: {
            $0.bundleIdentifier == bundleIdentifier
        }) {
            return known.displayName
        }
        if let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier
        ).first,
           let name = running.localizedName,
           !name.isEmpty {
            return name
        }
        return bundleIdentifier
    }

    private static func routeSourceLabel(_ source: String) -> String {
        switch source {
        case "frontmost": return "当前前台程序"
        case "accessibility-focus": return "当前输入焦点"
        case "cached": return "最近使用程序"
        case "global": return "通用映射"
        default: return "当前程序"
        }
    }

    static func actionLines(
        for button: RemoteButton,
        binding: ButtonBinding,
        profile: ButtonGestureProfile
    ) -> [KeymapActionLine] {
        if button == .microphone {
            return [
                KeymapActionLine(
                    id: "\(button.rawValue)-long",
                    gesture: "长按",
                    action: "遥控器语音输入"
                )
            ]
        }

        var lines: [KeymapActionLine] = []

        if case .voiceKeyDefault = binding {
            lines.append(
                KeymapActionLine(
                    id: "\(button.rawValue)-single-voice",
                    gesture: "单击",
                    action: "禁用"
                )
            )
        } else {
            let trigger = (!profile.usesAdvancedGestures && binding.shortcutTriggerMode == .repeatWhileHeld)
                ? "单击 · 重复"
                : "单击"
            lines.append(
                KeymapActionLine(
                    id: "\(button.rawValue)-single",
                    gesture: trigger,
                    action: binding.hudDisplayName
                )
            )
        }

        let hasRemoteVoiceLongPress = profile.longPressEnabled
            && profile.longPress == .voiceKeyDefault
            && profile.longPressBehavior != .none
        guard profile.usesAdvancedGestures || hasRemoteVoiceLongPress else {
            return lines
        }

        if profile.doubleTapEnabled,
           let doubleTap = profile.doubleTap,
           doubleTap.isUsableGestureAction {
            lines.append(
                KeymapActionLine(
                    id: "\(button.rawValue)-double",
                    gesture: "双击",
                    action: doubleTap.hudDisplayName
                )
            )
        }

        if profile.longPressEnabled,
           let longPress = profile.longPress,
           profile.longPressBehavior != .none,
           longPress.isUsableGestureAction || longPress == .voiceKeyDefault {
            let gesture = profile.longPressBehavior == .repeatWhileHeld
                ? "长按 · 重复"
                : "长按"
            let action = longPress == .voiceKeyDefault
                ? "遥控器语音输入"
                : longPress.hudDisplayName
            lines.append(
                KeymapActionLine(
                    id: "\(button.rawValue)-long",
                    gesture: gesture,
                    action: action
                )
            )
        }

        return lines
    }
}

enum KeymapConsolePalette {
    static let green = Color(red: 57.0 / 255, green: 217.0 / 255, blue: 138.0 / 255)
    static let background = Color(red: 0.07, green: 0.09, blue: 0.10)
    static let card = Color.black.opacity(0.43)
    static let primary = Color(red: 0.96, green: 0.97, blue: 0.97)
    static let secondary = Color(red: 0.73, green: 0.77, blue: 0.78)
}

/// Explicit contrast rather than system accent-colored text on dark glass.
struct KeymapConsoleButtonStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(prominent ? Color.black : KeymapConsolePalette.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .background(prominent ? KeymapConsolePalette.green : Color.white.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? (configuration.isPressed ? 0.76 : 1) : 0.46)
            .contentShape(Rectangle())
    }
}

enum KeymapOverlayLayout {
    // Keep the physical power glyph as a passive reference only.
    // Move Up to the left column to balance six editable callouts per side.
    static let leftButtons: [RemoteButton] = [.up, .left, .down, .back, .home, .menu]
    static let rightButtons: [RemoteButton] = [.microphone, .ok, .right, .volumeUp, .volumeDown, .tv]
    static let maximumMapWidth: CGFloat = 2200
    static let maximumCardWidth: CGFloat = 460
    static let remoteDesignSize = CGSize(width: 160, height: 420)
    static let primaryFontSize: CGFloat = 18
    static let cardTitleSize: CGFloat = 20
    static let secondaryFontSize: CGFloat = 14

    struct OverviewMetrics {
        let side: CGFloat
        let remoteWidth: CGFloat
        let remoteHeight: CGFloat
        let gap: CGFloat
        let padding: CGFloat
        let cardSpacing: CGFloat
        let cardVerticalPadding: CGFloat
        let cardHorizontalPadding: CGFloat
        let cardLineSpacing: CGFloat
        let cardMinHeight: CGFloat
        let iconSize: CGFloat
        let titleFontSize: CGFloat
        let actionFontSize: CGFloat
        let gestureFontSize: CGFloat
        let estimatedColumnHeights: (left: CGFloat, right: CGFloat)
    }

    /// Fit the overview map to the viewport left between the header and status
    /// bar. Line counts include each card title and its visible action/status
    /// rows, so dense cards influence the same scale as the rendered content.
    static func overviewMetrics(
        panelWidth: CGFloat,
        viewportHeight: CGFloat,
        leftLineCounts: [Int],
        rightLineCounts: [Int]
    ) -> OverviewMetrics {
        let widths = centeredWidths(panelWidth: panelWidth)
        let safeHeight = max(1, viewportHeight)
        let remoteHeight = min(safeHeight, min(widths.remote * 420 / 160, max(180, safeHeight - 8)))
        let remoteWidth = min(widths.remote, remoteHeight * 160 / 420)
        let gap = (panelWidth - widths.padding * 2 - widths.side * 2 - remoteWidth) / 2
        let leftCounts = leftLineCounts.map { max(1, $0) }
        let rightCounts = rightLineCounts.map { max(1, $0) }

        func cardHeight(_ count: Int, scale: CGFloat) -> CGFloat {
            let title = 15 + (cardTitleSize - 15) * scale
            let action = 14 + (primaryFontSize - 14) * scale
            let icon = 20 + 10 * scale
            let lineSpacing = 2 + 4 * scale
            let verticalPadding = 3 + 9 * scale
            let minimumHeight = 46 + 30 * scale
            let titleRow = max(icon, title * 1.2)
            let actionRows = CGFloat(max(0, count - 1))
            let contentHeight = titleRow + (actionRows > 0 ? lineSpacing : 0)
                + actionRows * (action * 1.22 + lineSpacing)
                + verticalPadding * 2
            return max(minimumHeight, contentHeight)
        }
        func columnHeight(_ counts: [Int], scale: CGFloat, spacing: CGFloat) -> CGFloat {
            counts.reduce(CGFloat(0)) { $0 + cardHeight($1, scale: scale) }
                + CGFloat(max(0, counts.count - 1)) * spacing
        }

        let baseCardSpacing = cardSpacing(remoteWidth: remoteWidth)
        let cardBudget = max(1, safeHeight - 8) // reserve the map's vertical inset
        var scale: CGFloat = 1
        let tallestColumn = max(
            columnHeight(leftCounts, scale: scale, spacing: baseCardSpacing),
            columnHeight(rightCounts, scale: scale, spacing: baseCardSpacing)
        )
        if tallestColumn > cardBudget {
            var low: CGFloat = 0
            var high: CGFloat = 1
            for _ in 0..<24 {
                let middle = (low + high) / 2
                let spacing = 2 + (baseCardSpacing - 2) * middle
                let needed = max(
                    columnHeight(leftCounts, scale: middle, spacing: spacing),
                    columnHeight(rightCounts, scale: middle, spacing: spacing)
                )
                if needed <= cardBudget { low = middle } else { high = middle }
            }
            scale = low
        }

        let fittedSpacing = 2 + (baseCardSpacing - 2) * scale
        let titleSize = 15 + (cardTitleSize - 15) * scale
        let actionSize = 14 + (primaryFontSize - 14) * scale
        let gestureSize = 12 + (secondaryFontSize - 12) * scale
        let verticalPadding = 3 + 9 * scale
        let minHeight = 46 + 30 * scale
        return OverviewMetrics(
            side: widths.side,
            remoteWidth: remoteWidth,
            remoteHeight: remoteHeight,
            gap: gap,
            padding: widths.padding,
            cardSpacing: fittedSpacing,
            cardVerticalPadding: verticalPadding,
            cardHorizontalPadding: 4 + 8 * scale,
            cardLineSpacing: 2 + 4 * scale,
            cardMinHeight: minHeight,
            iconSize: 20 + 10 * scale,
            titleFontSize: titleSize,
            actionFontSize: actionSize,
            gestureFontSize: gestureSize,
            estimatedColumnHeights: (
                columnHeight(leftCounts, scale: scale, spacing: fittedSpacing),
                columnHeight(rightCounts, scale: scale, spacing: fittedSpacing)
            )
        )
    }

    static func centeredWidths(panelWidth: CGFloat) -> (side: CGFloat, remote: CGFloat, gap: CGFloat, padding: CGFloat) {
        // Let the map grow on a large display without making the cards
        // themselves into full-width strips. Spend surplus width on leaders.
        let contentWidth = min(panelWidth, max(1120, min(maximumMapWidth, panelWidth * 0.93)))
        let compact = contentWidth < 850
        let padding = (compact ? CGFloat(14) : CGFloat(24)) + (panelWidth - contentWidth) / 2
        let minimumGap: CGFloat = compact ? 24 : 54
        let remote = min(300, max(108, contentWidth * 0.22))
        let innerWidth = panelWidth - 2 * padding
        let side = min(maximumCardWidth, max(0, (innerWidth - 2 * minimumGap - remote) / 2))
        let gap = max(minimumGap, (innerWidth - remote - 2 * side) / 2)
        return (side, remote, gap, padding)
    }

    static func cardSpacing(remoteWidth: CGFloat) -> CGFloat {
        min(24, max(10, (remoteWidth - 160) * 0.14))
    }

    static func statusColumnCount(availableWidth: CGFloat) -> Int {
        max(1, min(7, Int(max(0, availableWidth) / 156)))
    }

    static func remoteCenter(for button: RemoteButton) -> CGPoint {
        switch button {
        case .power: return CGPoint(x: 47, y: 40)
        case .microphone: return CGPoint(x: 113, y: 40)
        case .up: return CGPoint(x: 80, y: 94)
        case .left: return CGPoint(x: 34, y: 140)
        case .ok: return CGPoint(x: 80, y: 140)
        case .right: return CGPoint(x: 126, y: 140)
        case .down: return CGPoint(x: 80, y: 186)
        case .back: return CGPoint(x: 45, y: 236)
        case .home: return CGPoint(x: 45, y: 294)
        case .volumeUp: return CGPoint(x: 115, y: 243)
        case .volumeDown: return CGPoint(x: 115, y: 287)
        case .menu: return CGPoint(x: 45, y: 352)
        case .tv: return CGPoint(x: 115, y: 352)
        }
    }

    static func remoteAnchor(for button: RemoteButton, in frame: CGRect) -> CGPoint {
        let center = remoteCenter(for: button)
        let scale = min(frame.width / remoteDesignSize.width, frame.height / remoteDesignSize.height)
        return CGPoint(x: frame.midX + (center.x - remoteDesignSize.width / 2) * scale,
                       y: frame.midY + (center.y - remoteDesignSize.height / 2) * scale)
    }

    static func editorWidth(sideWidth: CGFloat, availableWidth: CGFloat) -> CGFloat {
        min(availableWidth, min(480, max(290, sideWidth + 60)))
    }

    static func panelFrame(in visibleFrame: NSRect) -> NSRect {
        let width = visibleFrame.width * 0.8
        let height = visibleFrame.height * 0.8
        return NSRect(x: visibleFrame.midX - width / 2,
                      y: visibleFrame.midY - height / 2,
                      width: width, height: height)
    }
}

/// A held inspect action can produce repeated gesture callbacks. Only the
/// first callback may toggle the panel. Release merely re-arms the action.
struct KeymapInvocationGate {
    private var heldButtons: Set<RemoteButton> = []

    mutating func accept(_ button: RemoteButton, isHeld: Bool) -> Bool {
        if heldButtons.contains(button) { return false }
        if isHeld { heldButtons.insert(button) }
        return true
    }

    mutating func release(_ button: RemoteButton) {
        heldButtons.remove(button)
    }

    mutating func preserveHeld(_ buttons: Set<RemoteButton>) {
        heldButtons.formIntersection(buttons)
    }

    mutating func reset() {
        heldButtons.removeAll()
    }
}

struct KeymapRuntimeStatus: Identifiable, Equatable {
    enum Level: Equatable {
        case ready, standby, warning, problem
    }

    let id: String
    let title: String
    let detail: String
    let level: Level
}

enum KeymapFeedback: Equatable {
    case info, success, error

    var tint: Color {
        switch self {
        case .info: return .secondary
        case .success: return .green
        case .error: return .red
        }
    }

    var symbol: String {
        switch self {
        case .info: return "info.circle"
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.circle.fill"
        }
    }
}

enum KeymapEditorTransition: Equatable {
    case close
    case overview
    case select(RemoteButton)
    case scope(MappingEditScope)
    case createApplication
    case settings
    case settingsAt(String)
    case pin(RemoteButton, GlobalMappingSlot, Bool)
}

struct KeymapRecordingRequest: Equatable, Identifiable {
    let id = UUID()
    let button: RemoteButton
    let scope: MappingEditScope
    let slot: GlobalMappingSlot
}

/// Transient editing state for one panel. It never owns persisted mappings.
final class KeymapOverlaySession: ObservableObject {
    let route: ApplicationRouteSnapshot
    @Published private(set) var initialScope: MappingEditScope
    @Published private(set) var selection: RemoteButton?
    @Published var scope: MappingEditScope
    @Published var draft: MappingButtonDraft?
    @Published var pending: KeymapEditorTransition?
    @Published private(set) var recording: KeymapRecordingRequest?
    @Published private(set) var lastRecordingSlot: GlobalMappingSlot?
    @Published private(set) var voiceRecordingID: UUID?
    @Published var voiceEditing = false
    @Published var voiceDraftDirty = false
    @Published var voiceApplying = false
    @Published private(set) var settingsVisible = false
    @Published var settingsTarget: String?
    @Published var settingsModalActive = false
    @Published var settingsOperationActive = false
    var onRecordingChanged: (Bool) -> Void = { _ in }
    var onActionHUDChanged: (Bool) -> Void = { _ in }
    var onAudioChanged: () -> Void = {}
    var runtimeStatuses: () -> [KeymapRuntimeStatus] = { [] }
    var saveVoiceDraftForNavigation: (() -> Void)?
    var discardVoiceDraftForNavigation: (() -> Void)?

    var blocksNavigation: Bool {
        recording != nil || voiceRecordingID != nil || voiceEditing || voiceApplying
    }
    @Published var message: String?
    @Published private(set) var feedback: KeymapFeedback = .info
    private let store: MappingStore
    private var lastEnabledSingleBinding: ButtonBinding?
    var onClose: () -> Void = {}
    var presentFilePanel: (NSSavePanel, @escaping (NSApplication.ModalResponse) -> Void) -> Void = { panel, completion in
        completion(panel.runModal())
    }
    var acquireInputFocus: () -> Bool = { true }
    var releaseInputFocus: () -> Void = {}
    var hasInputFocus: () -> Bool = { true }

    init(store: MappingStore, route: ApplicationRouteSnapshot) {
        self.store = store
        self.route = route
        let template = store.activeTemplate(for: route.bundleIdentifier)
        let resolved = template.map {
            MappingEditScope.app(bundleID: $0.appBundleIdentifier, templateID: $0.id)
        } ?? .global
        initialScope = resolved
        scope = resolved
    }

    /// Explicit blank clicks cancel recording first; a pending confirmation
    /// is never replaced or silently discarded by subsequent outside clicks.
    func dismissFromClick(outsidePanel: Bool) {
        guard pending == nil, !voiceApplying, !settingsModalActive, !settingsOperationActive else { return }
        if settingsVisible && !outsidePanel { request(.overview); return }
        if recording != nil || voiceRecordingID != nil { interruptRecording() }
        if outsidePanel { request(.close) }
        else if selection != nil { request(.overview) }
    }

    func resolvePending(saveChanges: Bool) {
        guard pending != nil, !voiceApplying else { return }
        if voiceEditing {
            if saveChanges { saveVoiceDraftForNavigation?() }
            else {
                discardVoiceDraftForNavigation?()
                completeVoiceNavigation()
            }
        } else if saveChanges { save() }
        else { discard() }
    }

    func reportVoiceNavigationError(_ text: String) {
        guard pending != nil else { return }
        feedback = .error
        message = text
    }

    func completeVoiceNavigation() {
        guard let next = pending else { return }
        voiceEditing = false
        voiceDraftDirty = false
        perform(next)
    }

    func discardAndReturnToOverview() {
        guard !blocksNavigation, pending == nil else { return }
        releaseInputFocus()
        perform(.overview)
    }

    var editingAppName: String {
        if case let .app(bundleID, id) = scope {
            return store.template(withID: id)?.appName ?? KeymapPresentation.displayName(for: bundleID)
        }
        return "通用映射"
    }

    func isPinned(_ button: RemoteButton, slot: GlobalMappingSlot) -> Bool {
        store.isGloballyPinned(button, slot: slot)
    }

    /// Template management is only invoked after entering the clean settings layer.
    /// Changing the edit target never changes the captured foreground route.
    func editActiveTemplate(_ id: UUID) {
        guard settingsVisible, !settingsModalActive, !settingsOperationActive,
              let template = store.template(withID: id),
              store.activeTemplate(for: template.appBundleIdentifier)?.id == id else { return }
        refreshMappingScope()
        releaseInputFocus()
        scope = .app(bundleID: template.appBundleIdentifier, templateID: id)
        perform(.overview)
    }

    func refreshMappingScope() {
        initialScope = store.activeTemplate(for: route.bundleIdentifier).map {
            .app(bundleID: $0.appBundleIdentifier, templateID: $0.id)
        } ?? .global
        if case let .app(bundleID, _) = scope {
            scope = store.activeTemplate(for: bundleID).map {
                .app(bundleID: $0.appBundleIdentifier, templateID: $0.id)
            } ?? .global
        }
        reload()
    }

    func request(_ transition: KeymapEditorTransition) {
        guard !settingsModalActive, !settingsOperationActive else { return }
        if settingsVisible && transition == .settings { return }
        if voiceEditing, voiceRecordingID == nil, !voiceApplying, pending == nil {
            if case let .select(button) = transition, button == selection || button == .power { return }
            if case let .scope(target) = transition, target == scope { return }
            if voiceDraftDirty {
                pending = transition
                return
            }
            discardVoiceDraftForNavigation?()
            voiceEditing = false
            voiceDraftDirty = false
        }
        guard !blocksNavigation else {
            message = "请先完成或取消当前录制或语音快捷键编辑。"
            return
        }
        guard pending == nil else { return }
        if case let .select(button) = transition,
           button == selection || button == .power { return }
        if case let .scope(target) = transition, target == scope { return }
        releaseInputFocus()
        if draft?.isDirty == true {
            pending = transition
            return
        }
        perform(transition)
    }

    private func perform(_ transition: KeymapEditorTransition) {
        pending = nil
        voiceDraftDirty = false
        message = nil
        feedback = .info
        lastRecordingSlot = nil
        switch transition {
        case .close:
            onClose()
        case .settings:
            selection = nil
            draft = nil
            settingsTarget = nil
            settingsVisible = true
        case let .settingsAt(target):
            selection = nil
            draft = nil
            settingsTarget = target
            settingsVisible = true
        case .overview:
            settingsVisible = false
            selection = nil
            draft = nil
        case let .select(button):
            settingsVisible = false
            selection = button
            reload()
        case let .scope(target):
            scope = target
            reload()
        case let .pin(button, slot, pinned):
            guard button != .microphone, button != .power, store.configurationWarning == nil else {
                message = "当前配置不可修改"
                feedback = .error
                return
            }
            do {
                try store.setPinForSettings(pinned, button: button, slot: slot)
                reload()
                message = pinned ? "此手势已锁定为通用映射" : "已解除全局锁定"
                feedback = .success
            } catch {
                message = error.localizedDescription
                feedback = .error
            }
        case .createApplication:
            guard let bundleID = route.bundleIdentifier else { return }
            do {
                let id = try store.createContextualTemplate(bundleID: bundleID,
                    appName: KeymapPresentation.displayName(for: bundleID))
                initialScope = .app(bundleID: bundleID, templateID: id)
                scope = initialScope
                reload()
                feedback = .success
                message = "已创建当前应用映射"
            } catch {
                feedback = .error
                message = error.localizedDescription
            }
        }
    }

    func reload() {
        lastEnabledSingleBinding = nil
        guard let selection, selection != .microphone else {
            draft = nil
            return
        }
        draft = store.buttonEditSnapshot(for: selection, scope: scope).map { MappingButtonDraft(snapshot: $0) }
        if let binding = draft?.binding, binding.isUsableGestureAction {
            lastEnabledSingleBinding = binding
        }
        if draft == nil { message = "原模板已不再生效，请关闭并重新打开控制台。" }
    }

    func save() {
        guard recording == nil, let draft else { return }
        releaseInputFocus()
        do {
            try store.commitButtonEdit(draft)
            if let next = pending {
                perform(next)
            } else {
                reload()
                message = "已保存"
                feedback = .success
            }
        } catch {
            message = error.localizedDescription
            feedback = .error
        }
    }

    func discard() {
        guard recording == nil else { return }
        releaseInputFocus()
        if let next = pending {
            perform(next)
        } else {
            reload()
            message = nil
        }
    }

    func reset() {
        guard let draft, recording == nil, pending == nil else { return }
        var reset = store.resetButtonDraft(draft)
        normalize(&reset)
        self.draft = reset
        lastEnabledSingleBinding = reset.binding.isUsableGestureAction ? reset.binding : nil
        message = nil
    }

    @discardableResult
    func requestInputFocus() -> Bool {
        guard acquireInputFocus() else {
            feedback = .error
            message = "当前键盘输入由其他操作占用，请稍后再编辑或录制。"
            return false
        }
        return true
    }

    func canStartRecording(_ request: KeymapRecordingRequest) -> Bool {
        recording == request && hasInputFocus()
    }

    func startVoiceRecording() {
        guard selection == .microphone, voiceEditing, !voiceApplying,
              voiceRecordingID == nil, recording == nil, requestInputFocus() else { return }
        voiceRecordingID = UUID()
        message = nil
    }

    func canStartVoiceRecording(_ id: UUID) -> Bool {
        voiceRecordingID == id && hasInputFocus()
    }

    @discardableResult
    func finishVoiceRecording(_ id: UUID) -> Bool {
        guard voiceRecordingID == id else { return false }
        voiceRecordingID = nil
        releaseInputFocus()
        return true
    }

    func interruptRecording() {
        if let id = voiceRecordingID {
            voiceRecordingID = nil
            ShortcutCaptureMonitor.interruptInlineCapture(sessionID: id)
            feedback = .info
            message = "已中断语音快捷键录制，草稿仍保留。"
        }
        guard let request = recording else { return }
        // Invalidate the request before monitor teardown: onStopped can
        // synchronously complete a pending clear/cancel callback.
        recording = nil
        ShortcutCaptureMonitor.interruptInlineCapture(sessionID: request.id)
        feedback = .info
        message = "已取消录制，未保存的映射仍保留。"
    }

    func startRecording(_ slot: GlobalMappingSlot) {
        guard recording == nil, pending == nil, let draft,
              draft.original.canEdit(slot), requestInputFocus() else { return }
        lastRecordingSlot = slot
        recording = KeymapRecordingRequest(button: draft.original.button, scope: scope, slot: slot)
        message = nil
        feedback = .info
    }

    func cancelRecording(_ request: KeymapRecordingRequest) {
        guard recording == request else { return }
        recording = nil
        releaseInputFocus()
    }

    func finishRecording(_ request: KeymapRecordingRequest, binding: ButtonBinding?) {
        guard recording == request, selection == request.button, scope == request.scope else { return }
        setBinding(binding, for: request.slot)
        recording = nil
        releaseInputFocus()
    }

    func setBinding(_ value: ButtonBinding?, for slot: GlobalMappingSlot) {
        guard pending == nil, var draft, draft.original.canEdit(slot) else { return }
        switch slot {
        case .single:
            draft.binding = value ?? .preset(.disabled)
            lastEnabledSingleBinding = draft.binding.isUsableGestureAction ? draft.binding : nil
        case .doubleTap:
            draft.profile = MappingEditPolicy.updatedGestureProfile(draft.profile, setting: value, for: .doubleTap)
            draft.profile.doubleTapEnabled = value?.isUsableGestureAction == true
        case .longPress:
            draft.profile = MappingEditPolicy.updatedGestureProfile(draft.profile, setting: value, for: .longPress)
            draft.profile.longPressEnabled = value?.isUsableGestureAction == true
        }
        normalize(&draft)
        self.draft = draft
        message = nil
    }

    func setEnabled(_ enabled: Bool, for slot: GlobalMappingSlot) {
        guard pending == nil, recording == nil, var draft, draft.original.canEdit(slot) else { return }
        message = nil
        switch slot {
        case .single:
            if !enabled {
                if draft.binding.isUsableGestureAction { lastEnabledSingleBinding = draft.binding }
                draft.binding = .preset(.disabled)
            } else {
                if let previous = lastEnabledSingleBinding { draft.binding = previous }
                else {
                    let fallback = DefaultBindings.all[draft.original.button] ?? .preset(.disabled)
                    draft.binding = fallback
                    if fallback.isDisabled { message = "请选择功能或录制快捷键以启用单击。" }
                }
            }
        case .doubleTap:
            guard !enabled || draft.profile.doubleTap?.isUsableGestureAction == true else {
                message = "请选择功能或录制快捷键以启用双击。"
                return
            }
            draft.profile.doubleTapEnabled = enabled
        case .longPress:
            guard !enabled || draft.profile.longPress?.isUsableGestureAction == true else {
                message = "请选择功能或录制快捷键以启用长按。"
                return
            }
            draft.profile.longPressEnabled = enabled
            if enabled && draft.profile.longPressBehavior == .none { draft.profile.longPressBehavior = .triggerOnce }
        }
        normalize(&draft)
        self.draft = draft
    }

    func setLongBehavior(_ behavior: ButtonLongPressBehavior) {
        guard pending == nil, recording == nil, var draft, draft.original.canEdit(.longPress) else { return }
        draft.profile.longPressBehavior = behavior
        self.draft = draft
    }

    func setSingleTrigger(_ trigger: ShortcutTriggerMode) {
        guard pending == nil, recording == nil, var draft, draft.original.canEdit(.single),
              case let .shortcut(chord, _) = draft.binding else { return }
        draft.binding = .shortcut(chord, trigger: trigger)
        normalize(&draft)
        self.draft = draft
    }

    func effectiveProfile(_ draft: MappingButtonDraft) -> ButtonGestureProfile {
        let original = draft.original
        if original.scope == .global { return draft.profile }
        let pins = Set(original.pinnedSlots.map { GlobalMappingKey(button: original.button, slot: $0) })
        return MappingStore.mergedGestureProfile(global: original.effectiveProfile,
                                               template: draft.profile,
                                               button: original.button,
                                               globallyPinnedSlots: pins)
    }

    private func normalize(_ draft: inout MappingButtonDraft) {
        if draft.original.canEdit(.single) {
            draft.binding = MappingEditPolicy.normalizedSingleBinding(draft.binding, profile: effectiveProfile(draft))
            if draft.binding.isUsableGestureAction { lastEnabledSingleBinding = draft.binding }
        }
    }
}

private final class KeymapPanel: NSPanel {
    var permitsKeyboardFocus: () -> Bool = { true }
    override var canBecomeKey: Bool { permitsKeyboardFocus() }
    override var canBecomeMain: Bool { false }
}

final class KeymapOverlayController: NSObject, NSWindowDelegate {
    private var panel: KeymapPanel?
    private var session: KeymapOverlaySession?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }
    var settingsMaintenanceActive: Bool {
        session?.settingsOperationActive == true || session?.settingsModalActive == true
    }

    deinit {
        removeClickMonitors()
    }

    func show(store: MappingStore, permitsKeyboardFocus: @escaping () -> Bool = { true },
              runtimeStatuses: @escaping () -> [KeymapRuntimeStatus] = { [] },
              onRecordingChanged: @escaping (Bool) -> Void = { _ in },
              onActionHUDChanged: @escaping (Bool) -> Void = { _ in },
              onAudioChanged: @escaping () -> Void = {}) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.show(store: store, permitsKeyboardFocus: permitsKeyboardFocus,
                           runtimeStatuses: runtimeStatuses, onRecordingChanged: onRecordingChanged,
                           onActionHUDChanged: onActionHUDChanged,
                           onAudioChanged: onAudioChanged)
            }
            return
        }
        guard !isVisible else { return }

        // Capture before the interactive panel can change the focused app.
        let route = MappingStore.preferredApplicationRoute()
        guard let screen = NSScreen.screens.first(where: {
            $0.frame.contains(NSEvent.mouseLocation)
        }) ?? NSScreen.main ?? NSScreen.screens.first else { return }

        let frame = KeymapOverlayLayout.panelFrame(in: screen.visibleFrame)
        let panel = KeymapPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let session = KeymapOverlaySession(store: store, route: route)
        session.runtimeStatuses = runtimeStatuses
        session.onRecordingChanged = onRecordingChanged
        session.onActionHUDChanged = onActionHUDChanged
        session.onAudioChanged = onAudioChanged
        session.onClose = { [weak self] in self?.close() }
        session.presentFilePanel = { [weak self] filePanel, completion in
            guard let hostWindow = self?.panel else {
                completion(filePanel.runModal())
                return
            }
            let originalLevel = hostWindow.level
            hostWindow.level = .normal
            NSApp.activate(ignoringOtherApps: true)
            filePanel.beginSheetModal(for: hostWindow) { [weak hostWindow] response in
                hostWindow?.level = originalLevel
                completion(response)
            }
        }
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.permitsKeyboardFocus = permitsKeyboardFocus
        panel.delegate = self
        session.acquireInputFocus = { [weak panel] in
            guard let panel, panel.permitsKeyboardFocus() else { return false }
            panel.makeKeyAndOrderFront(nil)
            return panel.isKeyWindow
        }
        session.releaseInputFocus = { [weak self] in self?.endEditorKeyboardInput() }
        session.hasInputFocus = { [weak panel] in
            guard let panel else { return false }
            return panel.isKeyWindow && panel.permitsKeyboardFocus()
        }
        self.session = session
        let view = KeymapOverlayView(store: store, session: session)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isFloatingPanel = true
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.setFrame(frame, display: true)
        self.panel = panel
        // Overview is passive. Search and recording request key focus only
        // when needed, without activating the application's main window.
        panel.orderFrontRegardless()
        installClickMonitors()
    }

    private func installClickMonitors() {
        removeClickMonitors()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let monitoredPanel = panel
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self, weak monitoredPanel] _ in
            let location = NSEvent.mouseLocation
            DispatchQueue.main.async { [weak self, weak monitoredPanel] in
                guard let self, let monitoredPanel, self.panel === monitoredPanel else { return }
                self.handleOutsideClick(at: location)
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if let self, event.window !== self.panel {
                self.handleOutsideClick(at: NSEvent.mouseLocation)
            }
            return event
        }
    }

    private func handleOutsideClick(at point: CGPoint) {
        guard let panel, panel.isVisible, !panel.frame.contains(point) else { return }
        session?.dismissFromClick(outsidePanel: true)
    }

    private func removeClickMonitors() {
        if let monitor = globalClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        globalClickMonitor = nil
        localClickMonitor = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        session?.interruptRecording()
    }

    /// Finishing a search, changing a mapping or saving is not an external
    /// keyboard dispatch. End text editing without ordering the glass panel
    /// off screen. AppKit may keep the nonactivating panel key until the user
    /// clicks elsewhere or an actual remote action needs to return the lease.
    private func endEditorKeyboardInput() {
        guard let panel, panel.isKeyWindow else { return }
        _ = panel.makeFirstResponder(nil)
    }

    /// Only actual external keyboard/voice dispatch must surrender the
    /// nonactivating panel's key lease. Keep the existing proven routing
    /// fallback here; never use it on an ordinary edit/save/selection.
    func yieldKeyboardForExternalInput() {
        session?.interruptRecording()
        guard let panel, panel.isKeyWindow else { return }
        endEditorKeyboardInput()
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    func requestClose() {
        session?.request(.close)
    }

    func showSettings() { session?.request(.settings) }
    func showVoiceSettings() { session?.request(.select(.microphone)) }

    func close() {
        removeClickMonitors()
        if let sheet = panel?.attachedSheet {
            panel?.endSheet(sheet)
        }
        endEditorKeyboardInput()
        session?.interruptRecording()
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        session = nil
    }
}

private enum KeymapMapAnchor: Hashable {
    case remote
    case card(RemoteButton)
}

private struct KeymapMapAnchorPreference: PreferenceKey {
    static var defaultValue: [KeymapMapAnchor: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [KeymapMapAnchor: Anchor<CGRect>],
                       nextValue: () -> [KeymapMapAnchor: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct KeymapOverlayView: View {
    @ObservedObject var store: MappingStore
    @ObservedObject var session: KeymapOverlaySession
    @ObservedObject private var voice: VoiceShortcutPresentation

    init(store: MappingStore, session: KeymapOverlaySession,
         voice: VoiceShortcutPresentation = .shared) {
        self.store = store
        self.session = session
        self.voice = voice
    }

    private var selectedButton: RemoteButton? { session.selection }
    private var presentation: KeymapPresentation {
        KeymapPresentation.resolve(store: store, route: session.route, scope: session.scope)
    }

    var body: some View {
        GeometryReader { geometry in
            let widths = KeymapOverlayLayout.centeredWidths(panelWidth: geometry.size.width)
            let compact = geometry.size.width < 850
            let shortViewport = geometry.size.height < 1120
            let verticalPadding = shortViewport ? max(8, min(16, geometry.size.height * 0.014)) : 22
            VStack(spacing: compact ? 8 : (shortViewport ? 10 : 16)) {
                header(compact: compact, spacing: shortViewport ? 5 : 8)
                GeometryReader { viewport in
                    let lineCounts = overviewLineCounts()
                    let metrics = KeymapOverlayLayout.overviewMetrics(
                        panelWidth: geometry.size.width,
                        viewportHeight: viewport.size.height,
                        leftLineCounts: lineCounts.left,
                        rightLineCounts: lineCounts.right
                    )
                    ScrollView {
                        HStack(alignment: .center, spacing: metrics.gap) {
                            mappingColumn(KeymapOverlayLayout.leftButtons, metrics: metrics)
                                .frame(width: metrics.side)
                            remoteBody
                                .frame(width: metrics.remoteWidth, height: metrics.remoteHeight)
                                .anchorPreference(key: KeymapMapAnchorPreference.self, value: .bounds) {
                                    [.remote: $0]
                                }
                            mappingColumn(KeymapOverlayLayout.rightButtons, metrics: metrics)
                                .frame(width: metrics.side)
                        }
                        .overlayPreferenceValue(KeymapMapAnchorPreference.self) { anchors in
                            GeometryReader { proxy in
                                leaderLines(anchors: anchors, proxy: proxy)
                            }
                            .allowsHitTesting(false)
                        }
                        .padding(.vertical, 4)
                        .frame(minHeight: viewport.size.height)
                        .frame(maxWidth: .infinity)
                        .background {
                            Color.clear.contentShape(Rectangle())
                                .onTapGesture { session.dismissFromClick(outsidePanel: false) }
                        }
                    }
                    .overlay(alignment: selectedButton.map {
                        KeymapOverlayLayout.leftButtons.contains($0) ? .leading : .trailing
                    } ?? .trailing) {
                        if let button = selectedButton {
                            floatingEditor(button, height: viewport.size.height)
                                .frame(width: KeymapOverlayLayout.editorWidth(
                                    sideWidth: widths.side, availableWidth: viewport.size.width))
                                .id(button)
                                .zIndex(1)
                        }
                    }
                }
                footer(availableWidth: geometry.size.width - widths.padding * 2)
            }
            .padding(.horizontal, widths.padding)
            .padding(.vertical, verticalPadding)
            .allowsHitTesting(!session.settingsVisible)
            .accessibilityHidden(session.settingsVisible)
            .overlay {
                if session.settingsVisible {
                    ZStack {
                        Color.black.opacity(0.18)
                            .contentShape(Rectangle())
                            .onTapGesture { session.dismissFromClick(outsidePanel: false) }
                        UnifiedSettingsView(store: store, session: session)
                            .frame(width: min(1180, geometry.size.width - 48),
                                   height: max(0, geometry.size.height - 48))
                    }
                }
            }
            .background {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { session.dismissFromClick(outsidePanel: false) }
            }
        }
        .font(.system(size: KeymapOverlayLayout.primaryFontSize))
        .controlSize(.large)
        .buttonStyle(KeymapConsoleButtonStyle())
        .tint(KeymapConsolePalette.green)
        .accentColor(KeymapConsolePalette.green)
        .foregroundStyle(KeymapConsolePalette.primary)
        .background {
            Rectangle().fill(.ultraThinMaterial)
                .overlay(KeymapConsolePalette.background.opacity(0.20))
        }
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(Color.white.opacity(0.38), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .onExitCommand {
            if session.pending != nil { session.pending = nil }
            else if session.blocksNavigation { session.message = "请先完成或取消当前编辑。" }
            else if session.settingsVisible || session.selection != nil { session.request(.overview) }
            else { session.request(.close) }
        }
    }

    private func overviewLineCounts() -> (left: [Int], right: [Int]) {
        func count(for button: RemoteButton) -> Int {
            let resolved = presentation.buttons.first(where: { $0.button == button })?.lines ?? []
            let actionRows = max(1, resolved.count)
            if button == .microphone {
                return 1 + actionRows + (voice.snapshot.activeEntry == nil ? 0 : 1)
            }
            let disabled = ["双击", "长按"].filter { gesture in
                !resolved.contains { $0.gesture.hasPrefix(gesture) }
            }
            return 1 + actionRows + (disabled.isEmpty ? 0 : 1)
        }
        return (
            KeymapOverlayLayout.leftButtons.map(count(for:)),
            KeymapOverlayLayout.rightButtons.map(count(for:))
        )
    }

    private func mappingColumn(_ buttons: [RemoteButton], metrics: KeymapOverlayLayout.OverviewMetrics) -> some View {
        VStack(spacing: metrics.cardSpacing) {
            ForEach(buttons) { button in
                mappingCard(button, metrics: metrics)
                    .anchorPreference(key: KeymapMapAnchorPreference.self, value: .bounds) {
                        [.card(button): $0]
                    }
            }
        }
    }

    /// Leader lines use actual card bounds and the same physical centers as
    /// the remote drawing. Scrolling the map moves every endpoint together.
    private func leaderLines(anchors: [KeymapMapAnchor: Anchor<CGRect>],
                             proxy: GeometryProxy) -> some View {
        Canvas { context, _ in
            guard let remoteAnchor = anchors[.remote] else { return }
            let remote = proxy[remoteAnchor]
            for buttons in [KeymapOverlayLayout.leftButtons, KeymapOverlayLayout.rightButtons] {
                for (index, button) in buttons.enumerated() {
                    guard let cardAnchor = anchors[.card(button)] else { continue }
                    let card = proxy[cardAnchor]
                    let left = KeymapOverlayLayout.leftButtons.contains(button)
                    let start = KeymapOverlayLayout.remoteAnchor(for: button, in: remote)
                    let edge = left ? remote.minX : remote.maxX
                    let target = CGPoint(x: left ? card.maxX : card.minX, y: card.midY)
                    let fraction = CGFloat(index + 1) / CGFloat(buttons.count + 1)
                    let elbow = edge + (target.x - edge) * fraction
                    var path = Path()
                    path.move(to: start)
                    path.addLine(to: CGPoint(x: elbow, y: start.y))
                    path.addLine(to: CGPoint(x: elbow, y: target.y))
                    path.addLine(to: target)
                    let selected = selectedButton == button
                    let color = KeymapConsolePalette.green.opacity(selected ? 1 : 0.52)
                    context.stroke(path, with: .color(color),
                                   style: StrokeStyle(lineWidth: selected ? 2.5 : 1.25,
                                                      lineCap: .round, lineJoin: .round))
                    let radius: CGFloat = selected ? 3.5 : 2.25
                    let dot = Path(ellipseIn: CGRect(x: target.x - radius, y: target.y - radius,
                                                    width: radius * 2, height: radius * 2))
                    context.fill(dot, with: .color(color))
                }
            }
        }
    }

    private func header(compact: Bool, spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            if compact {
                HStack {
                    consoleTitle
                    Spacer()
                    headerActions
                }
                applicationHeading
            } else {
                HStack(alignment: .center, spacing: 12) {
                    consoleTitle.frame(maxWidth: .infinity, alignment: .leading)
                    applicationHeading
                    headerActions.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            scopeControls
            if session.initialScope == .global, session.route.bundleIdentifier != nil {
                Text("尚无专属映射 · 可添加当前应用或继续使用通用设置")
                    .font(.system(size: 14))
                    .foregroundStyle(KeymapConsolePalette.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var consoleTitle: some View {
        Label("快捷映射控制台", systemImage: "gamecontroller.fill")
            .font(.system(size: 18, weight: .semibold))
    }

    private var applicationHeading: some View {
        VStack(spacing: 4) {
            Text("当前应用").font(.system(size: 14, weight: .medium))
                .foregroundStyle(KeymapConsolePalette.secondary)
            Text(presentation.appName)
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(session.scope == .global ? "编辑：通用映射" : "编辑：\(session.editingAppName) · \(presentation.scopeName)")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(KeymapConsolePalette.secondary)
        }
    }

    private var headerActions: some View {
        HStack(spacing: 10) {
            Button { session.request(.settings) } label: {
                Label("设置", systemImage: "gearshape.fill")
            }
            closeButton
        }
    }

    private var closeButton: some View {
        Button { session.request(.close) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 36, height: 36)
        }
        .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
        .accessibilityLabel("关闭快捷映射")
    }

    private var scopeControls: some View {
        HStack(spacing: 10) {
            if session.initialScope != .global {
                Button { session.request(.scope(session.initialScope)) } label: {
                    Label("当前应用", systemImage: "app")
                }
                .buttonStyle(KeymapConsoleButtonStyle(prominent: session.scope == session.initialScope))
                .disabled(session.blocksNavigation || session.pending != nil)
            } else if session.route.bundleIdentifier != nil {
                Button { session.request(.createApplication) } label: {
                    Label("添加应用映射", systemImage: "plus.app")
                }
                .disabled(session.blocksNavigation || session.pending != nil)
            }
            Button { session.request(.scope(.global)) } label: {
                Label("通用映射", systemImage: "globe")
            }
            .buttonStyle(KeymapConsoleButtonStyle(prominent: session.scope == .global))
            .disabled(session.blocksNavigation || session.pending != nil)
        }
    }

    private var pendingBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Label("当前按键有未保存修改", systemImage: "exclamationmark.circle")
                Spacer()
                pendingActions
            }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                Label("当前按键有未保存修改", systemImage: "exclamationmark.circle")
                VStack(alignment: .leading, spacing: 6) {
                    Button { session.resolvePending(saveChanges: true) } label: { Label("保存并继续", systemImage: "checkmark") }
                    Button { session.resolvePending(saveChanges: false) } label: { Label("放弃修改", systemImage: "trash") }
                        .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                    Button { session.pending = nil } label: { Label("继续编辑", systemImage: "pencil") }
                        .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                }
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
        .disabled(session.voiceApplying)
    }

    private var pendingActions: some View {
        HStack(spacing: 8) {
            Button { session.resolvePending(saveChanges: true) } label: { Label("保存并继续", systemImage: "checkmark") }
            Button { session.resolvePending(saveChanges: false) } label: { Label("放弃修改", systemImage: "trash") }
                .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
            Button { session.pending = nil } label: { Label("继续编辑", systemImage: "pencil") }
                .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
        }
    }

    private func mappingCard(_ button: RemoteButton, metrics: KeymapOverlayLayout.OverviewMetrics) -> some View {
        let selected = selectedButton == button
        let resolved = presentation.buttons.first(where: { $0.button == button })?.lines ?? []
        let lines = resolved.isEmpty
            ? [KeymapActionLine(id: "\(button.rawValue)-stale", gesture: "", action: "模板已变更")]
            : resolved
        return Button {
            session.request(selected ? .overview : .select(button))
        } label: {
            VStack(alignment: .leading, spacing: metrics.cardLineSpacing) {
                HStack(spacing: 9) {
                    Image(systemName: symbolName(for: button))
                        .font(.system(size: metrics.gestureFontSize + 3, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : KeymapConsolePalette.primary)
                        .frame(width: metrics.iconSize, height: metrics.iconSize)
                        .background(selected ? KeymapConsolePalette.green : Color.white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 7))
                    Text(button.displayName)
                        .font(.system(size: metrics.titleFontSize, weight: .semibold))
                    Spacer(minLength: 2)
                    Image(systemName: "pencil").font(.system(size: metrics.gestureFontSize, weight: .medium))
                }
                ForEach(lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.gesture)
                            .font(.system(size: metrics.gestureFontSize, weight: .medium))
                            .foregroundStyle(KeymapConsolePalette.secondary)
                            .fixedSize()
                        Text(line.action)
                            .font(.system(size: metrics.actionFontSize, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
                if button == .microphone {
                    if let active = voice.snapshot.activeEntry {
                        Text(active.displayName + " · " + active.binding.sideDescription)
                            .font(.system(size: metrics.actionFontSize, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    let disabled = ["双击", "长按"].filter { gesture in
                        !resolved.contains { $0.gesture.hasPrefix(gesture) }
                    }
                    if !disabled.isEmpty {
                        Text("\(disabled.joined(separator: " / ")) 未启用")
                            .font(.system(size: metrics.gestureFontSize))
                            .foregroundStyle(KeymapConsolePalette.secondary)
                    }
                }
            }
            .padding(.horizontal, metrics.cardHorizontalPadding)
            .padding(.vertical, metrics.cardVerticalPadding)
            .frame(maxWidth: .infinity, minHeight: metrics.cardMinHeight, alignment: .leading)
            .foregroundStyle(KeymapConsolePalette.primary)
            .background(KeymapConsolePalette.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? KeymapConsolePalette.green : Color.white.opacity(0.24),
                                  lineWidth: selected ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Same-window floating card: never inserted into either mapping column.
    /// The map and its leader-line anchors keep the same geometry while editing.
    private func floatingEditor(_ button: RemoteButton, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(button.displayName, systemImage: symbolName(for: button))
                    .font(.system(size: 23, weight: .semibold))
                Spacer(minLength: 4)
                Button { session.request(.overview) } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                .accessibilityLabel("关闭按键编辑")
            }
            Text(button == .microphone ? "全局语音快捷键" :
                 (session.scope == .global ? "通用映射" : "应用映射 · \(session.editingAppName)"))
                .font(.system(size: 15))
                .foregroundStyle(KeymapConsolePalette.secondary)
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if button == .microphone {
                            KeymapVoiceEditor(session: session, voice: voice)
                        } else if session.draft != nil {
                            KeymapInlineEditor(session: session, button: button)
                        } else {
                            Text("当前模板不可编辑，请关闭后重新打开。")
                                .foregroundStyle(KeymapConsolePalette.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(2)
                }
                .opacity(session.recording == nil ? 1 : 0)
                .allowsHitTesting(session.recording == nil && session.pending == nil)
                .accessibilityHidden(session.recording != nil || session.pending != nil)
                if let request = session.recording, let draft = session.draft {
                    ScrollView {
                        ShortcutRecorderSheet(
                            button: button,
                            title: "录制\(request.slot.displayName)快捷键",
                            showsTriggerMode: request.slot == .single && !session.effectiveProfile(draft).usesAdvancedGestures,
                            clearButtonTitle: "清除",
                            initialTriggerMode: request.slot == .single ? (draft.binding.shortcutTriggerMode ?? .single) : .single,
                            inline: true,
                            inlineSessionID: request.id,
                            canStartCapture: { session.canStartRecording(request) },
                            onCancel: { session.cancelRecording(request) },
                            onClear: { session.finishRecording(request, binding: nil) },
                            onRecord: { chord, trigger in
                                session.finishRecording(request, binding: .shortcut(chord, trigger: request.slot == .single ? trigger : .single))
                            }
                        )
                        .id(request.id)
                        .padding(2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                if session.pending != nil {
                    Rectangle().fill(KeymapConsolePalette.background.opacity(0.78))
                    VStack(alignment: .leading, spacing: 8) {
                        pendingBar
                        if session.voiceApplying {
                            ProgressView("正在应用语音配置")
                        }
                        if let message = session.message {
                            Text(message).font(.system(size: 14))
                                .foregroundStyle(session.feedback == .error ? Color.red : KeymapConsolePalette.primary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if session.draft != nil {
                Divider()
                editorActions
            }
        }
        .padding(16)
        .frame(height: max(0, height - 8), alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(.regularMaterial)
                .overlay(KeymapConsolePalette.background.opacity(0.64), in: RoundedRectangle(cornerRadius: 18))
                .onTapGesture { } // Blank space INSIDE the editor is not click-away.
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(KeymapConsolePalette.green.opacity(0.85), lineWidth: 1.5)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.55), radius: 18, x: 0, y: 8)
        .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }

    private var editorActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.draft?.isDirty == true {
                Label("未保存", systemImage: "circle.fill")
                    .font(.system(size: 14)).foregroundStyle(.orange)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { editorActionButtons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { editorActionButtons }
            }
            .disabled(session.blocksNavigation || session.pending != nil)
        }
    }

    @ViewBuilder
    private var editorActionButtons: some View {
        Button { session.reset() } label: { Label("恢复默认", systemImage: "arrow.counterclockwise") }
            .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
        Button { session.discardAndReturnToOverview() } label: { Label("取消修改", systemImage: "xmark") }
            .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
        Button { session.save() } label: { Label("保存", systemImage: "checkmark") }
    }

    private var remoteBody: some View {
        GeometryReader { geometry in
            let design = KeymapOverlayLayout.remoteDesignSize
            let scale = min(geometry.size.width / design.width, geometry.size.height / design.height)
            ZStack {
                RoundedRectangle(cornerRadius: 34)
                    .fill(LinearGradient(colors: [Color.white.opacity(0.27),
                                                  Color.white.opacity(0.08),
                                                  Color.black.opacity(0.26)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius: 34)
                        .strokeBorder(Color.white.opacity(0.40), lineWidth: 1))
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
                Circle().fill(Color.black.opacity(0.22))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                    .frame(width: 132, height: 132)
                    .position(x: 80, y: 140)
                Capsule().fill(Color.black.opacity(0.22))
                    .frame(width: 48, height: 92)
                    .position(x: 115, y: 265)
                // Physical power glyph remains recognizable but has no action.
                Circle().fill(Color.white.opacity(0.06))
                    .overlay(Image(systemName: "power").font(.system(size: 15))
                        .foregroundStyle(KeymapConsolePalette.secondary.opacity(0.65)))
                    .frame(width: 36, height: 36)
                    .position(KeymapOverlayLayout.remoteCenter(for: .power))
                    .accessibilityHidden(true)
                ForEach(KeymapOverlayLayout.leftButtons + KeymapOverlayLayout.rightButtons) { button in
                    remoteButton(button, size: button == .ok ? 42 :
                        ([RemoteButton.up, .left, .right, .down, .microphone].contains(button) ? 36 : 40))
                        .position(KeymapOverlayLayout.remoteCenter(for: button))
                }
            }
            .frame(width: design.width, height: design.height)
            .scaleEffect(scale)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("遥控器")
    }

    private func remoteButton(_ button: RemoteButton, size: CGFloat) -> some View {
        let selected = selectedButton == button
        return Button {
            session.request(.select(button))
        } label: {
            ZStack {
                Circle().fill(selected ? KeymapConsolePalette.green : Color.white.opacity(0.14))
                if button == .ok {
                    Text("OK").font(.system(size: 15, weight: .semibold))
                } else {
                    Image(systemName: symbolName(for: button))
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .foregroundStyle(selected ? Color.black : KeymapConsolePalette.primary)
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(button.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func footer(availableWidth: CGFloat) -> some View {
        VStack(spacing: 8) {
            Label(session.message ?? "点击空白处返回 · 点击窗口外关闭", systemImage: session.message == nil ? "info.circle" : session.feedback.symbol)
                .font(.system(size: 14))
                .foregroundStyle(session.feedback == .error && session.message != nil ? Color.red : KeymapConsolePalette.secondary)
                .lineLimit(2)
                .frame(minHeight: 22)
                .help(session.message ?? "")
            KeymapRuntimeStatusBar(provider: session.runtimeStatuses, availableWidth: availableWidth, isActive: !session.settingsVisible) { status in
                switch status.id {
                case "voice": session.request(.select(.microphone))
                case "audio": session.request(.settingsAt("devices"))
                default: session.request(.settingsAt("installation"))
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func symbolName(for button: RemoteButton) -> String {
        switch button {
        case .microphone: return "mic.fill"
        case .power: return "power"
        case .up: return "chevron.up"
        case .left: return "chevron.left"
        case .ok: return "checkmark"
        case .right: return "chevron.right"
        case .down: return "chevron.down"
        case .back: return "arrow.uturn.backward"
        case .volumeUp: return "speaker.plus"
        case .home: return "house.fill"
        case .volumeDown: return "speaker.minus"
        case .menu: return "line.3.horizontal"
        case .tv: return "rectangle.on.rectangle"
        }
    }
}


/// Inline-only editor. The existing recorder view is embedded directly rather
/// than presented as a sheet or routed through Settings.
private struct KeymapInlineEditor: View {
    @ObservedObject var session: KeymapOverlaySession
    let button: RemoteButton
    @State private var choosingSlot: GlobalMappingSlot?
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let draft = session.draft {
                ForEach(GlobalMappingSlot.allCases) { slot in
                    slotCard(slot, draft: draft).id(slot)
                }
            }
        }
        .onChange(of: session.scope) { _ in choosingSlot = nil; search = "" }
    }

    private func slotBinding(_ slot: GlobalMappingSlot, draft: MappingButtonDraft) -> ButtonBinding? {
        let effective = !draft.original.canEdit(slot)
        switch slot {
        case .single: return effective ? draft.original.effectiveBinding : draft.binding
        case .doubleTap: return effective ? draft.original.effectiveProfile.doubleTap : draft.profile.doubleTap
        case .longPress: return effective ? draft.original.effectiveProfile.longPress : draft.profile.longPress
        }
    }

    private func enabled(_ slot: GlobalMappingSlot, draft: MappingButtonDraft) -> Bool {
        let profile = session.effectiveProfile(draft)
        switch slot {
        case .single: return slotBinding(slot, draft: draft)?.isUsableGestureAction == true
        case .doubleTap: return profile.doubleTapEnabled
        case .longPress: return profile.longPressEnabled
        }
    }

    private func slotCard(_ slot: GlobalMappingSlot, draft: MappingButtonDraft) -> some View {
        let editable = draft.original.canEdit(slot)
        let binding = slotBinding(slot, draft: draft)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(slot.displayName).font(.system(size: 22, weight: .semibold))
                Spacer()
                if !editable {
                    Label("通用锁定", systemImage: "lock.fill").font(.system(size: 14)).foregroundStyle(KeymapConsolePalette.secondary)
                }
                Button {
                    session.setEnabled(!enabled(slot, draft: draft), for: slot)
                } label: {
                    Label(enabled(slot, draft: draft) ? "已启用" : "已关闭",
                          systemImage: enabled(slot, draft: draft) ? "checkmark.circle.fill" : "circle")
                }
                .buttonStyle(KeymapConsoleButtonStyle(prominent: enabled(slot, draft: draft)))
                .disabled(!editable || session.pending != nil)
            }
            Button {
                session.request(.pin(button, slot, !session.isPinned(button, slot: slot)))
            } label: {
                Label(session.isPinned(button, slot: slot) ? "解除全局锁定" : "全局统一使用通用映射",
                      systemImage: session.isPinned(button, slot: slot) ? "lock.open" : "lock")
            }
            .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
            .disabled(session.pending != nil || session.blocksNavigation)
            .help("只改变这个手势的全局覆盖规则，保留应用模板原有配置")
            Text(binding?.displayName ?? "未配置")
                .font(.system(size: 20, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if editable {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { slotActions(slot) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 8) { slotActions(slot) }
                }
                .disabled(session.pending != nil)
                if slot == .single, let binding, case .shortcut = binding, !session.effectiveProfile(draft).usesAdvancedGestures {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(ShortcutTriggerMode.allCases) { mode in
                            Button { session.setSingleTrigger(mode) } label: {
                                Label(mode.shortLabel, systemImage: "keyboard")
                            }
                            .buttonStyle(KeymapConsoleButtonStyle(prominent: draft.binding.shortcutTriggerMode == mode))
                        }
                    }
                }
                if slot == .longPress, enabled(slot, draft: draft) {
                    VStack(alignment: .leading, spacing: 6) {
                        Button { session.setLongBehavior(.triggerOnce) } label: {
                            Label("触发一次", systemImage: "1.circle")
                        }
                        .buttonStyle(KeymapConsoleButtonStyle(prominent: draft.profile.longPressBehavior == .triggerOnce))
                        Button { session.setLongBehavior(.repeatWhileHeld) } label: {
                            Label("按住重复", systemImage: "repeat")
                        }
                        .buttonStyle(KeymapConsoleButtonStyle(prominent: draft.profile.longPressBehavior == .repeatWhileHeld))
                    }
                }
                if choosingSlot == slot {
                    actionList(slot)
                }
            }
        }
        .padding(18)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .disabled(session.pending != nil)
    }

    @ViewBuilder
    private func slotActions(_ slot: GlobalMappingSlot) -> some View {
        Button {
            if choosingSlot == slot {
                choosingSlot = nil
                session.releaseInputFocus()
            } else if session.requestInputFocus() {
                choosingSlot = slot
                search = ""
            }
        } label: { Label("选择功能", systemImage: "magnifyingglass") }
        Button {
            choosingSlot = nil
            session.startRecording(slot)
        } label: { Label("录制", systemImage: "keyboard") }
        Button { session.setBinding(nil, for: slot) } label: {
            Label("清除", systemImage: "eraser")
        }
        .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
    }

    private func actionList(_ slot: GlobalMappingSlot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                TextField("搜索功能", text: $search)
                    .font(.system(size: 18))
                    .textFieldStyle(.plain)
            }
            .padding(10)
            .foregroundStyle(KeymapConsolePalette.primary)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(KeymapConsolePalette.green.opacity(0.6)))
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(MappingEditPolicy.actionCategories(for: session.scope.bundleID)) { category in
                        let actions = ButtonAction.allCases.filter {
                            $0 != .disabled && $0.category == category &&
                                (search.isEmpty || $0.displayName.localizedCaseInsensitiveContains(search))
                        }
                        if !actions.isEmpty {
                            Text(category.displayName).font(.system(size: 15, weight: .semibold)).foregroundStyle(KeymapConsolePalette.secondary)
                            ForEach(actions) { action in
                                Button {
                                    session.setBinding(.preset(action), for: slot)
                                    choosingSlot = nil
                                    search = ""
                                    session.releaseInputFocus()
                                } label: {
                                    Label(action.displayName, systemImage: "arrow.right.circle")
                                        .foregroundStyle(KeymapConsolePalette.primary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(14)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .disabled(session.pending != nil)
    }
}


private struct KeymapVoiceEditor: View {
    @ObservedObject var session: KeymapOverlaySession
    @ObservedObject var voice: VoiceShortcutPresentation
    @State private var draft: VoiceShortcutEntry?
    @State private var baseline: VoiceShortcutSnapshot?
    @State private var deleting: VoiceShortcutEntry?
    @State private var error: String?
    @State private var success: String?

    private var unavailable: Bool {
        session.voiceApplying || voice.readOnlyReason != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("语音快捷键 · 全局生效", systemImage: "mic.fill")
                .font(.system(size: 18, weight: .semibold))
            Text("短按：无操作\n长按约 300ms：直接遥控器语音")
                .font(.system(size: 15))
                .foregroundStyle(KeymapConsolePalette.secondary)
            if let id = session.voiceRecordingID {
                makeInlineVoiceShortcutRecorder(
                    sessionID: id,
                    canStartCapture: { session.canStartVoiceRecording(id) },
                    onCancel: { session.finishVoiceRecording(id) },
                    onRecord: { binding in
                        guard session.finishVoiceRecording(id) else { return }
                        draft?.binding = binding
                    }
                )
                .id(id)
            } else if let entry = draft {
                draftEditor(entry)
            } else if let entry = deleting {
                Label("删除 \(entry.displayName)？", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                Button { confirmDelete(entry) } label: { Label("确认删除", systemImage: "trash") }
                    .disabled(unavailable)
                Button { cancelEdit() } label: { Label("取消", systemImage: "xmark") }
                    .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                    .disabled(session.voiceApplying)
            } else {
                ForEach(voice.snapshot.entries) { entry in
                    entryRow(entry)
                }
                Button {
                    beginEdit(VoiceShortcutEntry(displayName: "自定义语音快捷键",
                                                   binding: .pureModifier(.leftOption)))
                } label: { Label("添加语音快捷键", systemImage: "plus.circle") }
                    .disabled(unavailable)
            }
            if let reason = voice.readOnlyReason {
                Text(reason.localizedDescription).foregroundStyle(.orange)
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            if let success { Label(success, systemImage: "checkmark.circle").foregroundStyle(KeymapConsolePalette.primary) }
            Text("快捷键选择全局有效；不改变麦克风键的固定长按语音行为。")
                .font(.system(size: 14))
                .foregroundStyle(KeymapConsolePalette.secondary)
        }
        .onAppear { installNavigationActions() }
        .onChange(of: draft) { _ in
            session.voiceDraftDirty = draft.map { entry in
                baseline?.entries.first(where: { $0.id == entry.id }) != entry
            } ?? false
        }
        .onDisappear {
            session.saveVoiceDraftForNavigation = nil
            session.discardVoiceDraftForNavigation = nil
        }
    }

    private func installNavigationActions() {
        session.saveVoiceDraftForNavigation = { saveEdit() }
        session.discardVoiceDraftForNavigation = { cancelEdit() }
    }

    private func entryRow(_ entry: VoiceShortcutEntry) -> some View {
        let active = entry.id == voice.snapshot.activeEntryID
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                guard !active else { return }
                var proposed = voice.snapshot
                proposed.activeEntryID = entry.id
                apply(proposed, closeEditor: false)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label(entry.displayName, systemImage: active ? "checkmark.circle.fill" : "circle")
                    Text(entry.binding.sideDescription).font(.system(size: 14))
                        .fixedSize(horizontal: false, vertical: true)
                    if active { Text("当前使用").font(.system(size: 14, weight: .semibold)) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(KeymapConsoleButtonStyle(prominent: active))
            .disabled(unavailable)
            HStack(spacing: 8) {
                Button { beginEdit(entry) } label: { Label("编辑", systemImage: "pencil") }
                Button {
                    baseline = voice.snapshot
                    deleting = entry
                    session.voiceEditing = true
                    session.voiceDraftDirty = false
                    error = nil
                    success = nil
                } label: { Label("删除", systemImage: "trash") }
                    .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                    .disabled(voice.snapshot.entries.count <= 1)
            }
            .disabled(unavailable)
        }
        .padding(10)
        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
    }

    private func draftEditor(_ entry: VoiceShortcutEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("编辑语音快捷键", systemImage: "pencil")
                .font(.system(size: 20, weight: .semibold))
            TextField("名称", text: Binding(
                get: { draft?.displayName ?? "" },
                set: { draft?.displayName = $0 }
            ))
            .textFieldStyle(.plain)
            .padding(10)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            .onTapGesture { session.requestInputFocus() }
            Text(entry.binding.sideDescription)
                .font(.system(size: 18, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Button { session.startVoiceRecording() } label: { Label("录制快捷键", systemImage: "keyboard") }
                .disabled(unavailable)
            HStack(spacing: 8) {
                Button { cancelEdit() } label: { Label("取消", systemImage: "xmark") }
                    .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                    .disabled(session.voiceApplying)
                Button { saveEdit() } label: { Label("保存", systemImage: "checkmark") }
                    .disabled(unavailable)
            }
        }
    }

    private func beginEdit(_ entry: VoiceShortcutEntry) {
        guard !unavailable, session.requestInputFocus() else { return }
        baseline = voice.snapshot
        draft = entry
        session.voiceEditing = true
        session.voiceDraftDirty = baseline?.entries.first(where: { $0.id == entry.id }) != entry
        error = nil
        success = nil
    }

    private func cancelEdit() {
        guard !session.voiceApplying, session.voiceRecordingID == nil else { return }
        draft = nil
        deleting = nil
        baseline = nil
        session.voiceEditing = false
        session.voiceDraftDirty = false
        session.releaseInputFocus()
        error = nil
    }

    private func saveEdit() {
        guard let draft, let baseline else { return }
        guard baseline == voice.snapshot else {
            error = "语音快捷键配置已被其他入口修改，请取消后重新编辑。"
            session.reportVoiceNavigationError(error ?? "")
            return
        }
        do {
            let proposed = try VoiceShortcutStore.replacingEntry(draft, in: baseline)
            apply(proposed, closeEditor: true)
        } catch {
            self.error = error.localizedDescription
            session.reportVoiceNavigationError(error.localizedDescription)
        }
    }

    private func confirmDelete(_ entry: VoiceShortcutEntry) {
        guard let baseline, baseline == voice.snapshot else {
            error = "语音快捷键配置已变化，请取消后重试。"
            return
        }
        do {
            let replacement = baseline.activeEntryID == entry.id
                ? baseline.entries.first(where: { $0.id != entry.id })?.id : nil
            let proposed = try VoiceShortcutStore.deletingEntry(id: entry.id, from: baseline,
                                                                 replacementActiveID: replacement)
            apply(proposed, closeEditor: true)
        } catch { self.error = error.localizedDescription }
    }

    private func apply(_ proposed: VoiceShortcutSnapshot, closeEditor: Bool) {
        guard !unavailable else { return }
        session.releaseInputFocus()
        session.voiceApplying = true
        error = nil
        success = nil
        voice.updateSnapshot(proposed) { result in
            DispatchQueue.main.async {
                session.voiceApplying = false
                switch result {
                case .applied, .unchanged:
                    if closeEditor {
                        cancelEdit()
                        session.completeVoiceNavigation()
                    }
                    success = "语音快捷键已更新"
                case .busy, .busyActiveHold:
                    error = "语音键仍在按住，请松开后重试。"
                case .busyReleaseDrain:
                    error = "语音输出仍在收尾，请稍后重试。"
                case .locked:
                    error = voice.readOnlyReason?.localizedDescription
                        ?? "语音配置未能安全切换。请先在统一设置检查虚拟键盘组件和权限，再重试；若仍锁定，请重启 RemoteOrbit。"
                case .failed:
                    error = "语音快捷键应用或回读失败，未确认保存。"
                }
                if let error { session.reportVoiceNavigationError(error) }
            }
        }
    }
}


private struct KeymapRuntimeStatusBar: View {
    let provider: () -> [KeymapRuntimeStatus]
    let availableWidth: CGFloat
    var isActive: Bool = true
    let onSelect: (KeymapRuntimeStatus) -> Void

    var body: some View {
        if isActive {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                statusBarContent
            }
        } else {
            statusBarContent
        }
    }

    @ViewBuilder
    private var statusBarContent: some View {
        let statuses = provider()
        if !statuses.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("运行状态", systemImage: "waveform.path")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(KeymapConsolePalette.primary)
                let count = KeymapOverlayLayout.statusColumnCount(availableWidth: availableWidth - 28)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8, alignment: .leading), count: count),
                          alignment: .leading, spacing: 8) {
                    ForEach(statuses) { status in
                        Button { onSelect(status) } label: { chip(status).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func chip(_ status: KeymapRuntimeStatus) -> some View {
        let color: Color = status.level == .ready ? KeymapConsolePalette.green :
            (status.level == .problem ? .red : (status.level == .warning ? .orange : KeymapConsolePalette.secondary))
        return HStack(alignment: .top, spacing: 7) {
            Image(systemName: status.level == .ready ? "checkmark.circle.fill" :
                  (status.level == .problem ? "xmark.circle.fill" :
                    (status.level == .warning ? "exclamationmark.triangle.fill" : "circle.dotted")))
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 3) {
                Text(status.title).font(.system(size: 14, weight: .semibold))
                Text(status.detail).font(.system(size: 13))
                    .foregroundStyle(KeymapConsolePalette.secondary)
                    .lineLimit(2)
            }
        }
        .frame(minHeight: 47, alignment: .topLeading)
        .foregroundStyle(KeymapConsolePalette.primary)
        .help(status.title + " · " + status.detail)
    }
}
