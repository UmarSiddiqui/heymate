//
//  ChatBrowserRuns.swift
//  HeyMate
//
//  What a chat's turn did in the user's Chrome, step by step, for the live
//  browser card in that chat: one plain sentence per step, the page it was
//  on, and the small picture the extension sends back after the step (0.5.3
//  and later; older extensions just leave the picture out). Runs live in
//  memory for this session only and are capped, so pictures never pile up.
//

import AppKit
import Combine
import Foundation

struct ChatBrowserFrame: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    /// One plain sentence: "Clicked “Performance”".
    var action: String
    var url: String
    var title: String
    var tabID: Int?
    var image: NSImage?
    var failed: Bool

    var host: String {
        guard let host = URL(string: url)?.host?.lowercased() else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// A page that asks the user to sign in, which only they can do.
    var looksLikeSignIn: Bool {
        guard let address = URL(string: url) else { return false }
        let host = address.host?.lowercased() ?? ""
        let path = address.path.lowercased()
        let words = ["signin", "sign-in", "sign_in", "login", "log-in", "auth", "sso"]
        if host.hasPrefix("accounts.") || host.hasPrefix("login.") || host.hasPrefix("auth.") || host.hasPrefix("idmsa.") { return true }
        return words.contains { path.contains($0) }
    }

    static func == (lhs: ChatBrowserFrame, rhs: ChatBrowserFrame) -> Bool {
        lhs.id == rhs.id && lhs.action == rhs.action && lhs.url == rhs.url && lhs.image === rhs.image
    }
}

struct ChatBrowserRun: Identifiable, Equatable {
    let id = UUID()
    let chatID: UUID?
    let owner: String
    let scope: String
    let startedAt: Date
    var endedAt: Date?
    var frames: [ChatBrowserFrame] = []

    var isLive: Bool { endedAt == nil }
    var latest: ChatBrowserFrame? { frames.last }
    var latestImage: NSImage? { frames.last(where: { $0.image != nil })?.image }

    /// Sites in the order they were first visited.
    var hosts: [String] {
        var seen: [String] = []
        for frame in frames where !frame.host.isEmpty && !seen.contains(frame.host) { seen.append(frame.host) }
        return seen
    }

    var duration: TimeInterval { (endedAt ?? Date()).timeIntervalSince(startedAt) }
}

@MainActor
final class ChatBrowserRuns: ObservableObject {
    static let shared = ChatBrowserRuns()

    /// Off sends no picture request to the extension.
    static let previewsKey = "chatBrowserPreviews"
    static var previewsEnabled: Bool {
        UserDefaults.standard.object(forKey: previewsKey) as? Bool ?? true
    }

    static let maximumRuns = 16
    static let maximumFrames = 60

    @Published private(set) var runs: [ChatBrowserRun] = []

    private init() {}

    func runs(forChat chatID: UUID) -> [ChatBrowserRun] {
        runs.filter { $0.chatID == chatID && !$0.frames.isEmpty }
    }

    func liveRun(forChat chatID: UUID) -> ChatBrowserRun? {
        runs.last { $0.chatID == chatID && $0.isLive && !$0.frames.isEmpty }
    }

    /// Records one finished browser step. `tabs`, `end` and `keep` are
    /// bookkeeping, not something worth watching, so they add nothing.
    func record(owner: String, scope: String, command: BrowserCommand, element: BrowserElement?,
                result: [String: Any], isError: Bool, now: Date = Date()) {
        guard let action = Self.describe(command, element: element, isError: isError) else { return }
        let body = result["result"] as? [String: Any] ?? [:]
        // A tab opened a moment ago can report an empty address; the address it was sent to is still right.
        let reported = (body["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let requested: String? = {
            switch command {
            case .open(let target), .navigate(_, let target): return target.absoluteString
            default: return nil
            }
        }()
        let url = reported ?? requested ?? runs.last(where: { $0.owner == owner && $0.scope == scope })?.latest?.url ?? ""
        let title = body["title"] as? String ?? ""
        let tabID = (body["tabId"] as? Int) ?? command.tabID
        let image = (body["preview"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:))

        var index = runs.lastIndex { $0.owner == owner && $0.scope == scope && $0.isLive }
        if index == nil {
            runs.append(ChatBrowserRun(chatID: Self.chatID(fromOwner: owner), owner: owner, scope: scope, startedAt: now))
            if runs.count > Self.maximumRuns { runs.removeFirst(runs.count - Self.maximumRuns) }
            index = runs.count - 1
        }
        guard let index else { return }
        var run = runs[index]
        // Reading the page just acted on adds no new step, only a fresher picture.
        if case .snapshot = command, let last = run.frames.last, last.url == url, !isError {
            run.frames[run.frames.count - 1].image = image ?? last.image
            if !title.isEmpty { run.frames[run.frames.count - 1].title = title }
        } else {
            run.frames.append(ChatBrowserFrame(date: now, action: action, url: url, title: title, tabID: tabID,
                                               image: image ?? (isError ? run.latestImage : nil), failed: isError))
            if run.frames.count > Self.maximumFrames {
                // Keep the first frame (where it started) and the most recent ones.
                run.frames.remove(at: 1)
            }
        }
        runs[index] = run
    }

    func finish(owner: String, scope: String, now: Date = Date()) {
        for index in runs.indices where runs[index].owner == owner && runs[index].scope == scope && runs[index].isLive {
            runs[index].endedAt = now
        }
    }

    /// Owner keys are "mateID/chatID".
    nonisolated static func chatID(fromOwner owner: String) -> UUID? {
        owner.split(separator: "/").last.flatMap { UUID(uuidString: String($0)) }
    }

    /// The sentence a step shows as, or nil for steps not worth showing.
    static func describe(_ command: BrowserCommand, element: BrowserElement?, isError: Bool) -> String? {
        let label = element.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let quoted = label.map { "“\(String($0.prefix(60)))”" }
        let sentence: String?
        switch command {
        case .tabs, .end, .keep: sentence = nil
        case .open(let url): sentence = "Opened \(host(url))"
        case .navigate(_, let url): sentence = "Went to \(host(url))"
        case .snapshot: sentence = "Read the page"
        case .extract: sentence = "Read the page"
        case .click: sentence = quoted.map { "Clicked \($0)" } ?? "Clicked on the page"
        case .type(_, _, _, let submit):
            // Never echo what was typed: it may be personal.
            let target = element?.secret == true ? nil : quoted
            sentence = (target.map { "Typed into \($0)" } ?? "Typed into a field") + (submit ? " and searched" : "")
        case .scroll(_, let up): sentence = up ? "Scrolled up" : "Scrolled down"
        case .press(_, let key): sentence = "Pressed \(key)"
        case .back: sentence = "Went back"
        case .waitFor: sentence = "Waited for the page"
        case .show: sentence = "Brought the tab to the front"
        case .close: sentence = "Closed a tab"
        case .upload(_, _, let paths): sentence = paths.count == 1 ? "Uploaded a file" : "Uploaded \(paths.count) files"
        case .download: sentence = "Downloaded a file"
        case .dialog(_, let accept, _): sentence = accept ? "Answered a page dialog" : "Dismissed a page dialog"
        }
        guard let sentence else { return nil }
        return isError ? "Couldn't finish: " + sentence.prefix(1).lowercased() + sentence.dropFirst() : sentence
    }

    private static func host(_ url: URL) -> String {
        guard let host = url.host?.lowercased() else { return "the page" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
