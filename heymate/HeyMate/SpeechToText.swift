//
//  SpeechToText.swift
//  HeyMate
//
//  The seam between voice capture and the engines that turn speech into
//  text. `VoiceDictation` owns the microphone and talks only to these two
//  protocols, so ElevenLabs, the on-device model and Apple Speech are
//  interchangeable and a failing engine can be swapped mid-press.
//

import AVFoundation
import Foundation

/// What a live session reports back. Handlers may be called from any thread;
/// the receiver hops to its own actor.
nonisolated struct TranscriptionHandlers {
    /// The best transcript so far, in full (not a delta).
    let onPartial: (String) -> Void
    /// The finished transcript. Called at most once per session.
    let onFinal: (String) -> Void
    let onError: (Error) -> Void
}

nonisolated protocol LiveTranscriptionSession: AnyObject, Sendable {
    /// How long to wait for `onFinal` after `finish()` before giving up and
    /// using the latest partial instead.
    var finalTranscriptTimeout: TimeInterval { get }
    /// Called on the audio thread, in capture order.
    func append(_ buffer: AVAudioPCMBuffer)
    /// No more audio is coming; produce the final transcript.
    func finish()
    func cancel()
}

protocol SpeechToTextProvider {
    var displayName: String { get }
    var needsSpeechRecognitionPermission: Bool { get }
    var isConfigured: Bool { get }
    /// Why the provider cannot run right now, phrased for Settings.
    var unavailableExplanation: String? { get }

    /// Opens a session that is ready to take audio. Throws if the engine
    /// cannot start, so the caller can fall back before the user speaks.
    @MainActor func openSession(
        keyterms: [String],
        handlers: TranscriptionHandlers
    ) async throws -> any LiveTranscriptionSession
}

nonisolated struct SpeechToTextError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum SpeechToTextProviders {
    static func preferred() -> any SpeechToTextProvider {
        let provider = resolve(VoiceListenProvider.fromUserDefaults(), language: DictationLanguage.selected)
        HeyMateLog.log("🎙️ Transcription: using \(provider.displayName)")
        return provider
    }

    /// Whether the engine this choice opens is Apple's speech recognizer,
    /// the only one that needs the Speech Recognition permission. Setup asks
    /// for that permission only when this is true.
    static func needsSpeechRecognitionPermission(
        for choice: VoiceListenProvider = VoiceListenProvider.fromUserDefaults(), language: String = DictationLanguage.selected
    ) -> Bool {
        resolve(choice, language: language).needsSpeechRecognitionPermission
    }

    /// The chosen provider when it is set up, otherwise the best offline one.
    static func resolve(_ choice: VoiceListenProvider, language: String = DictationLanguage.automatic) -> any SpeechToTextProvider {
        if choice == .elevenLabs, ElevenLabsCredentials.isAvailable {
            let hint = DictationLanguage.scribeCode(for: language)
            if language == DictationLanguage.automatic || hint != nil {
                return ElevenLabsScribeTranscriptionProvider(languageIdentifier: language)
            }
        }
        return offlineFallback(language: language)
    }

    /// Local voice stays selected while its automatic download prepares.
    static func offlineFallback(language: String = DictationLanguage.automatic) -> any SpeechToTextProvider {
        if language == DictationLanguage.automatic { return ParakeetTranscriptionProvider() }
        let code = DictationLanguage.baseCode(for: language)
        let apple = AppleSpeechTranscriptionProvider(languageIdentifier: language)
        guard DictationLanguage.parakeetCodes.contains(code) else { return apple }
        if Locale(identifier: language).region != nil, apple.isConfigured { return apple }
        return ParakeetTranscriptionProvider(languageCode: code)
    }

    /// A different engine to try when `provider` failed to start, or nil
    /// when there is nothing left to fall back to.
    static func fallback(after provider: any SpeechToTextProvider) -> (any SpeechToTextProvider)? {
        guard let scribe = provider as? ElevenLabsScribeTranscriptionProvider else { return nil }
        let local = offlineFallback(language: scribe.languageIdentifier)
        return local.isConfigured ? local : nil
    }
}
