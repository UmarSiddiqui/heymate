//
//  AppleSpeechTranscriptionProvider.swift
//  HeyMate
//
//  Apple's on-device speech recognizer for languages outside Parakeet.
//

import AVFoundation
import Foundation
import Speech

struct AppleSpeechTranscriptionProvider: SpeechToTextProvider {
    let displayName = "Apple Speech (on-device)"
    let needsSpeechRecognitionPermission = true
    let languageIdentifier: String

    var isConfigured: Bool { makeRecognizer()?.supportsOnDeviceRecognition == true }
    var unavailableExplanation: String? {
        guard !isConfigured else { return nil }
        let name = DictationLanguage.title(for: languageIdentifier)
        return "On-device speech recognition for \(name) is unavailable on this Mac. Choose another language or use ElevenLabs."
    }

    func openSession(
        keyterms: [String],
        handlers: TranscriptionHandlers
    ) async throws -> any LiveTranscriptionSession {
        guard let recognizer = makeRecognizer(), recognizer.supportsOnDeviceRecognition else {
            throw SpeechToTextError(message: unavailableExplanation ?? "On-device speech recognition is unavailable.")
        }
        guard recognizer.isAvailable else {
            throw SpeechToTextError(message: "Apple Speech is temporarily unavailable for this language.")
        }
        return AppleSpeechSession(recognizer: recognizer, keyterms: keyterms, handlers: handlers)
    }

    private func makeRecognizer() -> SFSpeechRecognizer? {
        let requested = Locale(identifier: languageIdentifier)
        let supported = SFSpeechRecognizer.supportedLocales()
        if let exact = supported.first(where: { $0.identifier(.bcp47) == requested.identifier(.bcp47) }) {
            return SFSpeechRecognizer(locale: exact)
        }
        guard requested.region == nil else { return nil }
        let sameLanguage = supported.filter { $0.language.languageCode == requested.language.languageCode }
        let ordered = sameLanguage.sorted { $0.identifier < $1.identifier }
        let current = ordered.first { $0.identifier(.bcp47) == Locale.current.identifier(.bcp47) }
        return ([current].compactMap { $0 } + ordered)
            .compactMap { SFSpeechRecognizer(locale: $0) }.first { $0.supportsOnDeviceRecognition }
    }
}

private nonisolated final class AppleSpeechSession: LiveTranscriptionSession, @unchecked Sendable {
    let finalTranscriptTimeout: TimeInterval = 1.8

    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let handlers: TranscriptionHandlers
    private var task: SFSpeechRecognitionTask?

    /// Guards the three fields below; the audio thread and Speech's callback
    /// queue both touch them.
    private let lock = NSLock()
    private var latestText = ""
    private var isFinishing = false
    private var hasDeliveredFinal = false

    init(recognizer: SFSpeechRecognizer, keyterms: [String], handlers: TranscriptionHandlers) {
        self.handlers = handlers
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        // Names the user is likely to say (mates, apps, products) are much
        // more often heard right when Speech is told about them up front.
        request.contextualStrings = keyterms
        request.requiresOnDeviceRecognition = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handle(result: result, error: error)
        }
    }

    deinit { task?.cancel() }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard !lock.withLock({ isFinishing }) else { return }
        request.append(buffer)
    }

    func finish() {
        let shouldEnd = lock.withLock { () -> Bool in
            defer { isFinishing = true }
            return !isFinishing
        }
        if shouldEnd { request.endAudio() }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result {
            let text = result.bestTranscription.formattedString
            lock.withLock { latestText = text }
            handlers.onPartial(text)
            if result.isFinal {
                deliverFinal(text)
                return
            }
        }
        guard let error else { return }

        // Speech often reports an error after endAudio() even though it
        // already heard everything; what it heard is still the answer.
        let (finishing, text) = lock.withLock { (isFinishing, latestText) }
        if finishing && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            deliverFinal(text)
        } else {
            handlers.onError(error)
        }
    }

    private func deliverFinal(_ text: String) {
        let isFirst = lock.withLock { () -> Bool in
            defer { hasDeliveredFinal = true }
            return !hasDeliveredFinal
        }
        if isFirst { handlers.onFinal(text) }
    }
}
