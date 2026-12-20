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
