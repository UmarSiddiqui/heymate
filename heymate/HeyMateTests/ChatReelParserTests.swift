//
//  ChatReelParserTests.swift
//  HeyMateTests
//
//  The reel is HeyMate's default chat answer: a ```reel block of JSON lines
//  drawn as a verdict note and a dashed line of photo and sketch stops.
//

import Foundation
import Testing
@testable import HeyMate

struct ChatReelParserTests {

    private let trip = """
    {"verdict":"Go with Route A","sub":"fly south · 7 nights","stamp":"7","stampSub":"nights"}
    {"runnerUp":"Route B","sub":"rail + Ninh Bình","ask":"show route B as a reel"}
    {"stop":"Hanoi","badge":"21 Mar","tag":"2 nights","photo":"Hoan Kiem Lake Hanoi","ink":["lake, lunch, nap","the red bridge","a third label"],"caption":"land 07:10","detail":"Car 45 min to the lake."}
    {"link":"car · 3h to the port","icon":"car"}
    {"stop":"Hội An","badge":"26 Mar","photo":"Hoi An lanterns"}
    {"branch":"Mỹ Sơn day trip","photo":"My Son sanctuary"}
    {"bars":"weight","rows":[["Bose","235 g",0.6,true],["Max","385 g",1]]}
    {"note":"bring a light jacket"}
    {"next":"Check March flights","ask":"check March 2027 flights Hanoi to Hue"}
    """

    @Test func keepsAStopFoldedIntoTheVerdictLine() {
        let reel = ChatReelParser.parse(#"{"verdict":"a 3D formula one car","sub":"race red","stop":"open-wheel racer","badge":"3D","sketch":"car","ink":["low nose"]}"#)
        #expect(reel.verdict?.title == "a 3D formula one car")
        #expect(reel.verdict?.sub == "race red")
        guard case .stop(let stop)? = reel.items.first else {
            Issue.record("expected the folded stop")
            return
        }
        #expect(stop.title == "open-wheel racer")
        #expect(stop.sketch == "car")
        #expect(stop.ink == ["low nose"])
    }

    @Test func streamingTextNeverShowsAReelSource() {
        let reel = "```reel\n{\"verdict\":\"a red car\",\"sub\":\"open wheels\"}\n```\n\n"
        #expect(GuidedReplyParser.streamingDisplayText(reel + "```heymate\n{\"id\":\"car\"") == "")
        #expect(GuidedReplyParser.streamingDisplayText("```reel\n{\"verdict\":\"a red") == "")
        #expect(GuidedReplyParser.streamingDisplayText("Here it is.\n```re") == "Here it is.")
        #expect(GuidedReplyParser.streamingDisplayText(reel + "Parked beside your chat.") == "Parked beside your chat.")
    }

    @Test func readsEveryKindOfLine() {
        let reel = ChatReelParser.parse(trip)
        #expect(reel.verdict == .init(title: "Go with Route A", sub: "fly south · 7 nights", stamp: "7", stampSub: "nights"))
        #expect(reel.runnerUp?.ask == "show route B as a reel")
        #expect(reel.items.count == 5)
        guard case .stop(let hanoi) = reel.items[0] else { Issue.record("first item is not a stop"); return }
        #expect(hanoi.badge == "21 Mar")
        #expect(hanoi.photo == "Hoan Kiem Lake Hanoi")
        #expect(hanoi.ink == ["lake, lunch, nap", "the red bridge"])
        #expect(reel.items[1] == .link(.init(text: "car · 3h to the port", icon: "car")))
        guard case .bars(let bars) = reel.items[3] else { Issue.record("fourth item is not bars"); return }
        #expect(bars.rows.map(\.label) == ["Bose", "Max"])
        #expect(bars.rows.first?.isBest == true)
        #expect(reel.items[4] == .note("bring a light jacket"))
        #expect(reel.next == [.init(label: "Check March flights", ask: "check March 2027 flights Hanoi to Hue")])
    }

    @Test func aBranchHangsOffTheStopBeforeIt() {
        let reel = ChatReelParser.parse(trip)
        guard case .stop(let hoiAn) = reel.items[2] else { Issue.record("third item is not a stop"); return }
        #expect(hoiAn.branches == [.init(text: "Mỹ Sơn day trip", photo: "My Son sanctuary", sketch: nil)])
    }

    @Test func aReelStillStreamingDrawsItsFinishedLines() throws {
        let partial = "Here it is.\n```reel\n" + trip.components(separatedBy: "\n").prefix(3).joined(separator: "\n") + "\n{\"stop\":\"Hội"
        let reel = try #require(ChatReelParser.firstReel(in: partial))
        #expect(reel.verdict?.title == "Go with Route A")
        #expect(reel.runnerUp?.title == "Route B")
        #expect(reel.items.count == 1)
    }

    @Test func aHalfWrittenLineMidStreamIsSkipped() {
        let streaming = """
        {"verdict":"Phở in 3½ hours"}
        {"stop":"Char onion","badge":"0:00","sketch":"fla
        """
        let reel = ChatReelParser.parse(streaming)
        #expect(reel.verdict?.title == "Phở in 3½ hours")
        #expect(reel.items.isEmpty)
        #expect(!reel.isEmpty)
    }

    @Test func aPrettyPrintedArrayStillParses() {
        let array = """
        [
          {"verdict": "Bose, for flights"},
          {"stop": "weight", "sketch": "scale"}
        ]
        """
        let reel = ChatReelParser.parse(array)
        #expect(reel.verdict?.title == "Bose, for flights")
        #expect(reel.items.count == 1)
    }

    @Test func nothingDrawableIsEmpty() {
        #expect(ChatReelParser.parse("not json at all").isEmpty)
        #expect(ChatReelParser.parse("{\"next\":\"only a button\"}").isEmpty)
    }

    @Test func aReelFenceIsItsOwnSegment() {
        let reply = "```reel\n{\"verdict\":\"Go\"}\n```\nThe full answer."
        #expect(ChatMarkdownParser.segments(from: reply) == [.reel("{\"verdict\":\"Go\"}"), .prose("The full answer.")])
        #expect(ChatReplyText.hasReel(reply))
        #expect(!ChatReplyText.hasReel("```reel\nnope\n```"))
        #expect(!ChatReplyText.hasReel("plain words"))
    }

    @Test func copiedTextSpellsTheReelOut() {
        let reply = "```reel\n" + trip + "\n```\nWritten answer."
        let copied = ChatReplyText.readableMarkdown(reply)
        #expect(copied.contains("**Go with Route A**: fly south · 7 nights"))
        #expect(copied.contains("- 21 Mar · Hanoi (2 nights): land 07:10; lake, lunch, nap; the red bridge; Car 45 min to the lake."))
        #expect(copied.contains("→ car · 3h to the port"))
        #expect(copied.hasSuffix("Written answer."))
        #expect(!copied.contains("{\""))
    }

    @Test func unknownSketchNamesFallBackToAScribble() {
        #expect(ChatReelSketch.symbol(for: "car") == "car.side")
        #expect(ChatReelSketch.symbol(for: "definitely-not-a-symbol") == "scribble")
        #expect(ChatReelSketch.symbol(for: nil) == "scribble")
    }

    @Test func everyQuestionIsAReelWhetherReadOrHeard() {
        for prompt in [CompanionPrompts.readingStyle, CompanionPrompts.voiceStyle] {
            #expect(prompt.contains("every answer to a question is a reel"))
            #expect(prompt.contains("```reel"))
            #expect(prompt.contains("a single fact, a yes or no, an opinion or a word's meaning is a small reel"))
        }
        #expect(CompanionPrompts.readingStyle.contains("the fallback, only when a reel truly can't carry the answer"))
        #expect(CompanionPrompts.readingStyle.contains("it is folded under the reel"))
        #expect(CompanionPrompts.voiceStyle.contains("never read aloud"))
        // The little text a reel carries must add something, not restate it.
        #expect(CompanionPrompts.readingStyle.contains("\"caption\" is the line that earns the reel"))
        #expect(!CompanionPrompts.voiceStyle.contains("it is folded under the reel"))
    }

    @Test func aReelIsNeverSpoken() {
        let reply = "```reel\n{\"verdict\":\"Go with Route A\",\"sub\":\"fly south\"}\n{\"stop\":\"Hanoi\"}\n```\ni'd go with route a, it saves a day."
        #expect(ChatReelParser.liftingReels(from: reply) == "i'd go with route a, it saves a day.")
        // Only a reel: its verdict is what gets said.
        #expect(ChatReelParser.liftingReels(from: "```reel\n{\"verdict\":\"Go with Route A\",\"sub\":\"fly south\"}\n```") == "Go with Route A. fly south")
        // Still streaming, the half-written block is not read out either.
        #expect(ChatReelParser.liftingReels(from: "Sure.\n```reel\n{\"verdict\":\"Go") == "Sure.")
        #expect(ChatReelParser.liftingReels(from: "no reel here") == "no reel here")
    }
}
