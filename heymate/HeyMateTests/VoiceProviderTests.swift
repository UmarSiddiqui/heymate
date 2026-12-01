//
//  VoiceProviderTests.swift
//  HeyMateTests
//
//  Models settings persist Listen (STT) and Speak (TTS) independently of
//  the brain. Stored preference wins; the Info.plist value is only the
//  factory default when nothing has been chosen yet.
//

import Foundation
import Speech
import Testing
@testable import HeyMate

struct VoiceProviderTests {

    @Test func listenStoredPreferenceWinsOverBundleDefault() {
        let resolved = VoiceListenProvider.resolved(
            storedRawValue: "parakeet",
            bundleRawValue: "apple"
        )
        #expect(resolved == .onDevice)
    }

    @Test func listenFallsBackToBundleWhenNothingIsStored() {
        let resolved = VoiceListenProvider.resolved(
            storedRawValue: nil,
            bundleRawValue: "elevenlabs"
        )
        #expect(resolved == .elevenLabs)
    }

    @Test func retiredCloudListenChoicesMoveToElevenLabs() {
        #expect(VoiceListenProvider.resolved(storedRawValue: "assemblyai", bundleRawValue: "apple") == .elevenLabs)
        #expect(VoiceListenProvider.resolved(storedRawValue: "openai", bundleRawValue: "apple") == .elevenLabs)
        #expect(VoiceListenProvider.resolved(storedRawValue: "AssemblyAI", bundleRawValue: nil) == .elevenLabs)
    }

    @Test func retiredMacPreferencesMigrateToLocal() {
        #expect(VoiceListenProvider.resolved(storedRawValue: "apple", bundleRawValue: "elevenlabs") == .onDevice)
        #expect(VoiceSpeakProvider.resolved(storedRawValue: "macos", bundleRawValue: "elevenlabs") == .onDevice)
    }

    @Test func speakOnDeviceRoundTrips() {
        #expect(VoiceSpeakProvider.resolved(storedRawValue: "kokoro", bundleRawValue: "macos") == .onDevice)
    }

    @Test func listenInvalidStoredValueFallsBackToLocal() {
        #expect(
            VoiceListenProvider.resolved(
                storedRawValue: "not-a-provider",
                bundleRawValue: "apple"
            ) == .onDevice
        )
        #expect(
            VoiceListenProvider.resolved(
                storedRawValue: "not-a-provider",
                bundleRawValue: nil
            ) == .onDevice
        )
    }

    @Test func speakStoredPreferenceWinsOverLocalDefault() {
        #expect(
            VoiceSpeakProvider.resolved(
                storedRawValue: "elevenlabs",
                bundleRawValue: "macos"
            ) == .elevenLabs
        )
        #expect(
            VoiceSpeakProvider.resolved(
                storedRawValue: nil,
                bundleRawValue: nil
            ) == .onDevice
        )
        #expect(
            VoiceSpeakProvider.resolved(
                storedRawValue: "nope",
                bundleRawValue: nil
            ) == .onDevice
        )
    }

    @Test func speakFallsBackToBundleWhenNothingIsStored() {
        #expect(
            VoiceSpeakProvider.resolved(
                storedRawValue: nil,
                bundleRawValue: "elevenlabs"
            ) == .elevenLabs
        )
        #expect(
            VoiceSpeakProvider.resolved(
                storedRawValue: nil,
                bundleRawValue: "macos"
            ) == .onDevice
        )
    }

    @Test func speakInvalidStoredValueFallsBackToLocal() {
        #expect(
            VoiceSpeakProvider.resolved(
                storedRawValue: "not-a-provider",
                bundleRawValue: "elevenlabs"
            ) == .elevenLabs
        )
        #expect(
            VoiceSpeakProvider.resolved(
                storedRawValue: "not-a-provider",
                bundleRawValue: nil
            ) == .onDevice
        )
    }

    @Test func listenFactoryHonorsPreferredProvider() {
        let apple = SpeechToTextProviders.resolve(.apple)
        #expect(apple.displayName == "On-device")
    }

    @Test func listenFactoryFallsBackWhenOnDeviceIsMissing() {
        // Missing local models must never silently select Apple Speech.
        let provider = SpeechToTextProviders.resolve(.onDevice)
        #expect(provider.displayName == "On-device")
        #expect(SpeechToTextProviders.fallback(after: provider) == nil)
    }

    @Test func selectedLanguageUsesMatchingLocalEngineAndCloudHint() {
        let french = SpeechToTextProviders.resolve(.onDevice, language: "fr") as? ParakeetTranscriptionProvider
        #expect(french?.languageCode == "fr")
        let japanese = SpeechToTextProviders.resolve(.onDevice, language: "ja-JP") as? AppleSpeechTranscriptionProvider
        #expect(japanese?.languageIdentifier == "ja-JP")
        #expect(japanese?.needsSpeechRecognitionPermission == true)
        #expect(DictationLanguage.scribeCode(for: "ne-NP") == "nep")
        #expect(DictationLanguage.scribeCode(for: "yue-Hant-HK") == "yue")
        #expect(DictationLanguage.scribeCode(for: DictationLanguage.automatic) == nil)
    }

    @Test func localPickerIncludesRegionalSpeechLocalesAlongsideParakeetLanguages() {
        let options = Set(DictationLanguage.options(for: .onDevice))
        #expect(options.isSuperset(of: DictationLanguage.parakeetCodes))
        #expect(options.isSuperset(of: SFSpeechRecognizer.supportedLocales().map { $0.identifier(.bcp47) }))
        #expect(options.contains("en-AU"))
    }

    @Test func regionalSpeechUsesAppleWhenAvailableAndKeepsTheOriginalCloudSelection() {
        let language = "en-AU"
        let apple = AppleSpeechTranscriptionProvider(languageIdentifier: language)
        let local = SpeechToTextProviders.offlineFallback(language: language)
        if apple.isConfigured {
            #expect((local as? AppleSpeechTranscriptionProvider)?.languageIdentifier == language)
        } else {
            #expect((local as? ParakeetTranscriptionProvider)?.languageCode == "en")
        }

        let cloud = ElevenLabsScribeTranscriptionProvider(languageIdentifier: language)
        #expect(cloud.languageCode == "eng")
        #expect(cloud.languageIdentifier == language)
        let fallback = SpeechToTextProviders.fallback(after: cloud)
        if local.isConfigured {
            #expect(fallback?.displayName == local.displayName)
            if apple.isConfigured {
                #expect((fallback as? AppleSpeechTranscriptionProvider)?.languageIdentifier == language)
            }
        } else {
            #expect(fallback == nil)
        }
    }
}

@MainActor
struct VoiceProviderPersistenceTests {

    @Test func retiredMacSpeakingChoiceUsesTheLocalVoice() {
        let phononRuns = PhononEngine.unsupportedReason == nil
        for provider in [VoiceSpeakProvider.macOS, .onDevice] {
            let client = CompanionManager.makeSpeakingClient(for: provider, workerBaseURL: "http://localhost")
            // Never the Mac system voice: a Mac without Phonon stays quiet.
            #expect(phononRuns ? client is PhononTTSClient : client is QuietTTSClient)
            #expect(!(client is MacOSSpeechSynthesizerClient))
        }
    }

    @Test func kokoroStaysOffWhereAppleBNNSCrashesIt() {
        func reason(_ major: Int, _ minor: Int) -> String? {
            KokoroEngine.unsupportedReason(for: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
        }
        #expect(reason(26, 3) == nil)
        #expect(reason(26, 4) != nil)
        #expect(reason(26, 5) != nil)
        #expect(reason(26, 6) == nil)
        #expect(reason(27, 0) == nil)
        #expect(reason(27, 1) == nil)
    }

    @Test func companionDefaultsSpeakToLocalWhenNothingStored() {
        UserDefaults.standard.removeObject(forKey: CompanionManager.speakPreferenceKey)
        let manager = CompanionManager()
        #expect(manager.selectedSpeakProvider == .onDevice)
        UserDefaults.standard.removeObject(forKey: CompanionManager.speakPreferenceKey)
    }

    @Test func companionPersistsListenAndSpeakChoices() {
        UserDefaults.standard.removeObject(forKey: CompanionManager.listenPreferenceKey)
        UserDefaults.standard.removeObject(forKey: CompanionManager.speakPreferenceKey)
        let manager = CompanionManager()

        manager.setSelectedListenProvider(.apple)
        manager.setSelectedSpeakProvider(.elevenLabs)

        #expect(UserDefaults.standard.string(forKey: CompanionManager.listenPreferenceKey) == "parakeet")
        #expect(UserDefaults.standard.string(forKey: CompanionManager.speakPreferenceKey) == "elevenlabs")
        #expect(manager.selectedListenProvider == .onDevice)
        #expect(manager.selectedSpeakProvider == .elevenLabs)
        #expect(manager.voiceDictation.transcriptionProviderDisplayName == "On-device")

        UserDefaults.standard.removeObject(forKey: CompanionManager.listenPreferenceKey)
        UserDefaults.standard.removeObject(forKey: CompanionManager.speakPreferenceKey)
    }
}
