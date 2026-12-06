// Shared settings services are reused; this view is presented inside the mapping panel.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A single vertically ordered content root for the settings scroll view.
struct UnifiedSettingsContent<Leading: View, Trailing: View, Compact: View, About: View>: View {
    let width: CGFloat
    let leading: Leading
    let trailing: Trailing
    let compact: Compact
    let about: About

    init(width: CGFloat, @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing,
         @ViewBuilder compact: () -> Compact, @ViewBuilder about: () -> About) {
        self.width = width
        self.leading = leading()
        self.trailing = trailing()
        self.compact = compact()
        self.about = about()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if width >= 820 {
                HStack(alignment: .top, spacing: 18) {
                    leading.frame(maxWidth: .infinity)
                    trailing.frame(maxWidth: .infinity)
                }
            } else {
                compact.frame(maxWidth: .infinity)
            }
            about.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct UnifiedSettingsView: View {
    @ObservedObject var store: MappingStore
    @ObservedObject var session: KeymapOverlaySession
    @State private var launchAtLoginEnabled = LaunchAtLogin.isEnabled
    @State private var launchAtLoginError: String?
    @State private var actionHUDEnabled = AppStorage.actionHUDEnabled
    @State private var loggingEnabled = Log.isEnabled
    @State private var recordingEnabled = AppStorage.recordingEnabled
    @State private var isRepairingInstallation = false
    @State private var isInstallingVirtualHID = false
    @State private var installationMessage: String?
    @State private var logsSizeText = "计算中…"
    @State private var recordingsSizeText = "计算中…"
    @State private var installationSnapshot: InstallationStatusSnapshot? = nil
    @State private var diagnosticsRefreshGeneration = 0
    @State private var audioRefreshGeneration = 0
    @State private var appsRefreshGeneration = 0
    @State private var configurationMessage: String?
    @State private var isExportingDiagnostics = false
    @State private var diagnosticExportMessage: String?
    @State private var exportedArchiveURL: URL?
    @State private var inputDevices: [SystemAudioDevice] = []
    @State private var outputDevices: [SystemAudioDevice] = []
    @State private var inputSelection = ""
    @State private var outputSelection = ""
    @State private var audioMessage: String?
    @State private var confirmation: Confirmation?
    @State private var isFilePanelActive = false
    @State private var applicationChoices: [AppTemplateChoice] = []
    @State private var applicationSearch = ""
    @State private var selectedAppID = ""
    @State private var newTemplateName = ""
    @State private var pendingTemplateID: UUID?
    @State private var pendingPresetID: String?
    @State private var templateMessage: String?
    @State private var settingsWriteError: String?
    @State private var storageMessage: String?
    @State private var storageClearFailed = false

    private enum Confirmation: String, Identifiable {
        case clearLogs, clearRecordings, importConfiguration, resetGlobal, resetTemplate, deleteTemplate, applyPreset
        var id: String { rawValue }
        var title: String {
            switch self {
            case .clearLogs: return "清空运行日志？"
            case .clearRecordings: return "清空调试录音？"
            case .importConfiguration: return "导入并替换当前映射配置？"
            case .resetGlobal: return "重置全部通用映射及全局锁定？"
            case .resetTemplate: return "恢复此模板的默认映射？"
            case .deleteTemplate: return "删除此应用模板？"
            case .applyPreset: return "套用预设并替换同名模板的映射？"
            }
        }
    }

    private var operationActive: Bool { session.settingsOperationActive }

    private func syncSettingsModalActive(
        hasAlert: Bool? = nil,
        filePanelActive: Bool? = nil
    ) {
        let alertActive = hasAlert ?? (confirmation != nil)
        let panelActive = filePanelActive ?? isFilePanelActive
        session.settingsModalActive = alertActive || panelActive
    }

    private func beginOperation() -> Bool {
        guard !session.settingsOperationActive, !session.settingsModalActive else { return false }
        session.settingsOperationActive = true
        return true
    }

    private func endOperation() {
        session.settingsOperationActive = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("统一设置", systemImage: "gearshape.fill")
                    .font(.system(size: 26, weight: .semibold))
                Spacer()
                Button { session.request(.overview) } label: {
                    Label("返回映射", systemImage: "xmark")
                }
                .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                .disabled(operationActive || session.settingsModalActive)
            }
            if let settingsWriteError {
                Label(settingsWriteError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.system(size: 14))
            }
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                ScrollView {
                    UnifiedSettingsContent(width: geometry.size.width) {
                        VStack(spacing: 16) { preferencesCard; audioCard.id("devices"); templatesCard; mappingConfigurationCard }
                    } trailing: {
                        VStack(spacing: 16) { installationCard.id("installation"); logsAndDiagnosticsSection }
                    } compact: {
                        VStack(spacing: 16) {
                            preferencesCard; audioCard.id("devices"); templatesCard; installationCard.id("installation"); logsAndDiagnosticsSection; mappingConfigurationCard
                        }
                    } about: {
                        aboutCard
                    }
                }
                .disabled(operationActive)
                .onAppear {
                    if let target = session.settingsTarget {
                        DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top) }
                    }
                }
                .onChange(of: session.settingsTarget) { target in
                    if let target { proxy.scrollTo(target, anchor: .top) }
                }
                }
            }
        }
        .padding(22)
        .foregroundStyle(KeymapConsolePalette.primary)
        .background {
            RoundedRectangle(cornerRadius: 22).fill(.regularMaterial)
                .overlay(KeymapConsolePalette.background.opacity(0.60), in: RoundedRectangle(cornerRadius: 22))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.32), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.5), radius: 20)
        .onAppear {
            refreshLiveState()
            refreshAudio()
            refreshInstalledApplications()
            selectedAppID = session.scope.bundleID ?? session.route.bundleIdentifier ?? ""
        }
        .onChange(of: confirmation != nil) { hasAlert in
            syncSettingsModalActive(hasAlert: hasAlert)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !operationActive { refreshLiveState(); refreshAudio() }
        }
        .alert(item: $confirmation) { action in
            Alert(title: Text(action.title), message: Text("此操作将改变本机数据。"),
                  primaryButton: .destructive(Text("确认")) {
                      if action == .importConfiguration {
                          guard !operationActive, !isFilePanelActive else {
                              syncSettingsModalActive(hasAlert: false)
                              return
                          }
                          isFilePanelActive = true
                          syncSettingsModalActive(hasAlert: false, filePanelActive: true)
                          DispatchQueue.main.async {
                              importMappingConfiguration(preArmedFilePanel: true)
                          }
                      } else {
                          syncSettingsModalActive(hasAlert: false)
                          switch action {
                          case .clearLogs: reportStorageClear(AppStorage.clearAllLogs())
                          case .clearRecordings: reportStorageClear(AppStorage.clearFiles(in: AppStorage.recordingsDirectory))
                          case .importConfiguration: break
                          case .resetGlobal:
                              mutateMappings { try store.resetGlobalForSettings() }
                          case .resetTemplate:
                              if let id = pendingTemplateID { mutateMappings { try store.resetTemplateForSettings(id) } }
                          case .deleteTemplate:
                              if let id = pendingTemplateID { mutateMappings { try store.deleteTemplateForSettings(id) } }
                          case .applyPreset:
                              if let id = pendingPresetID, let app = selectedApplication {
                                  mutateMappings { _ = try store.applyPresetForSettings(id, bundleID: app.bundleIdentifier, appName: app.displayName) }
                              }
                          }
                      }
                  }, secondaryButton: .cancel { syncSettingsModalActive(hasAlert: false) })
        }
    }

    private func reportStorageClear(_ failures: [String]) {
        storageClearFailed = !failures.isEmpty
        storageMessage = failures.isEmpty
            ? "清理完成；正在运行的日志可能重新生成。"
            : "部分清理失败：" + failures.joined(separator: "；")
        refreshDiagnosticsAndStorage()
    }

    private func mutateMappings(_ operation: () throws -> Void) {
        do {
            try operation()
            session.refreshMappingScope()
            settingsWriteError = nil
        } catch {
            settingsWriteError = "保存失败：\(error.localizedDescription)"
        }
    }

    private func refreshInstalledApplications() {
        let generation = appsRefreshGeneration + 1
        appsRefreshGeneration = generation
        DispatchQueue.global(qos: .utility).async {
            let directories = [
                URL(fileURLWithPath: "/Applications"),
                URL(fileURLWithPath: "/System/Applications"),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
            ]
            let choices = Array(Dictionary(directories.flatMap {
                SettingsApplicationCatalog.installedApplicationsChoices(applicationsDirectoryURL: $0)
            }.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first }).values)
            DispatchQueue.main.async {
                guard appsRefreshGeneration == generation else { return }
                applicationChoices = choices
            }
        }
    }

    private func refreshAudio() {
        let generation = audioRefreshGeneration + 1
        audioRefreshGeneration = generation
        DispatchQueue.global(qos: .utility).async {
            let inputs = SystemAudioDeviceManager.inputDevices()
            let outputs = SystemAudioDeviceManager.outputDevices()
            let selectedInput = SystemAudioDeviceManager.defaultInputDevice?.stableIdentifier ?? ""
            let selectedOutput = SystemAudioDeviceManager.defaultOutputDevice?.stableIdentifier ?? ""
            DispatchQueue.main.async {
                guard audioRefreshGeneration == generation else { return }
                inputDevices = inputs
                outputDevices = outputs
                inputSelection = selectedInput
                outputSelection = selectedOutput
            }
        }
    }

    private func refreshDiagnosticsAndStorage() {
        let generation = diagnosticsRefreshGeneration + 1
        diagnosticsRefreshGeneration = generation
        DispatchQueue.global(qos: .utility).async {
            let logsSize = AppStorage.formattedSize(AppStorage.logsTotalByteSizeWithoutFlush())
            let recordingsSize = AppStorage.formattedSize(AppStorage.byteSize(of: AppStorage.recordingsDirectory))
            let snapshot = InstallationStatusSnapshot.capture()
            DispatchQueue.main.async {
                guard diagnosticsRefreshGeneration == generation else { return }
                logsSizeText = logsSize
                recordingsSizeText = recordingsSize
                installationSnapshot = snapshot
            }
        }
    }

    private var audioCard: some View {
        workspaceCard(title: "输入与输出设备", symbolName: "speaker.wave.2") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("输入设备", selection: Binding(get: { inputSelection }, set: { id in
                    let ok = SystemAudioDeviceManager.selectInput(identifier: id)
                    if ok { inputSelection = id }
                    session.onAudioChanged()
                    refreshAudio()
                    audioMessage = ok ? "输入设备已切换" : "输入设备切换失败"
                })) {
                    if !inputDevices.contains(where: { $0.stableIdentifier == inputSelection }) {
                        Text("未检测到当前设备").tag(inputSelection)
                    }
                    ForEach(inputDevices) { Text(SystemAudioDeviceManager.displayName(for: $0)).tag($0.stableIdentifier) }
                }
                Picker("输出设备", selection: Binding(get: { outputSelection }, set: { id in
                    let ok = SystemAudioDeviceManager.selectOutput(identifier: id)
                    if ok { outputSelection = id }
                    session.onAudioChanged()
                    refreshAudio()
                    audioMessage = ok ? "输出设备已切换" : "输出设备切换失败"
                })) {
                    if !outputDevices.contains(where: { $0.stableIdentifier == outputSelection }) {
                        Text("未检测到当前设备").tag(outputSelection)
                    }
                    ForEach(outputDevices) { Text(SystemAudioDeviceManager.displayName(for: $0)).tag($0.stableIdentifier) }
                }
                Button { session.onAudioChanged(); refreshAudio() } label: {
                    Label("刷新设备", systemImage: "arrow.clockwise")
                }
                if let audioMessage { Text(audioMessage).font(.system(size: 14)) }
            }
        }
    }

    private var applications: [AppTemplateChoice] {
        var byID = Dictionary(applicationChoices.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        for template in store.appTemplates {
            byID[template.appBundleIdentifier] = AppTemplateChoice(bundleIdentifier: template.appBundleIdentifier,
                                                                  displayName: template.appName)
        }
        if let id = session.route.bundleIdentifier, byID[id] == nil {
            byID[id] = AppTemplateChoice(bundleIdentifier: id, displayName: KeymapPresentation.displayName(for: id))
        }
        return byID.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private var selectedApplication: AppTemplateChoice? {
        applications.first { $0.bundleIdentifier == selectedAppID }
    }

    private var templatesCard: some View {
        workspaceCard(title: "应用与模板", symbolName: "square.stack.3d.up") {
            VStack(alignment: .leading, spacing: 12) {
                Text("管理任意应用的模板；选择 Active 决定实际生效的映射。")
                    .font(.system(size: 14)).foregroundStyle(KeymapConsolePalette.secondary)
                TextField("搜索已安装或已配置的应用", text: $applicationSearch)
                    .textFieldStyle(.roundedBorder)
                    .onTapGesture { session.requestInputFocus() }
                let choices = applications.filter {
                    applicationSearch.isEmpty || $0.displayName.localizedCaseInsensitiveContains(applicationSearch)
                    || $0.bundleIdentifier.localizedCaseInsensitiveContains(applicationSearch) || $0.bundleIdentifier == selectedAppID
                }
                Picker("应用", selection: $selectedAppID) {
                    if !choices.contains(where: { $0.bundleIdentifier == selectedAppID }) {
                        Text("选择应用").tag(selectedAppID)
                    }
                    ForEach(choices, id: \.bundleIdentifier) { app in
                        Text(app.displayName).tag(app.bundleIdentifier)
                    }
                }
                if let app = selectedApplication {
                    ForEach(store.templates(for: app.bundleIdentifier)) { template in
                        templateRow(template)
                    }
                    TextField("新模板名称", text: $newTemplateName)
                        .textFieldStyle(.roundedBorder)
                        .onTapGesture { session.requestInputFocus() }
                    Button {
                        mutateMappings {
                            _ = try store.createTemplateForSettings(bundleID: app.bundleIdentifier,
                                                                   appName: app.displayName, name: newTemplateName)
                            newTemplateName = ""
                            templateMessage = "已创建模板"
                        }
                    } label: { Label("新建模板", systemImage: "plus.app") }
                    .disabled(store.configurationWarning != nil)
                    ForEach(store.templatePresets(for: app.bundleIdentifier), id: \.id) { preset in
                        Button {
                            pendingPresetID = preset.id
                            confirmation = .applyPreset
                        } label: { Label("套用 " + preset.templateName, systemImage: "square.and.arrow.down") }
                        .disabled(store.configurationWarning != nil)
                    }
                }
                Divider()
                Button { confirmation = .resetGlobal } label: {
                    Label("重置通用映射", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                .disabled(store.configurationWarning != nil)
                if let templateMessage { Text(templateMessage).font(.system(size: 14)) }
            }
        }
    }

    private func templateRow(_ template: AppMappingTemplate) -> some View {
        let active = store.activeTemplate(for: template.appBundleIdentifier)?.id == template.id
        return VStack(alignment: .leading, spacing: 8) {
            Label(template.templateName, systemImage: active ? "checkmark.circle.fill" : "square.stack")
                .font(.system(size: 17, weight: .medium))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { templateActions(template, active: active) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { templateActions(template, active: active) }
            }
        }
        .padding(10)
        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
        .disabled(store.configurationWarning != nil)
    }

    @ViewBuilder
    private func templateActions(_ template: AppMappingTemplate, active: Bool) -> some View {
        if active {
            Button { session.editActiveTemplate(template.id) } label: { Label("编辑映射", systemImage: "pencil") }
        } else {
            Button {
                mutateMappings { try store.activateTemplateForSettings(template.id) }
            } label: { Label("设为 Active", systemImage: "checkmark") }
        }
        Button {
            pendingTemplateID = template.id
            confirmation = .resetTemplate
        } label: { Label("恢复", systemImage: "arrow.counterclockwise") }
        .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
        Button {
            pendingTemplateID = template.id
            confirmation = .deleteTemplate
        } label: { Label("删除", systemImage: "trash") }
        .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
    }

    private var aboutCard: some View {
        workspaceCard(title: "关于与本地数据", symbolName: "info.circle") {
            Text(ProductIdentity.name + " · " + ProductIdentity.versionLabel)
                .font(.system(size: 18, weight: .semibold))
            if let sourceHead = Bundle.main.object(forInfoDictionaryKey: "RemoteOrbitDiagnosticSourceHead") as? String,
               !sourceHead.isEmpty {
                Text("Git SHA: " + sourceHead)
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Bundle ID: " + ProductIdentity.bundleIdentifier)
            Text("音频设备：RemoteOrbit Mic 2ch")
            Text("配置、语音快捷键、日志和调试录音保存在本机。")
            Text(AppStorage.configurationDirectory.path)
                .font(.system(size: 14)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func refreshLiveState() {
        launchAtLoginEnabled = LaunchAtLogin.isEnabled
        actionHUDEnabled = AppStorage.actionHUDEnabled
        loggingEnabled = Log.isEnabled
        recordingEnabled = AppStorage.recordingEnabled
        refreshDiagnosticsAndStorage()
    }
    private var preferencesCard: some View {
        workspaceCard(title: "通用偏好", symbolName: "gearshape") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("登录时自动启动", isOn: Binding(
                        get: { launchAtLoginEnabled },
                        set: { value in
                            do {
                                try LaunchAtLogin.setEnabled(value)
                                launchAtLoginEnabled = LaunchAtLogin.isEnabled
                                launchAtLoginError = nil
                            } catch {
                                launchAtLoginEnabled = LaunchAtLogin.isEnabled
                                launchAtLoginError = error.localizedDescription
                                print("[SETTINGS] 登录启动设置失败: \(error.localizedDescription)")
                            }
                        }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Toggle("显示按键提示", isOn: Binding(
                        get: { actionHUDEnabled },
                        set: { value in
                            AppStorage.actionHUDEnabled = value
                            actionHUDEnabled = AppStorage.actionHUDEnabled
                            session.onActionHUDChanged(actionHUDEnabled)
                        }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Toggle("记录运行日志", isOn: Binding(
                        get: { loggingEnabled },
                        set: { value in
                            Log.setEnabled(value)
                            loggingEnabled = Log.isEnabled
                            if loggingEnabled {
                                print("[APP] 日志已由用户开启")
                            }
                            refreshDiagnosticsAndStorage()
                        }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Toggle("保存调试录音", isOn: Binding(
                        get: { recordingEnabled },
                        set: { value in
                            AppStorage.recordingEnabled = value
                            recordingEnabled = AppStorage.recordingEnabled
                            session.onRecordingChanged(recordingEnabled)
                            refreshDiagnosticsAndStorage()
                        }
                    ))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.checkbox)

                if LaunchAtLogin.needsPathUpdate {
                    Label(
                        "当前登录启动项指向的旧路径与本次运行位置不同，建议取消勾选后重新开启以更新启动路径。",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.system(size: 14))
                    .foregroundStyle(.orange)
                }

                if let launchAtLoginError {
                    Label(launchAtLoginError, systemImage: "xmark.octagon.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.red)
                }

                if DiagnosticsRuntimeGate.shared.isEnvironmentOverrideEnabled {
                    Label(
                        "当前检测到环境变量 REMOTE_ORBIT_DIAGNOSTICS=1，结构化诊断收集正由环境变量强制开启。",
                        systemImage: "info.circle.fill"
                    )
                    .font(.system(size: 14))
                    .foregroundStyle(.orange)
                }

                Text("关闭“显示按键提示”后，按下遥控器任意按键（含语音键）都不会弹出悬浮提示。")
                    .font(.system(size: 14))
                    .foregroundStyle(KeymapConsolePalette.secondary)

                Text("调试录音会保存遥控器语音的 WAV 与原始数据。")
                    .font(.system(size: 14))
                    .foregroundStyle(KeymapConsolePalette.secondary)

                Divider()
                scrollSpeedControl
            }
        }
    }

    private var logsAndDiagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                diagnosticCard(
                    title: "运行日志与诊断记录",
                    detail: logsSizeText,
                    symbolName: "doc.text.magnifyingglass",
                    openAction: {
                        AppStorage.ensureDirectory(AppStorage.logsDirectory)
                        NSWorkspace.shared.open(AppStorage.logsDirectory)
                    },
                    clearAction: {
                        confirmation = .clearLogs
                    }
                )
                diagnosticCard(
                    title: "调试录音",
                    detail: recordingsSizeText,
                    symbolName: "waveform",
                    openAction: {
                        AppStorage.ensureDirectory(AppStorage.recordingsDirectory)
                        NSWorkspace.shared.open(AppStorage.recordingsDirectory)
                    },
                    clearAction: {
                        confirmation = .clearRecordings
                    }
                )
            }
            if let storageMessage {
                Label(storageMessage, systemImage: storageClearFailed ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(storageClearFailed ? Color.orange : KeymapConsolePalette.green)
            }

            workspaceCard(title: "诊断包导出", symbolName: "shippingbox.and.arrow.backward") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("打包当前运行健康快照、结构化 JSONL 诊断日志与文本日志（含校验和），用于问题排查。")
                        .font(.system(size: 14))
                        .foregroundStyle(KeymapConsolePalette.secondary)

                    HStack(spacing: 10) {
                        Button {
                            exportDiagnosticBundle()
                        } label: {
                            if isExportingDiagnostics {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.regular)
                                    Text("正在导出…")
                                }
                            } else {
                                Label("导出诊断包…", systemImage: "square.and.arrow.up")
                            }
                        }
                        .buttonStyle(KeymapConsoleButtonStyle())
                        .disabled(isExportingDiagnostics)

                        if let exportedArchiveURL {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([exportedArchiveURL])
                            } label: { Label("在访达中显示", systemImage: "folder") }
                            .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                        }
                    }

                    if let diagnosticExportMessage {
                        Text(diagnosticExportMessage)
                            .font(.system(size: 14))
                            .foregroundStyle(
                                diagnosticExportMessage.contains("失败") ? .red : .green
                            )
                    }
                }
            }
        }
    }

    private func exportDiagnosticBundle() {
        guard !operationActive, !session.settingsModalActive, !isFilePanelActive else { return }
        let panel = NSOpenPanel()
        panel.title = "选择诊断包导出目录"
        panel.prompt = "导出到此目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        isFilePanelActive = true
        syncSettingsModalActive(filePanelActive: true)
        session.presentFilePanel(panel) { response in
            isFilePanelActive = false
            syncSettingsModalActive(filePanelActive: false)
            guard response == .OK, let outputDirectory = panel.url else { return }
            guard beginOperation() else { return }

            isExportingDiagnostics = true
            diagnosticExportMessage = nil
            exportedArchiveURL = nil

            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let archiveURL = try DiagnosticExporter().export(
                        options: DiagnosticExportOptions(outputDirectory: outputDirectory)
                    )
                    DispatchQueue.main.async {
                        isExportingDiagnostics = false
                        endOperation()
                        exportedArchiveURL = archiveURL
                        diagnosticExportMessage = "诊断包已导出：\(archiveURL.lastPathComponent)"
                    }
                } catch {
                    DispatchQueue.main.async {
                        isExportingDiagnostics = false
                        endOperation()
                        diagnosticExportMessage = "导出诊断包失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private var mappingConfigurationCard: some View {
        workspaceCard(title: "配置导入与导出", symbolName: "arrow.up.arrow.down") {
            VStack(alignment: .leading, spacing: 12) {
                Text("配置保存在本机。需要复制按键映射时请手动导出；导入会替换当前映射、模板和 Active 选择，请先导出备份。若当前配置不可读，恢复导入会额外保留原文件。")
                    .font(.system(size: 14))
                    .foregroundStyle(KeymapConsolePalette.secondary)

                if let warning = store.configurationWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.orange)
                }

                HStack(spacing: 10) {
                    Button(action: exportMappingConfiguration) { Label("导出当前配置…", systemImage: "square.and.arrow.up") }
                        .buttonStyle(KeymapConsoleButtonStyle())
                    Button { confirmation = .importConfiguration } label: { Label("导入配置…", systemImage: "square.and.arrow.down") }
                        .buttonStyle(KeymapConsoleButtonStyle())
                }

                if let configurationMessage {
                    Text(configurationMessage)
                        .font(.system(size: 14))
                        .foregroundStyle(
                            configurationMessage.contains("失败") ? .red : .green
                        )
                }
            }
        }
    }

    private func exportMappingConfiguration() {
        guard !operationActive, !session.settingsModalActive, !isFilePanelActive else { return }
        let panel = NSSavePanel()
        panel.title = "导出 Remote Orbit 按键配置"
        panel.nameFieldStringValue = "RemoteOrbit-mapping.json"
        panel.allowedContentTypes = [.json]
        isFilePanelActive = true
        syncSettingsModalActive(filePanelActive: true)
        session.presentFilePanel(panel) { response in
            isFilePanelActive = false
            syncSettingsModalActive(filePanelActive: false)
            guard response == .OK, let url = panel.url else { return }

            do {
                try store.exportCurrentConfiguration(to: url)
                configurationMessage = "配置已导出：\(url.lastPathComponent)"
            } catch {
                configurationMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func importMappingConfiguration(preArmedFilePanel: Bool = false) {
        if preArmedFilePanel {
            guard !operationActive, isFilePanelActive else {
                isFilePanelActive = false
                syncSettingsModalActive(filePanelActive: false)
                return
            }
        } else {
            guard !operationActive, !session.settingsModalActive, !isFilePanelActive else { return }
            isFilePanelActive = true
            syncSettingsModalActive(filePanelActive: true)
        }
        let panel = NSOpenPanel()
        panel.title = "导入 Remote Orbit 按键配置"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        session.presentFilePanel(panel) { response in
            isFilePanelActive = false
            syncSettingsModalActive(filePanelActive: false)
            guard response == .OK, let url = panel.url else { return }

            do {
                try store.importConfiguration(from: url)
                session.refreshMappingScope()
                configurationMessage = "配置已导入：\(url.lastPathComponent)"
            } catch {
                configurationMessage = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    private func diagnosticCard(
        title: String,
        detail: String,
        symbolName: String,
        openAction: @escaping () -> Void,
        clearAction: @escaping () -> Void
    ) -> some View {
        workspaceCard(title: title, symbolName: symbolName) {
            VStack(alignment: .leading, spacing: 12) {
                Text(detail)
                    .font(.title3.monospacedDigit().weight(.semibold))
                HStack {
                    Button(action: openAction) { Label("打开文件夹", systemImage: "folder") }
                        .buttonStyle(KeymapConsoleButtonStyle())
                    Button(role: .destructive, action: clearAction) { Label("清空", systemImage: "trash") }
                        .buttonStyle(KeymapConsoleButtonStyle(prominent: false))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var installationCard: some View {
        let snapshot = installationSnapshot
        let appDisplay: (String, Color) = {
            guard let snapshot else {
                return ("检测中…", KeymapConsolePalette.secondary)
            }
            switch snapshot.appInstallLocationStatus {
            case .installedInApplications:
                return ("已安装（/Applications）", .green)
            case let .runningOutsideApplications(path):
                return ("从外部位置运行：\(path)（建议移入 /Applications）", .orange)
            case .developmentBinary:
                return ("未检测到 .app 安装", .red)
            }
        }()
        let driverStatus: (String, Color) = {
            guard let snapshot else {
                return ("检测中…", KeymapConsolePalette.secondary)
            }
            if let deviceName = snapshot.audioDeviceName {
                return ("已安装 · \(deviceName)", .green)
            }
            if snapshot.audioDriverInstalled {
                return ("驱动已安装，设备未加载", .orange)
            }
            return ("未检测到", .red)
        }()
        let virtualHIDState = snapshot?.virtualHIDStatus
        let virtualHIDDisplay: (String, Color) = {
            guard let virtualHIDState else {
                return ("检测中…", KeymapConsolePalette.secondary)
            }
            switch virtualHIDState {
            case .ready:
                return ("已就绪 · 支持任意真实组合键", .green)
            case .helperUpdateRequired:
                return ("已就绪 · 守护服务有可用更新", .orange)
            case .awaitingDriverApproval:
                return ("等待系统扩展批准（请在登录项与扩展中允许）", .orange)
            case .daemonDisconnected:
                return ("守护服务未连接", .orange)
            case .notInstalled:
                return ("未安装", .red)
            }
        }()
        let inputMonitoringDisplay: (String, Color) = {
            guard let snapshot else {
                return ("检测中…", KeymapConsolePalette.secondary)
            }
            return snapshot.inputMonitoringGranted
                ? ("已授权", .green)
                : ("需要授权", .orange)
        }()
        let accessibilityDisplay: (String, Color) = {
            guard let snapshot else {
                return ("检测中…", KeymapConsolePalette.secondary)
            }
            return snapshot.accessibilityTrusted
                ? ("已授权", .green)
                : ("需要授权", .orange)
        }()

        return workspaceCard(title: "安装与权限检查", symbolName: "shippingbox") {
            VStack(alignment: .leading, spacing: 12) {
                installationStatusRow(
                    label: "应用本体",
                    value: appDisplay.0,
                    color: appDisplay.1
                )
                installationStatusRow(
                    label: "虚拟音频组件",
                    value: driverStatus.0,
                    color: driverStatus.1
                )
                installationStatusRow(
                    label: "虚拟键盘驱动",
                    value: virtualHIDDisplay.0,
                    color: virtualHIDDisplay.1
                )
                installationStatusRow(
                    label: "输入监控",
                    value: inputMonitoringDisplay.0,
                    color: inputMonitoringDisplay.1
                )
                installationStatusRow(
                    label: "辅助功能",
                    value: accessibilityDisplay.0,
                    color: accessibilityDisplay.1
                )
                if let snapshot, snapshot.secureEventInputEnabled {
                    installationStatusRow(
                        label: "系统安全输入",
                        value: "\(snapshot.secureInputOwnerSummary ?? "已开启") · 已切换 BLE 语音旁路，普通遥控器改键暂时受系统限制",
                        color: .orange
                    )
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        beginInstallationRepair()
                    } label: {
                        if isRepairingInstallation {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.regular)
                                Text("正在补装…")
                            }
                        } else {
                            Label("重新安装音频组件", systemImage: "arrow.clockwise.circle")
                        }
                    }
                    .buttonStyle(KeymapConsoleButtonStyle())
                    .controlSize(.regular)
                    .disabled(
                        isRepairingInstallation ||
                            !(snapshot?.bundledAudioDriverAvailable ?? false)
                    )

                    if let snapshot, let virtualHIDState {
                        if virtualHIDState == .helperUpdateRequired,
                           snapshot.bundledHIDHelperDaemonURL != nil {
                            Button {
                                beginVirtualHIDHelperUpdate()
                            } label: {
                                if isInstallingVirtualHID {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .controlSize(.regular)
                                        Text("正在更新守护服务…")
                                    }
                                } else {
                                    Label("更新虚拟键盘守护服务", systemImage: "arrow.triangle.2.circlepath.circle")
                                }
                            }
                            .buttonStyle(KeymapConsoleButtonStyle())
                            .controlSize(.regular)
                            .disabled(isInstallingVirtualHID || isRepairingInstallation)
                        } else if virtualHIDState != .ready, snapshot.bundledVirtualHIDAvailable {
                            Button {
                                beginVirtualHIDInstallation()
                            } label: {
                                if isInstallingVirtualHID {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .controlSize(.regular)
                                        Text("正在安装虚拟键盘…")
                                    }
                                } else {
                                    Label(
                                        virtualHIDState == .notInstalled ? "安装并启用虚拟键盘驱动" : "修复虚拟键盘服务",
                                        systemImage: "keyboard.badge.ellipsis"
                                    )
                                }
                            }
                            .buttonStyle(KeymapConsoleButtonStyle())
                            .controlSize(.regular)
                            .disabled(isInstallingVirtualHID || isRepairingInstallation)
                        }

                        if virtualHIDState == .awaitingDriverApproval, snapshot.karabinerManagerInstalled {
                            Button {
                                guard beginOperation() else { return }
                                isInstallingVirtualHID = true
                                InstallationRepair.activateVirtualHIDDriverExtension { result in
                                    finishVirtualHIDRepair(result)
                                }
                            } label: { Label("激活虚拟键盘扩展", systemImage: "keyboard") }
                            .buttonStyle(KeymapConsoleButtonStyle())
                            .controlSize(.regular)
                        }
                    }

                    Button {
                        installationMessage = nil
                        if !RuntimeEnvironment.isRunningTests {
                            VoiceShortcutHIDUnixSocketProvider.shared.refreshStatusNow()
                        }
                        refreshLiveState()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            refreshDiagnosticsAndStorage()
                        }
                    } label: { Label("重新检测", systemImage: "arrow.clockwise") }
                    .buttonStyle(KeymapConsoleButtonStyle())
                    .controlSize(.regular)

                    Button {
                        openSystemPrivacySettings(anchor: "Privacy_ListenEvent")
                    } label: { Label("打开输入监控", systemImage: "hand.raised") }
                    .buttonStyle(KeymapConsoleButtonStyle())
                    .controlSize(.regular)

                    Button {
                        openSystemPrivacySettings(anchor: "Privacy_Accessibility")
                    } label: { Label("打开辅助功能", systemImage: "accessibility") }
                    .buttonStyle(KeymapConsoleButtonStyle())
                    .controlSize(.regular)

                    if let snapshot, !snapshot.bundledAudioDriverAvailable {
                        Text("当前安装包未附带可补装的音频组件")
                            .font(.system(size: 14))
                            .foregroundStyle(.orange)
                    }
                }

                if let installationMessage {
                    Text(installationMessage)
                        .font(.system(size: 14))
                        .foregroundStyle(KeymapConsolePalette.secondary)
                }

                Text("首次安装或音频设备没有出现在系统中时，可在这里重新安装组件。macOS 会弹出管理员授权对话框，现有驱动会先保留为带时间戳的备份。")
                    .font(.system(size: 14))
                    .foregroundStyle(KeymapConsolePalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func installationStatusRow(
        label: String,
        value: String,
        color: Color
    ) -> some View {
        let heading = HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .foregroundStyle(KeymapConsolePalette.secondary)
        }
        let status = Text(value)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(color)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                status.fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 5) {
                heading
                status
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 15)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func beginInstallationRepair() {
        guard beginOperation() else { return }
        isRepairingInstallation = true
        installationMessage = nil
        AudioPipe.shared.stop()

        InstallationRepair.reinstallBundledAudioDriver { result in
            let message: String
            switch result {
            case .success:
                message = "音频组件补装完成；正在重新加载设备。"
            case let .failure(error):
                message = error.localizedDescription
            }
            installationMessage = message

            // coreaudiod is restarted by the privileged installer. Give it a
            // moment to publish the device before probing and reopening HAL.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                AudioPipe.shared.restartOutputDevice()
                refreshDiagnosticsAndStorage()
                isRepairingInstallation = false
                endOperation()
            }
        }
    }

    private func beginVirtualHIDInstallation() {
        guard beginOperation() else { return }
        isInstallingVirtualHID = true
        installationMessage = nil

        InstallationRepair.reinstallBundledVirtualHIDStack { result in
            finishVirtualHIDRepair(result)
        }
    }

    private func beginVirtualHIDHelperUpdate() {
        guard beginOperation() else { return }
        isInstallingVirtualHID = true
        installationMessage = nil

        InstallationRepair.updateBundledHIDHelperDaemon { result in
            finishVirtualHIDRepair(result)
        }
    }

    private func finishVirtualHIDRepair(_ result: Result<String, Error>) {
        switch result {
        case let .success(msg):
            installationMessage = msg
        case let .failure(error):
            installationMessage = error.localizedDescription
        }
        refreshDiagnosticsAndStorage()
        for delay in [0.6, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if !RuntimeEnvironment.isRunningTests {
                    VoiceShortcutHIDUnixSocketProvider.shared.refreshStatusNow()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    refreshDiagnosticsAndStorage()
                    if delay == 1.2 {
                        isInstallingVirtualHID = false
                        endOperation()
                    }
                }
            }
        }
    }

    private func workspaceCard<Content: View>(
        title: String,
        symbolName: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(title, systemImage: symbolName)
                .font(.subheadline.weight(.semibold))
            content()
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.black.opacity(0.27))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func aboutLine(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(KeymapConsolePalette.secondary)
                .frame(width: 100, alignment: .leading)
            Text(value)
                .font(.body.monospaced())
            Spacer()
        }
    }

    private func openSystemPrivacySettings(anchor: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private var scrollSpeedControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("滚屏速度")
                    .font(.system(size: 14))
                    .foregroundStyle(KeymapConsolePalette.secondary)
                Spacer()
                Text("\(store.scrollLinesPerStep) 行/次")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(KeymapConsolePalette.secondary)
            }

            HStack(spacing: 10) {
                Text("慢")
                    .font(.system(size: 14))
                    .foregroundStyle(KeymapConsolePalette.secondary)
                Slider(
                    value: Binding(
                        get: { Double(store.scrollLinesPerStep) },
                        set: { value in mutateMappings { try store.setScrollForSettings(Int(value.rounded())) } }
                    ),
                    in: Double(MappingStore.scrollLinesPerStepRange.lowerBound)...Double(MappingStore.scrollLinesPerStepRange.upperBound),
                    step: 1
                )
                Text("快")
                    .font(.system(size: 14))
                    .foregroundStyle(KeymapConsolePalette.secondary)
                Button {
                    mutateMappings { try store.setScrollForSettings(MappingStore.defaultScrollLinesPerStep) }
                } label: { Label("默认", systemImage: "arrow.counterclockwise") }
                .controlSize(.regular)
            }

            Text("影响“向上滚屏”和“向下滚屏”预设动作；长按时也会同步加快。")
                .font(.system(size: 14))
                .foregroundStyle(KeymapConsolePalette.secondary)
        }
    }

}

private struct InstallationStatusSnapshot {
    let appInstallLocationStatus: InstallationDiagnostics.AppInstallLocationStatus
    let audioDeviceName: String?
    let audioDriverInstalled: Bool
    let virtualHIDStatus: InstallationDiagnostics.VirtualHIDStatus
    let inputMonitoringGranted: Bool
    let accessibilityTrusted: Bool
    let secureEventInputEnabled: Bool
    let secureInputOwnerSummary: String?
    let bundledAudioDriverAvailable: Bool
    let bundledVirtualHIDAvailable: Bool
    let bundledHIDHelperDaemonURL: URL?
    let karabinerManagerInstalled: Bool

    static func capture() -> InstallationStatusSnapshot {
        InstallationStatusSnapshot(
            appInstallLocationStatus: InstallationDiagnostics.appInstallLocationStatus,
            audioDeviceName: InstallationDiagnostics.audioDeviceName,
            audioDriverInstalled: InstallationDiagnostics.audioDriverInstalled,
            virtualHIDStatus: InstallationDiagnostics.virtualHIDStatus,
            inputMonitoringGranted: HIDMonitor.isInputMonitoringGranted,
            accessibilityTrusted: KeyInjector.isAccessibilityTrusted,
            secureEventInputEnabled: SecureEventInputDiagnostics.isSecureEventInputEnabled,
            secureInputOwnerSummary: SecureEventInputDiagnostics.secureInputOwnerSummary,
            bundledAudioDriverAvailable: InstallationDiagnostics.bundledAudioDriverAvailable,
            bundledVirtualHIDAvailable: InstallationDiagnostics.bundledVirtualHIDAvailable,
            bundledHIDHelperDaemonURL: InstallationDiagnostics.bundledHIDHelperDaemonURL,
            karabinerManagerInstalled: InstallationDiagnostics.karabinerManagerInstalled
        )
    }
}

struct AppTemplateChoice: Identifiable, Hashable {
    let bundleIdentifier: String
    let displayName: String

    var id: String { bundleIdentifier }
}

enum SettingsApplicationCatalog {
    static func installedApplicationsChoices(
        applicationsDirectoryURL: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    ) -> [AppTemplateChoice] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: applicationsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var byBundleID: [String: AppTemplateChoice] = [:]
        for url in entries {
            guard url.pathExtension.lowercased() == "app" else { continue }
            guard let info = infoDictionary(forAppAt: url),
                  let rawBundleID = info["CFBundleIdentifier"] as? String else {
                continue
            }
            let bundleID = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundleID.isEmpty else { continue }
            guard bundleID != ProductIdentity.canonicalBundleIdentifier,
                  !bundleID.hasPrefix(ProductIdentity.canonicalBundleIdentifier + ".") else {
                continue
            }
            if isBackgroundOnlyApp(info: info) || isUninstallerApp(url: url, bundleID: bundleID) {
                continue
            }

            let displayName = resolvedApplicationDisplayName(
                bundleID: bundleID,
                info: info,
                appURL: url
            )
            byBundleID[bundleID] = AppTemplateChoice(
                bundleIdentifier: bundleID,
                displayName: displayName
            )
        }

        return byBundleID.values.sorted { lhs, rhs in
            lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    private static func infoDictionary(forAppAt appURL: URL) -> [String: Any]? {
        if let bundle = Bundle(url: appURL), let info = bundle.infoDictionary {
            return info
        }
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        return NSDictionary(contentsOf: plistURL) as? [String: Any]
    }

    private static func isBackgroundOnlyApp(info: [String: Any]) -> Bool {
        if let flag = info["LSBackgroundOnly"] as? Bool, flag {
            return true
        }
        if let str = info["LSBackgroundOnly"] as? String,
           str == "1" || str.lowercased() == "true" {
            return true
        }
        return false
    }

    private static func isUninstallerApp(url: URL, bundleID: String) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent
        return bundleID.localizedCaseInsensitiveContains("uninstaller")
            || name.localizedCaseInsensitiveContains("uninstaller")
    }

    private static func resolvedApplicationDisplayName(
        bundleID: String,
        info: [String: Any],
        appURL: URL
    ) -> String {
        if let known = AppTemplatePresetLibrary.knownApps.first(where: {
            $0.bundleIdentifier == bundleID
        }) {
            return known.displayName
        }
        if let localized = Bundle(url: appURL)?.localizedInfoDictionary,
           let display = localized["CFBundleDisplayName"] as? String ?? localized["CFBundleName"] as? String,
           !display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return display
        }
        if let display = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String,
           !display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return display
        }
        return appURL.deletingPathExtension().lastPathComponent
    }

}
