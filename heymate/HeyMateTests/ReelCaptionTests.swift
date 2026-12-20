//
//  ReelCaptionTests.swift
//  HeyMateTests
//

import Foundation
import Testing
@testable import HeyMate

struct ReelCaptionTests {
    private let line = "Your sum **skips** this **45** because it's stored as **text**."

    @Test func boldWordsAndNumbersAreKeyWords() {
        let script = ReelCaptionScript(line)
        #expect(script.words.map(\.text) == ["Your", "sum", "skips", "this", "45", "because", "it's", "stored", "as", "text."])
        #expect(script.words.filter(\.isKey).map(\.text) == ["skips", "45", "text."])
    }

    @Test func chunksStayShortWithOneKeyWordEach() {
        let script = ReelCaptionScript(line)
        let chunks = script.chunks.map { script.words[$0].map(\.text).joined(separator: " ") }
        #expect(chunks == ["Your sum skips", "this 45", "because it's", "stored as", "text."])
        for range in script.chunks {
            #expect(range.count <= ReelCaptionScript.maximumChunkWords)
            #expect(script.words[range].filter(\.isKey).count <= 1)
        }
    }

    @Test func aChunkNeverEndsOnALeaningWord() {
        let script = ReelCaptionScript("Open the settings of the app.")
        let chunks = script.chunks.map { script.words[$0].map(\.text).joined(separator: " ") }
        #expect(chunks.first == "Open")
        #expect(!chunks.contains { ["the", "of"].contains($0.split(separator: " ").last.map(String.init) ?? "") })
    }

    @Test func aSentenceEndClosesTheChunk() {
        let script = ReelCaptionScript("Done. Now save it.")
        #expect(script.chunks.map { script.words[$0].map(\.text) } == [["Done."], ["Now", "save", "it."]])
    }

    @Test func wordTimesFollowSyllablesAndPauses() {
        let script = ReelCaptionScript("Hello, wonderful world.")
        let starts = script.wordStarts(secondsPerSyllable: 0.2)
        // hello = 2 syllables + comma pause, wonderful = 3.
        #expect(abs(starts[1] - (0.4 + 0.14)) < 0.001)
        #expect(abs(starts[2] - (0.4 + 0.14 + 0.6)) < 0.001)
        #expect(ReelCaptionScript.syllables(in: "45") == 3)
        #expect(ReelCaptionScript.syllables(in: "because") == 2)
    }

    @Test func controlTagsNeverReachTheCaption() {
        let script = ReelCaptionScript("Click **export** here. [POINT:120,40:export]")
        #expect(script.words.map(\.text) == ["Click", "export", "here."])
    }
}

extension ReelCaptionTests {
    @Test func aPlainSpokenSentenceStillGetsOneKeyWord() {
        let script = ReelCaptionScript("Open the inspector, then pick the color wheels. Done.")
        #expect(script.words.filter(\.isKey).map(\.text) == ["inspector,"])
        // A sentence that has a number keeps the number as its only key word.
        #expect(ReelCaptionScript("It costs 45 dollars because shipping is extra.").words.filter(\.isKey).map(\.text) == ["45"])
    }
}

extension ReelCaptionTests {
    @Test func wordsFollowWhereTheVoicePutEachSentence() throws {
        let script = ReelCaptionScript("Open the inspector. Then pick color wheels.")
        // The second sentence starts late: the voice took 2 s over the first.
        let progress = SpokenProgress(segments: [
            .init(text: "Open the inspector.", start: 0, speech: 2.0),
            .init(text: "Then pick color wheels.", start: 2.3, speech: 1.6),
        ], elapsed: 0, isFinished: false)
        let starts = try #require(script.wordStarts(following: progress, secondsPerSyllable: 0.25))
        #expect(starts[0] == 0)
        #expect(starts[3] == 2.3)
        // "inspector" is 3 of the first sentence's 6 syllables, so it starts halfway.
        #expect(abs(starts[2] - 1.0) < 0.001)
        #expect(starts == starts.sorted())
        #expect(starts.last! < 2.3 + 1.6)
    }

    @Test func aSentenceStillBeingMadeIsTimedByItsSyllables() throws {
        let script = ReelCaptionScript("Hello there.")
        let progress = SpokenProgress(segments: [.init(text: "Hello there.", start: 0.5, speech: nil)], elapsed: 0, isFinished: false)
        let starts = try #require(script.wordStarts(following: progress, secondsPerSyllable: 0.2))
        #expect(abs(starts[1] - (0.5 + 0.4)) < 0.001)
    }
}

extension ReelCaptionTests {
    @Test func aCommaLandsOnTheVoicesOwnSilence() throws {
        let script = ReelCaptionScript("Cats purr when relaxed, but also when hurt.")
        var segment = SpokenProgress.Segment(text: "Cats purr when relaxed, but also when hurt.", start: 1, speech: 3.6)
        segment.pauses = [0.3...0.36, 1.45...1.85]
        let starts = try #require(script.wordStarts(following: .init(segments: [segment], elapsed: 0, isFinished: false),
                                                     secondsPerSyllable: 0.25))
        // "but" starts the moment the longest silence ends.
        #expect(abs(starts[4] - (1 + 1.85)) < 0.001)
        #expect(starts[0] == 1)
        #expect(starts[3] < 1 + 1.45)
    }
}
