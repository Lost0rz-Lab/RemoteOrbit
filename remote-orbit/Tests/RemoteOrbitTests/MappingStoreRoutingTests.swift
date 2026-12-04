import XCTest
@testable import RemoteOrbit

final class MappingStoreRoutingTests: XCTestCase {
    private let ownBundleIdentifier = "com.lost0rz.RemoteOrbit"

    func testManualConfigurationRoundTripPreservesMappingsWithoutExtraFiles() throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("RemoteOrbitMappingStoreTests-\(UUID().uuidString)", isDirectory: true)
        let configurationURL = directory.appendingPathComponent("mapping-v3.json")
        let exportURL = directory.appendingPathComponent("exported.json")
        let suiteName = "RemoteOrbitMappingStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? fileManager.removeItem(at: directory)
        }

        let store = MappingStore(
            configurationFileURL: configurationURL,
            userDefaults: defaults
        )
        store.setBinding(.preset(.copy), for: .ok)
        store.setGestureProfile(
            ButtonGestureProfile(
                isEnabled: true,
                doubleTap: .preset(.paste),
                longPress: .preset(.deleteBackward),
                longPressBehavior: .repeatWhileHeld
            ),
            for: .ok
        )
        store.setGlobalPinning(false, for: .home, slot: .single)
        store.scrollLinesPerStep = 12
        let templateID = store.addTemplate(
            appBundleIdentifier: "com.example.MappingStoreTests",
            appName: "Mapping Store Tests",
            templateName: "Imported"
        )
        store.setBinding(.preset(.paste), for: .home, templateID: templateID)

        try store.exportCurrentConfiguration(to: exportURL)
        let exportedData = try Data(contentsOf: exportURL)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: exportedData))

        store.setBinding(.preset(.deleteBackward), for: .ok)
        store.scrollLinesPerStep = 2
        try store.importConfiguration(from: exportURL)

        XCTAssertEqual(store.binding(for: .ok), .preset(.copy))
        XCTAssertEqual(store.gestureProfile(for: .ok).doubleTap, .preset(.paste))
        XCTAssertFalse(store.isGloballyPinned(.home, slot: .single))
        XCTAssertEqual(store.scrollLinesPerStep, 12)
        XCTAssertEqual(store.template(withID: templateID)?.bindings[.home], .preset(.paste))
        XCTAssertEqual(
            store.activeTemplate(for: "com.example.MappingStoreTests")?.id,
            templateID
        )

        let storedFiles = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).map(\.lastPathComponent).sorted()
        XCTAssertEqual(storedFiles, ["exported.json", "mapping-v3.json"])
    }

    func testExternalFocusWinsOverFrontmostBridge() {
        let resolved = MappingStore.resolvedApplicationBundleIdentifier(
            focused: "com.openai.codex",
            frontmost: ownBundleIdentifier,
            cachedExternal: "com.mitchellh.ghostty",
            ownBundleIdentifier: ownBundleIdentifier
        )

        XCTAssertEqual(resolved, "com.openai.codex")
    }

    func testCachedExternalAppSurvivesBridgeMenuActivation() {
        let resolved = MappingStore.resolvedApplicationBundleIdentifier(
            focused: ownBundleIdentifier,
            frontmost: ownBundleIdentifier,
            cachedExternal: "com.openai.codex",
            ownBundleIdentifier: ownBundleIdentifier
        )

        XCTAssertEqual(resolved, "com.openai.codex")
    }

    func testNoExternalTargetFallsBackToGlobalMapping() {
        let resolved = MappingStore.resolvedApplicationBundleIdentifier(
            focused: ownBundleIdentifier,
            frontmost: ownBundleIdentifier,
            cachedExternal: nil,
            ownBundleIdentifier: ownBundleIdentifier
        )

        XCTAssertNil(resolved)
    }

    func testFrontmostExternalAppIsUsedWhenFocusIsUnavailable() {
        let resolved = MappingStore.resolvedApplicationBundleIdentifier(
            focused: nil,
            frontmost: "com.mitchellh.ghostty",
            cachedExternal: "com.openai.codex",
            ownBundleIdentifier: ownBundleIdentifier
        )

        XCTAssertEqual(resolved, "com.mitchellh.ghostty")
    }

    func testFrontmostExternalAppWinsOverStaleAccessibilityFocus() {
        let resolved = MappingStore.resolvedApplicationBundleIdentifier(
            focused: MappingStore.floatTabsBundleIdentifier,
            frontmost: MappingStore.codexBundleIdentifier,
            cachedExternal: "com.mitchellh.ghostty",
            ownBundleIdentifier: ownBundleIdentifier
        )

        XCTAssertEqual(resolved, MappingStore.codexBundleIdentifier)
    }

    func testFloatTabsFrontmostWinsOverWebKitChildFocus() {
        let resolved = MappingStore.resolvedApplicationBundleIdentifier(
            focused: "com.apple.WebKit.WebContent",
            frontmost: MappingStore.floatTabsBundleIdentifier,
            cachedExternal: "com.openai.codex",
            ownBundleIdentifier: ownBundleIdentifier
        )

        XCTAssertEqual(resolved, MappingStore.floatTabsBundleIdentifier)
    }

    func testFloatTabsSummonOnlyTogglesWhenFloatTabsIsFrontmost() {
        XCTAssertTrue(
            FloatTabsCommandClient.shouldToggleVisibility(
                frontmostBundleIdentifier: FloatTabsCommandClient.bundleIdentifier
            )
        )
        XCTAssertFalse(
            FloatTabsCommandClient.shouldToggleVisibility(
                frontmostBundleIdentifier: "com.apple.WebKit.WebContent"
            )
        )
        XCTAssertFalse(
            FloatTabsCommandClient.shouldToggleVisibility(
                frontmostBundleIdentifier: "com.apple.Safari"
            )
        )
    }

    func testMissingActiveTemplateIsRepairedToFirstTemplateForThatApp() {
        let firstID = UUID()
        let secondID = UUID()
        let templates = [
            AppMappingTemplate(
                id: firstID,
                appBundleIdentifier: MappingStore.codexBundleIdentifier,
                appName: "Codex",
                templateName: "默认"
            ),
            AppMappingTemplate(
                id: secondID,
                appBundleIdentifier: MappingStore.codexBundleIdentifier,
                appName: "Codex",
                templateName: "编辑"
            )
        ]

        let repaired = MappingStore.repairedActiveTemplateIDs(
            ["com.example.deleted": UUID()],
            templates: templates
        )

        XCTAssertEqual(repaired[MappingStore.codexBundleIdentifier], firstID)
        XCTAssertNil(repaired["com.example.deleted"])
    }

    func testValidActiveTemplateIsPreservedDuringRepair() {
        let activeID = UUID()
        let templates = [
            AppMappingTemplate(
                id: activeID,
                appBundleIdentifier: MappingStore.floatTabsBundleIdentifier,
                appName: "FloatTabs",
                templateName: "浏览"
            )
        ]

        let repaired = MappingStore.repairedActiveTemplateIDs(
            [MappingStore.floatTabsBundleIdentifier: activeID],
            templates: templates
        )

        XCTAssertEqual(repaired[MappingStore.floatTabsBundleIdentifier], activeID)
    }

    func testGlobalGesturePinningOnlyOverridesTheSelectedBehavior() {
        let global = ButtonGestureProfile(
            isEnabled: true,
            doubleTap: .preset(.copy),
            longPress: .preset(.deleteBackward),
            longPressBehavior: .repeatWhileHeld
        )
        let template = ButtonGestureProfile(
            isEnabled: true,
            doubleTap: .preset(.paste),
            longPress: .preset(.reloadPage),
            longPressBehavior: .triggerOnce
        )

        let merged = MappingStore.mergedGestureProfile(
            global: global,
            template: template,
            button: .ok,
            globallyPinnedSlots: [
                GlobalMappingKey(button: .ok, slot: .longPress)
            ]
        )

        XCTAssertEqual(merged.doubleTap, .preset(.paste))
        XCTAssertEqual(merged.longPress, .preset(.deleteBackward))
        XCTAssertEqual(merged.longPressBehavior, .repeatWhileHeld)
    }

    func testResetAllClearsGlobalPinningAndRestoresDefaultVolume() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteOrbitResetAllTests-\(UUID().uuidString)", isDirectory: true)
        let configurationURL = directory.appendingPathComponent("mapping-v3.json")
        let suiteName = "RemoteOrbitResetAllTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }

        let store = MappingStore(configurationFileURL: configurationURL, userDefaults: defaults)
        XCTAssertFalse(store.isGloballyPinned(.home))
        store.setGlobalPinning(true, for: .home)
        XCTAssertTrue(store.isGloballyPinned(.home))

        store.resetAll()
        XCTAssertFalse(store.isGloballyPinned(.home))
        XCTAssertEqual(store.binding(for: .volumeUp), .preset(.volumeUp))
        XCTAssertEqual(store.binding(for: .volumeDown), .preset(.volumeDown))
    }

    func testApplyTemplatePresetUpdatesExistingNamedPresetAndPreservesCodexGestures() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteOrbitApplyPresetTests-\(UUID().uuidString)", isDirectory: true)
        let configurationURL = directory.appendingPathComponent("mapping-v3.json")
        let suiteName = "RemoteOrbitApplyPresetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }

        let store = MappingStore(configurationFileURL: configurationURL, userDefaults: defaults)
        let codexTemplate = try XCTUnwrap(
            store.templates(for: MappingStore.codexBundleIdentifier).first {
                $0.templateName == "Codex 默认"
            }
        )
        XCTAssertEqual(codexTemplate.gestureProfiles?[.ok]?.longPress, .preset(.paste))

        let importedID = try XCTUnwrap(
            store.importTemplatePreset(
                "t3code.default",
                for: "com.t3tools.t3code",
                appName: "T3 Code"
            )
        )
        store.setBinding(.preset(.disabled), for: .home, templateID: importedID)
        XCTAssertEqual(
            store.importTemplatePreset("t3code.default", for: "com.t3tools.t3code", appName: "T3 Code"),
            importedID
        )
        XCTAssertEqual(store.binding(for: .home, templateID: importedID), .preset(.disabled))

        let appliedID = try XCTUnwrap(
            store.applyTemplatePreset(
                "t3code.default",
                for: "com.t3tools.t3code",
                appName: "T3 Code"
            )
        )
        XCTAssertEqual(appliedID, importedID)
        XCTAssertEqual(store.binding(for: .home, templateID: appliedID), .preset(.t3NewChat))
        XCTAssertEqual(
            store.gestureProfile(for: .menu, templateID: appliedID).longPress,
            .preset(.t3ToggleSidebar)
        )
    }

    private func withEditStore(_ body: (MappingStore, URL, UserDefaults) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteOrbitEdit-\(UUID().uuidString)", isDirectory: true)
        let file = root.appendingPathComponent("mapping.json")
        let suite = "RemoteOrbitEdit.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try body(MappingStore(configurationFileURL: file, userDefaults: defaults), file, defaults)
    }

    func testScopedEditPersistsAndCancelDoesNotWrite() throws {
        try withEditStore { store, file, defaults in
            let original = try XCTUnwrap(store.buttonEditSnapshot(for: .ok, scope: .global))
            var draft = MappingButtonDraft(snapshot: original)
            draft.binding = .preset(.copy)
            draft.profile = ButtonGestureProfile(doubleTap: .preset(.paste), doubleTapEnabled: true)
            let before = try Data(contentsOf: file)
            XCTAssertEqual(store.binding(for: .ok), original.binding)
            XCTAssertEqual(try Data(contentsOf: file), before)
            try store.commitButtonEdit(draft)
            XCTAssertEqual(store.binding(for: .ok), .preset(.copy))
            let reloaded = MappingStore(configurationFileURL: file, userDefaults: defaults)
            XCTAssertEqual(reloaded.binding(for: .ok), .preset(.copy))
            XCTAssertEqual(reloaded.gestureProfile(for: .ok).doubleTap, .preset(.paste))
        }
    }

    func testScopedEditRejectsPinnedSlotAndStaleTarget() throws {
        try withEditStore { store, file, _ in
            let bundleID = "com.example.EditTarget"
            let id = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "A")
            let scope = MappingEditScope.app(bundleID: bundleID, templateID: id)
            store.setGlobalPinning(true, for: .ok, slot: .single)
            let original = try XCTUnwrap(store.buttonEditSnapshot(for: .ok, scope: scope))
            var draft = MappingButtonDraft(snapshot: original)
            draft.binding = .preset(.copy)
            let before = try Data(contentsOf: file)
            XCTAssertThrowsError(try store.commitButtonEdit(draft))
            XCTAssertEqual(try Data(contentsOf: file), before)
            let replacement = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "B")
            store.setActiveTemplate(replacement)
            XCTAssertNil(store.buttonEditSnapshot(for: .ok, scope: scope))
            XCTAssertThrowsError(try store.commitButtonEdit(draft))
        }
    }

    func testScopedEditFailedWriteDoesNotPublish() throws {
        try withEditStore { store, file, _ in
            let original = try XCTUnwrap(store.buttonEditSnapshot(for: .ok, scope: .global))
            var draft = MappingButtonDraft(snapshot: original)
            draft.binding = .preset(.copy)
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            XCTAssertThrowsError(try store.commitButtonEdit(draft))
            XCTAssertEqual(store.binding(for: .ok), original.binding)
            XCTAssertEqual(store.gestureProfile(for: .ok), original.profile)
        }
    }

    func testScopedEditCannotModifyMicrophone() throws {
        try withEditStore { store, _, _ in
            let original = try XCTUnwrap(store.buttonEditSnapshot(for: .microphone, scope: .global))
            var draft = MappingButtonDraft(snapshot: original)
            draft.binding = .preset(.copy)
            XCTAssertThrowsError(try store.commitButtonEdit(draft))
        }
    }

    func testScopedResetLeavesPinnedSingleAndUnrelatedSlotsUnchanged() throws {
        try withEditStore { store, _, _ in
            let bundleID = "com.example.Reset"
            let id = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "A")
            store.setBinding(.preset(.copy), for: .ok, templateID: id)
            store.setBinding(.preset(.paste), for: .home, templateID: id)
            store.setGlobalPinning(true, for: .ok, slot: .single)
            store.setGestureProfile(ButtonGestureProfile(doubleTap: .preset(.copy), doubleTapEnabled: true),
                                    for: .ok, templateID: id)
            let scope = MappingEditScope.app(bundleID: bundleID, templateID: id)
            let snapshot = try XCTUnwrap(store.buttonEditSnapshot(for: .ok, scope: scope))
            let reset = store.resetButtonDraft(MappingButtonDraft(snapshot: snapshot))
            try store.commitButtonEdit(reset)
            XCTAssertEqual(store.binding(for: .ok, templateID: id), .preset(.copy))
            XCTAssertEqual(store.binding(for: .home, templateID: id), .preset(.paste))
            XCTAssertEqual(store.gestureProfile(for: .ok, templateID: id), .disabled)
        }
    }

    func testSettingsResetInactiveTemplateDoesNotChangeGlobalOrActiveTemplate() throws {
        try withEditStore { store, _, _ in
            let bundleID = "com.example.SettingsReset"
            let active = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "Active")
            let inactive = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "Inactive")
            store.setActiveTemplate(active)
            store.setBinding(.preset(.paste), for: .ok)
            store.setBinding(.preset(.copy), for: .ok, templateID: inactive)
            store.setGestureProfile(ButtonGestureProfile(doubleTap: .preset(.paste), doubleTapEnabled: true),
                                    for: .ok, templateID: inactive)
            store.setGlobalPinning(true, for: .ok, slot: .single)
            let scope = MappingEditScope.app(bundleID: bundleID, templateID: inactive)
            XCTAssertNil(store.buttonEditSnapshot(for: .ok, scope: scope))
            try store.resetButtonMappingForSettings(.ok, scope: scope)
            XCTAssertEqual(store.activeTemplate(for: bundleID)?.id, active)
            XCTAssertEqual(store.binding(for: .ok), .preset(.paste))
            XCTAssertEqual(store.binding(for: .ok, templateID: inactive), .preset(.copy))
            XCTAssertEqual(store.gestureProfile(for: .ok, templateID: inactive), .disabled)
        }
    }

    func testScopedEditRejectsChangedOriginalButAllowsUnrelatedChanges() throws {
        try withEditStore { store, _, _ in
            let snapshot = try XCTUnwrap(store.buttonEditSnapshot(for: .ok, scope: .global))
            var draft = MappingButtonDraft(snapshot: snapshot)
            draft.binding = .preset(.copy)
            store.setBinding(.preset(.paste), for: .home)
            try store.commitButtonEdit(draft)
            XCTAssertEqual(store.binding(for: .home), .preset(.paste))
            let next = try XCTUnwrap(store.buttonEditSnapshot(for: .ok, scope: .global))
            var stale = MappingButtonDraft(snapshot: next)
            stale.binding = .preset(.paste)
            store.setBinding(.preset(.returnKey), for: .ok)
            XCTAssertThrowsError(try store.commitButtonEdit(stale))
            XCTAssertEqual(store.binding(for: .ok), .preset(.returnKey))
        }
    }

    func testSettingsEditingUnpinnedGestureDoesNotOverwriteHiddenTemplateGesture() throws {
        try withEditStore { store, file, defaults in
            let bundleID = "com.example.HiddenGesture"
            let id = store.addTemplate(appBundleIdentifier: bundleID, appName: "Target", templateName: "A")
            let original = ButtonGestureProfile(
                doubleTap: .preset(.copy), longPress: .preset(.deleteBackward),
                longPressBehavior: .repeatWhileHeld, doubleTapEnabled: true, longPressEnabled: true
            )
            store.setGestureProfile(original, for: .ok, templateID: id)
            store.setGestureProfile(ButtonGestureProfile(longPress: .preset(.paste),
                longPressBehavior: .triggerOnce, longPressEnabled: true), for: .ok)
            store.setGlobalPinning(true, for: .ok, slot: .longPress)

            var effective = store.gestureProfile(for: .ok, appBundleIdentifier: bundleID)
            XCTAssertEqual(effective.longPress, .preset(.paste))
            effective.doubleTap = .preset(.paste)
            store.setEditableGestureProfileForSettings(effective, for: .ok, templateID: id)
            XCTAssertEqual(store.gestureProfile(for: .ok, templateID: id).longPress, original.longPress)
            XCTAssertEqual(store.gestureProfile(for: .ok, templateID: id).longPressBehavior, original.longPressBehavior)
            store.setGlobalPinning(false, for: .ok, slot: .longPress)

            let reloaded = MappingStore(configurationFileURL: file, userDefaults: defaults)
            let restored = reloaded.gestureProfile(for: .ok, appBundleIdentifier: bundleID)
            XCTAssertEqual(restored.doubleTap, .preset(.paste))
            XCTAssertEqual(restored.longPress, original.longPress)
            XCTAssertEqual(restored.longPressBehavior, original.longPressBehavior)
            XCTAssertEqual(restored.longPressEnabled, original.longPressEnabled)
        }
    }

    func testFutureSchemaImportDoesNotChangeFileMemoryOrMirror() throws {
        try withEditStore { store, url, defaults in
            let original = try Data(contentsOf: url)
            let before = store.appTemplates
            let mirror = defaults.data(forKey: "RemoteOrbit.mappingConfiguration.v3")
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            object["schemaVersion"] = 999
            object["futureField"] = "preserve"
            let source = url.deletingLastPathComponent().appendingPathComponent("future.json")
            let future = try JSONSerialization.data(withJSONObject: object)
            try future.write(to: source)
            XCTAssertThrowsError(try store.importConfiguration(from: source))
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertEqual(try Data(contentsOf: source), future)
            XCTAssertEqual(store.appTemplates, before)
            XCTAssertEqual(defaults.data(forKey: "RemoteOrbit.mappingConfiguration.v3"), mirror)
        }
    }

    func testFutureAndCorruptCanonicalFileSurviveStartupAndLegacySave() throws {
        try withEditStore { _, url, defaults in
            let original = try Data(contentsOf: url)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
            object["schemaVersion"] = 999
            let future = try JSONSerialization.data(withJSONObject: object)
            let mirror = defaults.data(forKey: "RemoteOrbit.mappingConfiguration.v3")
            for invalid in [future, Data("not JSON".utf8)] {
                try invalid.write(to: url)
                let recovered = MappingStore(configurationFileURL: url, userDefaults: defaults)
                XCTAssertNotNil(recovered.configurationWarning)
                XCTAssertThrowsError(try recovered.setScrollForSettings(20))
                recovered.scrollLinesPerStep = 21
                XCTAssertEqual(try Data(contentsOf: url), invalid)
                XCTAssertEqual(defaults.data(forKey: "RemoteOrbit.mappingConfiguration.v3"), mirror)
            }
        }
    }

    func testExplicitRecoveryImportPreservesOriginalBytes() throws {
        try withEditStore { _, url, defaults in
            let good = try Data(contentsOf: url)
            let invalid = Data("unreadable configuration".utf8)
            let source = url.deletingLastPathComponent().appendingPathComponent("restore.json")
            try good.write(to: source)
            try invalid.write(to: url)
            let recovered = MappingStore(configurationFileURL: url, userDefaults: defaults)
            XCTAssertNotNil(recovered.configurationWarning)
            try recovered.importConfiguration(from: source)
            XCTAssertNil(recovered.configurationWarning)
            let backups = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(),
                includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("mapping-recovery-") }
            XCTAssertEqual(backups.count, 1)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), invalid)
        }
    }

    func testSettingsRejectDuplicateNamesWithoutChangingExistingTemplates() throws {
        try withEditStore { store, url, _ in
            _ = try store.createTemplateForSettings(bundleID: "com.example.duplicate", appName: "Example", name: "Primary")
            let before = store.appTemplates
            let bytes = try Data(contentsOf: url)
            XCTAssertThrowsError(try store.createTemplateForSettings(bundleID: "com.example.duplicate", appName: "Example", name: " primary "))
            XCTAssertEqual(store.appTemplates, before)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }
}
