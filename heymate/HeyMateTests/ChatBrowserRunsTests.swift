//
//  ChatBrowserRunsTests.swift
//  HeyMateTests
//
//  The live browser card's record of a turn: plain step sentences, one run
//  per turn, pictures kept off the model's text, sign-in pages spotted.
//

import AppKit
import Foundation
import Testing
@testable import HeyMate

@MainActor
struct ChatBrowserRunsTests {

    private func owner() -> (String, UUID) {
        let chat = UUID()
        return (UUID().uuidString + "/" + chat.uuidString, chat)
    }

    @Test func stepsReadAsPlainSentencesAndNeverEchoTypedText() {
        let field = BrowserElement(ref: 2, role: "textbox", name: "Search")
        #expect(ChatBrowserRuns.describe(.open(URL(string: "https://www.github.com/x")!), element: nil, isError: false) == "Opened github.com")
        #expect(ChatBrowserRuns.describe(.click(tabID: 1, ref: 3), element: BrowserElement(ref: 3, role: "link", name: "Performance"), isError: false)
                == "Clicked “Performance”")
        let typed = ChatBrowserRuns.describe(.type(tabID: 1, ref: 2, text: "my secret plan", submit: true), element: field, isError: false)
        #expect(typed == "Typed into “Search” and searched")
        #expect(typed?.contains("secret") == false)
        #expect(ChatBrowserRuns.describe(.tabs, element: nil, isError: false) == nil)
        #expect(ChatBrowserRuns.describe(.end, element: nil, isError: false) == nil)
        #expect(ChatBrowserRuns.describe(.back(tabID: 1), element: nil, isError: true)?.hasPrefix("Couldn't finish") == true)
    }

    @Test func oneRunPerTurnWithPicturesAndARereadOnlyRefreshes() throws {
        let store = ChatBrowserRuns.shared
        let (key, chat) = owner()
        let picture = try #require(Self.jpegBase64())
        store.record(owner: key, scope: "t1", command: .open(URL(string: "https://example.com")!), element: nil,
                     result: ["ok": true, "result": ["tabId": 7, "url": "https://example.com/", "title": "Example", "preview": picture]],
                     isError: false)
        store.record(owner: key, scope: "t1", command: .snapshot(tabID: 7), element: nil,
                     result: ["ok": true, "result": ["tabId": 7, "url": "https://example.com/", "title": "Example"]], isError: false)
        store.record(owner: key, scope: "t1", command: .tabs, element: nil, result: ["ok": true], isError: false)

        let run = try #require(store.liveRun(forChat: chat))
        #expect(run.frames.count == 1)
        #expect(run.frames[0].image != nil)
        #expect(run.frames[0].tabID == 7)
        #expect(run.hosts == ["example.com"])

        store.finish(owner: key, scope: "t1")
        #expect(store.liveRun(forChat: chat) == nil)
        store.record(owner: key, scope: "t2", command: .open(URL(string: "https://example.org")!), element: nil,
                     result: ["ok": true, "result": ["tabId": 8, "url": "https://example.org/"]], isError: false)
        #expect(store.runs(forChat: chat).count == 2)
        store.finish(owner: key, scope: "t2")
    }

    @Test func signInPagesAreRecognised() {
        func frame(_ url: String) -> ChatBrowserFrame {
            ChatBrowserFrame(date: .now, action: "", url: url, title: "", image: nil, failed: false)
        }
        #expect(frame("https://accounts.google.com/v3/signin/identifier").looksLikeSignIn)
        #expect(frame("https://github.com/login").looksLikeSignIn)
        #expect(!frame("https://search.google.com/search-console/performance").looksLikeSignIn)
        #expect(ChatBrowserRuns.chatID(fromOwner: "\(UUID().uuidString)/not-a-uuid") == nil)
    }

    private static func jpegBase64() -> String? {
        let image = NSImage(size: NSSize(width: 8, height: 8))
        image.lockFocus(); NSColor.green.setFill(); NSRect(x: 0, y: 0, width: 8, height: 8).fill(); image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .jpeg, properties: [:]) else { return nil }
        return data.base64EncodedString()
    }
}
