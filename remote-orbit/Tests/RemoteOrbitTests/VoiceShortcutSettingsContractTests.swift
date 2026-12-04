import Foundation
import XCTest
@testable import RemoteOrbit

final class VoiceShortcutSettingsContractTests: XCTestCase {
    func testVoiceEditorHasCRUDRecordingAndNoTriggerModeSelector() throws {
        let source = try source("Sources/RemoteOrbit/KeyMapping/KeymapOverlay.swift")
        let editorStart = try XCTUnwrap(source.range(of: "private struct KeymapVoiceEditor"))
        let recorderStart = try XCTUnwrap(source.range(of: "private struct KeymapRuntimeStatusBar", range: editorStart.lowerBound..<source.endIndex))
        let editor = String(source[editorStart.lowerBound..<recorderStart.lowerBound])

        XCTAssertTrue(editor.contains("TextField(\"名称\""))
        XCTAssertTrue(editor.contains("录制快捷键"))
        XCTAssertTrue(editor.contains("saveEdit()"))
        XCTAssertTrue(editor.contains("VoiceShortcutStore.replacingEntry"))
        XCTAssertTrue(editor.contains("VoiceShortcutStore.deletingEntry"))
        XCTAssertTrue(editor.contains("makeInlineVoiceShortcutRecorder"))
        XCTAssertFalse(editor.contains("触发方式"))
        XCTAssertFalse(editor.contains("ShortcutTriggerMode"))
        let recorder = try settingsSource()
        XCTAssertTrue(recorder.contains("两个或更多不同类型的修饰键"))
        XCTAssertTrue(recorder.contains("Fn/Globe 尚未验证"))
    }

    func testSettingsAndMenuExposeLongOnlyContractAndSingleActiveSnapshot() throws {
        let settings = try source("Sources/RemoteOrbit/KeyMapping/KeymapOverlay.swift")
        XCTAssertTrue(settings.contains("长按约 300ms"))
        XCTAssertTrue(settings.contains("voice.snapshot.entries"))
        XCTAssertTrue(settings.contains("voice.snapshot.activeEntryID"))
        XCTAssertTrue(settings.contains("全局生效"))

        let main = try source("Sources/RemoteOrbit/main.swift")
        let menuStart = try XCTUnwrap(main.range(of: "private func rebuildVoiceInputProfileMenu()"))
        let menuEnd = try XCTUnwrap(main.range(of: "@objc private func selectVoiceInputProfile", range: menuStart.lowerBound..<main.endIndex))
        let menu = String(main[menuStart.lowerBound..<menuEnd.lowerBound])
        XCTAssertTrue(menu.contains("currentVoiceShortcutSnapshot.entries"))
        XCTAssertTrue(menu.contains("item.state = profile.id == currentVoiceInputProfile.id ? .on : .off"))
        XCTAssertTrue(menu.contains("管理语音快捷键"))
    }

    func testChordConfigurationDiagnosticsCoverBusyAndRollbackWithoutLabels() throws {
        let main = try source("Sources/RemoteOrbit/main.swift")
        for event in [
            "VOICE_SHORTCUT_CONFIG_BUSY",
            "VOICE_SHORTCUT_ROLLBACK_BEGIN",
            "VOICE_SHORTCUT_ROLLBACK_COMPLETE",
            "VOICE_SHORTCUT_ROLLBACK_FAILED",
        ] {
            XCTAssertTrue(main.contains(event), "missing configuration diagnostic \(event)")
        }

        let helperStart = try XCTUnwrap(main.range(of: "private func logVoiceShortcutConfiguration("))
        let helperEnd = try XCTUnwrap(main.range(of: "private func rollbackVoiceShortcutRuntime(", range: helperStart.lowerBound..<main.endIndex))
        let helper = String(main[helperStart.lowerBound..<helperEnd.lowerBound])
        XCTAssertTrue(helper.contains("entry?.diagnosticFields"))
        XCTAssertFalse(helper.contains("displayName"))
        XCTAssertFalse(helper.contains("transcription"))
        XCTAssertFalse(helper.contains("typed_text"))
    }

    func testVoiceRecorderStopsEventTapBeforePublishingCompletedBinding() throws {
        let source = try source("Sources/RemoteOrbit/KeyMapping/ShortcutCaptureMonitor.swift")
        let handlerStart = try XCTUnwrap(source.range(of: "func handle(type: CGEventType, event: CGEvent)"))
        let handlerEnd = try XCTUnwrap(source.range(of: "deinit {", range: handlerStart.lowerBound..<source.endIndex))
        let handler = String(source[handlerStart.lowerBound..<handlerEnd.lowerBound])
        let stopBeforePublish = try XCTUnwrap(handler.range(
            of: "self.stopInternal(notify: false)"
        ))
        let publishBinding = try XCTUnwrap(handler.range(of: "self.onVoiceRecord(voiceBinding)"))
        XCTAssertLessThan(
            stopBeforePublish.lowerBound,
            publishBinding.lowerBound,
            "the completed recorder tap must stop before the saved binding is published"
        )

        let stopStart = try XCTUnwrap(source.range(of: "private func stopInternal(notify: Bool)"))
        let stopEnd = try XCTUnwrap(source.range(of: "private func report(", range: stopStart.lowerBound..<source.endIndex))
        let stop = String(source[stopStart.lowerBound..<stopEnd.lowerBound])
        for requiredOperation in [
            "CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)",
            "CGEvent.tapEnable(tap: eventTap, enable: false)",
            "runLoopSource = nil",
            "eventTap = nil",
            "isRunning = false",
        ] {
            XCTAssertTrue(stop.contains(requiredOperation), "missing recorder teardown: \(requiredOperation)")
        }
    }

    private func settingsSource() throws -> String {
        try source("Sources/RemoteOrbit/KeyMapping/SettingsRecorderViews.swift")
    }

    private func source(_ relativePath: String) throws -> String {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: packageRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    func testVoiceUpdateAuthorityIsBoundBeforeEitherUIIsOpened() throws {
        let main = try source("Sources/RemoteOrbit/main.swift")
        let launch = try XCTUnwrap(main.range(of: "func applicationDidFinishLaunching("))
        let restore = try XCTUnwrap(main.range(of: "_ = restoreVoiceTriggerRuntime()", range: launch.upperBound..<main.endIndex))
        let bind = try XCTUnwrap(main.range(of: "bindVoiceShortcutPresentation()", range: launch.upperBound..<restore.lowerBound))
        XCTAssertLessThan(bind.lowerBound, restore.lowerBound)
        let console = try XCTUnwrap(main.range(of: "private func showKeymapConsole()"))
        let show = try XCTUnwrap(main.range(of: "keymapOverlayController.show", range: console.upperBound..<main.endIndex))
        XCTAssertTrue(main[console.upperBound..<show.lowerBound].contains("bindVoiceShortcutPresentation()"))
        let authority = try XCTUnwrap(main.range(of: "private func bindVoiceShortcutPresentation()"))
        let end = try XCTUnwrap(main.range(of: "// MARK: - Entry", range: authority.upperBound..<main.endIndex))
        let binding = main[authority.upperBound..<end.lowerBound]
        XCTAssertTrue(binding.contains("voiceShortcutPresentation.updateSnapshot"))
        XCTAssertTrue(binding.contains("self?.updateVoiceShortcutSnapshot"))
    }
}
