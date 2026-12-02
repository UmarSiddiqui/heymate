//
//  SilentModeTests.swift
//  HeyMateTests
//
//  Silent mode must keep every spoken line quiet while it is on, pass speech
//  through untouched while it is off, and be reachable by a typed command.
//

import Foundation
import Testing
@testable import HeyMate

@MainActor
struct SilentModeTests {

    private final class RecordingTTSClient: TTSClient {
        var spokenTexts: [String] = []
        var stopPlaybackCallCount = 0
        var isPlaying: Bool { false }

        func speakText(_ text: String) async throws {
            spokenTexts.append(text)
        }

        func stopPlayback() {
            stopPlaybackCallCount += 1
        }
    }

    @Test func speechIsSwallowedWhileSilentModeIsOn() async throws {
        let recordingClient = RecordingTTSClient()
        let silentClient = SilentModeAwareTTSClient(wrapping: recordingClient, isSilentModeEnabled: { true })

        try await silentClient.speakText("hello")

        #expect(recordingClient.spokenTexts.isEmpty)
    }

    @Test func speechPassesThroughWhileSilentModeIsOff() async throws {
        let recordingClient = RecordingTTSClient()
        let silentClient = SilentModeAwareTTSClient(wrapping: recordingClient, isSilentModeEnabled: { false })

        try await silentClient.speakText("hello")

        #expect(recordingClient.spokenTexts == ["hello"])
    }

    @Test func togglingTakesEffectWithoutRebuildingTheClient() async throws {
        let recordingClient = RecordingTTSClient()
        var isSilent = false
        let silentClient = SilentModeAwareTTSClient(wrapping: recordingClient, isSilentModeEnabled: { isSilent })

        try await silentClient.speakText("first")
        isSilent = true
        try await silentClient.speakText("second")

        #expect(recordingClient.spokenTexts == ["first"])
    }

    @Test func stopPlaybackAlwaysReachesTheWrappedClient() {
        let recordingClient = RecordingTTSClient()
        let silentClient = SilentModeAwareTTSClient(wrapping: recordingClient, isSilentModeEnabled: { true })

        silentClient.stopPlayback()

        #expect(recordingClient.stopPlaybackCallCount == 1)
    }

    @Test func preferenceDefaultsToOffAndPersists() {
        UserDefaults.standard.removeObject(forKey: SilentModePreferences.userDefaultsKey)
        #expect(SilentModePreferences.isEnabled == false)

        SilentModePreferences.isEnabled = true
        #expect(UserDefaults.standard.bool(forKey: SilentModePreferences.userDefaultsKey) == true)

        UserDefaults.standard.removeObject(forKey: SilentModePreferences.userDefaultsKey)
    }

    @Test func silentModeSwapsTheVoiceStyleForAReadingStyle() {
        let voicePrompt = CompanionManager.companionResponseSystemPrompt(isSilentModeEnabled: false)
        let readingPrompt = CompanionManager.companionResponseSystemPrompt(isSilentModeEnabled: true)

        #expect(voicePrompt.contains("spoken aloud via text-to-speech"))
        #expect(!readingPrompt.contains("spoken aloud via text-to-speech"))
        #expect(readingPrompt.contains("fenced code block"))
        // Pointing and drawing must survive in both styles.
        #expect(voicePrompt.contains("[POINT:x,y:label]"))
        #expect(readingPrompt.contains("[POINT:x,y:label]"))
        #expect(voicePrompt.contains(#""op":"target""#))
        #expect(readingPrompt.contains(#""op":"target""#))
    }

    @Test func aLiveTalkTurnCarriesTheStyleUnlessNobodyIsListening() {
        #expect(CompanionPrompts.talkStyle(isSilentModeEnabled: false, isUnattended: false) == CompanionPrompts.voiceStyle)
        #expect(CompanionPrompts.talkStyle(isSilentModeEnabled: true, isUnattended: false) == CompanionPrompts.readingStyle)
        #expect(CompanionPrompts.talkStyle(isSilentModeEnabled: false, isUnattended: true) == nil)
    }

    /// Every drawing the prompts show the model must be one the compiler accepts.
    @Test func everyDrawingExampleInThePromptsCompiles() throws {
        let prompt = CompanionPrompts.response(isSilentModeEnabled: false)
        let blocks = prompt.components(separatedBy: ExplanationProgram.fence).dropFirst()
        #expect(blocks.count >= 4)
        for block in blocks {
            let compiled = try #require(ExplanationProgram.compile(ExplanationProgram.fence + block))
            #expect(compiled.error == nil)
            #expect(compiled.closed)
            #expect(!compiled.lines.isEmpty)
        }
    }

    @Test func aModelWrittenScriptIsSpokenButNeverRun() {
        let js = "sure.\n```js\nstep(1); say('hello there.')\nfetch('https://example.com')\n```"
        let untrusted = GuidedReplyParser.parse(js)
        #expect(untrusted.explainerProgram == nil)
        #expect(untrusted.steps.contains { $0.text.contains("hello there") })
        #expect(GuidedReplyParser.parse(js, trustedProgram: true).explainerProgram != nil)
        let data = ExplanationProgram.fence + #"{"id":"a","say":"Look here.","ops":[{"op":"point","args":[10,10,"spot"]}]}"# + "\n```"
        #expect(GuidedReplyParser.parse(data).explainerProgram != nil)
    }

    @Test func aFlowArrowIsAPartTheCompilerAccepts() throws {
        let reply = ExplanationProgram.fence + #"""
        {"id":"a","say":"Air moves through.","ops":[{"op":"figure","id":"f","args":[10,10,400,300,{"spin":0.3}]},{"op":"part","figure":"f","id":"air","kind":"arrow","options":{"points":[[-1,0,0],[1,0,0]],"r":0.03,"mat":"glow:orange"}}]}
        """# + "\n```"
        let compiled = try #require(ExplanationProgram.compile(reply))
        #expect(compiled.error == nil)
        #expect(compiled.source.contains(".arrow("))
    }

    /// 2026-12-02: a follow-up biryani drawing failed with "Drawing beat 1
    /// contains an invalid or unsupported command" because the model dropped
    /// one bracket from every arrow's point list.
    @Test func anArrowMissingItsPointListBracketStillDraws() throws {
        let reply = ExplanationProgram.fence + #"""
        {"id":"rice-step","say":"next, soak the rice.","ops":[{"op":"rect","id":"rice-box","args":[260,555,390,90,{"tone":"blue"}]},{"op":"arrow","args":[[455,520],[455,547]],{"tone":"blue"}]},{"op":"text","args":[285,580,"2  parboil rice",{"size":24}]}]}
        {"id":"flat","say":"then layer it.","ops":[{"op":"arrow","id":"a2","args":[[660,725],[835,725],{"tone":"orange"}]}]}
        """# + "\n```"
        let compiled = try #require(ExplanationProgram.compile(reply))
        #expect(compiled.error == nil)
        #expect(compiled.lines.count == 2)
        #expect(compiled.source.contains("arrow([[455,520],[455,547]],{\"tone\":\"blue\"})"))
        #expect(compiled.source.contains("arrow([[660,725],[835,725]],{\"tone\":\"orange\"})"))
        #expect(compiled.rows.allSatisfy { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) != nil })

        let broken = ExplanationProgram.fence + #"{"id":"x","say":"bad.","ops":[{"op":"rect","args":[1,2,3]],{"tone":"blue"}]}"# + "\n```"
        #expect(try #require(ExplanationProgram.compile(broken)).error != nil)
    }

    @Test func speakersOfferOnlyWhenEveryConditionHolds() {
        #expect(SilentModePreferences.shouldOfferSilentMode(
            isSilentModeEnabled: false, isSuggestionDismissed: false,
            hasOfferedThisSession: false, isPlayingThroughBuiltInSpeakers: true
        ))
        #expect(!SilentModePreferences.shouldOfferSilentMode(
            isSilentModeEnabled: false, isSuggestionDismissed: false,
            hasOfferedThisSession: false, isPlayingThroughBuiltInSpeakers: false
        ))
        #expect(!SilentModePreferences.shouldOfferSilentMode(
            isSilentModeEnabled: true, isSuggestionDismissed: false,
            hasOfferedThisSession: false, isPlayingThroughBuiltInSpeakers: true
        ))
        #expect(!SilentModePreferences.shouldOfferSilentMode(
            isSilentModeEnabled: false, isSuggestionDismissed: true,
            hasOfferedThisSession: false, isPlayingThroughBuiltInSpeakers: true
        ))
        #expect(!SilentModePreferences.shouldOfferSilentMode(
            isSilentModeEnabled: false, isSuggestionDismissed: false,
            hasOfferedThisSession: true, isPlayingThroughBuiltInSpeakers: true
        ))
    }

    @Test func slashSilentAndQuietResolveToTheToggle() {
        #expect(CommandBarParser.parse("/silent") == .slashCommand(.silent, argument: ""))
        #expect(CommandBarParser.parse("/quiet") == .slashCommand(.silent, argument: ""))
    }
}
