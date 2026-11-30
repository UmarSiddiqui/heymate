//
//  VoiceProviders.swift
//  HeyMate
//
//  Listen (speech-to-text) and Speak (text-to-speech) choices for the
//  Models settings page. Independent of the brain (Claude / OpenCode).
//
//  Local voice is the default. ElevenLabs is optional under Advanced.
//  Retired Mac raw values remain readable for preference migration.
//

import Foundation
import Speech

enum DictationLanguage {
    static let automatic = "auto"
    static let preferenceKey = "dictationLanguageIdentifier"
    static let parakeetCodes = Set("bg hr cs da nl en et fi fr de el hu it lv lt mt pl pt ro ru sk sl es sv uk".split(separator: " ").map(String.init))
    // Scribe v2's published ISO 639-3 language hints.
    private static let scribeCodes = Set(("afr amh ara hye asm ast aze bel ben bos bul mya yue cat ceb nya hrv ces dan nld eng est fil fin fra ful glg lug kat deu ell guj hau heb hin hun isl ibo ind gle ita jpn jav kea kan kaz khm kor kur kir lao lav lin lit luo ltz mkd msa mal mlt zho mri mar mon nep nso nor oci ori pus fas pol por pan ron rus srp sna snd sin slk slv som spa swa swe tam tgk tel tha tur ukr umb urd uzb vie cym wol xho zul").split(separator: " ").map(String.init))

    static var selected: String { UserDefaults.standard.string(forKey: preferenceKey) ?? automatic }

    static func baseCode(for identifier: String) -> String {
        Locale(identifier: identifier).language.languageCode?.identifier(.alpha2) ?? identifier
    }

    static func scribeCode(for identifier: String) -> String? {
        let code = Locale(identifier: identifier).language.languageCode?.identifier(.alpha3)
        if code == "nob" || code == "nno" { return "nor" }
        return code.flatMap { scribeCodes.contains($0) ? $0 : nil }
    }

    static func options(for provider: VoiceListenProvider) -> [String] {
        if provider == .elevenLabs { return Array(scribeCodes) }
        let macLocales = SFSpeechRecognizer.supportedLocales().map { $0.identifier(.bcp47) }
        return Array(parakeetCodes.union(macLocales))
    }

    static func title(for identifier: String) -> String {
        guard identifier != automatic else { return "Automatic" }
        let locale = Locale(identifier: identifier)
        return Locale.current.localizedString(forIdentifier: locale.identifier) ?? identifier
    }
}

enum VoiceListenProvider: String, CaseIterable, Hashable {
    case elevenLabs = "elevenlabs"
    case onDevice = "parakeet"
    case apple

    var displayName: String {
        switch self {
        case .elevenLabs: return "ElevenLabs"
        case .onDevice: return "On-device"
        case .apple: return "Mac"
        }
    }

    var isSelectable: Bool {
        switch self {
        case .elevenLabs:
            return ElevenLabsCredentials.isAvailable
        case .onDevice:
            return ParakeetEngine.modelsAreInstalled()
        case .apple:
            return true
        }
    }

    /// Stored values from builds that offered AssemblyAI or OpenAI. Both
    /// were cloud picks, so they land on the cloud option; the factory falls
    /// back further if no ElevenLabs key is set.
    private static let retiredRawValues: Set<String> = ["assemblyai", "openai"]

    static func resolved(
        storedRawValue: String?,
        bundleRawValue: String?
    ) -> VoiceListenProvider {
        for candidateRawValue in [storedRawValue, bundleRawValue] {
            guard let normalizedRawValue = candidateRawValue?.lowercased() else { continue }
            if let provider = VoiceListenProvider(rawValue: normalizedRawValue) {
                return provider == .apple ? .onDevice : provider
            }
            if retiredRawValues.contains(normalizedRawValue) {
                return .elevenLabs
            }
        }
        return .onDevice
    }

    static func fromUserDefaults() -> VoiceListenProvider {
        resolved(
            storedRawValue: UserDefaults.standard.string(
                forKey: CompanionManager.listenPreferenceKey
            ),
            bundleRawValue: AppBundleConfiguration.stringValue(
                forKey: "VoiceTranscriptionProvider"
            )
        )
    }
}

enum VoiceSpeakProvider: String, CaseIterable, Hashable {
    case elevenLabs = "elevenlabs"
    case onDevice = "kokoro" // Persisted identifier retained across the Phonon migration.
    /// Raw value kept from earlier builds, so stored choices
    /// carry over. It picks the best installed voice automatically.
    case macOS = "macos"

    var displayName: String {
        switch self {
        case .elevenLabs: return "ElevenLabs"
        case .onDevice: return "On-device"
        case .macOS: return "Mac voice"
        }
    }

    var isSelectable: Bool {
        switch self {
        case .elevenLabs:
            return ElevenLabsCredentials.isAvailable
        case .onDevice:
            return PhononEngine.modelsAreInstalled()
        case .macOS:
            return true
        }
    }

    static func resolved(
        storedRawValue: String?,
        bundleRawValue: String?
    ) -> VoiceSpeakProvider {
        if let storedRawValue,
           let stored = VoiceSpeakProvider(rawValue: storedRawValue.lowercased()) {
            return stored == .macOS ? .onDevice : stored
        }
        if let bundleRawValue,
           let bundle = VoiceSpeakProvider(rawValue: bundleRawValue.lowercased()) {
            return bundle == .macOS ? .onDevice : bundle
        }
        return .onDevice
    }

    static func fromUserDefaults() -> VoiceSpeakProvider {
        resolved(
            storedRawValue: UserDefaults.standard.string(
                forKey: CompanionManager.speakPreferenceKey
            ),
            bundleRawValue: AppBundleConfiguration.stringValue(
                forKey: "VoiceSpeakProvider"
            )
        )
    }
}
