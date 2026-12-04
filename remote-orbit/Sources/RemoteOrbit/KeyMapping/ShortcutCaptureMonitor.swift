// ShortcutCaptureMonitor.swift — exclusive physical shortcut recording
//
// The recorder owns the complete physical gesture at the HID event boundary.
// It deliberately remains separate from EventSuppressor, which owns remote
// button/native-event suppression.

import AppKit
import CoreGraphics
import Foundation

enum ShortcutCapturePhase: Equatable {
    case waitingForNeutral
    case armed
    case chordFrozen
    case drainingRelease
    case inactive
}

enum ShortcutCaptureInput: Equatable {
    case keyDown(
        keyCode: UInt16,
        keyLabel: String,
        modifiers: KeyChord.Modifiers,
        isRepeat: Bool
    )
    case keyUp(keyCode: UInt16)
    case flagsChanged(
        keyCode: UInt16,
        modifier: KeyChord.Modifiers,
        label: String,
        isDown: Bool
    )
    case synthetic
}

struct ShortcutCaptureDecision: Equatable {
    let shouldSuppress: Bool
    let preview: KeyChord?
    let voicePreview: String?
    let committed: KeyChord?
    let voiceCommitted: VoiceShortcutBinding?
    let didStop: Bool
    let phase: ShortcutCapturePhase
}

struct ShortcutCaptureStateMachine {
    private(set) var phase: ShortcutCapturePhase
    private let voiceCaptureEnabled: Bool

    private var waitingModifiers: KeyChord.Modifiers
    private var waitingForFn: Bool
    private var ownedModifierKeyCodes = Set<UInt16>()
    private var capturedModifierKeyCodes = Set<UInt16>()
    private var ownedAdditionalKeyCodes = Set<UInt16>()
    private var primaryKeyCode: UInt16?
    private var primaryKeyReleased = false
    private var frozenChord: KeyChord?
    private var frozenVoiceBinding: VoiceShortcutBinding?
    private var pureModifierKeyCode: UInt16?
    private var pureModifierLabel: String?
    private var cancellationRequested = false
    private var releaseOnlyCancellation = false

    init(
        initiallyHeldModifiers: KeyChord.Modifiers = [],
        initiallyHoldingFn: Bool = false,
        voiceCaptureEnabled: Bool = false
    ) {
        self.voiceCaptureEnabled = voiceCaptureEnabled
        waitingModifiers = initiallyHeldModifiers
        waitingForFn = initiallyHoldingFn
        phase = initiallyHeldModifiers.isEmpty && !initiallyHoldingFn
            ? .armed
            : .waitingForNeutral
    }

    mutating func reset(
        initiallyHeldModifiers: KeyChord.Modifiers = [],
        initiallyHoldingFn: Bool = false
    ) {
        let voiceCaptureEnabled = self.voiceCaptureEnabled
        self = Self(
            initiallyHeldModifiers: initiallyHeldModifiers,
            initiallyHoldingFn: initiallyHoldingFn,
            voiceCaptureEnabled: voiceCaptureEnabled
        )
    }

    mutating func handle(_ input: ShortcutCaptureInput) -> ShortcutCaptureDecision {
        guard phase != .inactive else {
            return decision()
        }

        if case .synthetic = input {
            return decision()
        }

        switch phase {
        case .waitingForNeutral:
            return handleWaitingForNeutral(input)
        case .armed:
            return handleArmed(input)
        case .chordFrozen, .drainingRelease:
            return handleOwnedGesture(input)
        case .inactive:
            return decision()
        }
    }

    mutating func requestCancel(releaseOnly: Bool = false) -> ShortcutCaptureDecision {
        releaseOnlyCancellation = releaseOnlyCancellation || releaseOnly
        guard phase != .inactive else {
            return decision(didStop: true)
        }

        guard hasOwnedGesture else {
            phase = .inactive
            return decision(didStop: true)
        }

        cancellationRequested = true
        phase = .drainingRelease
        return decision()
    }

    mutating func abandon() {
        phase = .inactive
        ownedModifierKeyCodes.removeAll()
        capturedModifierKeyCodes.removeAll()
        ownedAdditionalKeyCodes.removeAll()
        primaryKeyCode = nil
        frozenChord = nil
        frozenVoiceBinding = nil
        pureModifierKeyCode = nil
        pureModifierLabel = nil
        cancellationRequested = true
    }

    var ownedReleaseKeyCodes: Set<UInt16> {
        var keys = ownedModifierKeyCodes.union(ownedAdditionalKeyCodes)
        if let primaryKeyCode, !primaryKeyReleased { keys.insert(primaryKeyCode) }
        return keys
    }

    private var hasOwnedGesture: Bool {
        !ownedReleaseKeyCodes.isEmpty
    }

    /// Recover a cancelled drain only if the physical source confirms all
    /// owned keys are up. Never force a held key up or commit a cancelled chord.
    mutating func recoverCancelledDrain(isPhysicallyDown: (UInt16) -> Bool) -> Bool {
        guard cancellationRequested, phase == .drainingRelease,
              !ownedReleaseKeyCodes.contains(where: isPhysicallyDown) else { return false }
        abandon()
        return true
    }

    private mutating func handleWaitingForNeutral(
        _ input: ShortcutCaptureInput
    ) -> ShortcutCaptureDecision {
        guard case let .flagsChanged(keyCode, modifier, _, isDown) = input else {
            return decision()
        }

        if isDown {
            waitingModifiers.formUnion(modifier)
            if keyCode == 63 { waitingForFn = true }
        } else {
            waitingModifiers.subtract(modifier)
            if keyCode == 63 { waitingForFn = false }
        }

        if waitingModifiers.isEmpty && !waitingForFn {
            phase = .armed
        }
        // The pre-existing modifier down already reached macOS before the tap
        // was installed, so its balancing release must pass through too.
        return decision()
    }

    private mutating func handleArmed(
        _ input: ShortcutCaptureInput
    ) -> ShortcutCaptureDecision {
        switch input {
        case let .flagsChanged(keyCode, _, label, isDown):
            if isDown {
                ownedModifierKeyCodes.insert(keyCode)
                capturedModifierKeyCodes.insert(keyCode)
                if primaryKeyCode == nil, pureModifierKeyCode == nil {
                    pureModifierKeyCode = keyCode
                    pureModifierLabel = label
                }
                return decision(
                    shouldSuppress: true,
                    voicePreview: voiceCaptureEnabled
                        ? voiceModifierPreview(capturedModifierKeyCodes)
                        : nil
                )
            }

            guard ownedModifierKeyCodes.remove(keyCode) != nil else {
                return decision()
            }
            if primaryKeyCode == nil, ownedModifierKeyCodes.isEmpty {
                return commitModifierGesture()
            }
            return decision(
                shouldSuppress: true,
                voicePreview: voiceCaptureEnabled
                    ? voiceModifierPreview(ownedModifierKeyCodes)
                    : nil
            )

        case let .keyDown(keyCode, keyLabel, modifiers, isRepeat):
            guard !isRepeat else {
                return decision(shouldSuppress: false)
            }

            var chordModifiers = modifiers
            chordModifiers.formUnion(modifiersForOwnedModifierKeys)
            let chord = KeyChord(
                keyCode: keyCode,
                keyLabel: keyLabel,
                modifiers: chordModifiers
            )
            frozenChord = chord
            frozenVoiceBinding = .chord(
                primaryKeyCode: keyCode,
                preview: chord.displayName,
                modifierKeyCodes: ownedModifierKeyCodes.sorted()
            )
            primaryKeyCode = keyCode
            primaryKeyReleased = false
            pureModifierKeyCode = nil
            pureModifierLabel = nil
            phase = .chordFrozen
            return decision(shouldSuppress: true, preview: chord)

        case .keyUp, .synthetic:
            return decision()
        }
    }

    private mutating func handleOwnedGesture(
        _ input: ShortcutCaptureInput
    ) -> ShortcutCaptureDecision {
        switch input {
        case let .flagsChanged(keyCode, _, _, isDown):
            if isDown {
                if releaseOnlyCancellation && !ownedModifierKeyCodes.contains(keyCode) {
                    return decision()
                }
                ownedModifierKeyCodes.insert(keyCode)
                capturedModifierKeyCodes.insert(keyCode)
                return decision(shouldSuppress: true)
            }

            guard ownedModifierKeyCodes.remove(keyCode) != nil else {
                return decision()
            }
            if primaryKeyCode == nil, ownedModifierKeyCodes.isEmpty, !cancellationRequested {
                return commitModifierGesture()
            }
            return finishIfReady(shouldSuppress: true)

        case let .keyDown(keyCode, _, _, _):
            if releaseOnlyCancellation {
                let ownedPrimary = keyCode == primaryKeyCode && !primaryKeyReleased
                return decision(shouldSuppress: ownedPrimary || ownedAdditionalKeyCodes.contains(keyCode))
            }
            if keyCode != primaryKeyCode {
                ownedAdditionalKeyCodes.insert(keyCode)
            }
            return decision(shouldSuppress: true)

        case let .keyUp(keyCode):
            if keyCode == primaryKeyCode {
                if releaseOnlyCancellation && primaryKeyReleased { return decision() }
                primaryKeyReleased = true
                return finishIfReady(shouldSuppress: true)
            }
            guard ownedAdditionalKeyCodes.remove(keyCode) != nil else {
                return decision()
            }
            return finishIfReady(shouldSuppress: true)

        case .synthetic:
            return decision()
        }
    }

    private var modifiersForOwnedModifierKeys: KeyChord.Modifiers {
        ownedModifierKeyCodes.reduce(into: KeyChord.Modifiers()) { result, keyCode in
            result.formUnion(Self.modifierForKeyCode(keyCode))
        }
    }

    private mutating func commitPureModifier() -> ShortcutCaptureDecision {
        guard
            let keyCode = pureModifierKeyCode,
            let label = pureModifierLabel
        else {
            phase = .inactive
            return decision(didStop: true)
        }

        phase = .inactive
        return decision(
            shouldSuppress: true,
            committed: KeyChord(keyCode: keyCode, keyLabel: label, modifiers: []),
            voiceCommitted: Self.voiceTriggerKey(for: keyCode).map(VoiceShortcutBinding.pureModifier),
            didStop: true
        )
    }

    private mutating func commitModifierGesture() -> ShortcutCaptureDecision {
        let keyCodes = capturedModifierKeyCodes.sorted()
        guard voiceCaptureEnabled, keyCodes.count >= 2 else {
            return commitPureModifier()
        }

        phase = .inactive
        return decision(
            shouldSuppress: true,
            voiceCommitted: .modifierChord(modifierKeyCodes: keyCodes),
            didStop: true
        )
    }

    private mutating func finishIfReady(
        shouldSuppress: Bool
    ) -> ShortcutCaptureDecision {
        guard (primaryKeyCode == nil ? cancellationRequested : primaryKeyReleased),
              ownedModifierKeyCodes.isEmpty,
              ownedAdditionalKeyCodes.isEmpty
        else {
            if cancellationRequested || primaryKeyReleased { phase = .drainingRelease }
            return decision(shouldSuppress: shouldSuppress)
        }

        phase = .inactive
        if cancellationRequested {
            return decision(shouldSuppress: shouldSuppress, didStop: true)
        }
        return decision(
            shouldSuppress: shouldSuppress,
            committed: frozenChord,
            voiceCommitted: frozenVoiceBinding,
            didStop: true
        )
    }

    private func decision(
        shouldSuppress: Bool = false,
        preview: KeyChord? = nil,
        voicePreview: String? = nil,
        committed: KeyChord? = nil,
        voiceCommitted: VoiceShortcutBinding? = nil,
        didStop: Bool = false
    ) -> ShortcutCaptureDecision {
        ShortcutCaptureDecision(
            shouldSuppress: shouldSuppress,
            preview: preview,
            voicePreview: voicePreview,
            committed: committed,
            voiceCommitted: voiceCommitted,
            didStop: didStop,
            phase: phase
        )
    }

    static func modifierForKeyCode(_ keyCode: UInt16) -> KeyChord.Modifiers {
        switch keyCode {
        case 54, 55: return .command
        case 59, 62: return .control
        case 58, 61: return .option
        case 56, 60: return .shift
        default: return []
        }
    }

    private func voiceModifierPreview(_ keyCodes: Set<UInt16>) -> String {
        let labels: [UInt16: String] = [
            55: "左 Command", 54: "右 Command",
            59: "左 Control", 62: "右 Control",
            58: "左 Option", 61: "右 Option",
            56: "左 Shift", 60: "右 Shift",
            63: "Fn/Globe",
        ]
        let order: [UInt16] = [59, 62, 58, 61, 56, 60, 55, 54, 63]
        return order.compactMap { code in keyCodes.contains(code) ? labels[code] : nil }
            .joined(separator: " + ")
    }

    private static func voiceTriggerKey(for keyCode: UInt16) -> VoiceTriggerKey? {
        switch keyCode {
        case 55: return .leftCommand
        case 54: return .rightCommand
        case 59: return .leftControl
        case 62: return .rightControl
        case 58: return .leftOption
        case 61: return .rightOption
        default: return nil
        }
    }
}

private func shortcutCaptureMonitorCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<ShortcutCaptureMonitor>
        .fromOpaque(userInfo)
        .takeUnretainedValue()
    return monitor.handle(type: type, event: event)
}

enum ShortcutCaptureMonitorError: LocalizedError {
    case eventTapUnavailable
    case eventTapDisabled
    case captureAlreadyRunning

    var errorDescription: String? {
        switch self {
        case .eventTapUnavailable:
            return "无法安装系统级快捷键捕获，请检查输入监控权限。"
        case .eventTapDisabled:
            return "系统级快捷键捕获已被 macOS 停用，本次录制已取消。"
        case .captureAlreadyRunning:
            return "另一个快捷键正在录制，请先完成或取消。"
        }
    }
}

final class ShortcutCaptureMonitor {
    typealias TriggerModeProvider = () -> ShortcutTriggerMode

    var onPreview: (String) -> Void = { _ in }
    var onRecord: (KeyChord, ShortcutTriggerMode) -> Void = { _, _ in }
    var onVoiceRecord: (VoiceShortcutBinding) -> Void = { _ in }
    var onVoiceCancel: () -> Void = {}
    var onKeyboardCancel: () -> Void = {}
    var onError: (String) -> Void = { _ in }
    var onStopped: () -> Void = {}

    private static let ownerLock = NSLock()
    private static weak var activeMonitor: ShortcutCaptureMonitor?

    private let triggerModeProvider: TriggerModeProvider
    private let voiceCaptureEnabled: Bool
    private let cancelOnEscape: Bool
    private let inlineSessionID: UUID?
    private var keyboardCancellationPending = false
    private let initialFlags: CGEventFlags
    private var stateMachine: ShortcutCaptureStateMachine
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var drainRetain: ShortcutCaptureMonitor?
    private var drainRecovery: DispatchWorkItem?
    private var captureGeneration: UInt64 = 0
    private(set) var isRunning = false

    init(
        initiallyHeldFlags: CGEventFlags = [],
        triggerModeProvider: @escaping TriggerModeProvider,
        voiceCaptureEnabled: Bool = false,
        cancelOnEscape: Bool = false,
        inlineSessionID: UUID? = nil
    ) {
        initialFlags = initiallyHeldFlags
        self.triggerModeProvider = triggerModeProvider
        self.voiceCaptureEnabled = voiceCaptureEnabled
        self.cancelOnEscape = cancelOnEscape
        self.inlineSessionID = inlineSessionID
        stateMachine = ShortcutCaptureStateMachine(
            initiallyHeldModifiers: Self.modifiers(from: initiallyHeldFlags),
            initiallyHoldingFn: initiallyHeldFlags.contains(.maskSecondaryFn),
            voiceCaptureEnabled: voiceCaptureEnabled
        )
    }

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        Self.ownerLock.lock()
        let available = Self.activeMonitor == nil || Self.activeMonitor === self
        if available { Self.activeMonitor = self }
        Self.ownerLock.unlock()
        guard available else {
            report(.captureAlreadyRunning)
            return false
        }

        captureGeneration &+= 1
        keyboardCancellationPending = false
        stateMachine.reset(
            initiallyHeldModifiers: Self.modifiers(from: initialFlags),
            initiallyHoldingFn: initialFlags.contains(.maskSecondaryFn)
        )
        if stateMachine.phase == .waitingForNeutral {
            onPreview("请先松开当前按键")
        }

        let eventMask = CGEventMask(1 << CGEventType.keyDown.rawValue) |
            CGEventMask(1 << CGEventType.keyUp.rawValue) |
            CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let eventTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: shortcutCaptureMonitorCallback,
            userInfo: context
        ) else {
            report(.eventTapUnavailable)
            return false
        }

        guard let runLoopSource = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            eventTap,
            0
        ) else {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            report(.eventTapUnavailable)
            return false
        }

        self.eventTap = eventTap
        self.runLoopSource = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)
        isRunning = true
        return true
    }

    /// Requests termination. Returns true when there was no owned gesture to
    /// drain and the caller may dismiss immediately.
    @discardableResult
    func requestCancel() -> Bool {
        let decision = stateMachine.requestCancel(releaseOnly: inlineSessionID != nil)
        if decision.didStop {
            stopInternal(notify: true)
            return true
        }
        retainForDrain()
        return false
    }

    /// Interrupt only the overlay recorder belonging to this exact request.
    /// Do not stop an unrelated Settings or voice recorder.
    static func interruptInlineCapture(sessionID: UUID) {
        ownerLock.lock()
        let monitor = activeMonitor
        ownerLock.unlock()
        guard let monitor, monitor.inlineSessionID == sessionID else { return }
        let decision = monitor.stateMachine.requestCancel(releaseOnly: true)
        if decision.didStop {
            monitor.stopInternal(notify: true)
        } else {
            monitor.retainForDrain()
        }
    }

    /// Called by the sheet after it disappears without an owned gesture.
    /// An active gesture is converted into a drain request instead of tearing
    /// down the tap and leaking its release edges.
    @discardableResult
    func stop() -> Bool {
        if isRunning, !requestCancelIfNeeded() {
            retainForDrain()
            return false
        }
        stopInternal(notify: false)
        return true
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            report(.eventTapDisabled)
            return Unmanaged.passUnretained(event)
        }

        let wasWaitingForNeutral = stateMachine.phase == .waitingForNeutral
        guard let input = Self.input(type: type, event: event, awaitingNeutral: wasWaitingForNeutral) else {
            return Unmanaged.passUnretained(event)
        }
        var decision = stateMachine.handle(input)
        let isEscapeCancel: Bool
        if case let .keyDown(code, _, modifiers, isRepeat) = input {
            isEscapeCancel = cancelOnEscape && !wasWaitingForNeutral && decision.shouldSuppress
                && code == 53 && modifiers.isEmpty && !isRepeat
        } else {
            isEscapeCancel = false
        }
        if (voiceCaptureEnabled && Self.isVoiceCancelInput(input)
            && (inlineSessionID == nil || decision.shouldSuppress)) || isEscapeCancel {
            let cancellation = stateMachine.requestCancel(releaseOnly: inlineSessionID != nil)
            keyboardCancellationPending = true
            if !cancellation.didStop { retainForDrain() }
            decision = ShortcutCaptureDecision(
                shouldSuppress: true,
                preview: nil,
                voicePreview: nil,
                committed: nil,
                voiceCommitted: nil,
                didStop: cancellation.didStop,
                phase: cancellation.phase
            )
        }
        if decision.preview == nil,
           decision.voicePreview == nil,
           decision.committed == nil,
           decision.voiceCommitted == nil,
           !decision.didStop {
            return decision.shouldSuppress ? nil : Unmanaged.passUnretained(event)
        }

        let generation = captureGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, self.captureGeneration == generation else { return }
            if decision.didStop {
                self.stopInternal(notify: false)
            }
            if let preview = decision.preview {
                self.onPreview(preview.displayName)
            } else if let voicePreview = decision.voicePreview {
                self.onPreview(voicePreview)
            }
            if let committed = decision.committed {
                self.onRecord(committed, self.triggerModeProvider())
            }
            if self.voiceCaptureEnabled, let voiceBinding = decision.voiceCommitted {
                self.onVoiceRecord(voiceBinding)
            } else if self.voiceCaptureEnabled, decision.committed != nil {
                self.onError(
                    "语音快捷键支持左右 Option、Control、Command 纯修饰键、两个或更多不同类型的左右修饰键，或带这些修饰键的普通按键组合。Fn/Globe 当前未验证。"
                )
            }
            if decision.didStop {
                if self.keyboardCancellationPending {
                    self.keyboardCancellationPending = false
                    if self.voiceCaptureEnabled { self.onVoiceCancel() }
                    else { self.onKeyboardCancel() }
                }
                self.onStopped()
            }
        }
        return decision.shouldSuppress ? nil : Unmanaged.passUnretained(event)
    }

    deinit {
        stopInternal(notify: false)
    }

    private func requestCancelIfNeeded() -> Bool {
        guard stateMachine.phase != .inactive else { return true }
        return requestCancel()
    }

    private func retainForDrain() {
        drainRetain = self
        // Limit lost-release recovery to the new inline recorder. Existing
        // Settings and voice capture keep their original recovery policy.
        guard inlineSessionID != nil, drainRecovery == nil else { return }
        let generation = captureGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning, self.captureGeneration == generation else { return }
            self.drainRecovery = nil
            if self.stateMachine.recoverCancelledDrain(isPhysicallyDown: {
                CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0))
            }) {
                let keyboardCancelled = self.keyboardCancellationPending
                self.keyboardCancellationPending = false
                self.stopInternal(notify: false)
                if keyboardCancelled {
                    if self.voiceCaptureEnabled { self.onVoiceCancel() }
                    else { self.onKeyboardCancel() }
                }
                self.onStopped()
            } else {
                self.retainForDrain()
            }
        }
        drainRecovery = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func stopInternal(notify: Bool) {
        drainRecovery?.cancel()
        drainRecovery = nil
        let wasActive = isRunning || eventTap != nil || runLoopSource != nil
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        runLoopSource = nil
        eventTap = nil
        isRunning = false
        captureGeneration &+= 1
        Self.ownerLock.lock()
        if Self.activeMonitor === self { Self.activeMonitor = nil }
        Self.ownerLock.unlock()
        drainRetain = nil
        if notify, wasActive { onStopped() }
    }

    private func report(_ error: ShortcutCaptureMonitorError) {
        stateMachine.abandon()
        let report = { [weak self] in
            guard let self else { return }
            self.onError(error.localizedDescription)
            self.stopInternal(notify: true)
        }
        if Thread.isMainThread { report() }
        else { DispatchQueue.main.async(execute: report) }
    }

    private static func input(
        type: CGEventType,
        event: CGEvent,
        awaitingNeutral: Bool
    ) -> ShortcutCaptureInput? {
        if event.getIntegerValueField(.eventSourceUserData) == KeyInjector.syntheticMarker {
            return .synthetic
        }

        switch type {
        case .keyDown:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            guard let label = KeyChord.keyLabel(for: event) else { return nil }
            return .keyDown(
                keyCode: keyCode,
                keyLabel: label,
                modifiers: modifiers(from: event.flags),
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            )
        case .keyUp:
            return .keyUp(
                keyCode: UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            )
        case .flagsChanged:
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            guard let info = modifierInfo(for: keyCode) else { return nil }
            return .flagsChanged(
                keyCode: keyCode,
                modifier: info.modifier,
                label: info.label,
                isDown: modifierIsDown(keyCode: keyCode, flags: event.flags, mask: info.mask,
                                       awaitingNeutral: awaitingNeutral)
            )
        default:
            return nil
        }
    }

    /// Device-independent flags aggregate both physical sides. Inspect
    /// device-dependent side bits when present; otherwise use physical state.
    static func modifierIsDown(
        keyCode: UInt16, flags: CGEventFlags, mask: CGEventFlags,
        awaitingNeutral: Bool = false,
        physicalKeyDown: (UInt16) -> Bool = { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
    ) -> Bool {
        guard flags.contains(mask) else { return false }
        if awaitingNeutral { return true }
        let sides: (this: UInt64, both: UInt64)
        switch keyCode {
        case 54: sides = (0x10, 0x18)
        case 55: sides = (0x08, 0x18)
        case 56: sides = (0x02, 0x06)
        case 60: sides = (0x04, 0x06)
        case 58: sides = (0x20, 0x60)
        case 61: sides = (0x40, 0x60)
        case 59: sides = (0x01, 0x2001)
        case 62: sides = (0x2000, 0x2001)
        default: return true
        }
        if flags.rawValue & sides.both != 0 {
            return flags.rawValue & sides.this != 0
        }
        return physicalKeyDown(keyCode)
    }

    private static func modifiers(from flags: CGEventFlags) -> KeyChord.Modifiers {
        var modifiers: KeyChord.Modifiers = []
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        return modifiers
    }

    private static func isVoiceCancelInput(_ input: ShortcutCaptureInput) -> Bool {
        switch input {
        case let .keyDown(keyCode, _, _, isRepeat):
            return keyCode == 53 && !isRepeat
        case let .flagsChanged(keyCode, _, _, isDown):
            return keyCode == 63 && isDown
        default:
            return false
        }
    }

    private static func modifierInfo(
        for keyCode: UInt16
    ) -> (modifier: KeyChord.Modifiers, label: String, mask: CGEventFlags)? {
        switch keyCode {
        case 54, 55: return (.command, "⌘", .maskCommand)
        case 59, 62: return (.control, "⌃", .maskControl)
        case 58, 61: return (.option, "⌥", .maskAlternate)
        case 56, 60: return (.shift, "⇧", .maskShift)
        case 63: return ([], "Fn", .maskSecondaryFn)
        default: return nil
        }
    }
}

extension KeyChord {
    static func keyLabel(for event: CGEvent) -> String? {
        let fixed: [UInt16: String] = [
            36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Escape",
            76: "Enter", 115: "Home", 116: "Page Up", 117: "Forward Delete",
            119: "End", 121: "Page Down", 123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
            105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18",
            80: "F19", 90: "F20", 63: "Fn", 54: "⌘", 55: "⌘", 59: "⌃", 62: "⌃",
            58: "⌥", 61: "⌥", 56: "⇧", 60: "⇧"
        ]
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if let label = fixed[keyCode] { return label }
        guard let characters = NSEvent(cgEvent: event)?.charactersIgnoringModifiers,
              characters.count == 1,
              let scalar = characters.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(scalar)
        else {
            return nil
        }
        return characters.uppercased()
    }
}
