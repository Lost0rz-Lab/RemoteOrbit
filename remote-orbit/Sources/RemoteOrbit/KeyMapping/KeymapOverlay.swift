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
        case let .app(_, id):
            scopeName = template?.id == id ? (template?.templateName ?? "程序模板") : "模板已变更 · 请重新打开"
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

    private static func displayName(for bundleIdentifier: String?) -> String {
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

enum KeymapOverlayLayout {
    static let cardMinimumWidth: CGFloat = 232
    static let cardSpacing: CGFloat = 16
    static let primaryFontSize: CGFloat = 18
    static let cardTitleSize: CGFloat = 20
    static let secondaryFontSize: CGFloat = 14

    static func overviewRemoteWidth(panelWidth: CGFloat) -> CGFloat {
        min(max(panelWidth * 0.17, 116), 240)
    }

    static func overviewColumnCount(panelWidth: CGFloat) -> Int {
        let padding: CGFloat = panelWidth < 850 ? 32 : 56
        let available = panelWidth - padding - overviewRemoteWidth(panelWidth: panelWidth) - 32
        return max(1, min(4, Int((available + cardSpacing) / (cardMinimumWidth + cardSpacing))))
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

enum KeymapFeedback {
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
    let initialScope: MappingEditScope
    @Published private(set) var selection: RemoteButton?
    @Published var scope: MappingEditScope
    @Published var draft: MappingButtonDraft?
    @Published var pending: KeymapEditorTransition?
    @Published private(set) var recording: KeymapRecordingRequest?
    @Published private(set) var lastRecordingSlot: GlobalMappingSlot?
    @Published var message: String?
    @Published private(set) var feedback: KeymapFeedback = .info
    private let store: MappingStore
    private var lastEnabledSingleBinding: ButtonBinding?
    var onClose: () -> Void = {}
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

    func request(_ transition: KeymapEditorTransition) {
        guard recording == nil else {
            message = "请先完成或取消快捷键录制。"
            return
        }
        guard pending == nil else { return }
        if case let .select(button) = transition, button == selection { return }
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
        message = nil
        feedback = .info
        lastRecordingSlot = nil
        switch transition {
        case .close: onClose()
        case .overview:
            selection = nil
            draft = nil
        case let .select(button):
            selection = button
            reload()
        case let .scope(target):
            scope = target
            reload()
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

    func interruptRecording() {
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
            draft.profile.doubleTap = value
            draft.profile.doubleTapEnabled = value?.isUsableGestureAction == true
        case .longPress:
            draft.profile.longPress = value
            draft.profile.longPressEnabled = value?.isUsableGestureAction == true
            if value == nil { draft.profile.longPressBehavior = .none }
            else if draft.profile.longPressBehavior == .none { draft.profile.longPressBehavior = .triggerOnce }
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

    var isVisible: Bool { panel?.isVisible == true }

    func show(store: MappingStore, permitsKeyboardFocus: @escaping () -> Bool = { true }) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.show(store: store, permitsKeyboardFocus: permitsKeyboardFocus)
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
        session.onClose = { [weak self] in self?.close() }
        panel.permitsKeyboardFocus = permitsKeyboardFocus
        panel.delegate = self
        session.acquireInputFocus = { [weak panel] in
            guard let panel, panel.permitsKeyboardFocus() else { return false }
            panel.makeKeyAndOrderFront(nil)
            return panel.isKeyWindow
        }
        session.releaseInputFocus = { [weak self] in self?.releasePanelKeyboardFocus() }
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
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel else { return }
        session?.interruptRecording()
    }

    /// External remote actions keep their original application routing.
    /// Ordering out releases the nonactivating key lease; ordering front
    /// does not acquire it again. The same session/draft remains intact.
    func yieldKeyboardForExternalInput() {
        session?.interruptRecording()
        releasePanelKeyboardFocus()
    }

    private func releasePanelKeyboardFocus() {
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    func requestClose() {
        session?.request(.close)
    }

    func close() {
        session?.interruptRecording()
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        session = nil
    }
}

struct KeymapOverlayView: View {
    @ObservedObject var store: MappingStore
    @ObservedObject var session: KeymapOverlaySession

    private var selectedButton: RemoteButton? { session.selection }

    private var presentation: KeymapPresentation {
        KeymapPresentation.resolve(store: store, route: session.route, scope: session.scope)
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 850
            VStack(spacing: compact ? 14 : 20) {
                header(compact: compact)
                if session.pending != nil { pendingBar }
                if session.selection != nil {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(spacing: 12) {
                            remoteBody
                                .frame(maxHeight: .infinity)
                            Text("点击按键切换").font(.system(size: 15)).foregroundStyle(.secondary)
                        }
                        .frame(width: min(compact ? 140 : 246, geometry.size.width * 0.23))
                        editor
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    overview(width: geometry.size.width)
                        .frame(maxHeight: .infinity)
                }
                footer
            }
            .padding(compact ? 16 : 28)
        }
        .font(.system(size: KeymapOverlayLayout.primaryFontSize))
        .controlSize(.large)
        .tint(.indigo)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .onExitCommand {
            if session.pending != nil {
                session.pending = nil
            } else if session.recording != nil {
                session.message = "请先取消录制。"
            } else if session.selection != nil {
                session.request(.overview)
            } else {
                session.request(.close)
            }
        }
    }

    private func overview(width: CGFloat) -> some View {
        let remoteWidth = KeymapOverlayLayout.overviewRemoteWidth(panelWidth: width)
        let count = KeymapOverlayLayout.overviewColumnCount(panelWidth: width)
        let columns = Array(repeating: GridItem(.flexible(minimum: count == 1 ? 0 : KeymapOverlayLayout.cardMinimumWidth),
            spacing: KeymapOverlayLayout.cardSpacing, alignment: .top), count: count)
        return HStack(alignment: .top, spacing: 24) {
            VStack(spacing: 12) {
                remoteBody.frame(maxHeight: .infinity)
                Text("13 键 · 点击编辑")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(width: remoteWidth)
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: KeymapOverlayLayout.cardSpacing) {
                    ForEach(RemoteButton.allCases) { button in mappingCard(button) }
                }
                .padding(4)
            }
        }
    }

    private func header(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("快捷映射控制台").font(.system(size: 28, weight: .semibold))
                    Text(session.scope == .global
                         ? "\(presentation.appName) · 通用映射（应用模板可覆盖）"
                         : "\(presentation.appName) · \(presentation.scopeName) · 生效映射")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if !compact { scopeControls }
                Button(action: { session.request(.close) }) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 26))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭快捷映射")
            }
            if compact { scopeControls }
        }
    }

    @ViewBuilder
    private var scopeControls: some View {
        if session.initialScope != .global {
            HStack(spacing: 12) {
                Button("当前应用") { session.request(.scope(session.initialScope)) }
                    .disabled(session.scope == session.initialScope || session.recording != nil || session.pending != nil)
                Button("通用映射") { session.request(.scope(.global)) }
                    .disabled(session.scope == .global || session.recording != nil || session.pending != nil)
            }
            .buttonStyle(.bordered)
        }
    }

    private var pendingBar: some View {
        HStack {
            Text("当前按键有未保存修改。")
            Spacer()
            Button("保存并继续") { session.save() }
                .buttonStyle(.borderedProminent)
            Button("放弃修改") { session.discard() }
            Button("继续编辑") { session.pending = nil }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var editor: some View {
        if let button = session.selection {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("\(button.displayName) · 编辑").font(.system(size: 24, weight: .semibold))
                    Spacer()
                    Button("总览") { session.request(.overview) }
                }
                Text(session.scope == .global ? "修改范围：通用映射" : "修改范围：打开时的应用模板")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if button == .microphone {
                                Text("麦克风键为遥控器语音专用键。")
                                Text("短按：无操作\n长按：遥控器语音输入")
                                    .foregroundStyle(.secondary)
                            } else if session.draft != nil {
                                KeymapInlineEditor(session: session, button: button).id(button)
                            } else {
                                Text("当前模板不可编辑，请重新打开控制台。").foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                        .id("editor-top")
                    }
                    .id(button)
                    .onChange(of: session.recording) { request in
                        if request != nil {
                            proxy.scrollTo("editor-top", anchor: .top)
                        } else if let slot = session.lastRecordingSlot {
                            DispatchQueue.main.async { proxy.scrollTo(slot, anchor: .top) }
                        }
                    }
                }
                if session.recording != nil {
                    Label("正在录入 · 完成后返回当前手势", systemImage: "keyboard")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.indigo)
                } else if let message = session.message {
                    Label(message, systemImage: session.feedback.symbol)
                        .font(.system(size: 16))
                        .foregroundStyle(session.feedback.tint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if session.draft != nil {
                    Divider()
                    HStack {
                        Button("恢复默认") { session.reset() }
                        Spacer()
                        if session.draft?.isDirty == true {
                            Label("未保存", systemImage: "circle.fill")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.orange)
                        }
                        Button("取消") { session.discard() }
                        Button("保存") { session.save() }
                            .buttonStyle(.borderedProminent)
                    }
                    .disabled(session.recording != nil || session.pending != nil)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func mappingCard(_ button: RemoteButton) -> some View {
        let resolved = presentation.buttons.first(where: { $0.button == button })?.lines ?? []
        let lines = resolved.isEmpty
            ? [KeymapActionLine(id: "\(button.rawValue)-stale", gesture: "", action: "模板已变更")]
            : resolved
        let disabledGestures = button == .microphone || resolved.isEmpty ? [] :
            ["双击", "长按"].filter { gesture in !resolved.contains { $0.gesture.hasPrefix(gesture) } }
        let selected = selectedButton == button
        return Button {
            session.request(.select(button))
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Label(button.displayName, systemImage: symbolName(for: button))
                    .font(.system(size: KeymapOverlayLayout.cardTitleSize, weight: .semibold))
                ForEach(lines) { line in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(line.gesture)
                            .font(.system(size: KeymapOverlayLayout.secondaryFontSize, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(line.action)
                            .font(.system(size: KeymapOverlayLayout.primaryFontSize, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !disabledGestures.isEmpty {
                    Text("\(disabledGestures.joined(separator: " / ")) 未启用")
                        .font(.system(size: KeymapOverlayLayout.secondaryFontSize))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.indigo.opacity(0.18) : Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Color.indigo : Color.primary.opacity(0.08),
                                  lineWidth: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var remoteBody: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / 160, geometry.size.height / 420)
            ZStack {
                RoundedRectangle(cornerRadius: 34)
                    .fill(Color.primary.opacity(0.09))
                    .overlay {
                        RoundedRectangle(cornerRadius: 34)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    }
                remoteButton(.power, size: 36).position(x: 47, y: 40)
                remoteButton(.microphone, size: 36).position(x: 113, y: 40)

                ZStack {
                    Circle().fill(Color.primary.opacity(0.08)).frame(width: 132, height: 132)
                    remoteButton(.up, size: 36).position(x: 66, y: 20)
                    remoteButton(.left, size: 36).position(x: 20, y: 66)
                    remoteButton(.ok, size: 42).position(x: 66, y: 66)
                    remoteButton(.right, size: 36).position(x: 112, y: 66)
                    remoteButton(.down, size: 36).position(x: 66, y: 112)
                }
                .frame(width: 132, height: 132)
                .position(x: 80, y: 140)

                remoteButton(.back, size: 42).position(x: 45, y: 236)
                remoteButton(.home, size: 42).position(x: 45, y: 294)
                VStack(spacing: 4) {
                    remoteButton(.volumeUp, size: 40)
                    remoteButton(.volumeDown, size: 40)
                }
                .padding(4)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .position(x: 115, y: 265)
                remoteButton(.menu, size: 42).position(x: 45, y: 352)
                remoteButton(.tv, size: 42).position(x: 115, y: 352)
            }
            .frame(width: 160, height: 420)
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
                Circle().fill(selected ? Color.indigo : Color.primary.opacity(0.16))
                if button == .ok {
                    Text("OK").font(.system(size: 15, weight: .semibold))
                } else {
                    Image(systemName: symbolName(for: button))
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(button.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        HStack {
            Text(selectedButton.map { "已选择：\($0.displayName)" } ?? "点击遥控器按键或映射卡片")
            Spacer()
            Text("再次触发或点击关闭 · 编辑时支持 Esc")
        }
        .font(.system(size: 14))
        .foregroundStyle(.secondary)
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
                if let request = session.recording {
                    let slot = request.slot
                    ShortcutRecorderSheet(
                        button: button,
                        title: "录制\(slot.displayName)快捷键",
                        showsTriggerMode: slot == .single && !session.effectiveProfile(draft).usesAdvancedGestures,
                        clearButtonTitle: "清除",
                        initialTriggerMode: slot == .single ? (draft.binding.shortcutTriggerMode ?? .single) : .single,
                        inline: true,
                        inlineSessionID: request.id,
                        canStartCapture: { session.canStartRecording(request) },
                        onCancel: { session.cancelRecording(request) },
                        onClear: { session.finishRecording(request, binding: nil) },
                        onRecord: { chord, trigger in
                            session.finishRecording(request, binding: .shortcut(chord, trigger: slot == .single ? trigger : .single))
                        }
                    )
                    .id(request.id)
                } else {
                    ForEach(GlobalMappingSlot.allCases) { slot in
                        slotCard(slot, draft: draft).id(slot)
                    }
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
                    Label("通用锁定", systemImage: "lock.fill").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                Toggle("启用", isOn: Binding(
                    get: { enabled(slot, draft: session.draft ?? draft) },
                    set: { session.setEnabled($0, for: slot) }
                ))
                .toggleStyle(.checkbox)
                .disabled(!editable || session.pending != nil)
            }
            Text(binding?.displayName ?? "未配置")
                .font(.system(size: 20, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if editable {
                HStack {
                    Button("选择功能") {
                        if choosingSlot == slot {
                            choosingSlot = nil
                            session.releaseInputFocus()
                        } else if session.requestInputFocus() {
                            choosingSlot = slot
                            search = ""
                        }
                    }
                    Button("录制快捷键") {
                        choosingSlot = nil
                        session.startRecording(slot)
                    }
                    Button("清除") { session.setBinding(nil, for: slot) }
                }
                .controlSize(.large)
                .disabled(session.pending != nil)
                if slot == .single, let binding, case .shortcut = binding, !session.effectiveProfile(draft).usesAdvancedGestures {
                    Picker("触发方式", selection: Binding(
                        get: { session.draft?.binding.shortcutTriggerMode ?? .single },
                        set: { session.setSingleTrigger($0) }
                    )) {
                        ForEach(ShortcutTriggerMode.allCases) { mode in
                            Text(mode.shortLabel).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                if slot == .longPress, enabled(slot, draft: draft) {
                    Picker("长按行为", selection: Binding(
                        get: { session.draft?.profile.longPressBehavior ?? .triggerOnce },
                        set: { session.setLongBehavior($0) }
                    )) {
                        Text("触发一次").tag(ButtonLongPressBehavior.triggerOnce)
                        Text("按住重复").tag(ButtonLongPressBehavior.repeatWhileHeld)
                    }
                    .pickerStyle(.segmented)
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

    private func actionList(_ slot: GlobalMappingSlot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("搜索功能", text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(MappingEditPolicy.actionCategories(for: session.scope.bundleID)) { category in
                        let actions = ButtonAction.allCases.filter {
                            $0 != .disabled && $0.category == category &&
                                (search.isEmpty || $0.displayName.localizedCaseInsensitiveContains(search))
                        }
                        if !actions.isEmpty {
                            Text(category.displayName).font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary)
                            ForEach(actions) { action in
                                Button {
                                    session.setBinding(.preset(action), for: slot)
                                    choosingSlot = nil
                                    search = ""
                                    session.releaseInputFocus()
                                } label: {
                                    Text(action.displayName)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 340)
        }
        .padding(14)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .disabled(session.pending != nil)
    }
}
