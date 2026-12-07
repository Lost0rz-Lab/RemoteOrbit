import AppKit
import SwiftUI
import XCTest
@testable import RemoteOrbit

final class KeymapOverlayTests: XCTestCase {
    func testUnifiedSettingsNativeLayoutStacksAboutBelowBothResponsiveModes() {
        // Use the production layout container with deterministic, side-effect-free
        // cards. Hosting the real live settings would query system audio and TCC.
        for (width, expectedHeight) in [(CGFloat(700), CGFloat(316)), (819, 316), (820, 216), (1100, 216)] {
            let content = UnifiedSettingsContent(width: width) {
                Color.clear.frame(height: 120)
            } trailing: {
                Color.clear.frame(height: 140)
            } compact: {
                Color.clear.frame(height: 240)
            } about: {
                Color.clear.frame(height: 60)
            }
            .frame(width: width)
            let hosting = NSHostingView(rootView: content)
            XCTAssertEqual(hosting.fittingSize.height, expectedHeight, accuracy: 1,
                           "About card must add its height below the primary content at width \(width)")
        }
    }

    func testActionHUDNativeLayoutCentersTitleAndStateForEveryPhase() throws {
        let hud = RemoteActionHUD()
        let states: [RemoteActionHUDState] = [.pending, .voiceStarting, .voiceAudioReady,
                                             .recording, .ending, .queued, .success, .failure]
        func descendant(_ root: NSView, _ id: String) -> NSView? {
            if root.identifier?.rawValue == id { return root }
            return root.subviews.lazy.compactMap { descendant($0, id) }.first
        }
        for state in states {
            for action in ["语音", "遥控器语音输入 · 较长的动作名称",
                           String(repeating: "超长动作名称", count: 20)] {
                let content = hud.makeContent(button: .microphone, gesture: "长按", action: action, state: state)
                content.layoutSubtreeIfNeeded()
                let row = try XCTUnwrap(descendant(content, "hud-title-row"))
                let detail = try XCTUnwrap(descendant(content, "hud-detail") as? NSTextField)
                let title = try XCTUnwrap(descendant(content, "hud-title") as? NSTextField)
                let column = try XCTUnwrap(descendant(content, "hud-content"))
                let rowRect = row.convert(row.bounds, to: content)
                let detailRect = detail.convert(detail.bounds, to: content)
                let columnRect = column.convert(column.bounds, to: content)
                XCTAssertEqual(rowRect.midX, content.bounds.midX, accuracy: 1)
                XCTAssertEqual(detailRect.midX, content.bounds.midX, accuracy: 1)
                XCTAssertEqual(columnRect.midY, content.bounds.midY, accuracy: 1)
                XCTAssertFalse(rowRect.intersects(detailRect))
                XCTAssertTrue(content.bounds.contains(columnRect))
                XCTAssertGreaterThan(rowRect.width, 0)
                XCTAssertGreaterThan(detailRect.height, 0)
                XCTAssertEqual(title.alignment, .center)
                XCTAssertEqual(detail.alignment, .center)
                XCTAssertEqual(title.font?.pointSize, 18)
                XCTAssertEqual(detail.font?.pointSize, 16)
                XCTAssertTrue(detail.stringValue.hasSuffix(state.title))
                XCTAssertEqual(detail.lineBreakMode, .byTruncatingMiddle)
                XCTAssertLessThanOrEqual(detailRect.width, content.bounds.width - 32 + 1)
                XCTAssertGreaterThanOrEqual(detailRect.minX, content.bounds.minX + 15)
                XCTAssertLessThanOrEqual(detailRect.maxX, content.bounds.maxX - 15)
            }
        }
    }

    func testActionHUDUsesNonBlurredTranslucentSurfaceWithoutWindowShadow() throws {
        let hud = RemoteActionHUD(
            reduceTransparency: { false },
            increaseContrast: { false }
        )
        let content = hud.makeContent(button: .microphone, gesture: "长按", action: "遥控器语音输入", state: .recording)

        func containsVisualEffectView(_ root: NSView) -> Bool {
            if root is NSVisualEffectView { return true }
            return root.subviews.contains(where: containsVisualEffectView)
        }
        func descendant(_ root: NSView, _ id: String) -> NSView? {
            if root.identifier?.rawValue == id { return root }
            return root.subviews.lazy.compactMap { descendant($0, id) }.first
        }

        XCTAssertFalse(containsVisualEffectView(content))
        let layer = try XCTUnwrap(content.layer)
        let backgroundColor = try XCTUnwrap(layer.backgroundColor)
        let borderColor = try XCTUnwrap(layer.borderColor)
        XCTAssertEqual(backgroundColor.alpha, RemoteActionHUD.backgroundAlpha, accuracy: 0.01)
        XCTAssertEqual(borderColor.alpha, RemoteActionHUD.borderAlpha, accuracy: 0.01)
        XCTAssertEqual(layer.cornerRadius, 16)
        XCTAssertTrue(layer.masksToBounds)
        XCTAssertEqual(layer.borderWidth, 1)

        let marker = try XCTUnwrap(descendant(content, "hud-marker") as? NSImageView)
        let title = try XCTUnwrap(descendant(content, "hud-title") as? NSTextField)
        let detail = try XCTUnwrap(descendant(content, "hud-detail") as? NSTextField)
        XCTAssertNotNil(marker.shadow)
        XCTAssertNotNil(title.shadow)
        XCTAssertNotNil(detail.shadow)

        let panel = hud.makePanel()
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertFalse(panel.hasShadow)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(panel.level.rawValue, NSWindow.Level.statusBar.rawValue + 1)
    }

    func testActionHUDAdaptsToAccessibilityReduceTransparencyAndIncreaseContrast() throws {
        var reduceTransparency = true
        var increaseContrast = false
        let hud = RemoteActionHUD(
            reduceTransparency: { reduceTransparency },
            increaseContrast: { increaseContrast }
        )

        let reducedOnly = hud.makeContent(button: .ok, gesture: "单击", action: "Return", state: .success)
        let reducedBg = try XCTUnwrap(reducedOnly.layer?.backgroundColor)
        let reducedBorder = try XCTUnwrap(reducedOnly.layer?.borderColor)
        XCTAssertEqual(reducedBg.alpha, RemoteActionHUD.reducedTransparencyBackgroundAlpha, accuracy: 0.01)
        XCTAssertEqual(reducedBorder.alpha, RemoteActionHUD.borderAlpha, accuracy: 0.01)

        reduceTransparency = false
        increaseContrast = true
        let contrastOnly = hud.makeContent(button: .ok, gesture: "单击", action: "Return", state: .success)
        let contrastBg = try XCTUnwrap(contrastOnly.layer?.backgroundColor)
        let contrastBorder = try XCTUnwrap(contrastOnly.layer?.borderColor)
        XCTAssertGreaterThanOrEqual(contrastBg.alpha, RemoteActionHUD.increasedContrastBackgroundAlpha - 0.01)
        XCTAssertEqual(contrastBorder.alpha, RemoteActionHUD.increasedContrastBorderAlpha, accuracy: 0.01)

        reduceTransparency = true
        increaseContrast = true
        let both = hud.makeContent(button: .ok, gesture: "单击", action: "Return", state: .success)
        let bothBg = try XCTUnwrap(both.layer?.backgroundColor)
        let bothBorder = try XCTUnwrap(both.layer?.borderColor)
        XCTAssertEqual(bothBg.alpha, RemoteActionHUD.reducedTransparencyBackgroundAlpha, accuracy: 0.01)
        XCTAssertEqual(bothBorder.alpha, RemoteActionHUD.increasedContrastBorderAlpha, accuracy: 0.01)
    }

    func testActionHUDDismissAndToggleOffCancelAutoDismissTimerAndHidePanel() {
        var enabled = true
        var presentedCount = 0
        var dismissedCount = 0
        let hud = RemoteActionHUD(
            isEnabled: { enabled },
            presentPanel: { _ in presentedCount += 1 },
            dismissPanel: { _ in dismissedCount += 1 }
        )

        hud.show(button: .ok, gesture: "单击", action: "Return", state: .success)
        XCTAssertEqual(presentedCount, 1)
        XCTAssertEqual(dismissedCount, 0)
        XCTAssertTrue(hud.hasPendingAutoDismiss)

        hud.dismiss()
        XCTAssertFalse(hud.hasPendingAutoDismiss)
        XCTAssertEqual(dismissedCount, 1)

        hud.show(button: .ok, gesture: "单击", action: "Return", state: .failure)
        XCTAssertEqual(presentedCount, 2)
        XCTAssertTrue(hud.hasPendingAutoDismiss)

        enabled = false
        hud.show(button: .microphone, gesture: "长按", action: "遥控器语音输入", state: .recording, keepsVisible: true)
        XCTAssertEqual(presentedCount, 2)
        XCTAssertFalse(hud.hasPendingAutoDismiss)
        XCTAssertEqual(dismissedCount, 2)
    }

    func testActionHUDReusesContentViewAcrossRepeatedShows() throws {
        var presentedPanels: [NSPanel] = []
        let hud = RemoteActionHUD(
            isEnabled: { true },
            presentPanel: { presentedPanels.append($0) },
            dismissPanel: { _ in }
        )
        func descendant(_ root: NSView, _ id: String) -> NSView? {
            if root.identifier?.rawValue == id { return root }
            return root.subviews.lazy.compactMap { descendant($0, id) }.first
        }

        hud.show(button: .ok, gesture: "单击", action: "Return", state: .pending, keepsVisible: true)
        let firstPanel = try XCTUnwrap(presentedPanels.last)
        let firstContent = try XCTUnwrap(firstPanel.contentView)

        hud.show(button: .microphone, gesture: "长按", action: "遥控器语音输入", state: .recording, keepsVisible: true)
        let secondPanel = try XCTUnwrap(presentedPanels.last)
        let secondContent = try XCTUnwrap(secondPanel.contentView)

        XCTAssertTrue(firstPanel === secondPanel)
        XCTAssertTrue(firstContent === secondContent)
        let title = try XCTUnwrap(descendant(secondContent, "hud-title") as? NSTextField)
        let detail = try XCTUnwrap(descendant(secondContent, "hud-detail") as? NSTextField)
        XCTAssertEqual(title.stringValue, "\(RemoteButton.microphone.displayName) · 长按")
        XCTAssertEqual(detail.stringValue, "遥控器语音输入 · \(RemoteActionHUDState.recording.title)")
    }

    func testActionHUDReusedTitleRowRemainsCenteredAfterDismissAndOverflow() throws {
        var presentedPanels: [NSPanel] = []
        let hud = RemoteActionHUD(
            isEnabled: { true },
            presentPanel: { presentedPanels.append($0) },
            dismissPanel: { $0.orderOut(nil) }
        )
        func descendant(_ root: NSView, _ id: String) -> NSView? {
            if root.identifier?.rawValue == id { return root }
            return root.subviews.lazy.compactMap { descendant($0, id) }.first
        }
        let samples: [(RemoteButton, String)] = [
            (.microphone, "按下"),
            (.ok, "识别中"),
            (.tv, "单击"),
            (.volumeDown, "按下"),
            (.ok, String(repeating: "超长标题", count: 80)),
            (.tv, "单击"),
        ]
        for (button, gesture) in samples {
            hud.show(button: button, gesture: gesture, action: "动作", state: .pending, keepsVisible: true)
            let panel = try XCTUnwrap(presentedPanels.last)
            let content = try XCTUnwrap(panel.contentView)
            content.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(descendant(content, "hud-title-row") as? NSStackView)
            let marker = try XCTUnwrap(descendant(content, "hud-marker"))
            let title = try XCTUnwrap(descendant(content, "hud-title"))
            let rowRect = row.convert(row.bounds, to: content)
            let markerRect = marker.convert(marker.bounds, to: content)
            let titleRect = title.convert(title.bounds, to: content)
            XCTAssertFalse(row.hasAmbiguousLayout)
            XCTAssertEqual(rowRect.midX, content.bounds.midX, accuracy: 2)
            XCTAssertEqual((markerRect.minX + titleRect.maxX) / 2, content.bounds.midX, accuracy: 2)
            hud.dismiss()
        }
    }

    func testActionHUDEnabledPreferenceDefaultsTrueAndPersists() throws {
        let suite = "RemoteOrbitActionHUDPref.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(AppStorage.readActionHUDEnabled(from: defaults))
        AppStorage.writeActionHUDEnabled(false, to: defaults)
        XCTAssertFalse(AppStorage.readActionHUDEnabled(from: defaults))
        AppStorage.writeActionHUDEnabled(true, to: defaults)
        XCTAssertTrue(AppStorage.readActionHUDEnabled(from: defaults))
    }

    func testActionHUDToggleSuppressesAllButtonAndVoiceHints() {
        var enabled = false
        var presentedCount = 0
        let hud = RemoteActionHUD(
            isEnabled: { enabled },
            presentPanel: { _ in presentedCount += 1 }
        )

        for voiceState in [RemoteActionHUDState.voiceStarting, .voiceAudioReady, .recording, .ending] {
            hud.show(button: .microphone, gesture: "长按", action: "遥控器语音输入", state: voiceState, keepsVisible: true)
        }
        for button in [RemoteButton.ok, .up, .volumeUp, .tv] {
            for state in [RemoteActionHUDState.pending, .queued, .success, .failure] {
                hud.show(button: button, gesture: "单击", action: "测试动作", state: state)
            }
        }
        XCTAssertEqual(presentedCount, 0)

        enabled = true
        hud.show(button: .ok, gesture: "单击", action: "Return", state: .success)
        XCTAssertEqual(presentedCount, 1)

        enabled = false
        hud.show(button: .microphone, gesture: "长按", action: "遥控器语音输入", state: .recording, keepsVisible: true)
        XCTAssertEqual(presentedCount, 1)
    }

    func testLongOnlyVoicePressKeepsThe300MillisecondThreshold() {
        XCTAssertEqual(VoicePressCoordinator.holdActivationThreshold, 0.30)
    }

    func testInspectCurrentKeymapIsSystemAction() {
        let action = ButtonAction.inspectCurrentKeymap

        XCTAssertEqual(action.displayName, "检查当前快捷映射")
        XCTAssertEqual(action.category, .system)
        XCTAssertTrue(ButtonBinding.preset(action).isUsableGestureAction)
    }

    func testActionLinesExposeSingleDoubleAndLongPress() {
        let profile = ButtonGestureProfile(
            isEnabled: true,
            doubleTap: .preset(.paste),
            longPress: .preset(.deleteBackward),
            longPressBehavior: .repeatWhileHeld
        )

        let lines = KeymapPresentation.actionLines(
            for: .ok,
            binding: .preset(.returnKey),
            profile: profile
        )

        XCTAssertEqual(lines.map(\.gesture), ["单击", "双击", "长按 · 重复"])
        XCTAssertEqual(lines.map(\.action), ["Return", "粘贴", "Delete"])
    }

    func testGestureSlotsCanBeDisabledIndependently() {
        let profile = ButtonGestureProfile(
            isEnabled: true,
            doubleTap: .preset(.paste),
            longPress: .preset(.deleteBackward),
            longPressBehavior: .repeatWhileHeld,
            doubleTapEnabled: false,
            longPressEnabled: true
        )

        let lines = KeymapPresentation.actionLines(
            for: .ok,
            binding: .preset(.returnKey),
            profile: profile
        )

        XCTAssertEqual(lines.map(\.gesture), ["单击", "长按 · 重复"])
        XCTAssertTrue(profile.usesAdvancedGestures)
    }

    func testMicrophonePresentationShowsOnlyRetainedRemoteLongVoice() {
        let lines = KeymapPresentation.actionLines(
            for: .microphone,
            binding: .voiceKeyDefault,
            profile: MappingStore.defaultMicrophoneGestureProfile
        )

        XCTAssertEqual(lines.map(\.gesture), ["长按"])
        XCTAssertEqual(lines.map(\.action), ["遥控器语音输入"])
    }

    func testMicrophonePresentationIgnoresLegacyCodexShortBinding() {
        let lines = KeymapPresentation.actionLines(
            for: .microphone,
            binding: .preset(.chatGPTStartVoiceChat),
            profile: MappingStore.defaultMicrophoneGestureProfile
        )

        XCTAssertEqual(lines.map(\.gesture), ["长按"])
        XCTAssertEqual(lines.map(\.action), ["遥控器语音输入"])
    }

    func testDisabledMicrophoneShortInputKeepsRemoteLongInput() {
        let lines = KeymapPresentation.actionLines(
            for: .microphone,
            binding: .preset(.disabled),
            profile: MappingStore.defaultMicrophoneGestureProfile
        )

        XCTAssertEqual(lines.map(\.gesture), ["长按"])
        XCTAssertEqual(lines.map(\.action), ["遥控器语音输入"])
    }

    func testVoiceKeyDefaultRoundTripsWithoutPersistentUserWording() throws {
        let encoded = try JSONEncoder().encode(ButtonBinding.voiceKeyDefault)
        let decoded = try JSONDecoder().decode(ButtonBinding.self, from: encoded)

        XCTAssertEqual(decoded, .voiceKeyDefault)
        XCTAssertEqual(decoded.displayName, "语音键默认（长按遥控器语音输入）")
        XCTAssertFalse(decoded.displayName.contains("持续会话"))
        XCTAssertFalse(decoded.displayName.contains("短按"))
    }

    func testBuiltInPresetsDoNotUseTVLongPressForKeymapInspection() throws {
        let profile = AppTemplatePresetLibrary.defaultKeymapInspectionProfile

        XCTAssertTrue(profile.isEnabled)
        XCTAssertEqual(profile.longPress, .preset(.inspectCurrentKeymap))
        XCTAssertEqual(profile.longPressBehavior, .triggerOnce)

        for preset in AppTemplatePresetLibrary.all {
            let tvProfile = preset.gestureProfiles?[.tv]
            XCTAssertNotEqual(tvProfile?.longPress, .preset(.inspectCurrentKeymap),
                              "\(preset.id) must not open the keymap console on TV long press")
        }

        let t3 = try XCTUnwrap(AppTemplatePresetLibrary.all.first { $0.id == "t3code.default" })
        let t3TV = try XCTUnwrap(t3.gestureProfiles?[.tv])
        XCTAssertEqual(t3TV.doubleTap, .preset(.t3ToggleTerminal))
        XCTAssertTrue(t3TV.doubleTapEnabled)
        XCTAssertNil(t3TV.longPress)
        XCTAssertEqual(t3TV.longPressBehavior, .none)
        XCTAssertFalse(t3TV.longPressEnabled)
    }

    func testPanelOccupiesCenteredEightyPercentOfUsableScreen() {
        let screen = NSRect(x: -1920, y: 24, width: 1920, height: 1056)
        let frame = KeymapOverlayLayout.panelFrame(in: screen)
        XCTAssertEqual(frame.width, screen.width * 0.8, accuracy: 0.001)
        XCTAssertEqual(frame.height, screen.height * 0.8, accuracy: 0.001)
        XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.001)
        XCTAssertEqual(frame.midY, screen.midY, accuracy: 0.001)
        XCTAssertTrue(screen.contains(frame))
    }

    func testHeldInspectionTogglesOnceUntilRelease() {
        var gate = KeymapInvocationGate()
        XCTAssertTrue(gate.accept(.tv, isHeld: true))
        XCTAssertFalse(gate.accept(.tv, isHeld: true))
        gate.release(.tv)
        XCTAssertTrue(gate.accept(.tv, isHeld: true))
        XCTAssertFalse(gate.accept(.tv, isHeld: true))
    }

    func testReconnectPreservesHeldInspectionWithoutBlockingOtherButtons() {
        var gate = KeymapInvocationGate()
        XCTAssertTrue(gate.accept(.tv, isHeld: true))
        gate.preserveHeld([.tv])
        XCTAssertFalse(gate.accept(.tv, isHeld: true))
        XCTAssertTrue(gate.accept(.menu, isHeld: false))
        gate.release(.tv)
        XCTAssertTrue(gate.accept(.tv, isHeld: false))
        XCTAssertTrue(gate.accept(.tv, isHeld: false))
    }

    func testLostHoldAndShutdownRearmInspection() {
        var gate = KeymapInvocationGate()
        XCTAssertTrue(gate.accept(.tv, isHeld: true))
        gate.preserveHeld([])
        XCTAssertTrue(gate.accept(.tv, isHeld: true))
        gate.reset()
        XCTAssertTrue(gate.accept(.tv, isHeld: true))
    }

    private func withSessionStore(_ body: (MappingStore, ApplicationRouteSnapshot) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteOrbitOverlay-\(UUID().uuidString)", isDirectory: true)
        let suite = "RemoteOrbitOverlay.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = MappingStore(configurationFileURL: root.appendingPathComponent("mapping.json"),
                                 userDefaults: defaults)
        let route = ApplicationRouteSnapshot(bundleIdentifier: "com.example.OverlayTarget",
                                             source: "frontmost", focusedBundleIdentifier: nil,
                                             frontmostBundleIdentifier: "com.example.OverlayTarget",
                                             cachedBundleIdentifier: nil)
        try body(store, route)
    }

    func testSessionDirtySelectionAndCloseDoNotSilentlyDiscard() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            var didClose = false
            session.onClose = { didClose = true }
            session.request(.select(.ok))
            let original = try XCTUnwrap(session.draft?.binding)
            session.setBinding(.preset(.copy), for: .single)
            session.request(.select(.back))
            XCTAssertEqual(session.selection, .ok)
            XCTAssertEqual(session.pending, .select(.back))
            XCTAssertEqual(store.binding(for: .ok), original)
            session.pending = nil
            session.request(.close)
            XCTAssertFalse(didClose)
            XCTAssertEqual(session.pending, .close)
            session.discard()
            XCTAssertTrue(didClose)
            XCTAssertEqual(store.binding(for: .ok), original)
        }
    }

    func testSessionSaveAndSwitchCommitsOnlySelectedButton() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            let backBefore = store.binding(for: .back)
            session.request(.select(.ok))
            session.setBinding(.preset(.copy), for: .single)
            session.request(.select(.back))
            session.save()
            XCTAssertEqual(session.selection, .back)
            XCTAssertNil(session.pending)
            XCTAssertEqual(store.binding(for: .ok), .preset(.copy))
            XCTAssertEqual(store.binding(for: .back), backBefore)
        }
    }

    func testSessionFreezesTemplateAndRefusesToRerouteAfterChange() throws {
        try withSessionStore { store, route in
            let bundleID = try XCTUnwrap(route.bundleIdentifier)
            let first = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "First")
            let session = KeymapOverlaySession(store: store, route: route)
            XCTAssertEqual(session.initialScope, .app(bundleID: bundleID, templateID: first))
            session.request(.select(.ok))
            session.setBinding(.preset(.copy), for: .single)
            let second = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "Second")
            store.setActiveTemplate(second)
            session.save()
            XCTAssertTrue(session.draft?.isDirty == true)
            XCTAssertNotNil(session.message)
            XCTAssertEqual(store.activeTemplate(for: bundleID)?.id, second)
            XCTAssertNotEqual(store.binding(for: .ok, templateID: second), .preset(.copy))
            XCTAssertTrue(KeymapPresentation.resolve(store: store, route: route, scope: session.initialScope).buttons.allSatisfy { $0.lines.isEmpty })
        }
    }

    func testSessionRecordingIdentityRejectsLateCallbacksAndBlocksNavigation() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.ok))
            session.startRecording(.single)
            let old = try XCTUnwrap(session.recording)
            session.request(.select(.back))
            XCTAssertEqual(session.selection, .ok)
            session.cancelRecording(old)
            session.startRecording(.single)
            let next = try XCTUnwrap(session.recording)
            XCTAssertNotEqual(old.id, next.id)
            session.finishRecording(old, binding: .preset(.copy))
            XCTAssertEqual(session.recording, next)
            XCTAssertFalse(session.draft?.isDirty == true)
            session.finishRecording(next, binding: .preset(.paste))
            XCTAssertNil(session.recording)
            XCTAssertEqual(session.draft?.binding, .preset(.paste))
            XCTAssertNotEqual(store.binding(for: .ok), .preset(.paste))
        }
    }

    func testSessionMicrophoneHasNoEditableDraftOrRecorder() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.microphone))
            session.startRecording(.single)
            XCTAssertNil(session.draft)
            XCTAssertNil(session.recording)
        }
    }

    func testSingleDisableAndReenablePreservesUnsavedNewChoice() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.ok))
            session.setBinding(.preset(.copy), for: .single)
            session.setEnabled(false, for: .single)
            XCTAssertEqual(session.draft?.binding, .preset(.disabled))
            session.setEnabled(true, for: .single)
            XCTAssertEqual(session.draft?.binding, .preset(.copy))
            XCTAssertNotEqual(store.binding(for: .ok), .preset(.copy))
        }
    }

    func testPendingTransitionCannotBeOverwrittenOrEdited() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.ok))
            session.setBinding(.preset(.copy), for: .single)
            session.request(.select(.back))
            session.request(.close)
            session.setBinding(.preset(.paste), for: .single)
            XCTAssertEqual(session.pending, .select(.back))
            XCTAssertEqual(session.draft?.binding, .preset(.copy))
            session.save()
            XCTAssertEqual(session.selection, .back)
            XCTAssertEqual(store.binding(for: .ok), .preset(.copy))
        }
    }

    func testCenteredLayoutKeepsEqualSideColumnsOnDifferentDisplays() {
        XCTAssertGreaterThanOrEqual(KeymapOverlayLayout.primaryFontSize, 18)
        XCTAssertGreaterThanOrEqual(KeymapOverlayLayout.cardTitleSize, 20)
        XCTAssertGreaterThanOrEqual(KeymapOverlayLayout.secondaryFontSize, 14)
        for panelWidth: CGFloat in [600, 800, 1024, 1536] {
            let widths = KeymapOverlayLayout.centeredWidths(panelWidth: panelWidth)
            XCTAssertGreaterThan(widths.side, 0)
            XCTAssertEqual(widths.side * 2 + widths.remote + widths.gap * 2 + widths.padding * 2,
                           panelWidth, accuracy: 0.01)
        }
    }

    func testOverviewMetricsFitRemoteAndCardsAcrossDisplaySizes() {
        let displays: [(CGFloat, CGFloat)] = [
            (1440, 900), (1512, 982), (1920, 1080), (2560, 1440), (2880, 1800),
        ]
        let lineCounts = Array(repeating: 3, count: 6)
        for (screenWidth, screenHeight) in displays {
            let panelWidth = screenWidth * 0.8
            let panelHeight = screenHeight * 0.8
            // Reserve representative room for the title, app/scope controls,
            // runtime status footer, and compact outer padding.
            let viewportHeight = panelHeight - 270
            let metrics = KeymapOverlayLayout.overviewMetrics(
                panelWidth: panelWidth,
                viewportHeight: viewportHeight,
                leftLineCounts: lineCounts,
                rightLineCounts: lineCounts
            )
            XCTAssertLessThanOrEqual(metrics.remoteHeight, viewportHeight,
                                     "remote overflow at \(screenWidth)×\(screenHeight)")
            XCTAssertLessThanOrEqual(metrics.estimatedColumnHeights.left + 8, viewportHeight + 0.01,
                                     "left cards overflow at \(screenWidth)×\(screenHeight)")
            XCTAssertLessThanOrEqual(metrics.estimatedColumnHeights.right + 8, viewportHeight + 0.01,
                                     "right cards overflow at \(screenWidth)×\(screenHeight)")
            XCTAssertEqual(metrics.side * 2 + metrics.remoteWidth + metrics.gap * 2 + metrics.padding * 2,
                           panelWidth, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(metrics.titleFontSize, 15)
            XCTAssertGreaterThanOrEqual(metrics.actionFontSize, 14)
            XCTAssertGreaterThanOrEqual(metrics.gestureFontSize, 12)
            XCTAssertEqual(metrics.remoteWidth / metrics.remoteHeight, 160 / 420, accuracy: 0.001)
        }
    }

    func testScopeSwitchProjectsTheSelectedScopeInsteadOfFrozenInitialScope() throws {
        try withSessionStore { store, route in
            let bundleID = try XCTUnwrap(route.bundleIdentifier)
            let id = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "Scope")
            store.setBinding(.preset(.copy), for: .ok)
            store.setBinding(.preset(.paste), for: .ok, templateID: id)
            let session = KeymapOverlaySession(store: store, route: route)
            func action() -> String? {
                KeymapPresentation.resolve(store: store, route: route, scope: session.scope)
                    .buttons.first { $0.button == .ok }?.lines.first?.action
            }
            XCTAssertEqual(action(), ButtonBinding.preset(.paste).hudDisplayName)
            session.request(.scope(.global))
            XCTAssertEqual(action(), ButtonBinding.preset(.copy).hudDisplayName)
            session.request(.scope(session.initialScope))
            XCTAssertEqual(action(), ButtonBinding.preset(.paste).hudDisplayName)
        }
    }

    func testFocusDenialPreventsRecordingAndInterruptionRejectsOldCallbacks() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.ok))
            session.setBinding(.preset(.copy), for: .single)
            session.acquireInputFocus = { false }
            session.startRecording(.doubleTap)
            XCTAssertNil(session.recording)
            session.acquireInputFocus = { true }
            session.hasInputFocus = { true }
            session.startRecording(.doubleTap)
            let request = try XCTUnwrap(session.recording)
            XCTAssertTrue(session.canStartRecording(request))
            session.hasInputFocus = { false }
            XCTAssertFalse(session.canStartRecording(request))
            session.interruptRecording()
            XCTAssertNil(session.recording)
            session.finishRecording(request, binding: .preset(.paste))
            XCTAssertEqual(session.draft?.binding, .preset(.copy))
            XCTAssertEqual(session.draft?.profile, session.draft?.original.profile)
            XCTAssertTrue(session.draft?.isDirty == true)
            XCTAssertNotEqual(store.binding(for: .ok), .preset(.copy))
        }
    }

    func testInputFocusReleasedAfterRecordingSaveAndOverview() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            var released = 0
            session.releaseInputFocus = { released += 1 }
            session.request(.select(.ok))
            released = 0
            session.startRecording(.longPress)
            session.cancelRecording(try XCTUnwrap(session.recording))
            XCTAssertEqual(released, 1)
            session.startRecording(.single)
            session.finishRecording(try XCTUnwrap(session.recording), binding: .preset(.copy))
            XCTAssertEqual(released, 2)
            session.save()
            XCTAssertEqual(released, 3)
            session.request(.overview)
            XCTAssertEqual(released, 4)
        }
    }

    func testCenteredLayoutCoversEveryRemoteButtonExactlyOnce() {
        let combined = KeymapOverlayLayout.leftButtons + KeymapOverlayLayout.rightButtons
        let expected = RemoteButton.allCases.filter { $0 != .power }
        XCTAssertEqual(combined.count, expected.count)
        XCTAssertEqual(Set(combined), Set(expected))
        XCTAssertEqual(KeymapOverlayLayout.leftButtons.count, KeymapOverlayLayout.rightButtons.count)
        XCTAssertTrue(KeymapOverlayLayout.rightButtons.contains(.microphone))
        XCTAssertFalse(combined.contains(.power))
    }

    func testCreateApplicationCopiesGlobalGesturesAndChangesScopeOnlyAfterExplicitRequest() throws {
        try withSessionStore { store, route in
            let bundleID = try XCTUnwrap(route.bundleIdentifier)
            store.setBinding(.preset(.copy), for: .ok)
            store.setGestureProfile(ButtonGestureProfile(doubleTap: .preset(.paste), doubleTapEnabled: true), for: .ok)
            let session = KeymapOverlaySession(store: store, route: route)
            XCTAssertEqual(session.scope, .global)
            XCTAssertNil(store.activeTemplate(for: bundleID))
            session.request(.createApplication)
            let created = try XCTUnwrap(store.activeTemplate(for: bundleID))
            XCTAssertEqual(session.scope, .app(bundleID: bundleID, templateID: created.id))
            XCTAssertEqual(store.binding(for: .ok, templateID: created.id), .preset(.copy))
            XCTAssertEqual(store.gestureProfile(for: .ok, templateID: created.id).doubleTap, .preset(.paste))
            session.request(.scope(.global))
            session.request(.scope(session.initialScope))
            XCTAssertEqual(store.templates(for: bundleID).count, 1)
        }
    }

    func testVoiceRecordingIdentityBlocksNavigationAndRejectsStaleCompletion() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.microphone))
            session.voiceEditing = true
            session.startVoiceRecording()
            let id = try XCTUnwrap(session.voiceRecordingID)
            session.request(.select(.ok))
            XCTAssertEqual(session.selection, .microphone)
            session.interruptRecording()
            XCTAssertNil(session.voiceRecordingID)
            XCTAssertFalse(session.finishVoiceRecording(id))
            XCTAssertTrue(session.voiceEditing)
            session.voiceEditing = false
            session.request(.select(.ok))
            XCTAssertEqual(session.selection, .ok)
        }
    }

    func testMapGrowsOnWideScreensWithoutStretchingCardsUnboundedly() {
        let normal = KeymapOverlayLayout.centeredWidths(panelWidth: 1120)
        let wide = KeymapOverlayLayout.centeredWidths(panelWidth: 1920)
        let ultra = KeymapOverlayLayout.centeredWidths(panelWidth: 2880)
        XCTAssertGreaterThan(wide.remote, normal.remote)
        XCTAssertGreaterThan(wide.side, normal.side)
        XCTAssertGreaterThan(wide.gap, normal.gap)
        XCTAssertGreaterThan(KeymapOverlayLayout.cardSpacing(remoteWidth: wide.remote),
                             KeymapOverlayLayout.cardSpacing(remoteWidth: normal.remote))
        XCTAssertLessThanOrEqual(ultra.side, KeymapOverlayLayout.maximumCardWidth)
        XCTAssertLessThanOrEqual(ultra.remote, 300)
        XCTAssertEqual(2880 - 2 * ultra.padding, KeymapOverlayLayout.maximumMapWidth - 48, accuracy: 0.01)
        XCTAssertLessThanOrEqual(KeymapOverlayLayout.editorWidth(sideWidth: wide.side, availableWidth: 1120), 480)
    }

    func testOrdinaryEditorFocusReleaseDoesNotHideOrReorderPanel() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/RemoteOrbit/KeyMapping/KeymapOverlay.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private func endEditorKeyboardInput()"))
        let end = try XCTUnwrap(source.range(of: "func yieldKeyboardForExternalInput()", range: start.upperBound..<source.endIndex))
        let ordinary = source[start.upperBound..<end.lowerBound]
        XCTAssertTrue(ordinary.contains("makeFirstResponder(nil)"))
        XCTAssertFalse(ordinary.contains("orderOut("))
        XCTAssertFalse(ordinary.contains("orderFrontRegardless("))
        XCTAssertTrue(source.contains("session.releaseInputFocus = { [weak self] in self?.endEditorKeyboardInput() }"))
    }

    func testLeaderEndpointsUsePhysicalRemoteCoordinatesAtMultipleScales() {
        let original = CGRect(x: 200, y: 100, width: 160, height: 420)
        let larger = CGRect(x: 400, y: 200, width: 320, height: 840)
        for button in KeymapOverlayLayout.leftButtons + KeymapOverlayLayout.rightButtons {
            let first = KeymapOverlayLayout.remoteAnchor(for: button, in: original)
            let second = KeymapOverlayLayout.remoteAnchor(for: button, in: larger)
            XCTAssertTrue(original.contains(first))
            XCTAssertTrue(larger.contains(second))
            XCTAssertEqual(second.x, first.x * 2, accuracy: 0.001)
            XCTAssertEqual(second.y, first.y * 2, accuracy: 0.001)
        }
    }

    func testPowerCannotEnterContextualEditor() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.power))
            XCTAssertNil(session.selection)
            XCTAssertNil(session.draft)
        }
    }

    func testClickAwayClosesCleanEditorAndPromptsForDirtyDraft() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            var closed = false
            session.onClose = { closed = true }
            session.request(.select(.ok))
            session.dismissFromClick(outsidePanel: false)
            XCTAssertNil(session.selection)
            XCTAssertFalse(closed)
            session.request(.select(.ok))
            session.setBinding(.preset(.copy), for: .single)
            session.dismissFromClick(outsidePanel: false)
            XCTAssertEqual(session.pending, .overview)
            session.dismissFromClick(outsidePanel: true)
            XCTAssertEqual(session.pending, .overview)
            session.resolvePending(saveChanges: false)
            XCTAssertNil(session.selection)
            session.dismissFromClick(outsidePanel: true)
            XCTAssertTrue(closed)
        }
    }

    func testOutsideClickPreservesDirtyDraftAndCanSaveBeforeClosing() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            var closed = false
            session.onClose = { closed = true }
            session.request(.select(.ok))
            session.setBinding(.preset(.paste), for: .single)
            session.dismissFromClick(outsidePanel: true)
            XCTAssertEqual(session.pending, .close)
            XCTAssertFalse(closed)
            session.resolvePending(saveChanges: true)
            XCTAssertTrue(closed)
            XCTAssertEqual(store.binding(for: .ok), .preset(.paste))
        }
    }

    func testVoiceDraftClickAwayUsesSameConfirmationBoundary() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.microphone))
            session.voiceEditing = true
            session.voiceDraftDirty = true
            var discarded = false
            session.discardVoiceDraftForNavigation = { discarded = true }
            session.dismissFromClick(outsidePanel: false)
            XCTAssertEqual(session.pending, .overview)
            XCTAssertFalse(discarded)
            session.resolvePending(saveChanges: false)
            XCTAssertTrue(discarded)
            XCTAssertNil(session.selection)
            XCTAssertFalse(session.voiceDraftDirty)
        }
    }

    func testStatusColumnsDependOnlyOnAvailableWidth() {
        XCTAssertEqual(KeymapOverlayLayout.statusColumnCount(availableWidth: 220), 1)
        XCTAssertEqual(KeymapOverlayLayout.statusColumnCount(availableWidth: 780), 5)
        XCTAssertEqual(KeymapOverlayLayout.statusColumnCount(availableWidth: 1400), 7)
    }

    func testSettingsTransitionPreservesDirtyMappingUntilConfirmed() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.ok))
            session.setBinding(.preset(.copy), for: .single)
            session.request(.settings)
            XCTAssertEqual(session.pending, .settings)
            XCTAssertFalse(session.settingsVisible)
            session.resolvePending(saveChanges: false)
            XCTAssertTrue(session.settingsVisible)
            XCTAssertNil(session.selection)
            session.settingsModalActive = true
            session.dismissFromClick(outsidePanel: false)
            XCTAssertTrue(session.settingsVisible)
            session.settingsModalActive = false
            session.dismissFromClick(outsidePanel: false)
            XCTAssertFalse(session.settingsVisible)
        }
    }

    func testEditingOtherActiveApplicationDoesNotChangeCapturedForeground() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            let target = "com.example.Other"
            let id = store.addTemplate(appBundleIdentifier: target, appName: "Other", templateName: "Other template")
            session.request(.settings)
            session.editActiveTemplate(id)
            XCTAssertFalse(session.settingsVisible)
            XCTAssertEqual(session.scope, .app(bundleID: target, templateID: id))
            XCTAssertEqual(session.route.bundleIdentifier, route.bundleIdentifier)
            XCTAssertEqual(session.editingAppName, "Other")
            XCTAssertEqual(KeymapPresentation.resolve(store: store, route: route, scope: session.scope).scopeName, "Other template")
        }
    }

    func testPinChangeUsesDirtyDraftBoundary() throws {
        try withSessionStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.ok))
            let pinned = store.isGloballyPinned(.ok, slot: .single)
            session.setBinding(.preset(.copy), for: .single)
            session.request(.pin(.ok, .single, !pinned))
            XCTAssertEqual(session.pending, .pin(.ok, .single, !pinned))
            XCTAssertEqual(store.isGloballyPinned(.ok, slot: .single), pinned)
            session.resolvePending(saveChanges: false)
            XCTAssertEqual(store.isGloballyPinned(.ok, slot: .single), !pinned)
        }
    }

    func testSettingsMutationFailureLeavesCanonicalMemoryUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RemoteOrbitTxn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "RemoteOrbitTxn.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let url = root.appendingPathComponent("mapping.json")
        let store = MappingStore(configurationFileURL: url, userDefaults: defaults)
        let id = try store.createTemplateForSettings(bundleID: "com.example.txn", appName: "Txn", name: "One")
        let before = store.appTemplates
        let pins = store.globallyPinnedSlots
        let active = store.activeTemplateIDs
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        XCTAssertThrowsError(try store.deleteTemplateForSettings(id))
        XCTAssertThrowsError(try store.setPinForSettings(true, button: .ok, slot: .single))
        XCTAssertThrowsError(try store.createTemplateForSettings(bundleID: "com.example.txn", appName: "Txn", name: "Two"))
        XCTAssertEqual(store.appTemplates, before)
        XCTAssertEqual(store.globallyPinnedSlots, pins)
        XCTAssertEqual(store.activeTemplateIDs, active)
    }
}
