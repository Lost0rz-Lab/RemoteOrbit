// AudioPipe sends decoded ATVV PCM into RemoteOrbit Mic 2ch. The remote
// controller is the only microphone source; RemoteOrbit itself never opens
// the Mac/external microphone.
//
// ATVV Int16 PCM → CoreAudio IOProc → RemoteOrbit Mic 2ch

import AudioToolbox
import CoreAudio
import Darwin
import Foundation

final class AudioPipe: NSObject {
    static let shared = AudioPipe()

    // RemoteOrbit owns a fresh audio namespace. The installer moves old
    // project drivers into a recoverable backup, so runtime never silently
    // attaches to an inherited legacy endpoint.
    private static let targetDeviceNames = ["RemoteOrbit Mic 2ch"]
    private static let outputSampleRate: Double = 48_000
    /// Structural transport capacity only. The ring starts empty; this is
    /// not a startup reserve or a jitter/playout threshold.
    static let pcmRingCapacityFrames = 96_000
    /// The remote's decoded ATVV signal is intentionally quiet. Add roughly
    /// +26 dB and use a soft limiter so a nearby speaker does not hard-clip.
    private static let remoteGain: Float = 20.0

    static let defaultReceiverReadinessMaxHoldNanoseconds: UInt64 = 320_000_000
    static let receiverHoldMaxSafeBufferedFrames: Int = 36_000
    static let defaultOutputDrainSafetyTimeout: TimeInterval = 1.5

    private let stateLock = NSLock()
    private let halLifecycleLock = NSLock()
    private let halListenerQueue = DispatchQueue(
        label: "com.lost0rz.RemoteOrbit.audio-hal",
        qos: .userInitiated
    )
    private var remoteActive = false
    private var remoteCandidateActive = false
    private var inputPreparedForNextActivation = false
    private var receiverHoldDeadlineNanoseconds: Int64 = 0
    private var lastResampleInputSample: Float?
    private var feedFloatScratch: [Float] = []
    private var resampledFloatScratch: [Float] = []
    // ATVV starts sending PCM before VoicePressCoordinator crosses the hold
    // guard. Keep only a short pre-roll so the first syllable is not lost.
    private var pendingRemotePrebuffer: [Int16] = []
    private let remotePrebufferLimit = 16_000
    private var outputDeviceID: AudioDeviceID?
    private var outputIOProcID: AudioDeviceIOProcID?
    private var outputDeviceName: String?
    private var outputDeviceReady = false
    private var deviceIsAliveListenerDeviceID: AudioDeviceID?
    private var deviceIsAliveListenerBlock: AudioObjectPropertyListenerBlock?
    private var hardwareDevicesListenerBlock: AudioObjectPropertyListenerBlock?
    private let outputRing = FixedCapacityPCMFrameRing(
        capacity: AudioPipe.pcmRingCapacityFrames
    )
    private let playoutReserve = AudioPipePlayoutReserve()
    private let realtimeDiagnostics = AudioPipeRealtimeDiagnostics()
    private var remoteOutputDrainWaiter: (() -> Void)?
    private var remoteOutputDrainWaiterGeneration: UInt64 = 0
    private var outputDrainTimeoutWorkItem: DispatchWorkItem?
    private let outputDrainSignal = DispatchSemaphore(value: 0)
    private let outputDrainMonitorQueue = DispatchQueue(
        label: "com.lost0rz.RemoteOrbit.audio-drain",
        qos: .userInteractive
    )
    private let outputDrainTimeoutQueue = DispatchQueue(
        label: "com.lost0rz.RemoteOrbit.audio-drain-timeout",
        qos: .userInteractive
    )
    private var outputDrainMonitorStarted = false
    private var scheduledRemoteBuffers = 0
    private var scheduledPeak: Float = 0
    private var lastIdleMeterAt: TimeInterval = 0
    private var diagnosticsCumulative = AudioPipeDiagnosticsCounters()
    private var diagnosticsWindow = AudioPipeDiagnosticsCounters()
    private var diagnosticsTimer: Timer?
    private var remoteDiagnosticsActive = false
    private var remoteDiagnosticsSawActiveRoute = false
    private var longTermPrimaryTrace = FixedCapacityObservationTrace(
        frontCapacity: 64,
        recentCapacity: 512,
        incidentProducer: .audioPipe
    )
    private var longTermSecondaryTrace = FixedCapacityObservationTrace(
        frontCapacity: 64,
        recentCapacity: 512,
        incidentProducer: .audioPipe
    )
    private var longTermPrimaryTraceIsActive = true
    private var mainQueueResponsivenessProbe: MainQueueResponsivenessProbe?
    private var continuityRenderLedger: AudioContinuityRenderLedger?
    private var lastRemoteSubmittedMonotonicNanoseconds: UInt64?
    private var diagnosticStreamIdentity: UInt64 = 0
    private var diagnosticObservationSequence: UInt64 = 0

    private override init() {
        super.init()

        if !RuntimeEnvironment.isRunningTests {
            registerHardwareDevicesListener()
            if let output = Self.findOutputDevice() {
                startOutputDevice(output.id, name: output.name)
                SystemAudioDeviceManager.applyPreferredInputSelection()
            } else {
                print(
                    "[AUDIO] ⚠️ 找不到语音输出设备；已查找: "
                        + Self.targetDeviceNames.joined(separator: ", ")
                        + "，请确认 RemoteOrbitAudio.driver 已安装"
                )
            }
        }

        DiagnosticsRuntimeGate.shared.observe { [weak self] enabled in
            self?.updateDiagnosticsTimer(enabled: enabled)
            if !enabled {
                self?.stopDiagnosticLifecycleForGate()
            }
        }
    }

    deinit {
        unregisterHardwareDevicesListener()
        halLifecycleLock.lock()
        unregisterDeviceIsAliveListenerLocked()
        halLifecycleLock.unlock()
    }

    // MARK: - public

    static var installedOutputDeviceName: String? {
        findOutputDevice()?.name
    }

    /// A device can exist in CoreAudio while this process has failed to
    /// create/start its IOProc. Expose the process-level readiness separately
    /// so the menu bar does not report a green voice path in that state.
    var isOutputReady: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return outputDeviceReady
    }

    /// Number of output frames still waiting for the CoreAudio render
    /// callback. This is used to sequence the final Option-up safely.
    var queuedOutputFrames: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return outputRing.queuedFrames
    }

    var diagnosticLifecycleActiveForTesting: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return remoteDiagnosticsActive
    }

    var mainQueueProbeActiveForTesting: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return mainQueueResponsivenessProbe != nil
    }

    func beginRemoteAudioDiagnostics(
        continuityContext: AudioContinuityCaptureContext? = nil
    ) {
        guard DiagnosticsRuntimeGate.shared.isEnabled else { return }
        realtimeDiagnostics.endDiagnosticsAndWait()
        DiagnosticOutputBoundaryClock.shared.reset()
        // AUDIO_START can precede HID. Establish the shared observability
        // generation before this producer can publish any pre-HID evidence;
        // a later HID binding is intentionally not a reset boundary.
        LongTermIncidentCoordinator.shared.beginCaptureIfNeeded()
        let nextContinuityLedger = continuityContext.map {
            AudioContinuityRenderLedger(capture: $0)
        }
        let nextMainQueueProbe = MainQueueResponsivenessProbe(
            sampleIntervalNanoseconds: 50_000_000,
            onMaterialLag: { [weak self] in
                self?.markLongTermMaterialAnomaly(trigger: .mainQueueLag)
            }
        )
        let previousMainQueueProbe: MainQueueResponsivenessProbe?
        stateLock.lock()
        flushRealtimeEvidenceLocked()
        previousMainQueueProbe = mainQueueResponsivenessProbe
        if longTermPrimaryTraceIsActive {
            longTermPrimaryTrace.reset()
        } else {
            longTermSecondaryTrace.reset()
        }
        diagnosticStreamIdentity = 0
        diagnosticObservationSequence = 0
        mainQueueResponsivenessProbe = nextMainQueueProbe
        let currentDepth = outputRing.queuedFrames
        remoteDiagnosticsActive = true
        remoteDiagnosticsSawActiveRoute = remoteActive
        continuityRenderLedger = nextContinuityLedger
        diagnosticsCumulative.reset(currentQueueDepthFrames: currentDepth)
        diagnosticsWindow.reset(currentQueueDepthFrames: currentDepth)
        realtimeDiagnostics.beginDiagnostics(remoteActive: remoteActive)
        stateLock.unlock()
        _ = previousMainQueueProbe?.stop()
        nextMainQueueProbe.start()
    }

    /// Bind a live AUDIO_START capture to the matching HID session without
    /// scanning or reallocating its fixed-capacity render storage. A capture
    /// can be bound only once and only by its exact transport identity.
    @discardableResult
    func bindRemoteAudioDiagnostics(
        captureID: UUID,
        session: AudioContinuitySessionContext
    ) -> Bool {
        guard DiagnosticsRuntimeGate.shared.isEnabled else { return false }
        stateLock.lock()
        defer { stateLock.unlock() }
        guard remoteDiagnosticsActive else { return false }
        return continuityRenderLedger?.bind(
            captureID: captureID,
            session: session
        ) ?? false
    }

    func setDiagnosticStreamIdentity(_ streamIdentity: UInt64) {
        guard DiagnosticsRuntimeGate.shared.isEnabled else { return }
        stateLock.lock()
        diagnosticStreamIdentity = streamIdentity
        stateLock.unlock()
    }

    func endRemoteAudioDiagnostics() -> AudioContinuityRenderSnapshot? {
        guard DiagnosticsRuntimeGate.shared.isEnabled else {
            stopDiagnosticLifecycleForGate()
            return nil
        }
        realtimeDiagnostics.endDiagnosticsAndWait()
        stateLock.lock()
        flushRealtimeEvidenceLocked()
        let detachedContinuityLedger = continuityRenderLedger
        continuityRenderLedger = nil
        remoteDiagnosticsActive = false
        remoteDiagnosticsSawActiveRoute = false
        stateLock.unlock()
        return detachedContinuityLedger?.snapshot()
    }

    func takeLongTermObservationSnapshot() -> LongTermAudioObservationSnapshot {
        guard DiagnosticsRuntimeGate.shared.isEnabled else {
            stopDiagnosticLifecycleForGate()
            return LongTermAudioObservationSnapshot(
                trace: .empty,
                mainQueueLag: .empty
            )
        }
        let detachedTrace: FixedCapacityObservationTrace
        let probe: MainQueueResponsivenessProbe?
        stateLock.lock()
        flushRealtimeEvidenceLocked()
        if longTermPrimaryTraceIsActive {
            detachedTrace = longTermPrimaryTrace
            longTermPrimaryTrace = longTermSecondaryTrace
            longTermSecondaryTrace = detachedTrace
        } else {
            detachedTrace = longTermSecondaryTrace
            longTermSecondaryTrace = detachedTrace
        }
        var synchronizedTrace = detachedTrace
        synchronizedTrace.synchronizeIncidentWithCoordinator()
        longTermPrimaryTrace.reset()
        longTermPrimaryTraceIsActive = true
        probe = mainQueueResponsivenessProbe
        mainQueueResponsivenessProbe = nil
        stateLock.unlock()

        return LongTermAudioObservationSnapshot(
            trace: synchronizedTrace.snapshot(),
            mainQueueLag: probe?.stop() ?? .empty
        )
    }

    func takeAudioDiagnosticsSnapshot(
        resettingWindow: Bool = false
    ) -> AudioPipeDiagnosticsSnapshot {
        stateLock.lock()
        flushRealtimeEvidenceLocked()
        let totalDepth = outputRing.queuedFrames
        let currentDepth = outputRing.queuedFrames
        let counters = resettingWindow ? diagnosticsWindow : diagnosticsCumulative
        let realtimeSnapshot = realtimeDiagnostics.snapshot(reset: resettingWindow)
        var mergedCounters = counters
        mergedCounters.mergeRealtime(realtimeSnapshot)
        let snapshot = mergedCounters.snapshot(
            remoteActive: remoteActive,
            currentQueueDepthFrames: currentDepth,
            audioQueueDepthFrames: totalDepth,
            pendingRemoteFrames: outputRing.queuedFrames,
            sampleRate: Self.outputSampleRate,
            reserve: playoutReserve.snapshot(
                at: P1A4MonotonicClock.nowNanoseconds()
            ),
            lastRemoteSubmittedMonotonicNanoseconds:
                lastRemoteSubmittedMonotonicNanoseconds,
            lastRemoteRenderedMonotonicNanoseconds:
                realtimeSnapshot.lastRemoteRenderedMonotonicNanoseconds
        )
        if resettingWindow {
            diagnosticsWindow.reset(currentQueueDepthFrames: currentDepth)
        }
        stateLock.unlock()
        return snapshot
    }

    func restartOutputDevice() {
        stop()
        recoverOutputDeviceIfNeeded()
        if !isOutputReady {
            print("[AUDIO] 补装后仍未发现语音输出设备")
        }
    }

    /// Re-open the virtual microphone only when the process is currently not
    /// ready. This is intentionally a no-op during normal operation, but lets
    /// the menu's “刷新设备列表” action recover a driver that appeared after
    /// launch without rebuilding the app or restarting CoreAudio again.
    func recoverOutputDeviceIfNeeded() {
        halLifecycleLock.lock()
        stateLock.lock()
        let alreadyReady = outputDeviceReady
        stateLock.unlock()
        guard !alreadyReady,
              let output = Self.findOutputDevice() else {
            halLifecycleLock.unlock()
            return
        }
        startOutputDeviceLocked(output.id, name: output.name)
        stateLock.lock()
        let recovered = outputDeviceReady
        let active = remoteActive
        if recovered && active {
            realtimeDiagnostics.setRemoteActive(true)
        }
        stateLock.unlock()
        halLifecycleLock.unlock()

        if recovered {
            if active {
                _ = SystemAudioDeviceManager.selectRemoteOrbitInputForVoice()
            } else {
                SystemAudioDeviceManager.applyPreferredInputSelection()
            }
        }
    }

    func beginRemoteCandidate(replacingExisting: Bool = false) {
        stateLock.lock()
        guard replacingExisting || !remoteCandidateActive else {
            stateLock.unlock()
            return
        }
        remoteCandidateActive = true
        pendingRemotePrebuffer.removeAll(keepingCapacity: true)
        stateLock.unlock()
    }

    /// Append PCM for a live pre-HID physical transport epoch without
    /// consulting the active output route. This is the candidate-only ingress
    /// used while a previous session's output tail is still rendering.
    func feedCandidate(samples: [Int16]) {
        guard !samples.isEmpty else { return }
        stateLock.lock()
        guard remoteCandidateActive else {
            stateLock.unlock()
            return
        }
        pendingRemotePrebuffer.append(contentsOf: samples)
        if pendingRemotePrebuffer.count > remotePrebufferLimit {
            pendingRemotePrebuffer.removeFirst(
                pendingRemotePrebuffer.count - remotePrebufferLimit
            )
        }
        stateLock.unlock()
    }

    var pendingRemoteCandidateSamplesForTesting: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return pendingRemotePrebuffer.count
    }

    func endRemoteCandidate() {
        stateLock.lock()
        remoteCandidateActive = false
        pendingRemotePrebuffer.removeAll(keepingCapacity: true)
        stateLock.unlock()
    }

    /// True only when the remote route is inactive and no output frames are
    /// waiting for the CoreAudio render callback.
    static func isOutputDrained(remoteActive: Bool, queuedFrames: Int) -> Bool {
        !remoteActive && queuedFrames <= 0
    }

    /// Complete on the main queue after already queued output has rendered.
    /// The caller owns session identity validation for the completion.
    func waitForOutputDrain(
        timeout: TimeInterval = AudioPipe.defaultOutputDrainSafetyTimeout,
        requiresReadyOutputDevice: Bool = !RuntimeEnvironment.isRunningTests,
        completion: @escaping () -> Void
    ) {
        stateLock.lock()
        if requiresReadyOutputDevice && !outputDeviceReady {
            remoteOutputDrainWaiterGeneration &+= 1
            outputDrainTimeoutWorkItem?.cancel()
            outputDrainTimeoutWorkItem = nil
            remoteOutputDrainWaiter = nil
            outputRing.reset()
            playoutReserve.reset(at: P1A4MonotonicClock.nowNanoseconds())
            lastResampleInputSample = nil
            realtimeDiagnostics.setDrainWaiterRequested(false)
            stateLock.unlock()

            VoiceTimingLogger.recordQueueEmpty(
                timestampNanoseconds: P1A4MonotonicClock.nowNanoseconds()
            )
            DispatchQueue.main.async(execute: completion)
            return
        }

        let queuedFrames = outputRing.queuedFrames
        let drained = Self.isOutputDrained(
            remoteActive: remoteActive,
            queuedFrames: queuedFrames
        )
        var scheduledTimeoutWorkItem: DispatchWorkItem?
        if !drained {
            remoteOutputDrainWaiterGeneration &+= 1
            let generation = remoteOutputDrainWaiterGeneration
            outputDrainTimeoutWorkItem?.cancel()
            outputDrainTimeoutWorkItem = nil
            remoteOutputDrainWaiter = completion
            realtimeDiagnostics.setDrainWaiterRequested(true)
            if timeout > 0 {
                let work = DispatchWorkItem { [weak self] in
                    self?.forceCompleteOutputDrain(
                        expectedGeneration: generation,
                        reason: "timeout"
                    )
                }
                outputDrainTimeoutWorkItem = work
                scheduledTimeoutWorkItem = work
            }
        } else {
            remoteOutputDrainWaiterGeneration &+= 1
            outputDrainTimeoutWorkItem?.cancel()
            outputDrainTimeoutWorkItem = nil
            remoteOutputDrainWaiter = nil
            realtimeDiagnostics.setDrainWaiterRequested(false)
        }
        stateLock.unlock()

        if drained {
            VoiceTimingLogger.recordQueueEmpty(
                timestampNanoseconds: P1A4MonotonicClock.nowNanoseconds()
            )
            DispatchQueue.main.async(execute: completion)
        } else {
            if let scheduledTimeoutWorkItem {
                outputDrainTimeoutQueue.asyncAfter(
                    deadline: .now() + timeout,
                    execute: scheduledTimeoutWorkItem
                )
            }
            startOutputDrainMonitorIfNeeded()
        }
    }

    func feed(samples: [Int16], inputSampleRate: Double = 16_000) {
        guard !samples.isEmpty else { return }
        stateLock.lock()
        let active = remoteActive
        if !active {
            if remoteCandidateActive {
                pendingRemotePrebuffer.append(contentsOf: samples)
                if pendingRemotePrebuffer.count > remotePrebufferLimit {
                    pendingRemotePrebuffer.removeFirst(
                        pendingRemotePrebuffer.count - remotePrebufferLimit
                    )
                }
            }
            stateLock.unlock()
            return
        }
        guard outputDeviceReady || RuntimeEnvironment.isRunningTests else {
            stateLock.unlock()
            return
        }
        guard inputSampleRate > 0 else {
            stateLock.unlock()
            return
        }
        feedFloatScratch.removeAll(keepingCapacity: true)
        if feedFloatScratch.capacity < samples.count {
            feedFloatScratch.reserveCapacity(samples.count)
        }
        for sample in samples {
            let amplified = Float(sample) / 32768.0 * Self.remoteGain
            feedFloatScratch.append(Float(tanh(Double(amplified))))
        }
        var previousSample = lastResampleInputSample
        Self.resample(
            feedFloatScratch,
            from: inputSampleRate,
            to: Self.outputSampleRate,
            previousSample: &previousSample,
            into: &resampledFloatScratch
        )
        lastResampleInputSample = previousSample
        guard !resampledFloatScratch.isEmpty else {
            stateLock.unlock()
            return
        }
        scheduleLocked(resampledSamples: resampledFloatScratch)
        stateLock.unlock()
    }

    func prepareRemoteInputSelectionForVoice() {
        stateLock.lock()
        inputPreparedForNextActivation = true
        stateLock.unlock()
        guard !RuntimeEnvironment.isRunningTests else { return }
        _ = SystemAudioDeviceManager.selectRemoteOrbitInputForVoice()
        DiagnosticRuntimeHealthRegistry.shared.recordSelectedInputIdentity(
            SystemAudioDeviceManager.defaultInputStableIdentifier
        )
    }

    func cancelPreparedRemoteInputSelection() {
        stateLock.lock()
        inputPreparedForNextActivation = false
        stateLock.unlock()
        releaseReceiverReadinessHold()
    }

    var isInputPreparedForNextActivationForTesting: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return inputPreparedForNextActivation
    }

    func armReceiverReadinessHold(
        nowNanoseconds: UInt64 = P1A4MonotonicClock.nowNanoseconds(),
        maxHoldNanoseconds: UInt64 = AudioPipe.defaultReceiverReadinessMaxHoldNanoseconds
    ) {
        let deadline = Int64(min(nowNanoseconds &+ maxHoldNanoseconds, UInt64(Int64.max)))
        atomicStore64(deadline, to: &receiverHoldDeadlineNanoseconds)
    }

    func releaseReceiverReadinessHold() {
        atomicStore64(0, to: &receiverHoldDeadlineNanoseconds)
    }

    func noteRemoteTransportStopReceived() {
        realtimeDiagnostics.setRemoteTransportStopping(true)
    }

    var isReceiverReadinessHoldArmedForTesting: Bool {
        atomicLoad64(&receiverHoldDeadlineNanoseconds) > 0
    }

    var hasDrainWaiterRequestedForTesting: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return realtimeDiagnostics.hasDrainWaiterRequested()
    }

    @discardableResult
    func setRemoteActive(_ active: Bool) -> Int {
        var prebufferCount = 0
        var alreadyPrepared = false
        stateLock.lock()
        remoteActive = active
        if active {
            var prebuffer: [Int16] = []
            alreadyPrepared = inputPreparedForNextActivation
            inputPreparedForNextActivation = false
            // A new voice session must never inherit a previous session's
            // samples. On deactivation, however, keep the already queued
            // frames alive so the BLE tail-drain window can render them.
            AudioPipeRemoteActivationTransition.perform(
                withdrawRealtimeActive: {
                    realtimeDiagnostics.setRemoteActive(false)
                },
                clearPriorDrainWaiter: {
                    remoteOutputDrainWaiterGeneration &+= 1
                    outputDrainTimeoutWorkItem?.cancel()
                    outputDrainTimeoutWorkItem = nil
                    remoteOutputDrainWaiter = nil
                    realtimeDiagnostics.setDrainWaiterRequested(false)
                },
                resetOutputRing: {
                    outputRing.reset()
                },
                resetPlayoutReserve: {
                    playoutReserve.reset(at: P1A4MonotonicClock.nowNanoseconds())
                },
                resetSessionBookkeeping: {
                    lastRemoteSubmittedMonotonicNanoseconds = nil
                    lastResampleInputSample = nil
                    prebuffer = pendingRemotePrebuffer
                    pendingRemotePrebuffer.removeAll(keepingCapacity: true)
                },
                publishRealtimeActive: {
                    realtimeDiagnostics.setRemoteActive(true)
                    if remoteDiagnosticsActive {
                        remoteDiagnosticsSawActiveRoute = true
                    }
                }
            )
            prebufferCount = prebuffer.count
            // Flush and schedule any prebuffer while still holding stateLock so
            // concurrent live feed() calls on bleQueue cannot interleave ahead of it.
            if !prebuffer.isEmpty, (outputDeviceReady || RuntimeEnvironment.isRunningTests) {
                feedFloatScratch.removeAll(keepingCapacity: true)
                if feedFloatScratch.capacity < prebuffer.count {
                    feedFloatScratch.reserveCapacity(prebuffer.count)
                }
                for sample in prebuffer {
                    let amplified = Float(sample) / 32768.0 * Self.remoteGain
                    feedFloatScratch.append(Float(tanh(Double(amplified))))
                }
                var previousSample = lastResampleInputSample
                Self.resample(
                    feedFloatScratch,
                    from: 16_000,
                    to: Self.outputSampleRate,
                    previousSample: &previousSample,
                    into: &resampledFloatScratch
                )
                lastResampleInputSample = previousSample
                if !resampledFloatScratch.isEmpty {
                    scheduleLocked(resampledSamples: resampledFloatScratch)
                }
            }
        } else {
            inputPreparedForNextActivation = false
            realtimeDiagnostics.setRemoteActive(false)
            // A replacement physical candidate may already own this
            // prebuffer while A's route is being retired. Only discard a
            // candidate when the candidate owner has explicitly ended it.
            if !remoteCandidateActive {
                pendingRemotePrebuffer.removeAll(keepingCapacity: true)
            }
        }
        stateLock.unlock()
        if !active {
            releaseReceiverReadinessHold()
        }
        DiagnosticRuntimeHealthRegistry.shared.setBool("audio_pipe_remote_active", active)
        if active, !alreadyPrepared, !RuntimeEnvironment.isRunningTests {
            // A target app can cache the physical microphone selected in its
            // own audio session. Re-assert the bridge as the app-facing input
            // at the exact remote-voice transition, before the synthetic
            // Option-down opens the speech UI. This does not change the
            // user's saved preferred input; the direct voice lifecycle
            // restores that preference only after the final output drain.
            _ = SystemAudioDeviceManager.selectRemoteOrbitInputForVoice()
            DiagnosticRuntimeHealthRegistry.shared.recordSelectedInputIdentity(
                SystemAudioDeviceManager.defaultInputStableIdentifier
            )
        }
        print(active
            ? "[AUDIO] 输入切换 → 遥控器麦克风"
            : "[AUDIO] 输入切换 → 等待下一次遥控器语音输入")

        if active, prebufferCount > 0 {
            print("[AUDIO] 远程语音预缓冲已补入: \(prebufferCount) samples")
        }

        return prebufferCount
    }

    /// Release the HAL callback before the process exits. BlackHole-derived
    /// drivers can leave coreaudiod waiting on a stale client when the process
    /// is killed while an IOProc is still registered.
    func stop() {
        diagnosticsTimer?.invalidate()
        diagnosticsTimer = nil

        halLifecycleLock.lock()
        unregisterDeviceIsAliveListenerLocked()
        if let deviceID = outputDeviceID, let ioProcID = outputIOProcID {
            let stopStatus = AudioDeviceStop(deviceID, ioProcID)
            let destroyStatus = AudioDeviceDestroyIOProcID(deviceID, ioProcID)
            print(
                "[AUDIO] \(outputDeviceName ?? "语音输出") IOProc 已释放: " +
                "stop=\(stopStatus), destroy=\(destroyStatus)"
            )
        }
        outputIOProcID = nil
        outputDeviceID = nil
        outputDeviceName = nil
        stateLock.lock()
        outputDeviceReady = false
        inputPreparedForNextActivation = false
        lastResampleInputSample = nil
        outputRing.reset()
        realtimeDiagnostics.setRemoteActive(false)
        realtimeDiagnostics.setDrainWaiterRequested(false)
        remoteOutputDrainWaiterGeneration &+= 1
        outputDrainTimeoutWorkItem?.cancel()
        outputDrainTimeoutWorkItem = nil
        remoteOutputDrainWaiter = nil
        stateLock.unlock()
        halLifecycleLock.unlock()
        releaseReceiverReadinessHold()
        DiagnosticRuntimeHealthRegistry.shared.markOutputDevice(ready: false, identity: nil)
        endRemoteCandidate()
    }

    // MARK: - playback

    private func schedule(
        monoSamples: [Float],
        sampleRate: Double
    ) {
        guard !monoSamples.isEmpty, sampleRate > 0 else { return }

        stateLock.lock()
        guard remoteActive else {
            stateLock.unlock()
            return
        }
        var previousSample = lastResampleInputSample
        Self.resample(
            monoSamples,
            from: sampleRate,
            to: Self.outputSampleRate,
            previousSample: &previousSample,
            into: &resampledFloatScratch
        )
        lastResampleInputSample = previousSample
        guard !resampledFloatScratch.isEmpty else {
            stateLock.unlock()
            return
        }
        scheduleLocked(resampledSamples: resampledFloatScratch)
        stateLock.unlock()
    }

    private func scheduleLocked(resampledSamples resampled: [Float]) {
        let remoteQueueBeforeSubmission = outputRing.queuedFrames
        let writeResult = outputRing.write(resampled)
        scheduledRemoteBuffers += 1
        if writeResult.acceptedFrames > 0, remoteDiagnosticsActive {
            diagnosticsCumulative.recordSubmittedRemoteFrames(
                writeResult.acceptedFrames
            )
            diagnosticsWindow.recordSubmittedRemoteFrames(
                writeResult.acceptedFrames
            )
        }
        if writeResult.droppedFrames > 0, remoteDiagnosticsActive {
            diagnosticsCumulative.recordOverflow(writeResult.droppedFrames)
            diagnosticsWindow.recordOverflow(writeResult.droppedFrames)
            if VoiceTimingLogger.continuityEvidenceEnabled {
                continuityRenderLedger?.recordOverflow(
                    timestampNanoseconds: P1A4MonotonicClock.nowNanoseconds(),
                    frames: writeResult.droppedFrames
                )
            }
        }
        if writeResult.acceptedFrames > 0 {
            let submissionTimestamp = P1A4MonotonicClock.nowNanoseconds()
            lastRemoteSubmittedMonotonicNanoseconds = submissionTimestamp
            if remoteDiagnosticsActive {
                appendLongTermObservationLocked(
                    LongTermObservationPoint(
                        timestampNanoseconds: submissionTimestamp,
                        kind: .pcmSubmitted,
                        requestedFrames: UInt64(writeResult.acceptedFrames),
                        filledFrames: UInt64(writeResult.acceptedFrames),
                        unfilledFrames: 0,
                        queueDepthFrames: UInt64(
                            max(0, writeResult.remoteQueueDepthAfterFrames)
                        ),
                        byteOrSampleCount: UInt64(writeResult.acceptedFrames),
                        marker: .active,
                        queueDepthBeforeFrames: UInt64(
                            max(0, remoteQueueBeforeSubmission)
                        )
                    )
                )
                if VoiceTimingLogger.continuityEvidenceEnabled {
                    continuityRenderLedger?.recordSubmitted(
                        timestampNanoseconds: submissionTimestamp,
                        frames: writeResult.acceptedFrames,
                        queueDepthFrames: writeResult.remoteQueueDepthAfterFrames
                    )
                }
            }
        }
        var peak = scheduledPeak
        for sample in resampled {
            let magnitude = abs(sample)
            if magnitude > peak {
                peak = magnitude
            }
        }
        scheduledPeak = peak
        recordQueueDepthLocked(outputRing.queuedFrames)
    }

    static func resample(
        _ input: [Float],
        from inputRate: Double,
        to outputRate: Double,
        previousSample: inout Float?
    ) -> [Float] {
        var output: [Float] = []
        resample(
            input,
            from: inputRate,
            to: outputRate,
            previousSample: &previousSample,
            into: &output
        )
        return output
    }

    private static func resample(
        _ input: [Float],
        from inputRate: Double,
        to outputRate: Double,
        previousSample: inout Float?,
        into output: inout [Float]
    ) {
        output.removeAll(keepingCapacity: true)
        guard !input.isEmpty else { return }
        if abs(inputRate - outputRate) < 1 {
            previousSample = input.last
            output.append(contentsOf: input)
            return
        }
        let ratio = outputRate / inputRate
        let outputCount = max(1, Int((Double(input.count) * ratio).rounded(.down)))
        if output.capacity < outputCount {
            output.reserveCapacity(outputCount)
        }
        let prev = previousSample ?? input[0]
        for index in 0..<outputCount {
            let position = Double(index + 1) / ratio
            let lowerIndex = min(Int(position), input.count)
            let upperIndex = min(lowerIndex + 1, input.count)
            let s0 = lowerIndex == 0 ? prev : input[lowerIndex - 1]
            let s1 = upperIndex == 0 ? prev : input[upperIndex - 1]
            let fraction = Float(position - Double(lowerIndex))
            output.append(s0 + (s1 - s0) * fraction)
        }
        previousSample = input.last
    }

    // MARK: - CoreAudio direct output

    private func startOutputDevice(_ deviceID: AudioDeviceID, name: String) {
        halLifecycleLock.lock()
        startOutputDeviceLocked(deviceID, name: name)
        halLifecycleLock.unlock()
    }

    private func startOutputDeviceLocked(_ deviceID: AudioDeviceID, name: String) {
        unregisterDeviceIsAliveListenerLocked()
        var ioProcID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(
            &ioProcID,
            deviceID,
            nil
        ) { [weak self] _, _, _, outputData, _ in
            self?.render(outputData)
        }
        guard createStatus == noErr, let ioProcID else {
            DiagnosticRuntimeHealthRegistry.shared.markOutputDevice(ready: false, identity: name)
            print("[AUDIO] ⚠️ 创建 RemoteOrbit IOProc 失败: OSStatus=\(createStatus)")
            return
        }

        let startStatus = AudioDeviceStart(deviceID, ioProcID)
        guard startStatus == noErr else {
            DiagnosticRuntimeHealthRegistry.shared.markOutputDevice(ready: false, identity: name)
            AudioDeviceDestroyIOProcID(deviceID, ioProcID)
            print("[AUDIO] ⚠️ 启动 RemoteOrbit IOProc 失败: OSStatus=\(startStatus)")
            return
        }

        outputDeviceID = deviceID
        outputIOProcID = ioProcID
        outputDeviceName = name
        stateLock.lock()
        outputDeviceReady = true
        stateLock.unlock()
        registerDeviceIsAliveListenerLocked(deviceID: deviceID)
        DiagnosticRuntimeHealthRegistry.shared.markOutputDevice(ready: true, identity: name)
        print("[AUDIO] \(name) IOProc 已启动: id=\(deviceID), 48000 Hz stereo")
    }

    func render(_ outputData: UnsafeMutablePointer<AudioBufferList>) {
        renderAtTimestamp(outputData, nowNanoseconds: P1A4MonotonicClock.nowNanoseconds())
    }

    private func renderAtTimestamp(
        _ outputData: UnsafeMutablePointer<AudioBufferList>,
        nowNanoseconds renderTimestamp: UInt64
    ) {
        let buffers = UnsafeMutableAudioBufferListPointer(outputData)
        guard let first = buffers.first else { return }
        let firstChannels = max(1, Int(first.mNumberChannels))
        let frameCount = Int(first.mDataByteSize) /
            MemoryLayout<Float>.size /
            firstChannels
        guard frameCount > 0 else { return }

        let remoteActive = realtimeDiagnostics.currentRemoteActive()
        let remoteWasActive = realtimeDiagnostics.currentRemoteWasActive()
        let diagnosticsActive = realtimeDiagnostics.beginRenderDiagnosticsIfActive()
        let currentDepth = outputRing.queuedFrames
        let holdingForReceiver = isHoldingForReceiverReadiness(
            remoteActive: remoteActive,
            queuedFrames: currentDepth,
            nowNanoseconds: renderTimestamp
        )
        let reserveDecision: AudioPipePlayoutReserveDecision = holdingForReceiver
            ? .wait
            : playoutReserve.decision(
                remoteActive: remoteActive,
                queuedFrames: currentDepth,
                now: renderTimestamp
            )
        let readResult: AudioPipePCMReadResult
        if reserveDecision == .wait {
            readResult = outputRing.writeReserveSilence(
                into: outputData,
                requestedFrames: frameCount
            )
        } else {
            readResult = outputRing.read(
                into: outputData,
                requestedFrames: frameCount
            )
        }
        let effectiveRemoteActiveForAccounting = remoteActive
            && !(realtimeDiagnostics.isRemoteTransportStopping()
                && readResult.remoteQueueDepthBeforeFrames < frameCount)
        let renderAccounting = AudioPipeRenderAccounting.measure(
            requestedFrames: frameCount,
            availableRemoteFrames: readResult.remoteQueueDepthBeforeFrames,
            pendingRemoteFrames: readResult.remoteQueueDepthBeforeFrames,
            remoteActive: effectiveRemoteActiveForAccounting,
            remoteWasActive: remoteWasActive || remoteActive,
            reserveWaiting: reserveDecision == .wait
        )
        realtimeDiagnostics.recordMeter(
            filledFrames: readResult.filledFrames,
            peak: readResult.peak
        )
        if diagnosticsActive {
            realtimeDiagnostics.recordRender(
                renderAccounting,
                requestedFrames: frameCount,
                readResult: readResult,
                remoteWasActive: remoteWasActive,
                timestampNanoseconds: renderTimestamp
            )
            realtimeDiagnostics.endRenderDiagnostics()
        }

        if diagnosticsActive,
           readResult.remoteFramesConsumed > 0,
           readResult.peak > 0 {
            DiagnosticOutputBoundaryClock.shared.record(
                timestampNanoseconds: renderTimestamp
            )
        }
        if !remoteActive,
           readResult.queueDepthAfterFrames == 0,
           realtimeDiagnostics.hasDrainWaiterRequested() {
            outputDrainSignal.signal()
        }
    }

    private func recordQueueDepthLocked(_ pendingRemoteFrames: Int) {
        guard remoteDiagnosticsActive else { return }
        diagnosticsCumulative.recordQueueDepth(pendingRemoteFrames)
        diagnosticsWindow.recordQueueDepth(pendingRemoteFrames)
    }

    private func flushRealtimeEvidenceLocked() {
        realtimeDiagnostics.drainObservations { [weak self] observation in
            guard let self else { return }
            let marker = self.longTermMarker(for: observation.marker)
            switch observation.kind {
            case .render:
                self.appendLongTermObservationLocked(
                    LongTermObservationPoint(
                        timestampNanoseconds: observation.timestampNanoseconds,
                        kind: .render,
                        requestedFrames: UInt64(max(0, observation.requestedFrames)),
                        filledFrames: UInt64(max(0, observation.filledFrames)),
                        unfilledFrames: UInt64(max(0, observation.unfilledFrames)),
                        queueDepthFrames: UInt64(max(0, observation.queueDepthAfterFrames)),
                        byteOrSampleCount: UInt64(max(0, observation.byteOrSampleCount)),
                        marker: marker,
                        queueDepthBeforeFrames: UInt64(
                            max(0, observation.queueDepthBeforeFrames)
                        )
                    )
                )
                if VoiceTimingLogger.continuityEvidenceEnabled {
                    self.continuityRenderLedger?.recordRender(
                        timestampNanoseconds: observation.timestampNanoseconds,
                        accounting: self.renderAccounting(for: observation),
                        queueDepthBefore: observation.queueDepthBeforeFrames,
                        queueDepthAfter: observation.queueDepthAfterFrames
                    )
                }
            case .queueStarvation:
                self.appendLongTermObservationLocked(
                    LongTermObservationPoint(
                        timestampNanoseconds: observation.timestampNanoseconds,
                        kind: .queueStarvation,
                        requestedFrames: UInt64(max(0, observation.requestedFrames)),
                        filledFrames: UInt64(max(0, observation.filledFrames)),
                        unfilledFrames: UInt64(max(0, observation.unfilledFrames)),
                        queueDepthFrames: UInt64(max(0, observation.queueDepthAfterFrames)),
                        byteOrSampleCount: UInt64(max(0, observation.byteOrSampleCount)),
                        marker: marker,
                        queueDepthBeforeFrames: UInt64(
                            max(0, observation.queueDepthBeforeFrames)
                        )
                    )
                )
                if observation.byteOrSampleCount > 0 {
                    self.markLongTermMaterialAnomalyLocked(
                        trigger: .renderStarvation,
                        timestampNanoseconds: observation.timestampNanoseconds
                    )
                }
            }
        }

        let markers = realtimeDiagnostics.markers()
        if markers.droppedObservationCount > 0 {
            markLongTermMaterialAnomalyLocked(trigger: .traceDrop)
        }
    }

    private func longTermMarker(
        for rawValue: Int32
    ) -> LongTermObservationSemanticMarker {
        switch rawValue {
        case 0, 4: return .active
        case 1: return .tail
        default: return .unclassified
        }
    }

    private func renderAccounting(
        for observation: AudioPipeRealtimeObservation
    ) -> AudioPipeRenderAccounting {
        switch observation.marker {
        case 4:
            return AudioPipeRenderAccounting(
                state: .reserveWait,
                accounted: false,
                activeRequestedFrames: 0,
                activeFilledFrames: 0,
                activeUnderrunFrames: 0,
                activeUnderrunCallbacks: 0,
                tailRenderedFrames: 0,
                tailEmptyCallbacks: 0,
                idleRenderCallbacks: 0
            )
        case 0:
            return AudioPipeRenderAccounting(
                state: .activeRemote,
                accounted: true,
                activeRequestedFrames: observation.requestedFrames,
                activeFilledFrames: observation.filledFrames,
                activeUnderrunFrames: observation.unfilledFrames,
                activeUnderrunCallbacks: observation.unfilledFrames > 0 ? 1 : 0,
                tailRenderedFrames: 0,
                tailEmptyCallbacks: 0,
                idleRenderCallbacks: 0
            )
        case 1:
            return AudioPipeRenderAccounting(
                state: .tailDrain,
                accounted: true,
                activeRequestedFrames: 0,
                activeFilledFrames: 0,
                activeUnderrunFrames: 0,
                activeUnderrunCallbacks: 0,
                tailRenderedFrames: observation.filledFrames,
                tailEmptyCallbacks: observation.filledFrames == 0 ? 1 : 0,
                idleRenderCallbacks: 0
            )
        default:
            return AudioPipeRenderAccounting(
                state: .idle,
                accounted: false,
                activeRequestedFrames: 0,
                activeFilledFrames: 0,
                activeUnderrunFrames: 0,
                activeUnderrunCallbacks: 0,
                tailRenderedFrames: 0,
                tailEmptyCallbacks: 0,
                idleRenderCallbacks: 1
            )
        }
    }

    private func startOutputDrainMonitorIfNeeded() {
        stateLock.lock()
        guard !outputDrainMonitorStarted else {
            stateLock.unlock()
            return
        }
        outputDrainMonitorStarted = true
        stateLock.unlock()

        outputDrainMonitorQueue.async { [weak self] in
            guard let self else { return }
            while true {
                self.outputDrainSignal.wait()
                self.deliverOutputDrainIfReady()
            }
        }
    }

    private func deliverOutputDrainIfReady() {
        stateLock.lock()
        guard let completion = remoteOutputDrainWaiter,
              Self.isOutputDrained(
                  remoteActive: remoteActive,
                  queuedFrames: outputRing.queuedFrames
              ) else {
            stateLock.unlock()
            return
        }
        remoteOutputDrainWaiter = nil
        outputDrainTimeoutWorkItem?.cancel()
        outputDrainTimeoutWorkItem = nil
        realtimeDiagnostics.setDrainWaiterRequested(false)
        stateLock.unlock()

        VoiceTimingLogger.recordQueueEmpty(
            timestampNanoseconds: P1A4MonotonicClock.nowNanoseconds()
        )
        DispatchQueue.main.async(execute: completion)
    }

    private func forceCompleteOutputDrain(
        expectedGeneration: UInt64? = nil,
        reason: String
    ) {
        stateLock.lock()
        guard let completion = remoteOutputDrainWaiter else {
            stateLock.unlock()
            return
        }
        if let expectedGeneration,
           expectedGeneration != remoteOutputDrainWaiterGeneration {
            stateLock.unlock()
            return
        }
        let droppedFrames = outputRing.queuedFrames
        remoteOutputDrainWaiter = nil
        outputDrainTimeoutWorkItem?.cancel()
        outputDrainTimeoutWorkItem = nil
        realtimeDiagnostics.setDrainWaiterRequested(false)
        outputRing.reset()
        playoutReserve.reset(at: P1A4MonotonicClock.nowNanoseconds())
        lastResampleInputSample = nil
        stateLock.unlock()

        print(
            "[AUDIO] output drain forced complete reason=\(reason) "
                + "dropped_frames=\(droppedFrames)"
        )
        VoiceTimingLogger.recordQueueEmpty(
            timestampNanoseconds: P1A4MonotonicClock.nowNanoseconds()
        )
        DispatchQueue.main.async(execute: completion)
    }

    private func registerHardwareDevicesListener() {
        halLifecycleLock.lock()
        defer { halLifecycleLock.unlock() }
        guard hardwareDevicesListenerBlock == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleCoreAudioDevicesChanged()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            halListenerQueue,
            block
        )
        if status == noErr {
            hardwareDevicesListenerBlock = block
        } else {
            print("[AUDIO] ⚠️ 注册 CoreAudio 设备列表监听失败: OSStatus=\(status)")
        }
    }

    private func unregisterHardwareDevicesListener() {
        halLifecycleLock.lock()
        let block = hardwareDevicesListenerBlock
        hardwareDevicesListenerBlock = nil
        halLifecycleLock.unlock()
        guard let block else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            halListenerQueue,
            block
        )
    }

    private func registerDeviceIsAliveListenerLocked(deviceID: AudioDeviceID) {
        unregisterDeviceIsAliveListenerLocked()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleOutputDeviceAliveChanged(deviceID: deviceID)
        }
        let status = AudioObjectAddPropertyListenerBlock(
            deviceID,
            &address,
            halListenerQueue,
            block
        )
        if status == noErr {
            deviceIsAliveListenerDeviceID = deviceID
            deviceIsAliveListenerBlock = block
        } else {
            print("[AUDIO] ⚠️ 注册输出设备存活监听失败: OSStatus=\(status)")
        }
    }

    private func unregisterDeviceIsAliveListenerLocked() {
        guard let deviceID = deviceIsAliveListenerDeviceID,
              let block = deviceIsAliveListenerBlock else {
            deviceIsAliveListenerDeviceID = nil
            deviceIsAliveListenerBlock = nil
            return
        }
        deviceIsAliveListenerDeviceID = nil
        deviceIsAliveListenerBlock = nil
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectRemovePropertyListenerBlock(
            deviceID,
            &address,
            halListenerQueue,
            block
        )
    }

    private func handleOutputDeviceAliveChanged(deviceID: AudioDeviceID) {
        guard !Self.isDeviceAlive(deviceID) else { return }
        halLifecycleLock.lock()
        guard outputDeviceID == deviceID else {
            halLifecycleLock.unlock()
            return
        }
        markOutputDeviceDeadLocked(reason: "device_not_alive", destroyIOProc: true)
        halLifecycleLock.unlock()
        recoverOutputDeviceIfNeeded()
    }

    private func handleCoreAudioDevicesChanged() {
        halLifecycleLock.lock()
        if let currentID = outputDeviceID {
            let alive = Self.isDeviceAlive(currentID)
            let matchesCurrent = Self.findOutputDevice()?.id == currentID
            if !alive || !matchesCurrent {
                markOutputDeviceDeadLocked(reason: "coreaudio_devices_changed", destroyIOProc: true)
            }
        }
        halLifecycleLock.unlock()
        recoverOutputDeviceIfNeeded()
    }

    private func markOutputDeviceDeadLocked(reason: String, destroyIOProc: Bool) {
        unregisterDeviceIsAliveListenerLocked()
        if destroyIOProc, let deviceID = outputDeviceID, let ioProcID = outputIOProcID {
            _ = AudioDeviceStop(deviceID, ioProcID)
            _ = AudioDeviceDestroyIOProcID(deviceID, ioProcID)
        }
        outputIOProcID = nil
        outputDeviceID = nil
        outputDeviceName = nil
        stateLock.lock()
        outputDeviceReady = false
        inputPreparedForNextActivation = false
        lastResampleInputSample = nil
        realtimeDiagnostics.setRemoteActive(false)
        stateLock.unlock()
        releaseReceiverReadinessHold()
        DiagnosticRuntimeHealthRegistry.shared.markOutputDevice(ready: false, identity: nil)
        forceCompleteOutputDrain(reason: reason)
    }

    private static func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &size,
            &alive
        )
        return status == noErr && alive != 0
    }

    private func appendLongTermObservationLocked(_ point: LongTermObservationPoint) {
        diagnosticObservationSequence &+= 1
        let attributedPoint = LongTermObservationPoint(
            timestampNanoseconds: point.timestampNanoseconds,
            kind: point.kind,
            requestedFrames: point.requestedFrames,
            filledFrames: point.filledFrames,
            unfilledFrames: point.unfilledFrames,
            queueDepthFrames: point.queueDepthAfterFrames,
            byteOrSampleCount: point.byteOrSampleCount,
            marker: point.marker,
            streamIdentity: point.streamIdentity == 0
                ? diagnosticStreamIdentity
                : point.streamIdentity,
            sequence: diagnosticObservationSequence,
            queueDepthBeforeFrames: point.queueDepthBeforeFrames,
            source: "audio_pipe"
        )
        let appended: Bool
        if longTermPrimaryTraceIsActive {
            appended = longTermPrimaryTrace.append(attributedPoint)
        } else {
            appended = longTermSecondaryTrace.append(attributedPoint)
        }
        if !appended {
            LongTermIncidentCoordinator.shared.trigger(
                producer: .audioPipe,
                kind: .traceDrop,
                timestampNanoseconds: attributedPoint.timestampNanoseconds
            )
            if longTermPrimaryTraceIsActive {
                longTermPrimaryTrace.synchronizeIncidentWithCoordinator()
            } else {
                longTermSecondaryTrace.synchronizeIncidentWithCoordinator()
            }
        }
    }

    private func markLongTermMaterialAnomalyLocked(
        trigger: LongTermIncidentTriggerKind,
        timestampNanoseconds: UInt64 = P1A4MonotonicClock.nowNanoseconds()
    ) {
        LongTermIncidentCoordinator.shared.trigger(
            producer: .audioPipe,
            kind: trigger,
            timestampNanoseconds: timestampNanoseconds
        )
        if longTermPrimaryTraceIsActive {
            longTermPrimaryTrace.synchronizeIncidentWithCoordinator()
        } else {
            longTermSecondaryTrace.synchronizeIncidentWithCoordinator()
        }
    }

    private func markLongTermMaterialAnomaly(
        trigger: LongTermIncidentTriggerKind
    ) {
        stateLock.lock()
        markLongTermMaterialAnomalyLocked(trigger: trigger)
        stateLock.unlock()
    }

    /// Test seam for the same bounded accounting used by the CoreAudio render
    /// callback. It exercises production observation semantics without faking a
    /// coordinator freeze or touching product audio behavior.
    func recordLongTermRenderObservationForTesting(
        timestampNanoseconds: UInt64,
        requestedFrames: UInt64,
        filledFrames: UInt64,
        unfilledFrames: UInt64,
        queueDepthFrames: UInt64,
        queueDepthBeforeFrames: UInt64? = nil,
        marker: LongTermObservationSemanticMarker = .active
    ) {
        stateLock.lock()
        guard remoteDiagnosticsActive else {
            stateLock.unlock()
            return
        }
        appendLongTermObservationLocked(
            LongTermObservationPoint(
                timestampNanoseconds: timestampNanoseconds,
                kind: .render,
                requestedFrames: requestedFrames,
                filledFrames: filledFrames,
                unfilledFrames: unfilledFrames,
                queueDepthFrames: queueDepthFrames,
                byteOrSampleCount: filledFrames,
                marker: marker,
                queueDepthBeforeFrames: queueDepthBeforeFrames
            )
        )
        if unfilledFrames > 0 {
            appendLongTermObservationLocked(
                LongTermObservationPoint(
                    timestampNanoseconds: timestampNanoseconds,
                    kind: .queueStarvation,
                    requestedFrames: requestedFrames,
                    filledFrames: filledFrames,
                    unfilledFrames: unfilledFrames,
                    queueDepthFrames: queueDepthFrames,
                    byteOrSampleCount: unfilledFrames,
                    marker: marker,
                    queueDepthBeforeFrames: queueDepthBeforeFrames
                )
            )
            markLongTermMaterialAnomalyLocked(
                trigger: .renderStarvation,
                timestampNanoseconds: timestampNanoseconds
            )
        }
        stateLock.unlock()
    }
    func renderForTesting(
        _ outputData: UnsafeMutablePointer<AudioBufferList>,
        nowNanoseconds: UInt64
    ) {
        renderAtTimestamp(outputData, nowNanoseconds: nowNanoseconds)
    }

    private func isHoldingForReceiverReadiness(
        remoteActive: Bool,
        queuedFrames: Int,
        nowNanoseconds: UInt64
    ) -> Bool {
        guard remoteActive else { return false }
        let deadline = atomicLoad64(&receiverHoldDeadlineNanoseconds)
        guard deadline > 0 else { return false }
        if nowNanoseconds >= UInt64(deadline)
            || queuedFrames >= Self.receiverHoldMaxSafeBufferedFrames {
            _ = OSAtomicCompareAndSwap64Barrier(deadline, 0, &receiverHoldDeadlineNanoseconds)
            return false
        }
        return true
    }

    private func atomicLoad64(_ value: UnsafeMutablePointer<Int64>) -> Int64 {
        OSAtomicAdd64Barrier(0, value)
    }

    private func atomicStore64(_ newValue: Int64, to value: UnsafeMutablePointer<Int64>) {
        while true {
            let oldValue = atomicLoad64(value)
            if OSAtomicCompareAndSwap64Barrier(oldValue, newValue, value) { return }
        }
    }

    private static func findOutputDevice() -> (id: AudioDeviceID, name: String)? {
        var propertySize: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &propertySize
        ) == noErr else { return nil }

        let count = Int(propertySize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address, 0, nil, &propertySize, &devices
        ) == noErr else { return nil }

        for id in devices where id != 0 {
            var nameRef: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var nameAddress = AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(
                id, &nameAddress, 0, nil, &nameSize, &nameRef
            ) == noErr else { continue }
            guard let name = nameRef?.takeRetainedValue() as String? else { continue }
            if let targetName = targetDeviceNames.first(where: {
                name.caseInsensitiveCompare($0) == .orderedSame
            }) {
                return (id: id, name: targetName)
            }
        }
        return nil
    }

    // MARK: - diagnostics

    private func startDiagnosticsTimer() {
        guard DiagnosticsRuntimeGate.shared.isEnabled, diagnosticsTimer == nil else { return }
        diagnosticsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) {
            [weak self] _ in
            guard let self else { return }
            self.stateLock.lock()
            let mode: String
            if self.remoteActive {
                mode = "remote"
            } else {
                mode = "idle"
            }
            let remoteBuffers = self.scheduledRemoteBuffers
            let peak = self.scheduledPeak
            let queuedFrames = self.outputRing.queuedFrames
            let now = ProcessInfo.processInfo.systemUptime
            let shouldPrint = DiagnosticAudioMeterCadence.shouldEmit(
                mode: mode,
                now: now,
                lastIdleEmission: self.lastIdleMeterAt
            )
            if mode == "idle", shouldPrint {
                self.lastIdleMeterAt = now
            }
            self.scheduledRemoteBuffers = 0
            self.scheduledPeak = 0
            self.stateLock.unlock()
            let meter = self.realtimeDiagnostics.takeMeterSnapshot(reset: true)
            guard shouldPrint else { return }
            print(String(
                format: "[AUDIO-METER] mode=%@ remoteBuffers=%d scheduledPeak=%.4f renders=%d renderedFrames=%d renderedPeak=%.4f queuedFrames=%d",
                mode,
                remoteBuffers,
                peak,
                meter.renderCallbackCount,
                meter.renderedFrames,
                meter.renderedPeak,
                queuedFrames
            ))
        }
    }

    private func updateDiagnosticsTimer(enabled: Bool) {
        let update = { [weak self] in
            guard let self else { return }
            if enabled {
                self.startDiagnosticsTimer()
            } else {
                self.diagnosticsTimer?.invalidate()
                self.diagnosticsTimer = nil
            }
        }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

    private func stopDiagnosticLifecycleForGate() {
        realtimeDiagnostics.endDiagnosticsAndWait()
        let probe: MainQueueResponsivenessProbe?
        stateLock.lock()
        probe = mainQueueResponsivenessProbe
        mainQueueResponsivenessProbe = nil
        continuityRenderLedger = nil
        remoteDiagnosticsActive = false
        remoteDiagnosticsSawActiveRoute = false
        diagnosticStreamIdentity = 0
        diagnosticObservationSequence = 0
        if longTermPrimaryTraceIsActive {
            longTermPrimaryTrace.reset()
        } else {
            longTermSecondaryTrace.reset()
        }
        stateLock.unlock()
        _ = probe?.stop()
    }
}

private extension AudioPipeDiagnosticsCounters {
    mutating func mergeRealtime(_ snapshot: AudioPipeRealtimeCounterSnapshot) {
        renderCallbackCount += snapshot.renderCallbackCount
        renderRequestedFrames += snapshot.renderRequestedFrames
        renderFilledFrames += snapshot.renderFilledFrames
        renderUnfilledFrames += snapshot.renderUnfilledFrames
        underrunCallbackCount += snapshot.underrunCallbackCount
        maxUnderrunFrames = max(maxUnderrunFrames, snapshot.maxUnderrunFrames)
        renderedRemoteFrames += snapshot.renderedRemoteFrames
        if let minDepth = snapshot.minQueueDepthFrames {
            minQueueDepthFrames = min(minQueueDepthFrames ?? minDepth, minDepth)
        }
        maxQueueDepthFrames = max(maxQueueDepthFrames, snapshot.maxQueueDepthFrames)
        tailRenderedFrames += snapshot.tailRenderedFrames
        tailEmptyCallbackCount += snapshot.tailEmptyCallbackCount
        idleRenderCallbackCount += snapshot.idleRenderCallbackCount
    }
}
