import AppKit
import XCTest
@testable import RemoteOrbit

final class KeymapOverlayTests: XCTestCase {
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

    func testTVLongPressDefaultsToCurrentKeymapInspection() {
        let profile = AppTemplatePresetLibrary.defaultKeymapInspectionProfile

        XCTAssertTrue(profile.isEnabled)
        XCTAssertEqual(profile.longPress, .preset(.inspectCurrentKeymap))
        XCTAssertEqual(profile.longPressBehavior, .triggerOnce)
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
}
