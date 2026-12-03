//
//  VoiceDictation.swift
//  HeyMate
//
//  Turns a held key or a held composer button into text. Owns the
//  microphone (AVAudioEngine), streams it to the selected speech-to-text
//  engine, falls back to an offline engine when that one can't start, and
//  hands the transcript to whoever started the utterance.
//
//  The microphone opens before the engine is ready: connecting to a cloud
//  engine takes a network round trip, and the first words would otherwise be
//  lost. Audio captured in that gap is queued and replayed into the session.
//

import Accelerate
import AppKit
import AVFoundation
import Combine
import CoreAudio
import Speech

@MainActor
final class VoiceDictation: ObservableObject {
    enum Trigger {
        case holdToTalkButton
        case keyboardShortcut
    }

    @Published private(set) var isPreparingToRecord = false
    @Published private(set) var isRecordingFromKeyboardShortcut = false
    @Published private(set) var isFinalizingTranscript = false
    @Published private(set) var currentAudioPowerLevel: CGFloat = 0
    @Published private(set) var transcriptionProviderDisplayName: String
    @Published var lastErrorMessage: String?

    var isDictationInProgress: Bool {
        isPreparingToRecord || isRecordingFromButton || isRecordingFromKeyboardShortcut || isFinalizingTranscript
    }

    /// Recognition hints sent with every utterance: names people say to
    /// HeyMate that generic models tend to mishear.
    private static let keyterms = [
        "HeyMate", "Codex", "Claude", "Anthropic", "OpenAI",
        "SwiftUI", "Xcode", "Vercel", "Next.js", "localhost"
    ]
    /// Words the user taught by correcting dictation come first: they are
    /// the ones this engine already got wrong.
    private static var currentKeyterms: [String] {
        let learned = DictationVocabulary.shared.keyterms
        return learned + keyterms.filter { !learned.contains($0) }
    }
    private static let defaultFinalTranscriptTimeout: TimeInterval = 2.4

    private var provider: any SpeechToTextProvider
    private let simulatedMicrophone: (() throws -> Void)?
    private let audioEngine = AVAudioEngine()
    /// Where live microphone buffers go while the mic is open. Kept so a
    /// device change mid-press can reopen capture into the same session.
    private var liveRouter: AudioBufferRouter?
    private var engineConfigurationObserver: NSObjectProtocol?
    private var isRecordingFromButton = false
    private var active: Utterance?
    /// Bumped by every start, stop and cancel, so a start still waiting on
    /// permissions can tell it has been overtaken.
    private var startGeneration = 0
    private var finalTranscriptDeadline: Task<Void, Never>?
    private var permissionRequest: Task<Bool, Never>?
    private var lastPermissionRequestEnded: Date?

    init(provider: (any SpeechToTextProvider)? = nil, simulatedMicrophone: (() throws -> Void)? = nil) {
        let selectedProvider = provider ?? SpeechToTextProviders.preferred()
        self.provider = selectedProvider
        self.simulatedMicrophone = simulatedMicrophone
        transcriptionProviderDisplayName = selectedProvider.displayName
    }

    func useProvider(_ provider: any SpeechToTextProvider) {
        guard !isDictationInProgress else { return }
        self.provider = provider
        transcriptionProviderDisplayName = provider.displayName
        HeyMateLog.log("🎙️ Transcription: switched to \(provider.displayName)")
    }

    // MARK: - Starting and stopping

    /// Hold-to-talk from the chat composer: releasing always submits.
    func beginHoldToTalk(
        existingDraft: String,
        onDraftChange: @escaping (String) -> Void,
        onInterrupted: @escaping (String, String) -> Void,
        onSubmit: @escaping (String) -> Void
    ) async {
        await begin(.holdToTalkButton, existingDraft: existingDraft, submitsWhenDone: true,
                    onMicrophoneStarted: {}, onDraftChange: onDraftChange,
                    onInterrupted: onInterrupted, onTranscriptUpdate: { _ in }, onSubmit: onSubmit)
    }

    /// A held global shortcut. Submits on release unless the user already
    /// had a draft going, in which case the words are added to the draft.
    func beginShortcutDictation(
        existingDraft: String,
        onMicrophoneStarted: () -> Void,
        onDraftChange: @escaping (String) -> Void,
        onInterrupted: @escaping (String, String) -> Void = { _, _ in },
        onTranscriptUpdate: @escaping (String) -> Void = { _ in },
        onSubmit: @escaping (String) -> Void
    ) async {
        let submitsWhenDone = existingDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        await begin(.keyboardShortcut, existingDraft: existingDraft, submitsWhenDone: submitsWhenDone,
                    onMicrophoneStarted: onMicrophoneStarted, onDraftChange: onDraftChange,
                    onInterrupted: onInterrupted, onTranscriptUpdate: onTranscriptUpdate, onSubmit: onSubmit)
    }

    func finishHoldToTalk() { finish(.holdToTalkButton) }
    func finishShortcutDictation() { finish(.keyboardShortcut) }

    /// Stops listening without submitting. With `keepingDraft`, whatever was
    /// heard so far is still written into the draft.
    func cancel(keepingDraft: Bool = true) {
        startGeneration += 1
        guard isDictationInProgress else { return }
        if keepingDraft, let active {
            active.onDraftChange(active.draft)
        }
        endUtterance()
    }

    private func begin(
        _ trigger: Trigger,
        existingDraft: String,
        submitsWhenDone: Bool,
        onMicrophoneStarted: () -> Void,
        onDraftChange: @escaping (String) -> Void,
        onInterrupted: @escaping (String, String) -> Void,
        onTranscriptUpdate: @escaping (String) -> Void,
        onSubmit: @escaping (String) -> Void
    ) async {
        guard !Task.isCancelled, !isDictationInProgress else { return }
        HeyMateLog.log("🎙️ VoiceDictation: start requested (\(trigger))")
        if provider is AppleSpeechTranscriptionProvider, let unavailable = provider.unavailableExplanation {
            lastErrorMessage = unavailable
            onInterrupted("", unavailable)
            return
        }

        startGeneration += 1
        let generation = startGeneration
        lastErrorMessage = nil
        isPreparingToRecord = true

        if simulatedMicrophone == nil, needsPermissionPrompt {
            // The system sheet only appears over an active app.
            NSApplication.shared.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .milliseconds(200))
        }

        guard generation == startGeneration else { return }
        let granted = !Task.isCancelled ? await ensureCapturePermissions() : false
        // An old permission request must never clear a newer press's state.
        guard generation == startGeneration else { return }
        guard granted, !Task.isCancelled else {
            HeyMateLog.log(Task.isCancelled
                ? "🎙️ VoiceDictation: start abandoned before recording began"
                : "🎙️ VoiceDictation: permissions missing or denied")
            isPreparingToRecord = false
            return
        }

        let utterance = Utterance(
            trigger: trigger,
            draftBefore: existingDraft,
            submitsWhenDone: submitsWhenDone,
            onDraftChange: onDraftChange,
            onInterrupted: onInterrupted,
            onTranscriptUpdate: onTranscriptUpdate,
            onSubmit: onSubmit
        )
        active = utterance
        currentAudioPowerLevel = 0

        do {
            try await startCapture(for: utterance) {
                isRecordingFromButton = trigger == .holdToTalkButton
                isRecordingFromKeyboardShortcut = trigger == .keyboardShortcut
                isPreparingToRecord = false
                HeyMateLog.log("🎙️ VoiceDictation: microphone started (\(trigger))")
                onMicrophoneStarted()
            }
        } catch {
            HeyMateLog.log("❌ VoiceDictation: couldn't start (\(provider.displayName)): \(error)")
            guard active === utterance else { return }
            recover(utterance, reason: Self.userFacingMessage(for: error, fallback: "Couldn't start voice input."))
        }
    }

    private func finish(_ trigger: Trigger, interruption: String? = nil) {
        startGeneration += 1
        guard let active, active.trigger == trigger else {
            isPreparingToRecord = false
            return
        }
        guard !isFinalizingTranscript else { return }
        active.interruption = interruption
        HeyMateLog.log("🎙️ VoiceDictation: stop requested (\(trigger))")

        // Finalizing goes up before recording comes down, so observers never
        // see a moment where neither is true. That gap read as an empty press
        // and dropped the companion to idle while the transcript was coming.
        isFinalizingTranscript = true
        isRecordingFromButton = false
        isRecordingFromKeyboardShortcut = false
        isPreparingToRecord = false
        active.isFinishing = true

        stopMicrophone()
        // A session still connecting is told to finish as soon as it attaches.
        active.session?.finish()

        let timeout = active.session?.finalTranscriptTimeout ?? Self.defaultFinalTranscriptTimeout
        finalTranscriptDeadline?.cancel()
        finalTranscriptDeadline = Task { [weak self, weak active] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, let active, self.active === active else { return }
            self.complete(active)
        }
    }

    // MARK: - Capture

    private func startCapture(for utterance: Utterance, onMicrophoneStarted: () -> Void) async throws {
        let router = AudioBufferRouter()
        try startMicrophone(feeding: router)
        onMicrophoneStarted()

        // Releasing the key cancels the caller's task. The transcription
        // session still needs to process the audio captured before release.
        let (session, displayName) = try await Task { try await self.openSession(for: utterance) }.value

        guard active === utterance else {
            // Cancelled while the engine was connecting.
            session.cancel()
            return
        }
        utterance.session = session
        transcriptionProviderDisplayName = displayName
        router.attach(session)
        if utterance.isFinishing { session.finish() }
        HeyMateLog.log("🎙️ VoiceDictation: \(transcriptionProviderDisplayName) ready, queued audio handed over")
    }

    /// Opens the selected engine, or for this one press an offline fallback
    /// when it can't start (offline, bad key, quota). The selection itself
    /// stays put, so the next press tries the chosen engine again.
    private func openSession(for utterance: Utterance) async throws -> (any LiveTranscriptionSession, String) {
        let provider = self.provider
        do {
            return (try await open(provider, for: utterance), provider.displayName)
        } catch {
            guard let fallback = SpeechToTextProviders.fallback(after: provider) else { throw error }
            HeyMateLog.log("⚠️ VoiceDictation: \(provider.displayName) failed to start (\(error.localizedDescription)), using \(fallback.displayName)")
            if fallback.needsSpeechRecognitionPermission {
                guard await requestSpeechRecognitionAccess() else { throw error }
            }
            return (try await open(fallback, for: utterance), fallback.displayName)
        }
    }

    private func open(
        _ provider: any SpeechToTextProvider,
        for utterance: Utterance
    ) async throws -> any LiveTranscriptionSession {
        HeyMateLog.log("🎙️ VoiceDictation: opening \(provider.displayName)")
        // Callbacks are tied to this utterance, so a late message from a
        // session that has been replaced or cancelled is ignored.
        let handlers = TranscriptionHandlers(
            onPartial: { [weak self, weak utterance] text in
                Task { @MainActor in
                    guard let self, let utterance else { return }
                    self.receiveTranscript(text, final: false, for: utterance)
                }
            },
            onFinal: { [weak self, weak utterance] text in
                Task { @MainActor in
                    guard let self, let utterance else { return }
                    self.receiveTranscript(text, final: true, for: utterance)
                }
            },
            onError: { [weak self, weak utterance] error in
                Task { @MainActor in
                    guard let self, let utterance, self.active === utterance else { return }
                    self.handleSessionError(error, in: utterance)
                }
            }
        )
        return try await provider.openSession(keyterms: Self.currentKeyterms, handlers: handlers)
    }

    private func receiveTranscript(_ text: String, final: Bool, for utterance: Utterance) {
        guard active === utterance else { return }
        let previous = utterance.heardTrimmed
        utterance.record(DictationVocabulary.shared.applyLearnedCorrections(to: text))
        if utterance.isFinishing {
            if final { complete(utterance) }
        } else if utterance.heardTrimmed != previous {
            // Some recognizers commit a segment before emitting a partial.
            // Report either kind of update while the microphone is open.
            utterance.onTranscriptUpdate(utterance.heardTrimmed)
        }
    }

    private func startMicrophone(feeding router: AudioBufferRouter) throws {
        if let simulatedMicrophone {
            try simulatedMicrophone()
            liveRouter = router
            return
        }
        // With no microphone at all (a Mac mini whose headset disconnected),
        // touching the engine's input node or tapping it raises an
        // Objective-C exception Swift can't catch, which froze dictation.
        // Check first and say what to do instead.
        try Self.requireMicrophone(AudioInputDeviceCatalog.availableInputDevices())
        let input = audioEngine.inputNode
        // The device has to be chosen before reading the format: switching
        // microphones changes sample rate and channel count, and a tap
        // installed with the old format makes the engine throw.
        selectPreferredInputDevice(on: input)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechToTextError(message: "No microphone input is available.")
        }
        let meter = AudioLevelMeter { [weak self] level in
            self?.publishAudioLevel(level)
        }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            router.append(buffer)
            meter.measure(buffer)
        }
        audioEngine.prepare()
        try audioEngine.start()
        liveRouter = router
        observeEngineConfigurationChanges()
    }

    static let noMicrophoneMessage = "No microphone is connected. Connect one, or pick one in System Settings > Sound > Input."

    static func requireMicrophone(_ devices: [AudioInputDevice]) throws {
        guard !devices.isEmpty else { throw SpeechToTextError(message: noMicrophoneMessage) }
    }

    private func stopMicrophone() {
        liveRouter = nil
        if let engineConfigurationObserver {
            NotificationCenter.default.removeObserver(engineConfigurationObserver)
            self.engineConfigurationObserver = nil
        }
        stopAudioEngine()
    }

    private func stopAudioEngine() {
        guard simulatedMicrophone == nil else { return }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
    }

    /// AirPods connecting, a USB mic unplugged or the system default input
    /// changing all stop the engine mid-press. Reopening on the new device
    /// keeps the press alive; the sessions resample per buffer, so a new
    /// sample rate is fine.
    private func observeEngineConfigurationChanges() {
        guard engineConfigurationObserver == nil else { return }
        engineConfigurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reopenMicrophoneAfterDeviceChange() }
        }
    }

    func reopenMicrophoneAfterDeviceChange() {
        guard let router = liveRouter, let active, !active.isFinishing else { return }
        HeyMateLog.log("🎙️ VoiceDictation: audio device changed mid-press, reopening the microphone")
        stopAudioEngine()
        do {
            try startMicrophone(feeding: router)
        } catch {
            HeyMateLog.log("❌ VoiceDictation: couldn't reopen the microphone after a device change: \(error)")
            // Give the provider a chance to decode audio it already received.
            finish(active.trigger, interruption: "The microphone disconnected and couldn't restart.")
        }
    }

    /// Points capture at the microphone chosen in Settings. Nil means the
    /// system default, which the engine already uses. A failure is logged
    /// and ignored: the default microphone beats no capture at all when the
    /// preferred one has been unplugged.
    private func selectPreferredInputDevice(on input: AVAudioInputNode) {
        guard var deviceID = AudioInputDeviceCatalog.resolvedAudioDeviceID(),
              let audioUnit = input.audioUnit else { return }
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            HeyMateLog.log("⚠️ VoiceDictation: couldn't select input device \(deviceID) (status \(status)), using the system default")
        }
    }

    private func publishAudioLevel(_ level: CGFloat) {
        // Rises instantly, falls off smoothly, so the waveform reads as speech.
        let smoothed = max(level, currentAudioPowerLevel * 0.72)
        guard abs(smoothed - currentAudioPowerLevel) > 0.002 else { return }
        currentAudioPowerLevel = smoothed
    }

    // MARK: - Ending

    private func handleSessionError(_ error: Error, in utterance: Utterance) {
        HeyMateLog.log("❌ VoiceDictation error (\(transcriptionProviderDisplayName)): \(error)")
        recover(utterance, reason: utterance.interruption
            ?? Self.userFacingMessage(for: error, fallback: "Dictation was interrupted."))
    }

    private func recover(_ utterance: Utterance, reason: String) {
        let transcript = utterance.heardTrimmed
        lastErrorMessage = reason
        endUtterance()
        utterance.onInterrupted(transcript, reason)
    }

    /// Delivers the utterance: submits it when it should, otherwise writes
    /// it into the draft.
    private func complete(_ utterance: Utterance) {
        guard active === utterance else { return }
        if let interruption = utterance.interruption {
            recover(utterance, reason: interruption)
            return
        }
        let draft = utterance.draft
        let heardSomething = !utterance.heardTrimmed.isEmpty
        endUtterance()

        if utterance.submitsWhenDone {
            if heardSomething { utterance.onSubmit(draft) }
        } else if !draft.isEmpty {
            utterance.onDraftChange(draft)
        }
    }

    private func endUtterance() {
        finalTranscriptDeadline?.cancel()
        finalTranscriptDeadline = nil
        stopMicrophone()
        active?.session?.cancel()
        active = nil
        startGeneration += 1
        isPreparingToRecord = false
        isRecordingFromButton = false
        isRecordingFromKeyboardShortcut = false
        isFinalizingTranscript = false
        currentAudioPowerLevel = 0
    }

    // MARK: - Permissions

    private func ensureCapturePermissions() async -> Bool {
        if simulatedMicrophone != nil { return true }
        return await ensurePermissions()
    }

    private var needsPermissionPrompt: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
            || (provider.needsSpeechRecognitionPermission
                && SFSpeechRecognizer.authorizationStatus() == .notDetermined)
    }

    /// One request at a time: overlapping requests can make macOS show the
    /// sheet twice, so rapid presses all wait on the same one. Right after a
    /// request, macOS can still briefly report "not determined" even though
    /// the user chose, so for a second the cached answer is trusted instead.
    private func ensurePermissions() async -> Bool {
        if let permissionRequest {
            return await permissionRequest.value
        }
        if let lastPermissionRequestEnded, Date().timeIntervalSince(lastPermissionRequestEnded) < 1 {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            guard !provider.needsSpeechRecognitionPermission else { return await requestPermissions() }
            return status != .denied && status != .restricted
        }

        let request = Task { await self.requestPermissions() }
        permissionRequest = request
        let granted = await request.value
        permissionRequest = nil
        lastPermissionRequestEnded = Date()
        return granted
    }

    private func requestPermissions() async -> Bool {
        guard await requestMicrophoneAccess() else {
            lastErrorMessage = "microphone permission is required for push to talk."
            return false
        }
        guard provider.needsSpeechRecognitionPermission else { return true }
        guard await requestSpeechRecognitionAccess() else {
            lastErrorMessage = "speech recognition permission is required for push to talk."
            return false
        }
        return true
    }

    private func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    private func requestSpeechRecognitionAccess() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        default:
            return false
        }
    }

    private static func userFacingMessage(for error: Error, fallback: String) -> String {
        let described = ((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isGeneric = described.isEmpty || described == "The operation couldn’t be completed."
        return isGeneric ? fallback : described
    }
}

/// One press: who started it, what was already in the draft, and what has
/// been heard so far.
@MainActor
private final class Utterance {
    let trigger: VoiceDictation.Trigger
    let draftBefore: String
    let submitsWhenDone: Bool
    let onDraftChange: (String) -> Void
    let onInterrupted: (String, String) -> Void
    let onTranscriptUpdate: (String) -> Void
    let onSubmit: (String) -> Void
    var session: (any LiveTranscriptionSession)?
    private var heard = ""
    var isFinishing = false
    var interruption: String?

    init(
        trigger: VoiceDictation.Trigger,
        draftBefore: String,
        submitsWhenDone: Bool,
        onDraftChange: @escaping (String) -> Void,
        onInterrupted: @escaping (String, String) -> Void,
        onTranscriptUpdate: @escaping (String) -> Void,
        onSubmit: @escaping (String) -> Void
    ) {
        self.trigger = trigger
        self.draftBefore = draftBefore
        self.submitsWhenDone = submitsWhenDone
        self.onDraftChange = onDraftChange
        self.onInterrupted = onInterrupted
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onSubmit = onSubmit
    }

    func record(_ transcript: String) {
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        heard = transcript
    }

    var heardTrimmed: String { heard.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The earlier draft with what was heard appended, one space between.
    var draft: String {
        let heard = heardTrimmed
        guard !heard.isEmpty else { return draftBefore }
        guard !draftBefore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return heard }
        let separator = draftBefore.hasSuffix(" ") || draftBefore.hasSuffix("\n") ? "" : " "
        return draftBefore + separator + heard
    }
}

/// Carries microphone buffers from the audio tap to the transcription
/// session. Until a session is attached, buffers are queued (capped at about
/// ten seconds) so speech from the moment the key went down isn't lost.
private nonisolated final class AudioBufferRouter: @unchecked Sendable {
    private static let maximumQueuedBuffers = 500

    private let lock = NSLock()
    private var session: (any LiveTranscriptionSession)?
    private var queued: [AVAudioPCMBuffer] = []

    /// Called on the audio thread.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if let session {
            lock.unlock()
            session.append(buffer)
            return
        }
        if queued.count < Self.maximumQueuedBuffers {
            queued.append(buffer)
        }
        lock.unlock()
    }

    /// Replays the queue in order, then routes live audio straight through.
    /// The lock isn't held while replaying, so the audio thread never waits
    /// on a conversion; buffers that arrive meanwhile are drained next pass.
    func attach(_ session: any LiveTranscriptionSession) {
        while true {
            lock.lock()
            if queued.isEmpty {
                self.session = session
                lock.unlock()
                return
            }
            let batch = queued
            queued.removeAll(keepingCapacity: true)
            lock.unlock()
            batch.forEach(session.append)
        }
    }
}

/// Microphone loudness for the waveform, measured on the audio thread with
/// vDSP and delivered to the main actor at most once per buffer.
nonisolated final class AudioLevelMeter: @unchecked Sendable {
    private let deliver: @MainActor (CGFloat) -> Void

    init(deliver: @escaping @MainActor (CGFloat) -> Void) {
        self.deliver = deliver
    }

    func measure(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(buffer.frameLength))
        let level = CGFloat(min(max(rms * 10.2, 0), 1))
        let deliver = self.deliver
        Task { @MainActor in deliver(level) }
    }
}
