//
//  ChatReelSurfaceTests.swift
//  HeyMateTests
//
//  Every place that shows a reply in one line shows a reel's words, never
//  its ```reel source.
//

import CoreGraphics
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

    @Test func aWidePhotoStaysCentredInItsFrame() {
        let fill = ChatReelPhotoFraming.fill(image: CGSize(width: 800, height: 400), in: CGSize(width: 300, height: 200))
        #expect(fill.height == 200)
        #expect(fill.minY == 0)
        #expect(fill.midX == 150)
    }

    @Test func aTallPhotoKeepsItsUpperPartWhereFacesAre() {
        // A statue 600 wide, 900 tall, in a 580 x 290 frame: a centre crop shows its middle.
        let fill = ChatReelPhotoFraming.fill(image: CGSize(width: 600, height: 900), in: CGSize(width: 580, height: 290))
        #expect(fill.width == 580)
        #expect(fill.minY <= 0)
        #expect(fill.maxY >= 290)
        // The frame shows the band around a fifth of the way down, not the middle.
        let shownMiddle = (145 - fill.minY) / fill.height
        #expect(abs(shownMiddle - ChatReelPhotoFraming.focus) < 0.001)
    }

    @Test func aBarelyTallPhotoNeverShowsAGapAtTheTop() {
        let fill = ChatReelPhotoFraming.fill(image: CGSize(width: 600, height: 320), in: CGSize(width: 580, height: 290))
        #expect(fill.minY <= 0)
        #expect(fill.maxY >= 290)
    }
}
