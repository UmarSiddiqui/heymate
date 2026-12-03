import AVFoundation
import Foundation
import Testing
@testable import HeyMate

@MainActor
struct VoiceDictationRecoveryTests {
    @Test func noMicrophoneStopsWithAClearMessageInsteadOfStartingAudio() {
        #expect(throws: SpeechToTextError.self) { try VoiceDictation.requireMicrophone([]) }
        do {
            try VoiceDictation.requireMicrophone([])
        } catch {
            #expect(error.localizedDescription == VoiceDictation.noMicrophoneMessage)
        }
        let headset = AudioInputDevice(id: "poly", name: "Poly V4320", audioDeviceID: 42)
        #expect(throws: Never.self) { try VoiceDictation.requireMicrophone([headset]) }
    }

    @Test(arguments: [false, true])
    func connectionDropSavesPartialWithoutSubmitting(releaseBeforeDrop: Bool) async throws {
        let capture = Capture()
        await capture.begin()
        let handlers = try #require(capture.provider.handlers)
        handlers.onPartial("Please add the second item")
        if releaseBeforeDrop { capture.recorder.finishShortcutDictation() }
        handlers.onError(URLError(.networkConnectionLost))
        handlers.onFinal("late completion")
        await capture.waitForEnd()

        #expect(capture.recovered == ["Please add the second item"])
        #expect(capture.submissions.isEmpty)
        #expect(capture.provider.session.finished == releaseBeforeDrop)
        #expect(capture.provider.session.cancelled)
    }

    @Test(arguments: ["Please add the second item tomorrow", ""])
    func microphoneDropFinalizesBufferedAudioOrKeepsPartial(finalText: String) async throws {
        let capture = Capture()
        await capture.begin()
        let handlers = try #require(capture.provider.handlers)
        handlers.onPartial("Please add the second item")
        capture.microphone.available = false
        capture.recorder.reopenMicrophoneAfterDeviceChange()
        capture.recorder.finishShortcutDictation()
        #expect(capture.recorder.isFinalizingTranscript)
        #expect(capture.provider.session.finished)
        handlers.onFinal(finalText)
        await capture.waitForEnd()

        #expect(capture.recovered == [finalText.isEmpty ? "Please add the second item" : finalText])
        #expect(capture.submissions.isEmpty)
        #expect(capture.recorder.lastErrorMessage?.contains("microphone") == true)
        #expect(capture.provider.session.cancelled)
    }

    @Test func microphoneSwitchKeepsRecordingWhenReopenSucceeds() async throws {
        let capture = Capture()
        await capture.begin()
        let handlers = try #require(capture.provider.handlers)
        handlers.onPartial("Please add the second item")
        capture.recorder.reopenMicrophoneAfterDeviceChange()
        #expect(capture.microphone.starts == 2)
        #expect(capture.recorder.isRecordingFromKeyboardShortcut)
        #expect(!capture.provider.session.finished)
        capture.recorder.finishShortcutDictation()
        handlers.onFinal("Please add the second item tomorrow")
        await capture.waitForEnd()

        #expect(capture.recovered.isEmpty)
        #expect(capture.submissions == ["Please add the second item tomorrow"])
    }

    @Test func emptyInterruptionLeavesNoTranscriptToAppend() async throws {
        let capture = Capture()
        await capture.begin()
        let handlers = try #require(capture.provider.handlers)
        handlers.onError(URLError(.networkConnectionLost))
        await capture.waitForEnd()

        #expect(capture.recovered == [""])
        #expect(capture.submissions.isEmpty)
    }

    @Test(arguments: [false, true])
    func interruptionRetainsSpeechThatTriggeredIt(firstResultIsFinal: Bool) async throws {
        let capture = Capture()
        await capture.begin { text in
            if !text.isEmpty { capture.recorder.finishShortcutDictation() }
        }
        let handlers = try #require(capture.provider.handlers)
        if firstResultIsFinal { handlers.onFinal("Wait a moment") }
        else { handlers.onPartial("Wait a moment") }
        let deadline = ContinuousClock.now + .seconds(1)
        while !capture.provider.session.finished && .now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(capture.provider.session.finished)
        handlers.onFinal("")
        await capture.waitForEnd()
        #expect(capture.submissions == ["Wait a moment"])
    }
}

@MainActor
private final class Capture {
    let provider = SimulatedTranscription()
    let microphone = SimulatedMicrophone()
    let recorder: VoiceDictation
    var recovered: [String] = []
    var submissions: [String] = []

    init() {
        recorder = VoiceDictation(provider: provider, simulatedMicrophone: microphone.start)
    }

    func begin(onTranscriptUpdate: @escaping (String) -> Void = { _ in }) async {
        await recorder.beginShortcutDictation(
            existingDraft: "",
            onMicrophoneStarted: {},
            onDraftChange: { _ in Issue.record("Interrupted shortcut should use its recovery handler") },
            onInterrupted: { text, _ in self.recovered.append(text) },
            onTranscriptUpdate: onTranscriptUpdate,
            onSubmit: { self.submissions.append($0) }
        )
    }

    func waitForEnd() async {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(1)
        while recorder.isDictationInProgress, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(!recorder.isDictationInProgress)
        await Task.yield()
    }
}

@MainActor
private final class SimulatedMicrophone {
    var available = true
    var starts = 0

    func start() throws {
        starts += 1
        if !available { throw SpeechToTextError(message: "Microphone unavailable") }
    }
}

@MainActor
private final class SimulatedTranscription: SpeechToTextProvider {
    let displayName = "Test transcription"
    let needsSpeechRecognitionPermission = false
    let isConfigured = true
    let unavailableExplanation: String? = nil
    let session = SimulatedTranscriptionSession()
    var handlers: TranscriptionHandlers?

    func openSession(keyterms: [String], handlers: TranscriptionHandlers) async throws -> any LiveTranscriptionSession {
        self.handlers = handlers
        return session
    }
}

private nonisolated final class SimulatedTranscriptionSession: LiveTranscriptionSession, @unchecked Sendable {
    let finalTranscriptTimeout: TimeInterval = 2
    var finished = false
    var cancelled = false

    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish() { finished = true }
    func cancel() { cancelled = true }
}
