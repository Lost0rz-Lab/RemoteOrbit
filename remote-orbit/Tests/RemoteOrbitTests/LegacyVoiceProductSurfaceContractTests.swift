import XCTest
@testable import RemoteOrbit

final class LegacyVoiceProductSurfaceContractTests: XCTestCase {
    func testSettingsSourceDoesNotOwnRetiredVoiceControls() throws {
        let settingsView = try source("Sources/RemoteOrbit/KeyMapping/KeymapOverlay.swift")
            + source("Sources/RemoteOrbit/KeyMapping/SettingsUnifiedView.swift")
            + source("Sources/RemoteOrbit/KeyMapping/SettingsRecorderViews.swift")
        let main = try source("Sources/RemoteOrbit/main.swift")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources/RemoteOrbit/KeyMapping/SettingsView.swift").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Sources/RemoteOrbit/KeyMapping/SettingsWindow.swift").path))
        XCTAssertTrue(settingsView.contains("语音快捷键 · 全局生效"))
        for retiredSurface in [
            "PersistentSessionTriggerKeyChangeHandler",
            "SecondaryVoiceTriggerKeyChangeHandler",
            "MicrophoneShortBindingChangeHandler",
            "VoiceSettingsRuntimeBridge",
            "MicrophoneShortInputMode",
            "microphoneSingleBehaviorCard",
            "microphoneSecondaryTriggerCard",
            "requestPersistentSessionTriggerKeyChange",
            "requestSecondaryVoiceTriggerKeyChange",
            "持续会话",
            "Receiver B"
        ] {
            XCTAssertFalse(
                settingsView.contains(retiredSurface),
                "SettingsView still owns retired surface: \(retiredSurface)"
            )
        }

        for retiredWiring in [
            "initialMomentaryVoiceTriggerKey",
            "initialPersistentSessionTriggerKey",
            "onVoiceTriggerChanged",
            "onPersistentSessionTriggerKeyChanged",
            "VoiceTriggerChangeHandler"
        ] {
            XCTAssertFalse(
                (main + settingsView).contains(retiredWiring),
                "Current settings still carry retired wiring: \(retiredWiring)"
            )
        }

        for retiredBridge in [
            "VoiceSettingsRuntimeBridge",
            "onPersistentSessionTriggerKeyChanged"
        ] {
            XCTAssertFalse(
                main.contains(retiredBridge),
                "main.swift still carries retired Settings-only bridge: \(retiredBridge)"
            )
        }
    }

    private func source(_ relativePath: String) throws -> String {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: packageRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
