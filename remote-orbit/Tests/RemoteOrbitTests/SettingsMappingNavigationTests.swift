import Foundation
import XCTest
@testable import RemoteOrbit

final class SettingsMappingNavigationTests: XCTestCase {
    private func withStore(_ body: (MappingStore, ApplicationRouteSnapshot) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RemoteOrbitSettings-\(UUID().uuidString)")
        let suite = "RemoteOrbitSettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = MappingStore(configurationFileURL: root.appendingPathComponent("mapping.json"), userDefaults: defaults)
        let route = ApplicationRouteSnapshot(bundleIdentifier: "com.example.target", source: "frontmost",
            focusedBundleIdentifier: nil, frontmostBundleIdentifier: "com.example.target", cachedBundleIdentifier: nil)
        try body(store, route)
    }

    func testEntryUsesForegroundActiveMappingOrGlobalFallback() throws {
        try withStore { store, route in
            XCTAssertEqual(KeymapOverlaySession(store: store, route: route).scope, .global)
            let id = try store.createTemplateForSettings(bundleID: "com.example.target", appName: "Target", name: "One")
            let session = KeymapOverlaySession(store: store, route: route)
            XCTAssertEqual(session.scope, .app(bundleID: "com.example.target", templateID: id))
            XCTAssertNil(session.selection)
        }
    }

    func testSettingsRoundTripPreservesCapturedRouteAndClearsSelection() throws {
        try withStore { store, route in
            let id = try store.createTemplateForSettings(bundleID: "com.example.target", appName: "Target", name: "One")
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.select(.back))
            session.request(.settings)
            XCTAssertTrue(session.settingsVisible)
            XCTAssertNil(session.selection)
            session.request(.overview)
            XCTAssertFalse(session.settingsVisible)
            XCTAssertEqual(session.scope, .app(bundleID: "com.example.target", templateID: id))
            XCTAssertEqual(session.route, route)
        }
    }

    func testSettingsRoundTripDoesNotChangeTemplateRuntimeState() throws {
        try withStore { store, route in
            _ = try store.createTemplateForSettings(bundleID: "com.example.target", appName: "Target", name: "One")
            let templates = store.appTemplates
            let active = store.activeTemplateIDs
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.settings)
            session.request(.select(.microphone))
            session.request(.overview)
            XCTAssertEqual(store.appTemplates, templates)
            XCTAssertEqual(store.activeTemplateIDs, active)
        }
    }

    func testGeneralVoiceAndStatusRoutesShareOneSession() throws {
        try withStore { store, route in
            let session = KeymapOverlaySession(store: store, route: route)
            session.request(.settingsAt("installation"))
            XCTAssertTrue(session.settingsVisible)
            XCTAssertEqual(session.settingsTarget, "installation")
            session.request(.select(.microphone))
            XCTAssertFalse(session.settingsVisible)
            XCTAssertEqual(session.selection, .microphone)
            session.request(.settings)
            XCTAssertTrue(session.settingsVisible)
            XCTAssertNil(session.selection)
            XCTAssertNil(session.settingsTarget)
        }
    }

    func testInstalledApplicationsFilterExcludesBackgroundUninstallersAndRemoteOrbit() throws {
        let fm = FileManager.default
        let tempAppsDir = fm.temporaryDirectory
            .appendingPathComponent("RemoteOrbitApps-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempAppsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempAppsDir) }

        func writeApp(
            folderName: String,
            bundleID: String,
            displayName: String,
            backgroundOnly: Bool = false
        ) throws {
            let contents = tempAppsDir
                .appendingPathComponent(folderName, isDirectory: true)
                .appendingPathComponent("Contents", isDirectory: true)
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            var plist: [String: Any] = [
                "CFBundleIdentifier": bundleID,
                "CFBundleName": displayName,
            ]
            if backgroundOnly {
                plist["LSBackgroundOnly"] = true
            }
            let data = try PropertyListSerialization.data(
                fromPropertyList: plist,
                format: .xml,
                options: 0
            )
            try data.write(to: contents.appendingPathComponent("Info.plist"))
        }

        try writeApp(folderName: "Ghostty.app", bundleID: "com.mitchellh.ghostty", displayName: "Ghostty")
        try writeApp(folderName: "ChatGPT.app", bundleID: "com.openai.codex", displayName: "ChatGPT")
        try writeApp(folderName: "BackgroundHelper.app", bundleID: "com.example.bg", displayName: "BG", backgroundOnly: true)
        try writeApp(folderName: "App Uninstaller.app", bundleID: "com.example.uninstaller", displayName: "Uninstaller")
        try writeApp(folderName: "RemoteOrbit.app", bundleID: "com.lost0rz.RemoteOrbit", displayName: "RemoteOrbit")
        try writeApp(folderName: "RemoteOrbit Test.app", bundleID: "com.lost0rz.RemoteOrbit.test", displayName: "RemoteOrbit Test")

        let choices = SettingsApplicationCatalog.installedApplicationsChoices(applicationsDirectoryURL: tempAppsDir)
        XCTAssertEqual(choices.map(\.bundleIdentifier), ["com.openai.codex", "com.mitchellh.ghostty"])
        XCTAssertEqual(choices.map(\.displayName), ["Codex", "Ghostty"])
    }

    func testOrderedActionCategoriesKeepAppExclusiveShortcutsFirstAndIsolated() {
        let globalCategories = MappingEditPolicy.actionCategories(for: nil)
        XCTAssertEqual(
            globalCategories,
            [.navigation, .editing, .selection, .media, .system, .applications]
        )

        let codexCategories = MappingEditPolicy.actionCategories(for: "com.openai.codex")
        XCTAssertEqual(
            Array(codexCategories.prefix(4)),
            [.chatGPTGeneral, .chatGPTChats, .chatGPTInputModes, .chatGPTWorkspaceBrowser]
        )
        XCTAssertFalse(codexCategories.contains(.ghostty))
        XCTAssertFalse(codexCategories.contains(.browser))
        XCTAssertFalse(codexCategories.contains(.applications))

        let ghosttyCategories = MappingEditPolicy.actionCategories(for: "com.mitchellh.ghostty")
        XCTAssertEqual(ghosttyCategories.first, .ghostty)
        XCTAssertFalse(ghosttyCategories.contains(.chatGPTGeneral))
        XCTAssertFalse(ghosttyCategories.contains(.obsidian))

        let chromeCategories = MappingEditPolicy.actionCategories(for: "com.google.Chrome")
        XCTAssertEqual(chromeCategories.first, .browser)
        XCTAssertFalse(chromeCategories.contains(.iina))

        let t3Categories = MappingEditPolicy.actionCategories(for: "com.t3tools.t3code")
        XCTAssertEqual(t3Categories.first, .t3Code)
        XCTAssertFalse(t3Categories.contains(.codeWorkspace))
        XCTAssertFalse(t3Categories.contains(.gemini))

        let antigravityCategories = MappingEditPolicy.actionCategories(for: "com.google.antigravity")
        XCTAssertEqual(antigravityCategories.first, .codeWorkspace)
        XCTAssertFalse(antigravityCategories.contains(.t3Code))

        let geminiCategories = MappingEditPolicy.actionCategories(for: "com.google.GeminiMacOS")
        XCTAssertEqual(geminiCategories.first, .gemini)
        XCTAssertFalse(geminiCategories.contains(.t3Code))
        XCTAssertFalse(geminiCategories.contains(.chatGPTChats))
    }

    func testProductionSettingsMenuRoutesUseUnifiedPanel() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let main = try String(contentsOf: root.appendingPathComponent("Sources/RemoteOrbit/main.swift"), encoding: .utf8)
        XCTAssertTrue(main.contains("keymapOverlayController.showSettings()"))
        XCTAssertTrue(main.contains("keymapOverlayController.showVoiceSettings()"))
        XCTAssertTrue(main.contains("onActionHUDChanged"))
        XCTAssertFalse(main.contains("SettingsWindow.open("))
        let view = try String(contentsOf: root.appendingPathComponent("Sources/RemoteOrbit/KeyMapping/SettingsUnifiedView.swift"), encoding: .utf8)
        for feature in ["LaunchAtLogin.setEnabled", "AppStorage.actionHUDEnabled", "session.onActionHUDChanged",
                        "session.presentFilePanel",
                        "Log.setEnabled", "AppStorage.recordingEnabled",
                        "SystemAudioDeviceManager.selectInput", "SystemAudioDeviceManager.selectOutput",
                        "DiagnosticExporter().export", "InstallationRepair.reinstallBundledAudioDriver",
                        "InstallationRepair.reinstallBundledVirtualHIDStack", "updateBundledHIDHelperDaemon",
                        "store.importConfiguration", "store.exportCurrentConfiguration",
                        "store.activateTemplateForSettings", "store.applyPresetForSettings", "store.deleteTemplateForSettings",
                        "store.resetTemplateForSettings", "store.resetGlobalForSettings"] {
            XCTAssertTrue(view.contains(feature), "Missing unified settings route: \(feature)")
        }
    }

    func testUnifiedSettingsModalAndLoadingInvariants() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(
            contentsOf: root.appendingPathComponent("Sources/RemoteOrbit/KeyMapping/SettingsUnifiedView.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(view.contains("@State private var isFilePanelActive = false"))
        XCTAssertTrue(view.contains("session.settingsModalActive = alertActive || panelActive"))
        XCTAssertTrue(view.contains("importMappingConfiguration(preArmedFilePanel: true)"))
        XCTAssertTrue(view.contains("@State private var installationSnapshot: InstallationStatusSnapshot? = nil"))
        XCTAssertTrue(view.contains("\"检测中…\""))
        XCTAssertFalse(view.contains("InstallationStatusSnapshot.loading"))
        XCTAssertFalse(view.contains("static let loading = InstallationStatusSnapshot("))
    }
}
