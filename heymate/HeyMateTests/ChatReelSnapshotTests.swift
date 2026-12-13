//
//  ChatReelSnapshotTests.swift
//  HeyMateTests
//
//  Renders a reel reply to PNG for design review. Opt-in, like
//  UISnapshotTests: runs only when HEYMATE_SNAPSHOT_DIR is set (pass it as
//  TEST_RUNNER_HEYMATE_SNAPSHOT_DIR to xcodebuild). Photos come from the real
//  photo finder, so the run needs the network and a few seconds to settle.
//

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import HeyMate

@MainActor
struct ChatReelSnapshotTests {

    nonisolated private static var outputDirectory: URL? {
        ProcessInfo.processInfo.environment["HEYMATE_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
    }

    static let tripReply = """
    ```reel
    {"verdict":"Go with Route A","sub":"fly south, dawn on the bay","stamp":"7","stampSub":"nights"}
    {"runnerUp":"Route B","sub":"rail + Ninh Bình, 9 nights","ask":"show route B as a reel"}
    {"stop":"Hanoi","badge":"21 Mar","tag":"2 nights","photo":"Hoan Kiem Lake","ink":["lake, lunch, nap"],"caption":"land 07:10, gentle day","detail":"Car 45–60 min to Hoàn Kiếm after bags."}
    {"link":"car · 3h to the port","icon":"car"}
    {"stop":"Hạ Long Bay","badge":"23 Mar","tag":"1 night on the boat","photo":"Ha Long Bay","ink":["06:10 dawn deck"],"caption":"the reason for Route A"}
    {"link":"car to Nội Bài, fly 1h 15","icon":"plane"}
    {"stop":"Huế","badge":"24 Mar","tag":"2 nights","photo":"Meridian Gate Hue","ink":["walk in here"],"caption":"citadel, tombs, food"}
    {"stop":"Hội An","badge":"26 Mar","tag":"2 nights","photo":"Hoi An","ink":["lanterns after dark"],"caption":"old town, beach if you like"}
    {"branch":"Mỹ Sơn day trip, leave at 6","photo":"My Son Sanctuary"}
    {"next":"Check March flights","ask":"check March 2027 flights Hanoi to Hue"}
    {"next":"Add a beach day","ask":"add a beach day to route A"}
    ```
    I'd go with Route A: Hanoi, an overnight Hạ Long Bay cruise, a flight to Huế, then Hội An. It protects dawn on the bay.
    """

    static let recipeReply = """
    ```reel
    {"verdict":"Phở in 3½ hours","sub":"20 minutes of work","stamp":"4","stampSub":"bowls"}
    {"stop":"Char onion + ginger","badge":"0:00","sketch":"flame","ink":["till black spots"]}
    {"stop":"Toast the spices","badge":"0:15","sketch":"leaf","ink":["star anise ×4"],"caption":"dry pan, 2 min"}
    {"stop":"Simmer the bones","badge":"0:20","sketch":"pot","ink":["3 hours","skim the foam"]}
    {"bars":"time","rows":[["work","20 min",0.1,true],["waiting","3 h",1]]}
    {"note":"freeze the beef 20 min, it slices paper-thin"}
    {"stop":"Bowl it","badge":"3:30","photo":"Pho","ink":["pour it boiling"],"caption":"noodles, beef, broth, herbs"}
    ```
    Char the aromatics, toast the spices, simmer bones three hours, then pour boiling broth over raw beef.
    """

    @Test(.enabled(if: outputDirectory != nil))
    func tripReel() async throws {
        await Self.prefetchPhotos(in: Self.tripReply)
        try Self.render(reply: Self.tripReply, height: 1900, name: "chat-reel-trip")
    }

    @Test(.enabled(if: outputDirectory != nil))
    func recipeReel() async throws {
        await Self.prefetchPhotos(in: Self.recipeReply)
        try Self.render(reply: Self.recipeReply, height: 1500, name: "chat-reel-recipe")
    }

    /// A real reply saved from chats.json, rendered as the chat draws it.
    /// Pass its path as TEST_RUNNER_HEYMATE_REEL_REPLY_FILE.
    @Test(.enabled(if: outputDirectory != nil && ProcessInfo.processInfo.environment["HEYMATE_REEL_REPLY_FILE"] != nil))
    func savedReply() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["HEYMATE_REEL_REPLY_FILE"])
        let reply = try String(contentsOfFile: path, encoding: .utf8)
        await Self.prefetchPhotos(in: reply)
        try Self.render(reply: reply, height: 2900, name: "chat-reel-saved")
    }

    /// The notch card with a reel: the strip above the words it is playing.
    @Test(.enabled(if: outputDirectory != nil))
    func notchCardReel() async throws {
        guard let directory = Self.outputDirectory else { return }
        await Self.prefetchPhotos(in: Self.tripReply)
        let reel = try #require(ChatReelParser.firstReel(in: Self.tripReply))
        let words = "I'd go with Route A: Hanoi, an overnight Hạ Long Bay cruise, a flight to Huế, then Hội An."
        let height = NotchLayoutMath.captionHeight(textHeight: 40, hasProgress: false, hasReel: true)
        let card = HStack(alignment: .top, spacing: NotchLayoutMath.captionColumnSpacing) {
            Image(systemName: "text.bubble").font(.system(size: 11)).foregroundStyle(DS.Colors.accent)
                .frame(width: NotchLayoutMath.captionGlyphWidth, height: NotchLayoutMath.captionLineHeight)
            VStack(alignment: .leading, spacing: 0) {
                NotchReelStrip(reel: reel) {}
                    .frame(height: NotchLayoutMath.captionReelHeight - 8, alignment: .top)
                    .padding(.bottom, 8)
                Text(words).font(DS.Fonts.reading).foregroundStyle(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: NotchLayoutMath.captionTextWidth, alignment: .leading)
            Color.clear.frame(width: NotchLayoutMath.captionControlsWidth, height: 1)
        }
        .padding(.horizontal, NotchLayoutMath.captionHorizontalPadding)
        .padding(.top, NotchLayoutMath.captionTopPadding)
        .frame(width: NotchLayoutMath.captionWidth, height: height, alignment: .top)
        .background(Color.black)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22))
        .padding(30)
        .background(Color(white: 0.35))
        let size = CGSize(width: NotchLayoutMath.captionWidth + 60, height: height + 60)
        let hosting = NSHostingView(rootView: card.frame(width: size.width, height: size.height))
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        hosting.display()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("notch-reel.png"))
    }

    /// A reel reply in the Mates messenger, on its cream paper.
    @Test(.enabled(if: outputDirectory != nil))
    func matesThreadReel() async throws {
        await Self.prefetchPhotos(in: Self.tripReply)
        let reel = try #require(ChatReelParser.firstReel(in: Self.tripReply))
        let words = ChatReelParser.liftingReels(from: Self.tripReply)
        try Self.render(
            MatesReelBubble(reel: reel, words: words) {}
                .padding(12)
                .frame(width: 370)
                .background(DS.Colors.paper)
                .environment(\.colorScheme, .light),
            size: CGSize(width: 370, height: 330), name: "mates-reel")
    }

    /// Finds every photo first, so the picture shows them rather than placeholders.
    private static func prefetchPhotos(in reply: String) async {
        for case .reel(let source) in ChatMarkdownParser.segments(from: reply) {
            for case .stop(let stop) in ChatReelParser.parse(source).items {
                for query in [stop.photo].compactMap({ $0 }) + stop.branches.compactMap(\.photo) {
                    let photo = await ChatReelPhotoCache.shared.photo(for: query)
                    print("reel photo \(query): \(photo == nil ? "none" : "found")")
                }
            }
        }
    }

    private static func render<V: View>(_ view: V, size: CGSize, name: String) throws {
        guard let directory = outputDirectory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top))
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        hosting.display()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name).png"))
    }

    private static func render(reply: String, height: CGFloat, name: String) throws {
        guard let directory = outputDirectory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let size = CGSize(width: 640, height: height)
        let view = ChatMarkdownText(text: reply)
            .chatReplyBubble(unlessReel: reply)
            .frame(width: 580)
            .padding(30)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(DS.Colors.background)
            .environment(\.chatReplyAction) { _ in }
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        // Photos are cached by now: let tasks and layout settle.
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        hosting.layoutSubtreeIfNeeded()
        hosting.display()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
