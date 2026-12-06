// Shared capture views. The console owns presentation and navigation; the monitor owns capture safety.
import AppKit
import SwiftUI

struct ShortcutRecorderSheet: View {
    let button: RemoteButton
    let title: String?
    let showsTriggerMode: Bool
    let clearButtonTitle: String
    let inline: Bool
    let inlineSessionID: UUID?
    let canStartCapture: () -> Bool
    let onCancel: () -> Void
    let onClear: () -> Void
    let onRecord: (KeyChord, ShortcutTriggerMode) -> Void

    @State private var triggerMode: ShortcutTriggerMode
    @State private var captureMonitor: ShortcutCaptureMonitor?
    @State private var pendingTermination: RecorderTermination?
    @State private var preview = "请按下快捷键"
    @State private var errorText = ""

    private enum RecorderTermination {
        case cancel
        case clear
    }

    init(
        button: RemoteButton,
        title: String? = nil,
        showsTriggerMode: Bool = true,
        clearButtonTitle: String = "禁用这个按键",
        initialTriggerMode: ShortcutTriggerMode,
        inline: Bool = false,
        inlineSessionID: UUID? = nil,
        canStartCapture: @escaping () -> Bool = { true },
        onCancel: @escaping () -> Void,
        onClear: @escaping () -> Void,
        onRecord: @escaping (KeyChord, ShortcutTriggerMode) -> Void
    ) {
        self.button = button
        self.title = title
        self.showsTriggerMode = showsTriggerMode
        self.clearButtonTitle = clearButtonTitle
        self.inline = inline
        self.inlineSessionID = inlineSessionID
        self.canStartCapture = canStartCapture
        self.onCancel = onCancel
        self.onClear = onClear
        self.onRecord = onRecord
        _triggerMode = State(initialValue: initialTriggerMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title ?? "设置 \(button.displayName) 的快捷键")
                .font(inline ? .system(size: 24, weight: .semibold) : .title3.weight(.semibold))
            Text("按下一个键（可带修饰键），或直接按下修饰键（如 Control、Option、Shift、Command、Fn）。")
                .foregroundColor(.secondary)

            HStack {
                Spacer()
                Text(preview)
                    .font(.system(size: inline ? 34 : 26, weight: .medium, design: .rounded))
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .background(Color.accentColor.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Spacer()
            }

            if showsTriggerMode {
                VStack(alignment: .leading, spacing: 8) {
                    Text("触发方式")
                        .font(inline ? .system(size: 15) : .caption)
                        .foregroundColor(.secondary)
                    if inline {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(ShortcutTriggerMode.allCases) { mode in
                                Button { triggerMode = mode } label: {
                                    Label(mode.displayName, systemImage: "keyboard")
                                }
                                .buttonStyle(KeymapConsoleButtonStyle(prominent: triggerMode == mode))
                            }
                        }
                    } else {
                        Picker("触发方式", selection: $triggerMode) {
                            ForEach(ShortcutTriggerMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    Text(triggerMode.helpText)
                        .font(inline ? .system(size: 14) : .footnote)
                        .foregroundColor(.secondary)
                }
            }

            if !errorText.isEmpty {
                Text(errorText)
                    .font(inline ? .system(size: 14) : .footnote)
                    .foregroundColor(.red)
            }

            if inline && !errorText.isEmpty && captureMonitor == nil {
                Button { startMonitoring() } label: { Label("重试录制", systemImage: "arrow.clockwise") }
            }
            Text(inline ? "录制期间按 Esc 取消，完成后回到当前按键。" : "录制只在此窗口打开期间生效。")
                .font(inline ? .system(size: 14) : .footnote)
                .foregroundColor(.secondary)

            HStack {
                Button { requestTermination(.clear) } label: { Label(clearButtonTitle, systemImage: "eraser") }
                Spacer()
                Button { requestTermination(.cancel) } label: { Label("取消", systemImage: "xmark") }
            }
        }
        .font(inline ? .system(size: 18) : .body)
        .controlSize(inline ? .large : .regular)
        .padding(inline ? 8 : 24)
        .frame(width: inline ? nil : 480)
        .onAppear { startMonitoring() }
        .onDisappear { stopMonitoring() }
        .onExitCommand {
            if inline { requestTermination(.cancel) }
        }
    }

    private func startMonitoring() {
        stopMonitoring()
        guard captureMonitor == nil else { return }
        guard canStartCapture() else {
            errorText = "窗口未获得键盘焦点，无法开始录制。"
            return
        }
        preview = "请按下快捷键"
        errorText = ""

        let initialFlags = CGEventSource.flagsState(.combinedSessionState)
        let monitor = ShortcutCaptureMonitor(
            initiallyHeldFlags: initialFlags,
            triggerModeProvider: { triggerMode },
            cancelOnEscape: inline,
            inlineSessionID: inlineSessionID
        )
        monitor.onPreview = { value in
            preview = value
            errorText = ""
        }
        monitor.onError = { value in
            errorText = value
        }
        monitor.onRecord = { chord, trigger in
            guard pendingTermination == nil else { return }
            preview = chord.displayName
            onRecord(chord, trigger)
        }
        monitor.onKeyboardCancel = {
            captureMonitor = nil
            pendingTermination = nil
            onCancel()
        }
        monitor.onStopped = {
            if pendingTermination != nil {
                finishPendingTermination()
            } else {
                captureMonitor = nil
            }
        }
        captureMonitor = monitor
        if !monitor.start() {
            captureMonitor = nil
        }
    }

    private func stopMonitoring() {
        if captureMonitor?.stop() == true {
            captureMonitor = nil
            pendingTermination = nil
        }
    }

    private func requestTermination(_ termination: RecorderTermination) {
        pendingTermination = termination
        if captureMonitor == nil || captureMonitor?.requestCancel() == true {
            finishPendingTermination()
        }
    }

    private func finishPendingTermination() {
        guard let termination = pendingTermination else { return }
        pendingTermination = nil
        captureMonitor = nil
        switch termination {
        case .cancel:
            onCancel()
        case .clear:
            onClear()
        }
    }
}

func makeInlineVoiceShortcutRecorder(
    sessionID: UUID, canStartCapture: @escaping () -> Bool,
    onCancel: @escaping () -> Void, onRecord: @escaping (VoiceShortcutBinding) -> Void
) -> some View {
    VoiceShortcutRecorderSheet(onCancel: onCancel, onRecord: onRecord,
                               inlineSessionID: sessionID, canStartCapture: canStartCapture)
}

private struct VoiceShortcutRecorderSheet: View {
    let onCancel: () -> Void
    let onRecord: (VoiceShortcutBinding) -> Void
    var inlineSessionID: UUID? = nil
    var canStartCapture: () -> Bool = { true }

    @State private var captureMonitor: ShortcutCaptureMonitor?
    @State private var preview = "请按下语音快捷键"
    @State private var errorText = ""
    @State private var pendingCancel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("录制语音快捷键")
                .font(.title3.weight(.semibold))
            Text("按住一个可用的纯修饰键、两个或更多不同类型的修饰键，或修饰键和普通按键；等全部相关按键释放后完成录制。")
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Text(preview)
                    .font(.system(size: 26, weight: .medium, design: .rounded))
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .background(Color.accentColor.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Spacer()
            }

            if !errorText.isEmpty {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            Text("录制会独占并抑制本次按键边沿。Fn/Globe 尚未验证，当前不可作为快捷键；按 Fn、Escape 或点击取消均可结束录制。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack {
                Button { requestCancel() } label: { Label("取消录制", systemImage: "xmark") }
                Spacer()
                Button { startMonitoring() } label: { Label("重新开始", systemImage: "arrow.clockwise") }
                    .disabled(captureMonitor?.isRunning == true)
            }
        }
        .padding(inlineSessionID == nil ? 24 : 8)
        .frame(width: inlineSessionID == nil ? 500 : nil)
        .onAppear { startMonitoring() }
        .onDisappear { stopMonitoring() }
        .onExitCommand { requestCancel() }
    }

    private func startMonitoring() {
        stopMonitoring()
        guard captureMonitor == nil, canStartCapture() else {
            errorText = "窗口未获得键盘焦点，无法开始录制。"
            return
        }
        pendingCancel = false
        preview = "请按下语音快捷键"
        errorText = ""
        let monitor = ShortcutCaptureMonitor(
            initiallyHeldFlags: CGEventSource.flagsState(.combinedSessionState),
            triggerModeProvider: { .single },
            voiceCaptureEnabled: true,
            inlineSessionID: inlineSessionID
        )
        monitor.onPreview = { preview = $0 }
        monitor.onError = { errorText = $0 }
        monitor.onVoiceRecord = { binding in
            do {
                try VoiceShortcutStore.validate(binding: binding)
                preview = binding.displayName
                onRecord(binding)
            } catch {
                errorText = error.localizedDescription
            }
        }
        monitor.onVoiceCancel = {
            pendingCancel = false
            onCancel()
        }
        monitor.onStopped = {
            captureMonitor = nil
            if pendingCancel {
                pendingCancel = false
                onCancel()
            }
        }
        captureMonitor = monitor
        if !monitor.start() { captureMonitor = nil }
    }

    private func requestCancel() {
        pendingCancel = true
        if captureMonitor == nil || captureMonitor?.requestCancel() == true {
            pendingCancel = false
            onCancel()
        }
    }

    private func stopMonitoring() {
        if captureMonitor?.stop() == true { captureMonitor = nil }
    }
}
