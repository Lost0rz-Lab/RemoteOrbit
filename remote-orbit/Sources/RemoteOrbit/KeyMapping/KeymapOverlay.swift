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
        route: ApplicationRouteSnapshot = MappingStore.preferredApplicationRoute()
    ) -> KeymapPresentation {
        let bundleID = route.bundleIdentifier
        let appName = displayName(for: bundleID)
        let template = bundleID.flatMap { store.activeTemplate(for: $0) }
        let scopeName = template?.templateName ?? "通用映射"
        let buttons = RemoteButton.allCases.map { button in
            KeymapButtonPresentation(
                button: button,
                lines: actionLines(
                    for: button,
                    binding: store.binding(for: button, appBundleIdentifier: bundleID),
                    profile: store.gestureProfile(
                        for: button,
                        appBundleIdentifier: bundleID
                    )
                )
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

private final class KeymapPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class KeymapOverlayController {
    private var panel: KeymapPanel?

    var isVisible: Bool { panel?.isVisible == true }

    func show(store: MappingStore) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.show(store: store) }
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
        let view = KeymapOverlayView(store: store, route: route, onClose: { [weak self] in
            self?.close()
        })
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
        panel.becomesKeyOnlyIfNeeded = false
        panel.setFrame(frame, display: true)
        self.panel = panel
        // Do not steal keyboard focus just to inspect the current mapping.
        panel.orderFrontRegardless()
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

struct KeymapOverlayView: View {
    @ObservedObject var store: MappingStore
    let route: ApplicationRouteSnapshot
    let onClose: () -> Void
    @State private var selectedButton: RemoteButton?

    private let leftButtons: [RemoteButton] = [.power, .left, .down, .back, .home, .menu]
    private let rightButtons: [RemoteButton] = [.microphone, .up, .ok, .right, .volumeUp, .volumeDown, .tv]

    private var presentation: KeymapPresentation {
        KeymapPresentation.resolve(store: store, route: route)
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 850
            VStack(spacing: 16) {
                header
                if compact {
                    ScrollView {
                        VStack(spacing: 16) {
                            remoteBody
                                .frame(width: 160, height: 420)
                            HStack(alignment: .top, spacing: 12) {
                                mappingColumn(leftButtons)
                                mappingColumn(rightButtons)
                            }
                        }
                        .padding(4)
                    }
                } else {
                    HStack(alignment: .center, spacing: 24) {
                        ScrollView { mappingColumn(leftButtons).padding(4) }
                            .frame(maxWidth: .infinity)
                        remoteBody
                            .frame(width: min(geometry.size.width * 0.19, 230),
                                   height: min(max(geometry.size.height - 170, 1), 650))
                        ScrollView { mappingColumn(rightButtons).padding(4) }
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxHeight: .infinity)
                }
                footer
            }
            .padding(compact ? 16 : 24)
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .onExitCommand(perform: onClose)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("快捷映射控制台").font(.title2.weight(.semibold))
                Text("\(presentation.appName) · \(presentation.scopeName)")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill").font(.title2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭快捷映射")
        }
    }

    private func mappingColumn(_ buttons: [RemoteButton]) -> some View {
        VStack(spacing: 8) {
            ForEach(buttons) { button in
                mappingCard(button)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func mappingCard(_ button: RemoteButton) -> some View {
        let lines = presentation.buttons.first(where: { $0.button == button })?.lines ?? []
        let selected = selectedButton == button
        return Button {
            selectedButton = button
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Label(button.displayName, systemImage: symbolName(for: button))
                    .font(.system(size: 17, weight: .semibold))
                ForEach(lines) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.gesture)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(line.action)
                            .font(.system(size: 15))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08),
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
            selectedButton = button
        } label: {
            ZStack {
                Circle().fill(selected ? Color.accentColor : Color.primary.opacity(0.16))
                if button == .ok {
                    Text("OK").font(.system(size: 12, weight: .semibold))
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
            Text("再次触发快捷映射或按 Esc 关闭")
        }
        .font(.callout)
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
