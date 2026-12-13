//
//  ChatReelSurfaceTests.swift
//  HeyMateTests
//
//  Every place that shows a reply in one line shows a reel's words, never
//  its ```reel source.
//

import Foundation
import Testing
@testable import HeyMate

@MainActor
struct ChatReelSurfaceTests {
    private let reply = "```reel\n{\"verdict\":\"Tarts, cod, and pork\",\"sub\":\"three classics\"}\n{\"stop\":\"Pastel de nata\",\"photo\":\"Pastel de nata\"}\n```\nget a warm custard tart at belém."

    @Test func theMatesInboxPreviewsTheReelByItsWords() {
        let preview = NotchMatesInboxCard.plain(reply)
        #expect(preview.hasPrefix("Tarts, cod, and pork: three classics"))
        #expect(!preview.contains("```"))
        #expect(!preview.contains("{\""))
    }

    @Test func theNotchCardGetsTheReelTheChatHas() {
        let reply = GuidedReplyParser.parse(self.reply)
        #expect(reply.reel?.verdict?.title == "Tarts, cod, and pork")
        #expect(reply.spokenText.contains("custard tart"))
        #expect(!reply.spokenText.contains("verdict"))
    }
}
